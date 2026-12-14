import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ outWindowID: UnsafeMutablePointer<CGWindowID>) -> AXError

@MainActor
final class PlatformWindows {
    struct ActiveWindow {
        let windowID: CGWindowID
        let pid: pid_t
        let appName: String
        let title: String
        let originalPosition: CGPoint
        let originalSize: CGSize
    }

    struct WindowEntry {
        let id: CGWindowID
        let pid: pid_t
        let appName: String
        let title: String
        let frame: CGRect
        let onVirtualDisplay: Bool
        let active: Bool

        var jsonObject: [String: Any] {
            [
                "id": Int(id),
                "pid": Int(pid),
                "app": appName,
                "title": title,
                "width": Int(frame.width.rounded()),
                "height": Int(frame.height.rounded()),
                "onVirtual": onVirtualDisplay,
                "active": active,
            ]
        }
    }

    private static let ignoredOwners: Set<String> = [
        "Window Server",
        "Dock",
        "Control Center",
        "Notification Center",
        "SystemUIServer",
        "Spotlight",
        "Wallpaper",
        "loginwindow",
        "ScreenSaverEngine",
        "TailRemote",
    ]

    private(set) var activeWindow: ActiveWindow?

    func activeWindowID() -> CGWindowID? {
        guard let active = activeWindow else { return nil }
        // Verify the window still exists; if closed, clear stale state.
        if findAXWindow(windowID: active.windowID, pid: active.pid) == nil {
            activeWindow = nil
            return nil
        }
        return active.windowID
    }

    /// Lists normal, movable on-screen windows across all apps.
    func list(virtualDisplayID: CGDirectDisplayID?) -> [WindowEntry] {
        let virtualBounds = virtualDisplayID.map { CGDisplayBounds($0) }
        let currentActiveID = activeWindowID()
        let myPID = getpid()

        guard let rawList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }

        // Cache AX window titles by CGWindowID when Accessibility is granted so apps
        // that leave kCGWindowName empty still show real window titles.
        let axTitles = AXIsProcessTrusted() ? fetchAXTitlesByWindowID(from: rawList, myPID: myPID) : [:]

        var entries: [WindowEntry] = []
        var seen: Set<CGWindowID> = []

        for info in rawList {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != myPID else { continue }
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            if ((info[kCGWindowAlpha as String] as? Double) ?? 1.0) <= 0.01 { continue }
            guard let rawID = info[kCGWindowNumber as String] as? UInt32 else { continue }
            let wid = CGWindowID(rawID)
            guard !seen.contains(wid) else { continue }

            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: boundsDict),
                  rect.width >= 120, rect.height >= 80 else {
                continue
            }

            let owner = (info[kCGWindowOwnerName as String] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if owner.isEmpty || Self.ignoredOwners.contains(owner) { continue }

            // Skip background-only/accessory processes unless they are the currently active window.
            if let app = NSRunningApplication(processIdentifier: pid),
               app.activationPolicy != .regular,
               wid != currentActiveID {
                continue
            }

            let cgTitle = (info[kCGWindowName as String] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = !cgTitle.isEmpty ? cgTitle : (axTitles[wid] ?? "")

            let center = CGPoint(x: rect.midX, y: rect.midY)
            let onVirtual = virtualBounds?.contains(center) ?? false

            seen.insert(wid)
            entries.append(WindowEntry(
                id: wid,
                pid: pid,
                appName: owner,
                title: title.isEmpty ? owner : title,
                frame: rect,
                onVirtualDisplay: onVirtual,
                active: wid == currentActiveID
            ))
        }

        return entries
    }

