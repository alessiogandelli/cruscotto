import SwiftUI
import AppKit

/// Auto-growing multiline composer backed by NSTextView.
/// Return sends, Shift+Return inserts a newline; Option+Return also inserts a
/// newline so long prompts stay easy to format.
struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    var placeholder: String
    var onSubmit: () -> Void
    var minHeight: CGFloat = 46
    var maxHeight: CGFloat = 170

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.scrollerStyle = .overlay
        let textView = ComposerNSTextView()
        textView.delegate = context.coordinator
        textView.onSubmit = { [weak coordinator = context.coordinator] in coordinator?.submit() }
        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.usesFontPanel = false
        textView.font = NSFont.systemFont(ofSize: 12.5)
        textView.textColor = .labelColor
        textView.insertionPointColor = .labelColor
        textView.backgroundColor = .clear
        textView.drawsBackground = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainerInset = NSSize(width: 2, height: 6)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 0
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.allowsUndo = true
        textView.placeholder = placeholder
        scroll.documentView = textView
        context.coordinator.textView = textView
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scroll.documentView as? ComposerNSTextView else { return }
        textView.onSubmit = { [weak coordinator = context.coordinator] in coordinator?.submit() }
        if textView.placeholder != placeholder {
            textView.placeholder = placeholder
        }
        if textView.string != text {
            textView.string = text
            textView.needsDisplay = true
        }
        context.coordinator.recalcHeight()
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView
        weak var textView: ComposerNSTextView?

        init(_ parent: ComposerTextView) {
            self.parent = parent
        }

        func submit() {
            parent.onSubmit()
        }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            if parent.text != textView.string {
                parent.text = textView.string
            }
            textView.needsDisplay = true
            recalcHeight()
        }

        func recalcHeight() {
            guard let textView, let layoutManager = textView.layoutManager,
                  let container = textView.textContainer else { return }
            layoutManager.ensureLayout(for: container)
            let used = layoutManager.usedRect(for: container).height + textView.textContainerInset.height * 2
            let clamped = min(max(ceil(used), parent.minHeight), parent.maxHeight)
            if abs(parent.height - clamped) > 0.5 {
                let binding = parent.$height
                DispatchQueue.main.async {
                    binding.wrappedValue = clamped
                }
            }
        }
    }
}

final class ComposerNSTextView: NSTextView {
    var onSubmit: (() -> Void)?
    var placeholder: String = "" {
        didSet { needsDisplay = true }
    }

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 {
            let modifiers = event.modifierFlags.intersection([.shift, .option, .command, .control])
            if modifiers.contains(.shift) || modifiers.contains(.option) {
                insertNewline(nil)
            } else if modifiers.isEmpty {
                onSubmit?()
            } else {
                super.keyDown(with: event)
            }
            return
        }
        super.keyDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty, !placeholder.isEmpty {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12.5),
                .foregroundColor: NSColor.placeholderTextColor,
            ]
            let padding = textContainer?.lineFragmentPadding ?? 0
            let rect = NSRect(
                x: textContainerInset.width + padding,
                y: textContainerInset.height,
                width: bounds.width - (textContainerInset.width + padding) * 2,
                height: 20
            )
            (placeholder as NSString).draw(in: rect, withAttributes: attributes)
        }
    }
}
