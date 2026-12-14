import SwiftUI

struct SillSettingsSheet: View {
    let host: RemoteHost
    @Binding var displays: [RemoteDisplay]
    @Binding var currentDisplayID: String?
    @Binding var streamMode: SillStreamMode
    @Binding var keepAwake: Bool
    @Binding var releaseWindowOnExit: Bool
    @Binding var activeWindow: ActiveWindowInfo?
    let onSelectDisplay: (RemoteDisplay) -> Void
    let onOpenWindowPicker: () -> Void
    let onStatusMessage: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var hiDPI = true
    @State private var errorMessage: String?

    private var currentDisplay: RemoteDisplay? {
        displays.first(where: { $0.id == currentDisplayID }) ?? displays.first
    }

    var body: some View {
        NavigationStack {
            Form {
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                            .font(.footnote)
                    }
                }

                Section("Stream Mode") {
                    ForEach(SillStreamMode.allCases) { mode in
                        Button {
                            streamMode = mode
                            if mode == .singleWindow {
                                onOpenWindowPicker()
                            } else if activeWindow != nil {
                                Task { await releaseActiveWindow() }
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: streamMode == mode ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(streamMode == mode ? .blue : .secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(mode.rawValue)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    Text(mode.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                Section("Displays") {
                    ForEach(displays) { disp in
                        Button {
                            onSelectDisplay(disp)
                            dismiss()
                        } label: {
                            HStack {
                                Image(systemName: disp.id == currentDisplayID ? "checkmark" : (disp.isVirtual ? "rectangle.dashed" : "display"))
                                    .foregroundStyle(disp.id == currentDisplayID ? .blue : .secondary)
                                    .frame(width: 22)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(disp.name)
                                        .foregroundStyle(.primary)
                                    Text(disp.summary)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                        }
                    }

                    if !displays.contains(where: { $0.isVirtual }) {
                        Button {
                            Task { await createVirtualDisplay() }
                        } label: {
                            Label("Add Virtual Display (Match This Device)", systemImage: "plus.rectangle.on.rectangle")
                        }
                        .disabled(busy)
                    }
                }

                if let disp = currentDisplay {
                    Section("Resolution & Scale") {
                        Picker("Retina", selection: $hiDPI) {
                            Text("1×").tag(false)
                            Text("2× HiDPI").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: hiDPI) { _, newValue in
                            Task { await applyMode(width: disp.width, height: disp.height, hiDPI: newValue) }
                        }

                        HStack(spacing: 6) {
                            ForEach(ResolutionFactor.allCases) { factor in
                                Button(factor.label) {
                                    let b = UIScreen.main.bounds
                                    let w = max(320, Int((b.width * factor.rawValue).rounded()))
                                    let h = max(240, Int((b.height * factor.rawValue).rounded()))
                                    Task { await applyMode(width: w, height: h, hiDPI: hiDPI) }
                                }
                                .buttonStyle(.bordered)
                                .font(.caption.weight(.semibold))
                                .disabled(busy)
                            }
                        }

                        Button {
                            let b = UIScreen.main.bounds
                            Task {
                                await applyMode(
                                    width: max(320, Int(b.width.rounded())),
                                    height: max(240, Int(b.height.rounded())),
                                    hiDPI: UIScreen.main.scale >= 1.5
                                )
                            }
                        } label: {
                            Label("Match This Screen", systemImage: "arrow.up.left.and.arrow.down.right")
                        }
                        .disabled(busy)

                        if disp.canRestore {
                            Button("Restore Original Resolution") {
                                Task { await restoreMode(disp.id) }
                            }
                            .disabled(busy)
                        }
                    }
                }

                Section("Behavior") {
                    Toggle("Keep Screen Awake", isOn: $keepAwake)
                    Toggle("Return Window on Disconnect", isOn: $releaseWindowOnExit)
                }
            }
            .navigationTitle(host.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                hiDPI = (currentDisplay?.scale ?? 2) >= 2
            }
        }
    }

    private func createVirtualDisplay() async {
        busy = true
        errorMessage = nil
        let b = UIScreen.main.bounds
        do {
            if let created = try await HostAPI.shared.createVirtualDisplay(
                for: host,
                width: max(640, Int(b.width.rounded())),
                height: max(480, Int(b.height.rounded())),
                hiDPI: UIScreen.main.scale >= 1.5
            ) {
                displays.append(created)
                onSelectDisplay(created)
                onStatusMessage("Created virtual display")
                dismiss()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        busy = false
    }

    private func applyMode(width: Int, height: Int, hiDPI: Bool) async {
        guard let disp = currentDisplay else { return }
        busy = true
        errorMessage = nil
        do {
            if let updated = try await HostAPI.shared.setDisplayMode(
                for: host,
                displayID: disp.id,
                width: width,
                height: height,
                hiDPI: hiDPI
            ) {
                if let idx = displays.firstIndex(where: { $0.id == updated.id }) {
                    displays[idx] = updated
                }
                onStatusMessage("Set \(updated.width)×\(updated.height) · \(updated.scale)×")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        busy = false
    }

    private func restoreMode(_ id: String) async {
        busy = true
        errorMessage = nil
        do {
            if let updated = try await HostAPI.shared.restoreDisplayMode(for: host, displayID: id) {
                if let idx = displays.firstIndex(where: { $0.id == updated.id }) {
                    displays[idx] = updated
                }
                onStatusMessage("Restored display resolution")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        busy = false
    }

    private func releaseActiveWindow() async {
        busy = true
        do {
            try await HostAPI.shared.releaseWindow(for: host)
            activeWindow = nil
            onStatusMessage("Returned window to host")
        } catch {
            errorMessage = error.localizedDescription
        }
        busy = false
    }
}
