import SwiftUI

@MainActor
final class HostStore: ObservableObject {
    private static let storageKey = "TailRemoteiOS.savedHosts.v1"

    @Published var hosts: [RemoteHost] = []
    @Published var isRefreshing = false

    init() {
        load()
        if hosts.isEmpty {
            hosts = [
                RemoteHost(
                    name: "Bruno's MacBook Pro",
                    url: "https://brunos-macbook-pro.tail9f993a.ts.net:7443",
                    platform: "macos"
                ),
                RemoteHost(
                    name: "eespark01",
                    url: "https://eespark01.tail9f993a.ts.net:7443",
                    platform: "linux"
                ),
                RemoteHost(
                    name: "eespark02",
                    url: "https://eespark02.tail9f993a.ts.net:7443",
                    platform: "linux"
                ),
                RemoteHost(
                    name: "eeutil-omarchy",
                    url: "https://eeutil-omarchy.tail9f993a.ts.net:7443",
                    platform: "linux"
                ),
            ]
            save()
        }
    }

    func addHost(name: String, rawURL: String) {
        var cleaned = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.hasPrefix("http://") && !cleaned.hasPrefix("https://") {
            cleaned = "https://\(cleaned)"
        }
        if cleaned.hasSuffix("/") { cleaned.removeLast() }
        guard URL(string: cleaned) != nil else { return }

        let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackName = URL(string: cleaned)?.host ?? cleaned
        let entry = RemoteHost(
            name: displayName.isEmpty ? fallbackName : displayName,
            url: cleaned,
            platform: "unknown",
            online: true
        )
        if let idx = hosts.firstIndex(where: { $0.id == entry.id }) {
            hosts[idx].name = entry.name
        } else {
            hosts.append(entry)
        }
        save()
        Task { await refreshAll() }
    }

    func removeHosts(at offsets: IndexSet) {
        hosts.remove(atOffsets: offsets)
        save()
    }

    func refreshAll() async {
        isRefreshing = true
        defer { isRefreshing = false }

        let snapshot = hosts
        await withTaskGroup(of: (Int, HostStatusSnapshot?, Int?).self) { group in
            for (index, host) in snapshot.enumerated() {
                group.addTask {
                    let start = Date()
                    do {
                        let status = try await HostAPI.shared.fetchStatus(for: host)
                        let ms = Int(Date().timeIntervalSince(start) * 1000)
                        return (index, status, ms)
                    } catch {
                        return (index, nil, nil)
                    }
                }
            }
            for await (index, status, ms) in group {
                guard index < hosts.count else { continue }
                if let status {
                    hosts[index].name = status.name
                    hosts[index].platform = status.platform
                    hosts[index].online = true
                    hosts[index].latencyMs = ms
                } else {
                    hosts[index].online = false
                    hosts[index].latencyMs = nil
                }
            }
        }
        save()
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: Self.storageKey),
              let decoded = try? JSONDecoder().decode([RemoteHost].self, from: data) else {
            return
        }
        hosts = decoded
    }

    private func save() {
        if let data = try? JSONEncoder().encode(hosts) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}

@main
struct TailRemoteiOSApp: App {
    @StateObject private var store = HostStore()

    var body: some Scene {
        WindowGroup {
            DevicesView(store: store)
                .preferredColorScheme(.dark)
        }
    }
}
