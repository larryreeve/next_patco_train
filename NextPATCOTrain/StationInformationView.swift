import SwiftUI
import MapKit
import SafariServices
import WebKit

struct BrowserURL: Identifiable {
    let url: URL

    var id: String {
        url.absoluteString
    }
}

struct StationInformationDestination: Identifiable {
    let station: Station
    let url: URL
    var stationName: String { station.name }

    var id: String {
        "\(stationName)|\(url.absoluteString)"
    }
}

struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let viewController = SFSafariViewController(url: url)
        viewController.dismissButtonStyle = .close
        viewController.isModalInPresentation = true
        return viewController
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}

private enum StationInformationLoadState: Equatable {
    case loading
    case loaded
    case failed
}

private struct StationInformationWebView: UIViewRepresentable {
    let url: URL
    @Binding var loadState: StationInformationLoadState

    func makeCoordinator() -> Coordinator {
        Coordinator(loadState: $loadState)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.preferredContentMode = .mobile
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        // A failed provisional load can leave webView.url nil. State updates
        // must not restart it; the browser identity controls explicit retries.
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.navigationDelegate = nil
        webView.stopLoading()
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        @Binding private var loadState: StationInformationLoadState

        init(loadState: Binding<StationInformationLoadState>) {
            _loadState = loadState
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation?) {
            loadState = .loading
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
            loadState = .loaded
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation?, withError error: Error) {
            loadState = .failed
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation?, withError error: Error) {
            loadState = .failed
        }
    }
}

private struct StationInformationBrowser: View {
    let destination: StationInformationDestination

    @State private var loadState: StationInformationLoadState = .loading
    @State private var reloadID = UUID()

    private var showsSavedLocation: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-offlineStationPreview") { return true }
        #endif
        return loadState == .failed
    }

    var body: some View {
        let url = destination.url
        ZStack {
            StationInformationWebView(url: url, loadState: $loadState)
                .id(reloadID)
                .id(url)

            if loadState == .loading && !showsSavedLocation {
                ProgressView("Loading station information...")
                    .padding(18)
                    .patcoBrandedPanel()
            } else if showsSavedLocation {
                let station = destination.station
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Label("Saved station location", systemImage: "mappin.and.ellipse")
                            .font(.headline)
                        let region = MKCoordinateRegion(center: station.coordinate,
                            latitudinalMeters: 700, longitudinalMeters: 700)
                        Map(initialPosition: .region(region)) {
                            Marker(station.name, coordinate: station.coordinate).tint(Color.patcoWine)
                        }
                        .frame(height: 220)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .accessibilityLabel("Map of \(station.name) Station")
                        Text("\(station.latitude.formatted(.number.precision(.fractionLength(5)))), \(station.longitude.formatted(.number.precision(.fractionLength(5))))")
                            .font(.caption.monospacedDigit())
                            .textSelection(.enabled)
                        Text("Live station information, including accessibility updates, is unavailable. Map details may also be limited offline.")
                            .foregroundStyle(.secondary)
                        Button("Retry official station information") {
                            loadState = .loading
                            reloadID = UUID()
                        }
                        .buttonStyle(PATCOPrimaryButtonStyle())
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .patcoBrandedPanel()
                    .padding(.vertical, 16)
                }
                .background(PATCOHomeBackground())
                .accessibilityIdentifier("station.savedLocation")
            }
        }
        .background(Color.white)
    }
}

struct StationInformationSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    let destination: StationInformationDestination

    var body: some View {
        NavigationStack {
            StationInformationBrowser(destination: destination)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("\(destination.stationName) Station")
                .modifier(PATCOBrandedTabSurface())
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button {
                            openURL(destination.url)
                        } label: {
                            Image(systemName: "safari")
                        }
                        .buttonStyle(PATCOToolbarButtonStyle())
                        .accessibilityLabel("Open in Safari")

                        PATCOCloseButton(label: "Close station information") { dismiss() }
                    }.patcoFlatToolbar()
                }
        }
        .environment(\.colorScheme, .light)
        .presentationBackground(Color.patcoWine)
        .interactiveDismissDisabled()
        .presentationDragIndicator(.hidden)
    }
}