    /// Moves the chosen window onto the virtual display (creating it if needed) and
    /// restores any previously isolated window back to its original screen and frame.
    func activate(
        windowID: CGWindowID,
        displays: PlatformDisplays,
        fallbackWidth: Int = 1920,
        fallbackHeight: Int = 1080,
        fallbackHiDPI: Bool = true
    ) async throws -> (active: ActiveWindow, virtualDisplayID: CGDirectDisplayID) {
        guard AXIsProcessTrusted() else {
            throw PlatformError("Accessibility permission is required to move windows to the virtual display.", status: 403)
        }

        // Ensure a virtual display exists.
        let virtualID: CGDirectDisplayID
        if let existing = displays.resolve("virtual") {
            virtualID = existing
        } else {
            try await displays.setVirtual(width: fallbackWidth, height: fallbackHeight, hiDPI: fallbackHiDPI)
            guard let created = displays.resolve("virtual") else {
                throw PlatformError("Could not create the virtual display.", status: 500)
            }
            virtualID = created
        }

        // If already active, just refit and raise it.
        if let current = activeWindow, current.windowID == windowID {
            if let axWin = findAXWindow(windowID: windowID, pid: current.pid) {
                let targetFrame = Self.usableFrame(for: virtualID)
                applyFrame(axWindow: axWin, origin: targetFrame.origin, size: targetFrame.size)
                focusWindow(axWindow: axWin, pid: current.pid)
                return (current, virtualID)
            }
            activeWindow = nil
        }

        // Locate the target window info before moving anything.
        let windows = list(virtualDisplayID: virtualID)
        guard let target = windows.first(where: { $0.id == windowID }) else {
            throw PlatformError("Window not found or no longer on screen.", status: 404)
        }
        guard let targetAX = findAXWindow(windowID: target.id, pid: target.pid) else {
            throw PlatformError("Cannot control this window via Accessibility.", status: 422)
        }

        // Restore previously isolated window before moving the new one in.
        restoreActive()

        let origPos = axPosition(targetAX) ?? target.frame.origin
        let origSize = axSize(targetAX) ?? target.frame.size

        // Unminimize if needed, then move & fit onto the virtual display.
        AXUIElementSetAttributeValue(targetAX, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        let targetFrame = Self.usableFrame(for: virtualID)
        applyFrame(axWindow: targetAX, origin: targetFrame.origin, size: targetFrame.size)
        focusWindow(axWindow: targetAX, pid: target.pid)

        let active = ActiveWindow(
            windowID: target.id,
            pid: target.pid,
            appName: target.appName,
            title: target.title,
            originalPosition: origPos,
            originalSize: origSize
        )
        activeWindow = active
        return (active, virtualID)
    }

    /// Re-fits the currently active window to the virtual display (e.g. after resolution change).
    func refitActive(virtualDisplayID: CGDirectDisplayID) {
        guard let active = activeWindow,
              AXIsProcessTrusted(),
              let axWin = findAXWindow(windowID: active.windowID, pid: active.pid) else {
            return
        }
        let targetFrame = Self.usableFrame(for: virtualDisplayID)
        applyFrame(axWindow: axWin, origin: targetFrame.origin, size: targetFrame.size)
    }

    /// Moves the currently isolated window back to its original screen and frame.
    func restoreActive() {
        guard let active = activeWindow else { return }
        activeWindow = nil
        guard AXIsProcessTrusted(),
              let axWin = findAXWindow(windowID: active.windowID, pid: active.pid) else {
            return
        }
        applyFrame(axWindow: axWin, origin: active.originalPosition, size: active.originalSize)
    }

    // MARK: - Private helpers

    /// Returns the usable frame (excluding menu bar / dock) for `displayID` in top-left CG coordinates.
    private static func usableFrame(for displayID: CGDirectDisplayID) -> CGRect {
        let cgBounds = CGDisplayBounds(displayID)
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        }) else {
            return cgBounds
        }
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        let visible = screen.visibleFrame
        let topY = primaryHeight - visible.maxY
        let rect = CGRect(x: visible.origin.x, y: topY, width: visible.width, height: visible.height)
        return rect.width >= 100 && rect.height >= 100 ? rect : cgBounds
    }

    private func fetchAXTitlesByWindowID(from rawList: [[String: Any]], myPID: pid_t) -> [CGWindowID: String] {
        var pids: Set<pid_t> = []
        for info in rawList {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != myPID else { continue }
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            pids.insert(pid)
        }
        var result: [CGWindowID: String] = [:]
        for pid in pids {
            let appEl = AXUIElementCreateApplication(pid)
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &value) == .success,
                  let axWindows = value as? [AXUIElement] else {
                continue
            }
            for win in axWindows {
                var wid: CGWindowID = 0
                if _AXUIElementGetWindow(win, &wid) == .success, wid != 0 {
                    var titleVal: CFTypeRef?
                    if AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &titleVal) == .success,
                       let title = titleVal as? String {
                        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { result[wid] = trimmed }
                    }
                }
            }
        }
        return result
    }

    private func findAXWindow(windowID: CGWindowID, pid: pid_t) -> AXUIElement? {
        let appEl = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &value) == .success,
              let axWindows = value as? [AXUIElement] else {
            return nil
        }
        for win in axWindows {
            var wid: CGWindowID = 0
            if _AXUIElementGetWindow(win, &wid) == .success, wid == windowID {
                return win
            }
        }
        return nil
    }

    private func axPosition(_ element: AXUIElement) -> CGPoint? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &value) == .success,
              let cfVal = value,
              CFGetTypeID(cfVal) == AXValueGetTypeID() else {
            return nil
        }
        let axVal = cfVal as! AXValue
        var point = CGPoint.zero
        return AXValueGetValue(axVal, .cgPoint, &point) ? point : nil
    }

    private func axSize(_ element: AXUIElement) -> CGSize? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &value) == .success,
              let cfVal = value,
              CFGetTypeID(cfVal) == AXValueGetTypeID() else {
            return nil
        }
        let axVal = cfVal as! AXValue
        var size = CGSize.zero
        return AXValueGetValue(axVal, .cgSize, &size) ? size : nil
    }

    private func setAXPosition(_ element: AXUIElement, _ point: CGPoint) {
        var pt = point
        if let val = AXValueCreate(.cgPoint, &pt) {
            AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, val)
        }
    }

    private func setAXSize(_ element: AXUIElement, _ size: CGSize) {
        var sz = size
        if let val = AXValueCreate(.cgSize, &sz) {
            AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, val)
        }
    }

    /// Position -> Size -> Position sequence ensures reliable cross-display moves even when
    /// source and destination displays have different dimensions.
    private func applyFrame(axWindow: AXUIElement, origin: CGPoint, size: CGSize) {
        setAXPosition(axWindow, origin)
        setAXSize(axWindow, size)
        setAXPosition(axWindow, origin)
    }

    private func focusWindow(axWindow: AXUIElement, pid: pid_t) {
        AXUIElementPerformAction(axWindow, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(axWindow, kAXMainAttribute as CFString, kCFBooleanTrue)
        NSRunningApplication(processIdentifier: pid)?.activate()
    }
}
