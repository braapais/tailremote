import Foundation

enum HostAPIError: LocalizedError {
    case invalidURL
    case serverError(String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid host URL."
        case .serverError(let msg): return msg
        case .invalidResponse: return "Unexpected response from host."
        }
    }
}

actor HostAPI {
    static let shared = HostAPI()

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 15
        return URLSession(configuration: config)
    }()

    private func requestJSON(
        base: URL,
        path: String,
        method: String = "GET",
        body: [String: Any]? = nil
    ) async throws -> [String: Any] {
        guard let url = URL(string: path, relativeTo: base) else {
            throw HostAPIError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, resp) = try await session.data(for: req)
        let http = resp as? HTTPURLResponse
        let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if let status = http?.statusCode, !(200..<300).contains(status) {
            let msg = (parsed?["error"] as? String) ?? "HTTP \(status)"
            throw HostAPIError.serverError(msg)
        }
        return parsed ?? [:]
    }

    func fetchStatus(for host: RemoteHost) async throws -> HostStatusSnapshot {
        guard let base = host.baseURL else { throw HostAPIError.invalidURL }
        let dict = try await requestJSON(base: base, path: "/api/status")

        let name = (dict["name"] as? String) ?? host.name
        let platform = (dict["platform"] as? String) ?? host.platform
        let rawDisplays = (dict["displays"] as? [[String: Any]]) ?? []
        let displays = rawDisplays.compactMap(Self.parseDisplay)

        var activeWin: ActiveWindowInfo?
        if let aw = dict["activeWindow"] as? [String: Any],
           let id = Self.stringifyID(aw["id"]) {
            activeWin = ActiveWindowInfo(
                id: id,
                app: (aw["app"] as? String) ?? "",
                title: (aw["title"] as? String) ?? ""
            )
        }

        let rawPeers = (dict["wakeablePeers"] as? [[String: Any]]) ?? []
        let peers = rawPeers.compactMap { p -> RemoteHost? in
            guard let pname = p["name"] as? String,
                  let purl = p["url"] as? String, !purl.isEmpty else { return nil }
            return RemoteHost(
                name: pname,
                url: purl,
                platform: (p["os"] as? String) ?? "linux",
                isDiscovered: true,
                online: false,
                peerID: p["id"] as? String
            )
        }

        return HostStatusSnapshot(
            name: name,
            platform: platform,
            displays: displays,
            activeWindow: activeWin,
            peers: peers,
            screenRecording: (dict["screenRecording"] as? Bool) ?? true,
            accessibility: (dict["accessibility"] as? Bool) ?? true
        )
    }

    func fetchWindows(for host: RemoteHost) async throws -> WindowsSnapshot {
        guard let base = host.baseURL else { throw HostAPIError.invalidURL }
        let dict = try await requestJSON(base: base, path: "/api/windows")

        let rawList = (dict["windows"] as? [[String: Any]]) ?? []
        let windows: [RemoteWindow] = rawList.compactMap { item in
            guard let id = Self.stringifyID(item["id"]) else { return nil }
            return RemoteWindow(
                id: id,
                app: (item["app"] as? String) ?? "App",
                title: (item["title"] as? String) ?? "",
                width: (item["width"] as? Int) ?? 0,
                height: (item["height"] as? Int) ?? 0,
                onVirtual: (item["onVirtual"] as? Bool) ?? false,
                active: (item["active"] as? Bool) ?? false
            )
        }

        let activeID = Self.stringifyID(dict["activeWindowId"])
        var activeWin: ActiveWindowInfo?
        if let aw = dict["activeWindow"] as? [String: Any],
           let id = Self.stringifyID(aw["id"]) {
            activeWin = ActiveWindowInfo(
                id: id,
                app: (aw["app"] as? String) ?? "",
                title: (aw["title"] as? String) ?? ""
            )
        }

        return WindowsSnapshot(
            windows: windows,
            activeWindowID: activeID,
            activeWindow: activeWin,
            virtualDisplayID: dict["virtualDisplayId"] as? String,
            accessibility: (dict["accessibility"] as? Bool) ?? true
        )
    }

    func activateWindow(
        for host: RemoteHost,
        windowID: String,
        displayID: String?,
        width: Int,
        height: Int,
        hiDPI: Bool
    ) async throws -> (active: ActiveWindowInfo?, virtualDisplay: RemoteDisplay?) {
        guard let base = host.baseURL else { throw HostAPIError.invalidURL }
        var payload: [String: Any] = [
            "width": width,
            "height": height,
            "hiDPI": hiDPI,
        ]
        if let intID = Int(windowID) {
            payload["windowId"] = intID
        } else {
            payload["windowId"] = windowID
        }
        if let displayID, !displayID.isEmpty {
            payload["displayId"] = displayID
        }
        let dict = try await requestJSON(base: base, path: "/api/windows/active", method: "POST", body: payload)

        var active: ActiveWindowInfo?
        if let aw = dict["activeWindow"] as? [String: Any],
           let id = Self.stringifyID(aw["id"]) {
            active = ActiveWindowInfo(
                id: id,
                app: (aw["app"] as? String) ?? "",
                title: (aw["title"] as? String) ?? ""
            )
        }
        let vdisp = (dict["virtualDisplay"] as? [String: Any]).flatMap(Self.parseDisplay)
        return (active, vdisp)
    }

    func releaseWindow(for host: RemoteHost) async throws {
        guard let base = host.baseURL else { throw HostAPIError.invalidURL }
        _ = try await requestJSON(base: base, path: "/api/windows/active", method: "DELETE")
    }

    func createVirtualDisplay(for host: RemoteHost, width: Int, height: Int, hiDPI: Bool) async throws -> RemoteDisplay? {
        guard let base = host.baseURL else { throw HostAPIError.invalidURL }
        let dict = try await requestJSON(
            base: base,
            path: "/api/displays",
            method: "POST",
            body: ["width": width, "height": height, "hiDPI": hiDPI]
        )
        return Self.parseDisplay(dict)
    }

    func setDisplayMode(
        for host: RemoteHost,
        displayID: String,
        width: Int,
        height: Int,
        hiDPI: Bool
    ) async throws -> RemoteDisplay? {
        guard let base = host.baseURL else { throw HostAPIError.invalidURL }
        let encoded = displayID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? displayID
        let dict = try await requestJSON(
            base: base,
            path: "/api/displays/\(encoded)/mode",
            method: "POST",
            body: ["width": width, "height": height, "hiDPI": hiDPI]
        )
        return Self.parseDisplay(dict)
    }

    func restoreDisplayMode(for host: RemoteHost, displayID: String) async throws -> RemoteDisplay? {
        guard let base = host.baseURL else { throw HostAPIError.invalidURL }
        let encoded = displayID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? displayID
        let dict = try await requestJSON(
            base: base,
            path: "/api/displays/\(encoded)/mode",
            method: "POST",
            body: ["restore": true]
        )
        return Self.parseDisplay(dict)
    }

    private static func stringifyID(_ raw: Any?) -> String? {
        if let s = raw as? String, !s.isEmpty { return s }
        if let i = raw as? Int { return String(i) }
        if let n = raw as? NSNumber { return n.stringValue }
        return nil
    }

    private static func parseDisplay(_ d: [String: Any]) -> RemoteDisplay? {
        guard let id = d["id"] as? String else { return nil }
        let width = (d["width"] as? Int) ?? 0
        let height = (d["height"] as? Int) ?? 0
        return RemoteDisplay(
            id: id,
            name: (d["name"] as? String) ?? id,
            width: width,
            height: height,
            pixelWidth: (d["pixelWidth"] as? Int) ?? width,
            pixelHeight: (d["pixelHeight"] as? Int) ?? height,
            isVirtual: (d["isVirtual"] as? Bool) ?? false,
            isPrimary: (d["primary"] as? Bool) ?? false,
            canRestore: (d["canRestore"] as? Bool) ?? false
        )
    }
}
