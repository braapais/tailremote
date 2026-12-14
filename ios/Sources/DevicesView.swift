import SwiftUI

struct DevicesView: View {
    @ObservedObject var store: HostStore
    @State private var activeHost: RemoteHost?
    @State private var showAddSheet = false
    @State private var showQRScanner = false
    @State private var newName = ""
    @State private var newURL = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(store.hosts) { host in
                        Button {
                            activeHost = host
                        } label: {
                            HStack(spacing: 14) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(host.online ? Color.blue.opacity(0.18) : Color.secondary.opacity(0.14))
                                        .frame(width: 42, height: 42)
                                    Image(systemName: host.systemImage)
                                        .font(.system(size: 18, weight: .semibold))
                                        .foregroundStyle(host.online ? .blue : .secondary)
                                }

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(host.name)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    HStack(spacing: 6) {
                                        Circle()
                                            .fill(host.online ? Color.green : Color.secondary.opacity(0.5))
                                            .frame(width: 7, height: 7)
                                        if host.online {
                                            Text(host.latencyMs.map { "Online · \($0) ms" } ?? "Online")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        } else {
                                            Text("Offline or Tailscale disconnected")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }

                                Spacer()

                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .onDelete(perform: store.removeHosts)
                } header: {
                    Text("Your Devices")
                } footer: {
                    Text("Make sure the Tailscale app is connected on this device. Tap any host to stream its screen or pick a single window.")
                }
            }
            .navigationTitle("TailRemote")
            .refreshable {
                await store.refreshAll()
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showQRScanner = true
                    } label: {
                        Image(systemName: "qrcode.viewfinder")
                    }
                    .accessibilityLabel("Scan QR Code")

                    Button {
                        showAddSheet = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add Host")
                }
            }
            .task {
                await store.refreshAll()
            }
            .sheet(isPresented: $showAddSheet) {
                NavigationStack {
                    Form {
                        Section("Host Details") {
                            TextField("Name (optional)", text: $newName)
                            TextField("https://machine.tailnet.ts.net:7443", text: $newURL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.URL)
                        }
                    }
                    .navigationTitle("Add Device")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { showAddSheet = false }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Add") {
                                store.addHost(name: newName, rawURL: newURL)
                                newName = ""
                                newURL = ""
                                showAddSheet = false
                            }
                            .disabled(newURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
                .presentationDetents([.medium])
            }
            .sheet(isPresented: $showQRScanner) {
                NavigationStack {
                    QRScannerView { code in
                        showQRScanner = false
                        store.addHost(name: "", rawURL: code)
                        if let added = store.hosts.first(where: { $0.url.lowercased() == code.lowercased() }) {
                            activeHost = added
                        }
                    }
                    .ignoresSafeArea()
                    .navigationTitle("Scan TailRemote QR")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { showQRScanner = false }
                        }
                    }
                }
            }
            .fullScreenCover(item: $activeHost) { host in
                ViewerView(host: host) {
                    activeHost = nil
                }
            }
        }
    }
}
