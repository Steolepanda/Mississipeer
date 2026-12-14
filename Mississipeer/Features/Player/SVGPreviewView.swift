import Foundation
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// Builds the page that shows an SVG read-only (DEC-0028).
///
/// An SVG can come from any peer and can carry scripts and external references.
/// It is shown through `<img>`, where WebKit runs no scripts and loads nothing
/// else, and the page's policy allows only that inline image.
enum SVGPreview {
    nonisolated static let maximumByteCount = 20_000_000

    nonisolated static func isSVG(_ url: URL) -> Bool {
        guard !url.pathExtension.isEmpty,
              let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return type.conforms(to: .svg)
    }

    nonisolated static func page(for data: Data) -> String? {
        guard data.count <= maximumByteCount,
              String(decoding: data.prefix(16_384), as: UTF8.self).range(of: "<svg", options: .caseInsensitive) != nil
        else { return nil }
        return """
        <!doctype html><html><head><meta charset="utf-8">\
        <meta name="viewport" content="width=device-width,initial-scale=1">\
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">\
        <style>html,body{margin:0;height:100%;background:repeating-conic-gradient(#808080 0% 25%,#969696 0% 50%) 0 0/24px 24px}\
        img{display:block;width:100%;height:100%;object-fit:contain}</style>\
        </head><body><img alt="" src="data:image/svg+xml;base64,\(data.base64EncodedString())"></body></html>
        """
    }

    nonisolated static func load(_ url: URL) -> String? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maximumByteCount,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return page(for: data)
    }

    @MainActor
    static func makeWebView(delegate: WKNavigationDelegate) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = delegate
        #if os(macOS)
        view.allowsMagnification = true
        #endif
        view.setAccessibilityLabelForSVG()
        return view
    }

    /// Only the page this view loaded may appear; a link can never navigate.
    final class NavigationGuard: NSObject, WKNavigationDelegate {
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            decisionHandler(navigationAction.request.url?.absoluteString == "about:blank" ? .allow : .cancel)
        }
    }
}

private extension WKWebView {
    func setAccessibilityLabelForSVG() {
        #if os(macOS)
        setAccessibilityLabel("SVG image")
        #else
        accessibilityLabel = "SVG image"
        #endif
    }
}

#if os(macOS)
private struct SVGWebView: NSViewRepresentable {
    let page: String
    func makeCoordinator() -> SVGPreview.NavigationGuard { SVGPreview.NavigationGuard() }
    func makeNSView(context: Context) -> WKWebView { SVGPreview.makeWebView(delegate: context.coordinator) }
    func updateNSView(_ view: WKWebView, context: Context) { view.loadHTMLString(page, baseURL: nil) }
}
#else
private struct SVGWebView: UIViewRepresentable {
    let page: String
    func makeCoordinator() -> SVGPreview.NavigationGuard { SVGPreview.NavigationGuard() }
    func makeUIView(context: Context) -> WKWebView { SVGPreview.makeWebView(delegate: context.coordinator) }
    func updateUIView(_ view: WKWebView, context: Context) { view.loadHTMLString(page, baseURL: nil) }
}
#endif

/// A read-only SVG: it can be looked at and zoomed, never edited or run.
struct SVGPreviewView: View {
    let url: URL
    @State private var page: String?
    @State private var failed = false

    var body: some View {
        ZStack {
            Color.gray
            if let page {
                SVGWebView(page: page)
            } else if failed {
                Label("This SVG could not be displayed.", systemImage: "photo.badge.exclamationmark")
                    .foregroundStyle(.white)
            } else {
                ProgressView()
            }
        }
        .task(id: url) {
            page = nil
            failed = false
            let url = url
            let loaded = await Task.detached(priority: .userInitiated) { SVGPreview.load(url) }.value
            guard !Task.isCancelled else { return }
            page = loaded
            failed = loaded == nil
        }
    }
}
