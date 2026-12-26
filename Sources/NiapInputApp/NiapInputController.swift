import Cocoa
import InputMethodKit
import Carbon
import NiapCore

@objc(NiapInputController)
final class NiapInputController: IMKInputController {
    private lazy var rimeSession = RimeSessionEngine(schemaId: "rime_ice")
    private lazy var stateMachine: NiapInputStateMachine = {
        let sm = NiapInputStateMachine(
            pinyin: rimeSession,
            translator: NiapAppDelegate.shared.translationClient,
            debounceMilliseconds: 220
        )
        sm.onStateChanged = { [weak self] hudState, marked in
            self?.render(hudState: hudState, markedText: marked)
        }
        sm.onAsyncCommit = { [weak self] text in
            self?.commitTextToActiveClient(text)
        }
        return sm
    }()

    private var lastClient: IMKTextInput?
    private var shiftPressedAlone = false
    private var shiftPressTimestamp: TimeInterval = 0

    private func resolvedClient(_ sender: Any? = nil) -> IMKTextInput? {
        if let s = sender as? IMKTextInput {
            return s
        }
        if let c = self.client() {
            return c
        }
        return lastClient
    }

    // MARK: - IMKInputController Lifecycle

    override func activateServer(_ sender: Any!) {
        super.activateServer(sender)
        lastClient = resolvedClient(sender)
        // Automatically ensure the bundled local translation daemon is alive whenever switching to NiapInput
        NiapAppDelegate.shared.llamaManager?.ensureRunningInBackground()
        CandidateHUDWindow.shared.onCandidateClicked = { [weak self] idx in
            guard let self else { return }
            let result = self.stateMachine.clickCandidate(at: idx)
            if case .commit(let text) = result {
                self.commitTextToActiveClient(text)
            }
        }
    }

    override func deactivateServer(_ sender: Any!) {
        if let flushed = stateMachine.flushOnDeactivate(), !flushed.isEmpty {
            commitTextToClient(flushed, client: resolvedClient(sender))
        }
        CandidateHUDWindow.shared.orderOut(nil)
        lastClient = nil
        super.deactivateServer(sender)
    }

    override func commitComposition(_ sender: Any!) {
        if let flushed = stateMachine.flushOnDeactivate(), !flushed.isEmpty {
            commitTextToClient(flushed, client: resolvedClient(sender))
        }
        CandidateHUDWindow.shared.orderOut(nil)
    }

    override func recognizedEvents(_ sender: Any!) -> Int {
        return Int(NSEvent.EventTypeMask.keyDown.rawValue | NSEvent.EventTypeMask.flagsChanged.rawValue)
    }

    // MARK: - Event Handling

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event else { return false }
        if let textClient = sender as? IMKTextInput {
            lastClient = textClient
        }

        if event.type == .flagsChanged {
            return handleFlagsChanged(event)
        }

        guard event.type == .keyDown else {
            return false
        }

        // Any real keyDown cancels a "Shift tap alone" gesture
        shiftPressedAlone = false

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // Ctrl+Shift+M -> cycle all 3 modes (中→英 / 中文 / ABC)
        if flags.contains(.control) && flags.contains(.shift) && !flags.contains(.command) {
            if let chars = event.charactersIgnoringModifiers?.lowercased(), chars == "m" {
                stateMachine.cycleAllModes()
                ModeToastWindow.shared.show(text: stateMachine.mode.shortBadge, near: caretRect())
                return true
            }
        }

        // Never intercept Command / Control / Option shortcuts
        if flags.contains(.command) || flags.contains(.control) || flags.contains(.option) {
            return false
        }

        guard let mapped = mapNSEvent(event, flags: flags) else {
            return false
        }

