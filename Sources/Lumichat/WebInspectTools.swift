import Foundation
import AppKit
import ImageIO
import WebKit
#if canImport(LumichatCore)
import LumichatCore
#endif

/// Vestavěný nástroj `inspect_url`: otevře stránku v integrovaném (neviditelném) prohlížeči,
/// počká na vykreslení a vrátí modelu snímek obrazovky jako skutečný obrázek plus viditelný
/// text, odkazy, ovládací prvky a přetečení přes šířku okna – model tak běžící aplikaci
/// (včetně localhost) skutečně vidí a nemusí tvrdit, že na ni nemá přístup.
/// Šířka/výška okna jdou nastavit, takže lze ověřit i responzivní rozložení (mobil apod.).
final class WebInspectToolExecutor: ToolExecuting, @unchecked Sendable {
    static let toolName = "inspect_url"

    func availableTools() async -> [ChatToolDefinition] {
        [
            ChatToolDefinition(
                name: Self.toolName,
                description: "Otevře URL (včetně běžící aplikace na http://localhost:…) v integrovaném prohlížeči, počká na vykreslení JavaScriptu a vrátí snímek obrazovky stránky jako obrázek, viditelný text, odkazy, tlačítka a údaje o přetečení stránky přes šířku okna. Volitelně nastav width/height (výchozí 1280×900; mobil např. 390×844) pro kontrolu responzivního rozložení a wait_ms pro pomalejší stránky. Použij, když máš stránku/aplikaci vizuálně zkontrolovat – nikdy neříkej, že na běžící aplikaci nemáš přístup.",
                parameters: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "url": .object(["type": .string("string"), "description": .string("Adresa stránky, např. http://localhost:5173")]),
                        "width": .object(["type": .string("integer"), "description": .string("Šířka okna v bodech (320–2560, výchozí 1280). Mobil: 390.")]),
                        "height": .object(["type": .string("integer"), "description": .string("Výška okna v bodech (320–2000, výchozí 900).")]),
                        "wait_ms": .object(["type": .string("integer"), "description": .string("Čekání navíc po načtení v milisekundách (0–5000, výchozí 800).")]),
                        "screenshot": .object(["type": .string("boolean"), "description": .string("Přiložit snímek obrazovky jako obrázek (výchozí true).")]),
                    ]),
                    "required": .array([.string("url")]),
                ])
            ),
        ]
    }

    func execute(_ call: ToolCall) async throws -> ToolResult {
        let request = try WebPageRequest.parse(arguments: call.arguments, toolName: Self.toolName)
        return try await WebPageInspector.inspect(request)
    }
}

