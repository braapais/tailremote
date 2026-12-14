import SwiftUI

struct WindowPickerSheet: View {
    let host: RemoteHost
    let currentDisplayID: String?
    let onWindowSelected: (ActiveWindowInfo?, RemoteDisplay?) -> Void
    let onWindowReleased: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var windows: [RemoteWindow] = []
    @State private var activeID: String?
    @State private var searchText = ""
    @State private var loading = true
    @State private var busy = false
    @State private var errorMessage: String?

    private var filteredWindows: [RemoteWindow] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return windows }
        return windows.filter {
            $0.app.lowercased().contains(q) || $0.title.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                            .font(.footnote)
                    }
                }

                if activeID != nil {
                    Section {
                        Button(role: .destructive) {
                            Task { await releaseWindow() }
                        } label: {
                            Label("Return Active Window to Host Screen", systemImage: "arrow.uturn.backward")
                        }
                        .disabled(busy)
                    }
                }

                Section {
                    if loading {
                        HStack {
                            Spacer()
                            ProgressView("Loading windows…")
                            Spacer()
                        }
                        .padding(.vertical, 20)
                    } else if filteredWindows.isEmpty {
                        ContentUnavailableView(
                            "No Open Windows",
                            systemImage: "macwindow",
                            description: Text("Open an app window on \(host.name) and pull to refresh.")
                        )
                    } else {
                        ForEach(filteredWindows) { win in
                            let isCurrent = win.id == activeID || win.active
                            Button {
                                Task { await selectWindow(win) }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: isCurrent ? "checkmark.circle.fill" : "macwindow")
                                        .foregroundStyle(isCurrent ? .blue : .secondary)
                                        .font(.title3)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(win.app)
                                            .font(.headline)
                                            .foregroundStyle(.primary)
                                        if !win.title.isEmpty && win.title != win.app {
                                            Text(win.title)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(2)
                                        }
                                    }

                                    Spacer()

                                    if win.width > 0 && win.height > 0 {
                                        Text("\(win.width)×\(win.height)")
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                            .disabled(busy)
                        }
                    }
                } header: {
                    Text("Pick Active Window")
                } footer: {
                    Text("Picked windows move onto \(host.name)'s virtual display while streaming, leaving the host screen uncluttered.")
                }
            }
            .searchable(text: $searchText, prompt: "Filter apps or windows")
            .navigationTitle("Active Window")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await loadWindows() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(loading || busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .refreshable {
                await loadWindows()
            }
            .task {
                await loadWindows()
            }
        }
    }

    private func loadWindows() async {
        loading = true
        errorMessage = nil
        do {
            let snap = try await HostAPI.shared.fetchWindows(for: host)
            windows = snap.windows
            activeID = snap.activeWindowID
            if !snap.accessibility {
                errorMessage = "Grant Accessibility permission to TailRemote on \(host.name) to move windows."
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        loading = false
    }

    private func selectWindow(_ win: RemoteWindow) async {
        busy = true
        errorMessage = nil
        let bounds = UIScreen.main.bounds
        let width = max(640, Int(bounds.width.rounded()))
        let height = max(480, Int(bounds.height.rounded()))
        let hiDPI = UIScreen.main.scale >= 1.5
        do {
            let (active, vdisp) = try await HostAPI.shared.activateWindow(
                for: host,
                windowID: win.id,
                displayID: currentDisplayID,
                width: width,
                height: height,
                hiDPI: hiDPI
            )
            onWindowSelected(active ?? ActiveWindowInfo(id: win.id, app: win.app, title: win.title), vdisp)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
        busy = false
    }

    private func releaseWindow() async {
        busy = true
        errorMessage = nil
        do {
            try await HostAPI.shared.releaseWindow(for: host)
            activeID = nil
            onWindowReleased()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
        busy = false
    }
}
