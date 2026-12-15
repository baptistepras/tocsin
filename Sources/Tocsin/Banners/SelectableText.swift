import AppKit
import SwiftUI

/// Text that can be selected and copied with ⌘C, in banners too. It is an `NSTextView`, which asks for the keyboard
/// only when clicked: a banner panel then becomes key for the copy, and clicks on buttons still leave the
/// keyboard to the terminal.
struct SelectableText: NSViewRepresentable {
    let text: String
    var font: NSFont = .systemFont(ofSize: 11)
    /// Part of the text in bold on a tint, as the culprit in a banner.
    var highlight: Range<String.Index>? = nil
    var highlightColor: NSColor = .clear
    /// One line cut at the end, or wrapped to the width.
    var singleLine: Bool = false

    func makeNSView(context: Context) -> CopyableTextView {
        let view: CopyableTextView = CopyableTextView(frame: .zero)
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.isRichText = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = false
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateNSView(_ view: CopyableTextView, context: Context) {
        view.textContainer?.maximumNumberOfLines = singleLine ? 1 : 0
        view.textContainer?.lineBreakMode = singleLine ? .byTruncatingTail : .byWordWrapping
        let content: NSAttributedString = attributed()
        if view.textStorage?.isEqual(to: content) != true { view.textStorage?.setAttributedString(content) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: CopyableTextView, context: Context) -> CGSize? {
        guard let container = view.textContainer, let layout = view.layoutManager else { return nil }
        let width: CGFloat = proposal.width ?? 300
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let used: NSRect = layout.usedRect(for: container)
        let lineHeight: CGFloat = layout.defaultLineHeight(for: font)
        return CGSize(width: width, height: ceil(max(used.height, lineHeight)))
    }

    private func attributed() -> NSAttributedString {
        let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
        let result: NSMutableAttributedString = NSMutableAttributedString(string: text, attributes: base)
        if let highlight {
            let range: NSRange = NSRange(highlight, in: text)
            let bold: NSFont = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
            result.addAttributes([.font: bold, .backgroundColor: highlightColor], range: range)
        }
        return result
    }
}

/// A read-only text view that copies with ⌘C and selects all with ⌘A even in a panel of an app that is not active,
/// where the menu bar's shortcuts do not reach.
final class CopyableTextView: NSTextView {
    override var needsPanelToBecomeKey: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers {
        case "c":
            copy(nil)
            return true
        case "a":
            selectAll(nil)
            return true
        default:
            return super.performKeyEquivalent(with: event)
        }
    }
}
