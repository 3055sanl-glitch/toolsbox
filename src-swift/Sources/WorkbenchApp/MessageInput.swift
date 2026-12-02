import SwiftUI
import AppKit

/// 聊天输入框控制器：供表情面板、外部按钮在光标处插入内容。
final class ChatInputController {
    weak var textView: NSTextView?

    /// 在光标处插入字符串（走 NSTextView 的编辑流程，保留撤销栈）。
    func insert(_ string: String) {
        guard let tv = textView, let storage = tv.textStorage else { return }
        let range = tv.selectedRange()
        if tv.shouldChangeText(in: range, replacementString: string) {
            storage.replaceCharacters(in: range, with: string)
            tv.didChangeText()
            let caret = range.location + (string as NSString).length
            tv.setSelectedRange(NSRange(location: caret, length: 0))
            tv.scrollRangeToVisible(NSRange(location: caret, length: 0))
        }
    }

    func focus() {
        guard let tv = textView else { return }
        tv.window?.makeFirstResponder(tv)
    }
}

// MARK: - NSTextView 子类

/// 定制键位：Return 发送，⌃Return / ⇧Return / ⌥Return 换行。
final class ChatTextView: NSTextView {
    var onSend: (() -> Void)?

    private func isReturnKey(_ event: NSEvent) -> Bool {
        event.keyCode == 36 || event.keyCode == 76 // Return / 小键盘 Enter
    }

    override func keyDown(with event: NSEvent) {
        guard isReturnKey(event) else {
            super.keyDown(with: event)
            return
        }
        // 输入法组字中：让 Return 用于上屏，不发送。
        if hasMarkedText() {
            super.keyDown(with: event)
            return
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.control) || flags.contains(.shift) || flags.contains(.option) {
            insertText("\n", replacementRange: selectedRange())
            return
        }
        onSend?()
    }

    override func insertNewline(_ sender: Any?) {
        // 兜底：某些输入路径会直接调用 insertNewline。
        let flags = NSApp.currentEvent?.modifierFlags ?? []
        if flags.contains(.control) || flags.contains(.shift) || flags.contains(.option) || hasMarkedText() {
            insertText("\n", replacementRange: selectedRange())
        } else {
            onSend?()
        }
    }
}

// MARK: - SwiftUI 包装

/// 多行输入框：透明背景、自动增高、回车发送。
struct MessageInput: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    /// 最小高度：设置页可调，输入框默认高度跟着变。
    var minHeight: CGFloat = 34
    @Binding var isFocused: Bool
    let controller: ChatInputController
    var onSubmit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.verticalScrollElasticity = .none

        let tv = ChatTextView()
        tv.delegate = context.coordinator
        tv.onSend = { context.coordinator.parent.onSubmit() }

        tv.isRichText = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.backgroundColor = .clear
        tv.textColor = .labelColor
        tv.insertionPointColor = .labelColor
        tv.font = NSFont.systemFont(ofSize: 14)
        tv.textContainerInset = NSSize(width: 0, height: 7)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.minSize = NSSize(width: 0, height: 0)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)

        // 聊天场景不需要这些自动替换。
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isGrammarCheckingEnabled = false

        tv.textContainer?.widthTracksTextView = true
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)

        scroll.documentView = tv
        controller.textView = tv
        context.coordinator.textView = tv

        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? ChatTextView else { return }
        // 刷新 coordinator 持有的最新绑定，避免回调写入过期的 binding。
        context.coordinator.parent = self
        tv.onSend = { context.coordinator.parent.onSubmit() }
        controller.textView = tv

        // 防重置：流式回复期间 SwiftUI 每秒重渲染很多次，若此时绑定值与文本框内容
        // 有瞬时错位，直接 tv.string = text 会把用户正在打的字清掉、光标跳到末尾。
        // 用户正在编辑（firstResponder）且差异来自他自己的键入时，以文本框为准。
        if tv.string != text, text != context.coordinator.typedText {
            tv.string = text
            let end = (text as NSString).length
            tv.setSelectedRange(NSRange(location: end, length: 0))
        }
        context.coordinator.recalculateHeight()
    }

    // MARK: Coordinator

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MessageInput
        weak var textView: ChatTextView?
        /// 用户最后一次键入后的文本框内容：区分「自己打的字」与「外部改了绑定」。
        var typedText: String = ""

        init(_ parent: MessageInput) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            typedText = tv.string
            if parent.text != tv.string {
                parent.text = tv.string
            }
            recalculateHeight()
        }

        func textDidBeginEditing(_ notification: Notification) {
            if !parent.isFocused { parent.isFocused = true }
        }

        func textDidEndEditing(_ notification: Notification) {
            if parent.isFocused { parent.isFocused = false }
        }

        /// 依据已排版文本高度回报，交给 SwiftUI 决定输入区高度。
        func recalculateHeight() {
            guard let tv = textView else { return }
            guard let lm = tv.layoutManager, let tc = tv.textContainer else { return }
            lm.ensureLayout(for: tc)
            let used = lm.usedRect(for: tc).height + tv.textContainerInset.height * 2 + 2
            let floorH = max(28, parent.minHeight)
            let clamped = min(max(used, floorH), 260)
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                if abs(self.parent.height - clamped) > 0.5 {
                    self.parent.height = clamped
                }
            }
        }
    }
}