/// Načtení stránky ve WKWebView – musí běžet na hlavním vlákně (WebKit/AppKit).
@MainActor
private enum WebPageInspector {
    static func inspect(_ request: WebPageRequest) async throws -> ToolResult {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(
            frame: NSRect(x: 0, y: 0, width: request.width, height: request.height),
            configuration: configuration
        )
        // Neviditelné okno mimo obrazovku – WebKit stránku vykreslí, uživatel ji nevidí.
        let window = NSWindow(
            contentRect: NSRect(x: -request.width - 100, y: -request.height - 100,
                                width: request.width, height: request.height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        // Okno drží Swift (let) – close() ho nesmí uvolnit taky, jinak ho scope exit
        // uvolní podruhé a poškodí haldu (EXC_BAD_ACCESS při další kontrole stránky).
        window.isReleasedWhenClosed = false
        window.contentView = webView
        window.isOpaque = false
        window.alphaValue = 0.01
        window.orderFrontRegardless()

        let loader = PageLoader()
        webView.navigationDelegate = loader
        defer {
            webView.navigationDelegate = nil
            webView.stopLoading()
            webView.removeFromSuperview()
            window.close()
        }

        var urlRequest = URLRequest(url: request.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        urlRequest.setValue("Lumichat (kontrola stránky)", forHTTPHeaderField: "User-Agent")
        webView.load(urlRequest)

        if let errorText = await loader.wait(timeoutSeconds: 30) {
            throw MCPError.toolError("Stránku \(request.url.absoluteString) se nepodařilo načíst: \(errorText) Zkontroluj, že aplikace běží a adresa/port sedí.")
        }
        if request.waitMilliseconds > 0 {
            try? await Task.sleep(nanoseconds: UInt64(request.waitMilliseconds) * 1_000_000)
        }

        let finalURL = webView.url ?? request.url
        let page = await evaluatePage(in: webView)

        var images: [APIImageAttachment] = []
        if request.includeScreenshot {
            if let image = await snapshot(of: webView, width: request.width),
               let prepared = preparedJPEG(from: image) {
                images.append(prepared)
            }
        }
        return ToolResult(
            text: format(page: page, finalURL: finalURL, request: request, hasScreenshot: !images.isEmpty),
            images: images
        )
    }

    private static func evaluatePage(in webView: WKWebView) async -> [String: Any] {
        await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(Self.pageScript) { value, _ in
                continuation.resume(returning: value as? [String: Any] ?? [:])
            }
        }
    }

    private static func snapshot(of webView: WKWebView, width: Int) async -> NSImage? {
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = true
        configuration.snapshotWidth = NSNumber(value: width)
        return await withCheckedContinuation { continuation in
            webView.takeSnapshot(with: configuration) { image, _ in
                continuation.resume(returning: image)
            }
        }
    }

    private static func format(page: [String: Any], finalURL: URL, request: WebPageRequest, hasScreenshot: Bool) -> String {
        var lines = ["URL: \(finalURL.absoluteString) | Okno: \(request.width)×\(request.height)"]
        if let title = page["title"] as? String, !title.isEmpty {
            lines.append("Titulek: \(title)")
        }

        let scrollWidth = page["scrollWidth"] as? NSNumber
        let innerWidth = page["innerWidth"] as? NSNumber
        let hasOverflow = page["hasHorizontalOverflow"] as? Bool ?? false
        if let scrollWidth, let innerWidth {
            if hasOverflow || scrollWidth.intValue > innerWidth.intValue + 1 {
                lines.append("Přetečení přes šířku: ANO (obsah má \(scrollWidth.intValue) pt proti oknu \(innerWidth.intValue) pt)")
            } else {
                lines.append("Přetečení přes šířku: ne")
            }
        }
        if let wide = page["wideElements"] as? [String], !wide.isEmpty {
            lines.append("Prvky širší než okno:")
            lines += wide.prefix(10).map { "- \($0)" }
        }
        if let broken = page["brokenImages"] as? NSNumber, broken.intValue > 0 {
            lines.append("Rozbité obrázky: \(broken.intValue)")
        }
        if let viewport = page["viewportMeta"] as? String, viewport.isEmpty {
            lines.append("Chybí meta viewport (width=device-width) – na mobilu se stránka nebude správně škálovat.")
        }

        lines.append("")
        lines.append("Viditelný text:")
        lines.append(((page["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines))

        if let links = page["links"] as? [[String: String]], !links.isEmpty {
            lines.append("")
            lines.append("Odkazy:")
            lines += links.prefix(80).map { link in
                let text = link["text"] ?? ""
                let href = link["href"] ?? ""
                return text.isEmpty ? "- \(href)" : "- \(text) -> \(href)"
            }
        }
        if let controls = page["controls"] as? [String], !controls.isEmpty {
            lines.append("")
            lines.append("Tlačítka a pole:")
            lines += controls.prefix(80).map { "- \($0)" }
        }
        if hasScreenshot {
            lines.append("")
            lines.append("Snímek obrazovky stránky je přiložen jako obrázek – posuď podle něj rozložení, prázdná místa a čitelnost.")
        }
        return lines.joined(separator: "\n")
    }

    /// Zmenšení snímku na max. 2048 px a JPEG – stejný postup jako u příloh v chatu.
    private static func preparedJPEG(from image: NSImage) -> APIImageAttachment? {
        guard let tiff = image.tiffRepresentation,
              let source = CGImageSourceCreateWithData(tiff as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 2048,
                  kCGImageSourceCreateThumbnailWithTransform: true,
              ] as CFDictionary),
              let jpeg = NSBitmapImageRep(cgImage: thumbnail)
                  .representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else { return nil }
        return APIImageAttachment(mimeType: "image/jpeg", base64: jpeg.base64EncodedString())
    }

    /// Data o stránce z živého DOM (po vykreslení JS) – text, odkazy, ovládání, přetečení.
    private static let pageScript = """
    (() => {
      const de = document.documentElement;
      const textOf = (el) => ((el.innerText || el.textContent || '') + '').trim().replace(/\\s+/g, ' ').slice(0, 80);
      const links = Array.from(document.querySelectorAll('a[href]')).slice(0, 80).map(a => ({
        text: textOf(a), href: a.href
      }));
      const controls = Array.from(document.querySelectorAll('button, input, select, textarea, [role="button"]'))
        .slice(0, 80)
        .map(el => (el.getAttribute('aria-label') || el.value || el.placeholder || textOf(el) || el.tagName).toString().trim())
        .filter(Boolean);
      const wideElements = [];
      Array.from(document.querySelectorAll('body *')).some(el => {
        const rect = el.getBoundingClientRect();
        if (rect.width > 0 && rect.right > window.innerWidth + 1) {
          const cls = (el.className && el.className.toString) ? el.className.toString().slice(0, 60) : '';
          wideElements.push(el.tagName.toLowerCase() + (cls ? '.' + cls : '') + ' (' + Math.round(rect.right) + ' pt)');
        }
        return wideElements.length >= 10;
      });
      const brokenImages = Array.from(document.images).filter(img => img.complete && img.naturalWidth === 0).length;
      const viewport = document.querySelector('meta[name="viewport"]');
      return {
        title: document.title || '',
        text: document.body ? document.body.innerText.slice(0, 30000) : '',
        links: links,
        controls: controls,
        scrollWidth: de.scrollWidth,
        innerWidth: window.innerWidth,
        hasHorizontalOverflow: de.scrollWidth > window.innerWidth + 1,
        wideElements: wideElements,
        brokenImages: brokenImages,
        viewportMeta: viewport ? (viewport.getAttribute('content') || '') : ''
      };
    })()
    """
}

/// Čekání na konec navigace WKWebView (úspěch/chyba/timeout) – resume vždy právě jednou.
@MainActor
private final class PageLoader: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<String?, Never>?
    private var finished = false

    func wait(timeoutSeconds: TimeInterval) async -> String? {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                self?.resume(with: "načtení trvalo déle než \(Int(timeoutSeconds)) s")
            }
        }
    }

    private func resume(with errorText: String?) {
        guard !finished, let continuation else { return }
        finished = true
        self.continuation = nil
        continuation.resume(returning: errorText)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        resume(with: nil)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        resume(with: error.localizedDescription)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        resume(with: error.localizedDescription)
    }
}
