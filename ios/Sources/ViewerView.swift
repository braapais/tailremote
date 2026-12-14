import SwiftUI
import WebKit

struct ViewerView: View {
    let host: RemoteHost
    let onDismiss: () -> Void

    @State private var currentURL: URL?
    @State private var displays: [RemoteDisplay] = []
    @State private var currentDisplayID: String?
    @State private var activeWindow: ActiveWindowInfo?
    @State private var streamMode: SillStreamMode = .singleWindow
    @State private var keepAwake = true
    @State private var releaseWindowOnExit = true
    @State private var showWindowPicker = false
    @State private var showSettings = false
    @State private var showPill = true
    @State private var statusBanner: String?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()

            if let url = currentURL ?? host.baseURL {
                RemoteWebView(url: url)
                    .ignoresSafeArea()
            }

            if showPill {
                HStack(spacing: 8) {
                    Button {
                        showWindowPicker = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: activeWindow != nil ? "macwindow.badge.plus" : "macwindow")
                            Text(activeWindow?.app ?? "Window")
                                .lineLimit(1)
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(activeWindow != nil ? Color.blue.opacity(0.85) : Color.white.opacity(0.14))
                        .foregroundStyle(.white)
                        .clipShape(Capsule())
                    }

                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.caption.weight(.semibold))
                            .padding(8)
                            .background(Color.white.opacity(0.14))
                            .foregroundStyle(.white)
                            .clipShape(Circle())
                    }
                    .accessibilityLabel("Stream settings")

                    Button {
                        disconnect()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.bold))
                            .padding(8)
                            .background(Color.red.opacity(0.75))
                            .foregroundStyle(.white)
                            .clipShape(Circle())
                    }
                    .accessibilityLabel("Disconnect")
                }
                .padding(6)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.top, 8)
                .padding(.trailing, 12)
            }

            if let banner = statusBanner {
                VStack {
                    Spacer()
                    Text(banner)
                        .font(.footnote.weight(.medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 24)
                }
                .frame(maxWidth: .infinity)
                .transition(.opacity)
            }
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            currentURL = host.baseURL
            UIApplication.shared.isIdleTimerDisabled = keepAwake
            Task { await refreshHostState() }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onChange(of: keepAwake) { _, newValue in
            UIApplication.shared.isIdleTimerDisabled = newValue
        }
        .sheet(isPresented: $showWindowPicker) {
            WindowPickerSheet(
                host: host,
                currentDisplayID: currentDisplayID,
                onWindowSelected: { info, virtualDisplay in
                    activeWindow = info
                    streamMode = .singleWindow
                    if let vd = virtualDisplay {
                        switchToDisplay(vd)
                    }
                    if let info {
                        flashBanner("Streaming \(info.app)")
                    }
                },
                onWindowReleased: {
                    activeWindow = nil
                    flashBanner("Returned window to host")
                }
            )
        }
        .sheet(isPresented: $showSettings) {
            SillSettingsSheet(
                host: host,
                displays: $displays,
                currentDisplayID: $currentDisplayID,
                streamMode: $streamMode,
                keepAwake: $keepAwake,
                releaseWindowOnExit: $releaseWindowOnExit,
                activeWindow: $activeWindow,
                onSelectDisplay: { disp in
                    switchToDisplay(disp)
                },
                onOpenWindowPicker: {
                    showSettings = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        showWindowPicker = true
                    }
                },
                onStatusMessage: { msg in
                    flashBanner(msg)
                }
            )
        }
    }

    private func refreshHostState() async {
        guard let status = try? await HostAPI.shared.fetchStatus(for: host) else { return }
        displays = status.displays
        activeWindow = status.activeWindow
        if currentDisplayID == nil {
            currentDisplayID = status.displays.first(where: { $0.isVirtual })?.id
                ?? status.displays.first(where: { $0.isPrimary })?.id
                ?? status.displays.first?.id
        }
    }

    private func switchToDisplay(_ display: RemoteDisplay) {
        currentDisplayID = display.id
        if let base = host.baseURL {
            let encoded = display.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? display.id
            currentURL = URL(string: "/display/\(encoded)", relativeTo: base)
        }
    }

    private func disconnect() {
        if releaseWindowOnExit && activeWindow != nil {
            let h = host
            Task { try? await HostAPI.shared.releaseWindow(for: h) }
        }
        onDismiss()
    }

    private func flashBanner(_ text: String) {
        withAnimation { statusBanner = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
            withAnimation {
                if statusBanner == text { statusBanner = nil }
            }
        }
    }
}

struct RemoteWebView: UIViewRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsPictureInPictureMediaPlayback = false

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.allowsBackForwardNavigationGestures = false
        webView.navigationDelegate = context.coordinator
        context.coordinator.lastLoadedURL = url
        webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        if context.coordinator.lastLoadedURL != url {
            context.coordinator.lastLoadedURL = url
            webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastLoadedURL: URL?
    }
}
