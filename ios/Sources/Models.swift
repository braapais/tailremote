import Foundation

struct RemoteHost: Identifiable, Codable, Equatable, Hashable {
    var id: String { url.lowercased() }
    var name: String
    var url: String
    var platform: String
    var isDiscovered: Bool = false
    var online: Bool = true
    var latencyMs: Int?
    var networkPath: String?
    var peerID: String?

    var baseURL: URL? {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        return URL(string: normalized)
    }

    var systemImage: String {
        switch platform.lowercased() {
        case "macos", "darwin": return "laptopcomputer"
        case "linux": return "server.rack"
        case "windows": return "pc"
        default: return "desktopcomputer"
        }
    }
}

struct RemoteDisplay: Identifiable, Equatable, Hashable {
    let id: String
    let name: String
    let width: Int
    let height: Int
    let pixelWidth: Int
    let pixelHeight: Int
    let isVirtual: Bool
    let isPrimary: Bool
    let canRestore: Bool

    var scale: Int {
        guard width > 0 else { return 1 }
        return (Double(pixelWidth) / Double(width)) >= 1.5 ? 2 : 1
    }

    var summary: String {
        "\(width) × \(height) · \(scale)×"
    }
}

struct RemoteWindow: Identifiable, Equatable, Hashable {
    let id: String
    let app: String
    let title: String
    let width: Int
    let height: Int
    let onVirtual: Bool
    let active: Bool
}

struct ActiveWindowInfo: Equatable, Hashable {
    let id: String
    let app: String
    let title: String
}

struct HostStatusSnapshot {
    let name: String
    let platform: String
    let displays: [RemoteDisplay]
    let activeWindow: ActiveWindowInfo?
    let peers: [RemoteHost]
    let screenRecording: Bool
    let accessibility: Bool
}

struct WindowsSnapshot {
    let windows: [RemoteWindow]
    let activeWindowID: String?
    let activeWindow: ActiveWindowInfo?
    let virtualDisplayID: String?
    let accessibility: Bool
}

enum SillStreamMode: String, CaseIterable, Identifiable {
    case singleWindow = "Single Window"
    case virtualDesktop = "Virtual Desktop"

    var id: String { rawValue }

    var subtitle: String {
        switch self {
        case .singleWindow:
            return "Picked windows leave host screen while they stream"
        case .virtualDesktop:
            return "A full virtual desktop sized for this device"
        }
    }
}

enum ResolutionFactor: Double, CaseIterable, Identifiable {
    case half = 0.5
    case threeQuarters = 0.75
    case native = 1.0
    case oneAndHalf = 1.5
    case double = 2.0

    var id: Double { rawValue }

    var label: String {
        switch self {
        case .half: return "0.5×"
        case .threeQuarters: return "0.75×"
        case .native: return "1×"
        case .oneAndHalf: return "1.5×"
        case .double: return "2×"
        }
    }
}