        let result = stateMachine.handleKey(mapped)
        switch result {
        case .passThrough:
            return false
        case .handled:
            return true
        case .commit(let text):
            commitTextToClient(text, client: resolvedClient(sender))
            return true
        }
    }

    private func handleFlagsChanged(_ event: NSEvent) -> Bool {
        let keyCode = event.keyCode
        // Left Shift (56) or Right Shift (60)
        guard keyCode == 56 || keyCode == 60 else {
            shiftPressedAlone = false
            return false
        }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .shift {
            // Shift pressed down with no other modifiers
            shiftPressedAlone = true
            shiftPressTimestamp = event.timestamp
        } else if flags.isEmpty && shiftPressedAlone {
            shiftPressedAlone = false
            let elapsed = event.timestamp - shiftPressTimestamp
            if elapsed < 0.4 {
                // Context-aware Shift tap:
                // - Inside an active sentence buffer: toggles inline English WITHOUT flushing the sentence!
                // - Outside a sentence buffer: toggles global mode (ZH->EN / ZH <-> ABC).
                let (toastText, committed) = stateMachine.handleShiftTap()
                if let committed, !committed.isEmpty {
                    commitTextToActiveClient(committed)
                }
                if let toastText {
                    ModeToastWindow.shared.show(text: toastText, near: caretRect())
                }
            }
        } else {
            shiftPressedAlone = false
        }
        return false
    }

    private func mapNSEvent(_ event: NSEvent, flags: NSEvent.ModifierFlags) -> NiapKeyEvent? {
        let shift = flags.contains(.shift)

        switch Int(event.keyCode) {
        case kVK_Return, kVK_ANSI_KeypadEnter:
            return .enter(shift: shift)
        case kVK_Delete:
            return .backspace
        case kVK_Escape:
            return .escape
        case kVK_Space:
            return .space(shift: shift)
        case kVK_Tab:
            return .tab
        case kVK_UpArrow:
            return .arrowUp
        case kVK_DownArrow:
            return .arrowDown
        case kVK_LeftArrow:
            return .arrowLeft
        case kVK_RightArrow:
            return .arrowRight
        case kVK_PageUp:
            return .pageUp
        case kVK_PageDown:
            return .pageDown
        default:
            break
        }

        guard let chars = event.characters, let ch = chars.first, chars.count == 1 else {
            return nil
        }

        if ch >= "a" && ch <= "z" {
            return .letter(ch)
        }
        if ch >= "A" && ch <= "Z" {
            return .uppercaseLetter(ch)
        }
        if let digit = ch.wholeNumberValue, ch.isASCII {
            return .digit(digit)
        }
        if ch.isASCII {
            return .punctuation(ch)
        }
        return nil
    }

    // MARK: - Rendering & Commit

    private func render(hudState: HUDState, markedText: String) {
        if let client = resolvedClient() {
            let attr = NSAttributedString(
                string: markedText,
                attributes: [
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                    .markedClauseSegment: 0
                ]
            )
            client.setMarkedText(
                attr,
                selectionRange: NSRange(location: (markedText as NSString).length, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: NSNotFound)
            )
        }

        if hudState.isVisible {
            CandidateHUDWindow.shared.update(state: hudState, anchorRect: caretRect())
        } else {
            CandidateHUDWindow.shared.orderOut(nil)
        }
    }

    private func commitTextToActiveClient(_ text: String) {
        commitTextToClient(text, client: resolvedClient())
    }

    private func commitTextToClient(_ text: String, client: IMKTextInput?) {
        guard let client else { return }
        // Clear marked text and insert final committed text
        client.insertText(text, replacementRange: NSRange(location: NSNotFound, length: NSNotFound))
        CandidateHUDWindow.shared.orderOut(nil)
    }

    private func caretRect() -> NSRect {
        guard let client = resolvedClient() else { return .zero }
        var rect = NSRect.zero
        client.attributes(forCharacterIndex: 0, lineHeightRectangle: &rect)
        return rect
    }

    // MARK: - Menu Bar Integration

    override func menu() -> NSMenu! {
        let menu = NSMenu(title: "NiapInput")

        // Mode section
        let modeHeader = NSMenuItem(title: "输入模式 (⌃⇧M 切换 / 轻按 Shift 切英文)", action: nil, keyEquivalent: "")
        modeHeader.isEnabled = false
        menu.addItem(modeHeader)

        for m in InputMode.allCases {
            let item = NSMenuItem(title: m.menuTitleZh, action: #selector(selectModeMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = m.rawValue
            item.state = (stateMachine.mode == m) ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())

        // Translation Style section
        let styleHeader = NSMenuItem(title: "英文表达风格 (Hy-MT3 1.8B 本地)", action: nil, keyEquivalent: "")
        styleHeader.isEnabled = false
        menu.addItem(styleHeader)

        for s in TranslationStyle.allCases {
            let item = NSMenuItem(title: "\(s.displayNameZh) (\(s.displayNameEn))", action: #selector(selectStyleMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = s.rawValue
            item.state = (stateMachine.style == s) ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let mgr = NiapAppDelegate.shared.llamaManager
        let statusTitle: String
        if mgr?.isReadySync == true {
            statusTitle = "● 本地翻译引擎已就绪 (Hy-MT3 1.8B)"
        } else if mgr?.isStartingSync == true {
            statusTitle = "◐ 正在唤醒本地翻译引擎…"
        } else {
            statusTitle = "○ 翻译引擎待机中（打字自动唤醒）"
        }
        let statusItem = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        statusItem.isEnabled = false
        menu.addItem(statusItem)

        let restartItem = NSMenuItem(title: "重启本地翻译引擎", action: #selector(restartTranslatorMenu(_:)), keyEquivalent: "")
        restartItem.target = self
        menu.addItem(restartItem)

        let logItem = NSMenuItem(title: "查看运行日志", action: #selector(openLogsMenu(_:)), keyEquivalent: "")
        logItem.target = self
        menu.addItem(logItem)

        return menu
    }

    @objc private func selectModeMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let m = InputMode(rawValue: raw) else { return }
        stateMachine.setMode(m)
        ModeToastWindow.shared.show(text: m.shortBadge, near: caretRect())
    }

    @objc private func selectStyleMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let s = TranslationStyle(rawValue: raw) else { return }
        stateMachine.setStyle(s)
    }

    @objc private func restartTranslatorMenu(_ sender: NSMenuItem) {
        Task.detached {
            let ok = await NiapAppDelegate.shared.llamaManager.restart()
            await MainActor.run {
                ModeToastWindow.shared.show(text: ok ? "翻译引擎已就绪" : "启动失败，请看日志", near: .zero)
            }
        }
    }

    @objc private func openLogsMenu(_ sender: NSMenuItem) {
        let logDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/NiapInput", isDirectory: true)
        NSWorkspace.shared.open(logDir)
    }
}
