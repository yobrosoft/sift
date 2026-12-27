import SiftCore
import SwiftUI
import WebKit

struct YouTubeEmbedView: UIViewRepresentable {
    let embedURL: URL

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.allowsPictureInPictureMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.isElementFullscreenEnabled = true

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        webView.allowsBackForwardNavigationGestures = false
        context.coordinator.loadEmbed(embedURL, in: webView)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        guard context.coordinator.loadedURL != embedURL else { return }
        context.coordinator.loadEmbed(embedURL, in: webView)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.stopPlayback(in: webView)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var loadedURL: URL?

        func loadEmbed(_ embedURL: URL, in webView: WKWebView) {
            loadedURL = embedURL
            webView.loadHTMLString(
                MediaClassifier.youtubeEmbedHTML(for: embedURL),
                baseURL: MediaClassifier.youtubeEmbedBaseURL()
            )
        }

        func stopPlayback(in webView: WKWebView) {
            webView.stopLoading()
            webView.pauseAllMediaPlayback(completionHandler: nil)
            webView.loadHTMLString("", baseURL: nil)
            loadedURL = nil
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            if navigationAction.targetFrame == nil {
                decisionHandler(.cancel)
                return
            }
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(Self.allowsNavigation(to: url) ? .allow : .cancel)
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            nil
        }

        static func allowsNavigation(to url: URL) -> Bool {
            if url.absoluteString == "about:blank" {
                return true
            }
            guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
                return false
            }
            guard var host = url.host?.lowercased(), !host.isEmpty else {
                return false
            }
            while host.hasSuffix(".") {
                host.removeLast()
            }
            if host == MediaClassifier.youtubeEmbedBaseURL().host?.lowercased() {
                return true
            }
            let allowedSuffixes = [
                "youtube-nocookie.com",
                "youtube.com",
                "youtu.be",
                "ytimg.com",
                "googlevideo.com",
                "ggpht.com",
                "google.com",
                "gstatic.com",
                "googleapis.com",
                "googleusercontent.com",
            ]
            return allowedSuffixes.contains { suffix in
                host == suffix || host.hasSuffix(".\(suffix)")
            }
        }
    }
}
