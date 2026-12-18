import SwiftUI
import AppKit
import WebKit

// MARK: - Sandboxed preview

/// Compiles (once) the content rule list that blocks every http/https request
/// from an artifact preview. Inline CSS/JS, data: URIs and about:blank are
/// unaffected, so artifacts stay self-contained and cannot reach the network.
@MainActor
final class ArtifactRuleList {
    static let shared = ArtifactRuleList()
    private static let identifier = "cruscotto-artifact-block-network"
    private static let encoded = """
    [{"trigger":{"url-filter":"^https?://","resource-type":["document","image","style-sheet","script","font","media","raw","svg-document"]},"action":{"type":"block"}}]
    """

    private var list: WKContentRuleList?
    private var waiters: [(WKContentRuleList?) -> Void] = []
    private var started = false
    private var failed = false

    func load(_ completion: @escaping (WKContentRuleList?) -> Void) {
        if let list {
            completion(list)
            return
        }
        if failed {
            completion(nil)
            return
        }
        waiters.append(completion)
        guard !started else { return }
        started = true
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: Self.identifier,
            encodedContentRuleList: Self.encoded
        ) { [weak self] compiled, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.list = compiled
                self.failed = compiled == nil
                let pending = self.waiters
                self.waiters = []
                pending.forEach { $0(compiled) }
            }
        }
    }
}

/// Container that installs its WKWebView only after the blocking rule list is
/// compiled, because the configuration must be complete before the web view
/// is created.
final class ArtifactWebContainer: NSView {
    private(set) var webView: WKWebView?

    func install(_ webView: WKWebView) {
        self.webView = webView
        webView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: trailingAnchor),
            webView.topAnchor.constraint(equalTo: topAnchor),
            webView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
}

/// SwiftUI wrapper for an inline artifact preview.
struct HTMLPreviewView: NSViewRepresentable {
    let html: String
    var reloadToken: Int = 0

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> ArtifactWebContainer {
        let container = ArtifactWebContainer()
        context.coordinator.container = container
        return container
    }

    func updateNSView(_ nsView: ArtifactWebContainer, context: Context) {
        context.coordinator.update(html: html, reloadToken: reloadToken)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        weak var container: ArtifactWebContainer?
        private var lastHTML: String?
        private var lastToken = -1
        private var installing = false

        func update(html: String, reloadToken: Int) {
            guard lastHTML != html || lastToken != reloadToken else { return }
            lastHTML = html
            lastToken = reloadToken
            if let webView = container?.webView {
                webView.loadHTMLString(html, baseURL: nil)
            } else {
                installIfNeeded()
            }
        }

        private func installIfNeeded() {
            guard !installing, let container, container.webView == nil else { return }
            installing = true
            ArtifactRuleList.shared.load { [weak self] ruleList in
                guard let self else { return }
                self.installing = false
                guard let container = self.container, container.webView == nil else { return }
                let configuration = WKWebViewConfiguration()
                configuration.websiteDataStore = .nonPersistent()
                configuration.defaultWebpagePreferences.allowsContentJavaScript = true
                configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
                if let ruleList {
                    configuration.userContentController.add(ruleList)
                }
                let webView = WKWebView(frame: .zero, configuration: configuration)
                webView.navigationDelegate = self
                webView.underPageBackgroundColor = .white
                container.install(webView)
                if let html = self.lastHTML {
                    webView.loadHTMLString(html, baseURL: nil)
                }
            }
        }

        // Only the initial about:blank document loaded via loadHTMLString is
        // allowed; links and redirects to any other URL are cancelled (the
        // content rule list blocks subresources as a second layer).
        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let url = navigationAction.request.url
            if let url, url.scheme == "about" {
                decisionHandler(.allow)
            } else if url == nil {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }

        func webView(_ webView: WKWebView,
                     createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? {
            nil
        }
    }
}

