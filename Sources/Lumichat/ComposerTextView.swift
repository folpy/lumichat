import SwiftUI
import AppKit

/// Nativní víceřádkový vstup zprávy.
/// Důvody volby NSTextView místo SwiftUI TextEditor:
/// – placeholder kreslíme přesně na pozici textu (u TextEditoru neseděl s kurzorem),
/// – Enter odesílá, Shift+Enter vkládá nový řádek (přímo v keyDown),
/// – Cmd+V s obrázkem/screen­shotem ze schránky přiloží obrázek místo znaků attachmentu,
/// – Cmd+V se soubory z Finderu přiloží soubory.
final class ChatTextView: NSTextView {
    var onSubmit: (() -> Void)?
    var onPasteImage: ((Data) -> Void)?
    var onPasteFiles: (([URL]) -> Void)?
    var placeholder: String = "Napište zprávu…"

    override func keyDown(with event: NSEvent) {
        // Return (36) / keypad Enter (76): odeslat, s Shift nový řádek.
        if event.keyCode == 36 || event.keyCode == 76 {
            if event.modifierFlags.contains(.shift) {
                super.keyDown(with: event)
            } else {
                onSubmit?()
            }
            return
        }
        super.keyDown(with: event)
    }

    override func paste(_ sender: Any?) {
        let pasteboard = NSPasteboard.general
        // 1) Soubory z Finderu / CleanShotu
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            onPasteFiles?(urls)
            return
        }
        // 2) Obrázek ze schránky (screenshot, obrázek z prohlížeče…)
        if let image = NSImage(pasteboard: pasteboard),
           let data = Self.pngData(from: image) {
            onPasteImage?(data)
            return
        }
        // 3) Text – necháme NSTextView vložit normálně
        super.paste(sender)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? NSFont.systemFont(ofSize: 13),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]
        let point = NSPoint(
            x: textContainerInset.width + (textContainer?.lineFragmentPadding ?? 0),
            y: textContainerInset.height + 1
        )
        (placeholder as NSString).draw(at: point, withAttributes: attributes)
    }

    static func pngData(from image: NSImage) -> Data? {
        for representation in image.representations {
            if let bitmap = representation as? NSBitmapImageRep,
               let data = bitmap.representation(using: .png, properties: [:]) {
                return data
            }
        }
        if let tiff = image.tiffRepresentation,
           let bitmap = NSBitmapImageRep(data: tiff) {
            return bitmap.representation(using: .png, properties: [:])
        }
        return nil
    }
}

struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String = "Napište zprávu…"
    var onSubmit: () -> Void
    var onPasteImage: (Data) -> Void
    var onPasteFiles: ([URL]) -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        // Viditelný jen při překročení maximální výšky composeru, jinak se sám skrývá.
        scrollView.hasVerticalScroller = true
        scrollView.scrollerStyle = .overlay
        scrollView.autohidesScrollers = true

        let textView = ChatTextView()
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        // Psaný text natvrdo černý/bílý podle režimu – labelColor se v praxi kreslil šedě.
        let initialColor: NSColor = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .white : .black
        textView.textColor = initialColor
        textView.typingAttributes = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: initialColor,
        ]
        textView.insertionPointColor = .controlAccentColor
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainerInset = NSSize(width: 4, height: 6)
        textView.placeholder = placeholder
        textView.onSubmit = onSubmit
        textView.onPasteImage = onPasteImage
        textView.onPasteFiles = onPasteFiles

        scrollView.documentView = textView
        DispatchQueue.main.async {
            scrollView.window?.makeFirstResponder(textView)
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? ChatTextView else { return }
        textView.onSubmit = onSubmit
        textView.onPasteImage = onPasteImage
        textView.onPasteFiles = onPasteFiles
        let resolvedColor: NSColor = textView.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .white : .black
        textView.textColor = resolvedColor
        textView.typingAttributes = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: resolvedColor,
        ]
        if textView.string != text {
            let selected = textView.selectedRange()
            textView.string = text
            let length = (text as NSString).length
            let location = min(selected.location, length)
            textView.setSelectedRange(NSRange(location: location, length: 0))
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView
        init(parent: ComposerTextView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
        }
    }
}
