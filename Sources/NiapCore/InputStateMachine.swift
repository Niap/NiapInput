import Foundation

public enum InputMode: String, CaseIterable, Sendable {
    case zhToEn = "zhToEn"
    case chinese = "chinese"
    case english = "english"

    public var shortBadge: String {
        switch self {
        case .zhToEn: return "中→英"
        case .chinese: return "中文"
        case .english: return "ABC"
        }
    }

    public var menuTitleZh: String {
        switch self {
        case .zhToEn: return "中→英 翻译模式"
        case .chinese: return "纯中文模式（雾凇拼音）"
        case .english: return "英文直出模式 (ABC)"
        }
    }
}

public enum TranslationStatus: Equatable, Sendable {
    case idle
    case translating
    case ready
    case error(String)
}

public enum InlineEnglishMode: Equatable, Sendable {
    case off
    /// Automatically entered when typing an uppercase letter (e.g. "Swift", "GitHub"); exits on Space.
    case autoWord
    /// Explicitly toggled via quick Shift tap inside the sentence buffer; stays active across spaces until Shift/Enter.
    case manual
}

public struct HUDState: Equatable, Sendable {
    public let isVisible: Bool
    public let mode: InputMode
    public let inlineEnglishMode: InlineEnglishMode
    public let style: TranslationStyle
    public let sentenceBuffer: String
    public let activePinyinPreedit: String
    public let activeChinesePreview: String
    public let effectiveChinese: String
    public let candidates: [RimeCandidateItem]
    public let highlightedIndex: Int
    public let pageNo: Int
    public let isLastPage: Bool
    public let englishPreview: String
    public let translationStatus: TranslationStatus
    public let pendingCommit: Bool

    public var isInlineEnglish: Bool {
        inlineEnglishMode != .off
    }

    public static let hidden = HUDState(
        isVisible: false,
        mode: .zhToEn,
        inlineEnglishMode: .off,
        style: .natural,
        sentenceBuffer: "",
        activePinyinPreedit: "",
        activeChinesePreview: "",
        effectiveChinese: "",
        candidates: [],
        highlightedIndex: 0,
        pageNo: 0,
        isLastPage: true,
        englishPreview: "",
        translationStatus: .idle,
        pendingCommit: false
    )
}

/// Platform-independent key events so InputStateMachine is cleanly testable.
public enum NiapKeyEvent: Equatable, Sendable {
    case letter(Character)          // a-z (lowercase)
    case uppercaseLetter(Character) // A-Z
    case digit(Int)                 // 0-9
    case punctuation(Character)     // , . ? ! ; : ' " ( ) - = etc.
    case space(shift: Bool)
    case enter(shift: Bool)
    case backspace
    case escape
    case tab
    case arrowUp
    case arrowDown
    case arrowLeft
    case arrowRight
    case pageUp
    case pageDown

    public static var space: NiapKeyEvent { .space(shift: false) }
}

public enum StateMachineResult: Equatable, Sendable {
    case passThrough
    case handled
    case commit(String)
}

/// Core state machine implementing NiapInput's Sentence Buffer + Live English Preview.
/// Must be driven on a single thread / MainActor in production.
public final class NiapInputStateMachine {
    public private(set) var mode: InputMode = .zhToEn
    private var lastNonEnglishMode: InputMode = .zhToEn
    public private(set) var inlineEnglishMode: InlineEnglishMode = .off
    public private(set) var style: TranslationStyle = .natural
    public private(set) var sentenceBuffer: String = ""

    private var lastTranslatedChinese: String = ""
    private var currentEnglishPreview: String = ""
    private var translationStatus: TranslationStatus = .idle
    private var pendingCommitEnglish: Bool = false

    private let pinyin: PinyinEngineProtocol
    private let translator: TranslationServiceProtocol
    private let debounceNanoseconds: UInt64

    private var previewTask: Task<Void, Never>?
    private var previewGeneration: UInt64 = 0

    /// Fired whenever HUD or markedText needs re-rendering (always dispatched on main queue or caller callback).
    public var onStateChanged: ((HUDState, String) -> Void)?
    /// Fired when an async Enter commit completes with the translated English (or fallback Chinese).
    public var onAsyncCommit: ((String) -> Void)?

    public init(
        pinyin: PinyinEngineProtocol,
        translator: TranslationServiceProtocol,
        debounceMilliseconds: UInt64 = 240
    ) {
        self.pinyin = pinyin
        self.translator = translator
        self.debounceNanoseconds = debounceMilliseconds * 1_000_000
    }

    public func setMode(_ newMode: InputMode) {
        guard mode != newMode else { return }
        resetAll()
        mode = newMode
        if newMode != .english {
            lastNonEnglishMode = newMode
        }
        notifyStateChanged()
    }

    public func toggleQuickMode() {
        // Quick Shift tap toggles between last active CN mode (ZH->EN or ZH) and ABC
        if mode == .english {
            setMode(lastNonEnglishMode)
        } else {
            lastNonEnglishMode = mode
            setMode(.english)
        }
    }

    /// Context-aware Shift tap:
    /// - Inside an active ZH->EN sentence buffer (or active Pinyin): toggles inline English WITHOUT flushing/breaking the sentence!
    /// - Outside a sentence buffer: toggles global mode between ZH->EN/ZH and ABC.
    public func handleShiftTap() -> (toastText: String?, committed: String?) {
        let snap = pinyin.currentSnapshot()

        if mode == .zhToEn && (snap.isComposing || !sentenceBuffer.isEmpty) {
            if snap.isComposing {
                // Convert active raw Pinyin letters straight into literal English inside sentenceBuffer
                let rawAscii = Self.extractRawAscii(from: snap.preedit)
                pinyin.clearComposition()
                if !rawAscii.isEmpty {
                    appendEnglishToken(rawAscii, addLeadingSpaceIfAfterCJK: true)
                }
                inlineEnglishMode = .manual
                scheduleLivePreview(immediate: false)
                notifyStateChanged()
                return (nil, nil)
            } else {
                // Toggle inline English on/off inside the existing sentence buffer
                if inlineEnglishMode == .off {
                    inlineEnglishMode = .manual
                    if Self.endsWithCJK(sentenceBuffer) {
                        sentenceBuffer.append(" ")
                    }
                } else {
                    inlineEnglishMode = .off
                    if Self.endsWithASCIIWord(sentenceBuffer) {
                        sentenceBuffer.append(" ")
                    }
                }
                scheduleLivePreview(immediate: false)
                notifyStateChanged()
                return (nil, nil)
            }
        }

        if mode == .chinese && snap.isComposing {
            let rawAscii = Self.extractRawAscii(from: snap.preedit)
            pinyin.clearComposition()
            lastNonEnglishMode = .chinese
            mode = .english
            notifyStateChanged()
            return (mode.shortBadge, rawAscii.isEmpty ? nil : rawAscii)
        }

        toggleQuickMode()
        return (mode.shortBadge, nil)
    }

    public func cycleAllModes() {
        switch mode {
        case .zhToEn: setMode(.chinese)
        case .chinese: setMode(.english)
        case .english: setMode(.zhToEn)
        }
    }

    public func setStyle(_ newStyle: TranslationStyle) {
        guard style != newStyle else { return }
        style = newStyle
        lastTranslatedChinese = ""
        currentEnglishPreview = ""
        translationStatus = .idle
        scheduleLivePreview(immediate: true)
        notifyStateChanged()
    }

    public func resetAll() {
        previewTask?.cancel()
        previewTask = nil
        previewGeneration &+= 1
        pinyin.clearComposition()
        sentenceBuffer = ""
        inlineEnglishMode = .off
        lastTranslatedChinese = ""
        currentEnglishPreview = ""
        translationStatus = .idle
        pendingCommitEnglish = false
        notifyStateChanged()
    }

    /// Called by macOS when the user clicks outside / switches apps during composition.
    public func flushOnDeactivate() -> String? {
        let snap = pinyin.currentSnapshot()
        let raw = buildEffectiveChinese(snapshot: snap)
        let readyEnglish: String? = (mode == .zhToEn && translationStatus == .ready && lastTranslatedChinese == raw && !currentEnglishPreview.isEmpty)
            ? currentEnglishPreview
            : nil

        resetAll()
        if let eng = readyEnglish {
            return eng
        }
        return raw.isEmpty ? nil : raw
    }

    public func currentMarkedText() -> String {
        let snap = pinyin.currentSnapshot()
        switch mode {
        case .english:
            return ""
        case .chinese:
            return snap.isComposing ? snap.preedit : ""
        case .zhToEn:
            let preedit = snap.isComposing ? snap.preedit : ""
            if sentenceBuffer.isEmpty {
                return preedit
            }
            if preedit.isEmpty {
                return sentenceBuffer
            }
            return sentenceBuffer + " " + preedit
        }
    }

    public func currentHUDState() -> HUDState {
        let snap = pinyin.currentSnapshot()
        let activePreedit = snap.isComposing ? snap.preedit : ""
        let activeChinese = snap.isComposing ? (!snap.commitPreview.isEmpty ? snap.commitPreview : (snap.candidates.first?.text ?? "")) : ""
        let effective = buildEffectiveChinese(snapshot: snap)

        let visible: Bool
        switch mode {
        case .english:
            visible = false
        case .chinese:
            visible = snap.isComposing
        case .zhToEn:
            visible = snap.isComposing || !sentenceBuffer.isEmpty
        }

        return HUDState(
            isVisible: visible,
            mode: mode,
            inlineEnglishMode: inlineEnglishMode,
            style: style,
            sentenceBuffer: sentenceBuffer,
            activePinyinPreedit: activePreedit,
            activeChinesePreview: activeChinese,
            effectiveChinese: effective,
            candidates: snap.isComposing ? snap.candidates : [],
            highlightedIndex: snap.highlightedIndex,
            pageNo: snap.pageNo,
            isLastPage: snap.isLastPage,
            englishPreview: currentEnglishPreview,
            translationStatus: translationStatus,
            pendingCommit: pendingCommitEnglish
        )
    }

    public func handleKey(_ event: NiapKeyEvent) -> StateMachineResult {
        if mode == .english {
            return .passThrough
        }

        // If we're waiting on an Enter translation commit:
        if pendingCommitEnglish {
            if case .escape = event {
                pendingCommitEnglish = false
                previewTask?.cancel()
                translationStatus = .idle
                notifyStateChanged()
                return .handled
            }
            if case .enter(shift: true) = event {
                let raw = sentenceBuffer
                resetAll()
                return raw.isEmpty ? .handled : .commit(raw)
            }
            // Swallow duplicate Enter while waiting so we don't double-commit
            if case .enter(shift: false) = event {
                return .handled
            }
        }

        if mode == .chinese {
            return handleChineseOnlyMode(event)
        }

        return handleZhToEnMode(event)
    }

    public func clickCandidate(at index: Int) -> StateMachineResult {
        guard mode != .english else { return .passThrough }
        let snap = pinyin.currentSnapshot()
        guard snap.isComposing, index >= 0, index < snap.candidates.count else { return .handled }
        let committed = pinyin.selectCandidateOnPage(index: index)
        if mode == .chinese {
            notifyStateChanged()
            if let committed, !committed.isEmpty {
                return .commit(committed)
            }
            return .handled
        } else {
            if let committed, !committed.isEmpty {
                sentenceBuffer += committed
            }
            scheduleLivePreview(immediate: false)
            notifyStateChanged()
            return .handled
        }
    }

    // MARK: - ZH -> EN Mode (Sentence Buffer + Live Preview)

    private func handleZhToEnMode(_ event: NiapKeyEvent) -> StateMachineResult {
        let snap = pinyin.currentSnapshot()
        let isComposingPinyin = snap.isComposing

        switch event {
        case .letter(let ch):
            if inlineEnglishMode != .off {
                sentenceBuffer.append(ch)
                scheduleLivePreview(immediate: false)
                notifyStateChanged()
                return .handled
            }
            guard let ascii = ch.asciiValue else { return .passThrough }
            let (_, committed) = pinyin.processKey(keycode: Int32(ascii), modifiers: 0)
            if let committed, !committed.isEmpty {
                sentenceBuffer += committed
            }
            scheduleLivePreview(immediate: false)
            notifyStateChanged()
            return .handled

        case .uppercaseLetter(let ch):
            if inlineEnglishMode != .off {
                sentenceBuffer.append(ch)
                scheduleLivePreview(immediate: false)
                notifyStateChanged()
                return .handled
            }

            if isComposingPinyin {
                // Handle camelCase/mixed-case words like "macOS", "iPhone" vs finishing Chinese Pinyin then typing "Swift"
                let topText = snap.candidates.first?.text ?? ""
                let rawAscii = Self.extractRawAscii(from: snap.preedit)
                if !topText.isEmpty && !HyMTTranslationClient.containsCJK(topText) && !rawAscii.isEmpty {
                    pinyin.clearComposition()
                    appendEnglishToken(rawAscii + String(ch), addLeadingSpaceIfAfterCJK: true)
                } else {
                    if let committed = pinyin.commitComposition(), !committed.isEmpty {
                        sentenceBuffer += committed
                    }
                    appendEnglishToken(String(ch), addLeadingSpaceIfAfterCJK: true)
                }
                inlineEnglishMode = .autoWord
                scheduleLivePreview(immediate: false)
                notifyStateChanged()
                return .handled
            }

            // Start or continue a capitalized English word seamlessly (e.g. "Swift", "GitHub", "NiapInput")
            appendEnglishToken(String(ch), addLeadingSpaceIfAfterCJK: true)
            inlineEnglishMode = .autoWord
            scheduleLivePreview(immediate: false)
            notifyStateChanged()
            return .handled

        case .digit(let n):
            if inlineEnglishMode != .off {
                sentenceBuffer += "\(n)"
                scheduleLivePreview(immediate: false)
                notifyStateChanged()
                return .handled
            }
            if isComposingPinyin {
                if n >= 1 && n <= 9 {
                    let idx = n - 1
                    if idx < snap.candidates.count {
                        if let committed = pinyin.selectCandidateOnPage(index: idx), !committed.isEmpty {
                            sentenceBuffer += committed
                        }
                        scheduleLivePreview(immediate: false)
                        notifyStateChanged()
                        return .handled
                    }
                }
                // Digit not matching a candidate -> commit active composition and append digit
                if let committed = pinyin.commitComposition(), !committed.isEmpty {
                    sentenceBuffer += committed
                }
                sentenceBuffer += "\(n)"
                scheduleLivePreview(immediate: false)
                notifyStateChanged()
                return .handled
            } else if !sentenceBuffer.isEmpty {
                sentenceBuffer += "\(n)"
                scheduleLivePreview(immediate: false)
                notifyStateChanged()
                return .handled
            } else {
                return .passThrough
            }

        case .space(let shift):
            // Shift+Space while composing Pinyin -> accept raw ASCII letters verbatim into sentenceBuffer!
            if shift && isComposingPinyin {
                let rawAscii = Self.extractRawAscii(from: snap.preedit)
                pinyin.clearComposition()
                if !rawAscii.isEmpty {
                    appendEnglishToken(rawAscii, addLeadingSpaceIfAfterCJK: true)
                    sentenceBuffer.append(" ")
                }
                scheduleLivePreview(immediate: false)
                notifyStateChanged()
                return .handled
            }

            // In autoWord English mode (started by uppercase letter), Space ends the English word & resumes Pinyin!
            if inlineEnglishMode == .autoWord {
                inlineEnglishMode = .off
                if !sentenceBuffer.hasSuffix(" ") {
                    sentenceBuffer.append(" ")
                }
                scheduleLivePreview(immediate: false)
                notifyStateChanged()
                return .handled
            }

            // In manual inline English mode (toggled via Shift tap), Space stays in inline English for multi-word phrases
            if inlineEnglishMode == .manual {
                if !sentenceBuffer.hasSuffix(" ") {
                    sentenceBuffer.append(" ")
                }
                scheduleLivePreview(immediate: false)
                notifyStateChanged()
                return .handled
            }

            if isComposingPinyin {
                let (_, committed) = pinyin.processKey(keycode: 0x0020, modifiers: 0)
                if let committed, !committed.isEmpty {
                    sentenceBuffer += committed
                }
                scheduleLivePreview(immediate: false)
                notifyStateChanged()
                return .handled
            } else if !sentenceBuffer.isEmpty {
                if !sentenceBuffer.hasSuffix(" ") {
                    sentenceBuffer.append(" ")
                    notifyStateChanged()
                }
                return .handled
            } else {
                return .passThrough
            }

        case .punctuation(let ch):
            // In inline English mode, keep all punctuation as ASCII half-width (e.g. README.md, docker-compose.yml, don't)
            if inlineEnglishMode != .off {
                sentenceBuffer.append(ch)
                scheduleLivePreview(immediate: false)
                notifyStateChanged()
                return .handled
            }

            // Page navigation when Pinyin is composing and user presses '-' or '='
            if isComposingPinyin && ch == "-" {
                _ = pinyin.changePage(backward: true)
                notifyStateChanged()
                return .handled
            }
            if isComposingPinyin && ch == "=" {
                _ = pinyin.changePage(backward: false)
                notifyStateChanged()
                return .handled
            }
            if isComposingPinyin && ch == "'" {
                // Syllable delimiter in Rime (e.g. xi'an)
                _ = pinyin.processKey(keycode: 0x0027, modifiers: 0)
                scheduleLivePreview(immediate: false)
                notifyStateChanged()
                return .handled
            }

            if isComposingPinyin {
                if let committed = pinyin.commitComposition(), !committed.isEmpty {
                    sentenceBuffer += committed
                }
                let mapped = Self.shouldKeepAsciiPunctuation(ch, after: sentenceBuffer)
                    ? ch
                    : Self.mapPunctuationForChineseSentence(ch)
                sentenceBuffer.append(mapped)
                scheduleLivePreview(immediate: false)
                notifyStateChanged()
                return .handled
            } else if !sentenceBuffer.isEmpty {
                let mapped = Self.shouldKeepAsciiPunctuation(ch, after: sentenceBuffer)
                    ? ch
                    : Self.mapPunctuationForChineseSentence(ch)
                sentenceBuffer.append(mapped)
                scheduleLivePreview(immediate: false)
                notifyStateChanged()
                return .handled
            } else {
                // Buffer empty & not composing -> pass straight through so typing normal symbols works
                return .passThrough
            }

        case .backspace:
            if isComposingPinyin {
                _ = pinyin.processKey(keycode: 0xff08, modifiers: 0)
                scheduleLivePreview(immediate: false)
                notifyStateChanged()
                return .handled
            } else if !sentenceBuffer.isEmpty {
                sentenceBuffer.removeLast()
                if sentenceBuffer.isEmpty {
                    resetAll()
                } else {
                    // If we backspaced out of an auto-English word back to whitespace or CJK, return to Pinyin cleanly
                    if inlineEnglishMode == .autoWord,
                       let last = sentenceBuffer.last,
                       last.isWhitespace || Self.isCJKChar(last) {
                        inlineEnglishMode = .off
                    }
                    scheduleLivePreview(immediate: false)
                    notifyStateChanged()
                }
                return .handled
            } else {
                return .passThrough
            }

        case .escape:
            if isComposingPinyin {
                pinyin.clearComposition()
                if sentenceBuffer.isEmpty {
                    resetAll()
                } else {
                    scheduleLivePreview(immediate: false)
                    notifyStateChanged()
                }
                return .handled
            } else if !sentenceBuffer.isEmpty {
                resetAll()
                return .handled
            } else {
                return .passThrough
            }

        case .enter(let shift):
            guard isComposingPinyin || !sentenceBuffer.isEmpty else {
                return .passThrough
            }

            // Finalize any active Rime composition into sentenceBuffer first
            if isComposingPinyin {
                let previewFallback = !snap.commitPreview.isEmpty ? snap.commitPreview : (snap.candidates.first?.text ?? snap.preedit)
                if let committed = pinyin.commitComposition(), !committed.isEmpty {
                    sentenceBuffer += committed
                } else if !previewFallback.isEmpty {
                    pinyin.clearComposition()
                    sentenceBuffer += previewFallback
                }
            }

            let targetChinese = sentenceBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !targetChinese.isEmpty else {
                resetAll()
                return .handled
            }

            // Shift+Enter -> commit raw Chinese directly
            if shift {
                resetAll()
                return .commit(targetChinese)
            }

            // Plain Enter -> commit English!
            // Fast path 1: already translated in live preview
            if translationStatus == .ready && lastTranslatedChinese == targetChinese && !currentEnglishPreview.isEmpty {
                let result = currentEnglishPreview
                resetAll()
                return .commit(result)
            }

            // Fast path 2: cache hit
            if let cached = translator.cachedTranslation(for: targetChinese, style: style) {
                resetAll()
                return .commit(cached)
            }

            // Slow path: run immediate async translation and commit when ready
            pendingCommitEnglish = true
            scheduleLivePreview(immediate: true)
            notifyStateChanged()
            return .handled

        case .tab:
            // Tab when composing -> cycle candidate page; when only buffer -> force re-translate / commit English
            if isComposingPinyin {
                _ = pinyin.changePage(backward: false)
                notifyStateChanged()
                return .handled
            } else if !sentenceBuffer.isEmpty {
                return handleZhToEnMode(.enter(shift: false))
            } else {
                return .passThrough
            }

        case .arrowDown:
            if isComposingPinyin {
                _ = pinyin.processKey(keycode: 0xff54, modifiers: 0)
                scheduleLivePreview(immediate: false)
                notifyStateChanged()
                return .handled
            }
            return .passThrough

        case .arrowUp:
            if isComposingPinyin {
                _ = pinyin.processKey(keycode: 0xff52, modifiers: 0)
                scheduleLivePreview(immediate: false)
                notifyStateChanged()
                return .handled
            }
            return .passThrough

        case .arrowLeft:
            if isComposingPinyin {
                _ = pinyin.processKey(keycode: 0xff51, modifiers: 0)
                notifyStateChanged()
                return .handled
            }
            return .passThrough

        case .arrowRight:
            if isComposingPinyin {
                _ = pinyin.processKey(keycode: 0xff53, modifiers: 0)
                notifyStateChanged()
                return .handled
            }
            return .passThrough

        case .pageUp:
            if isComposingPinyin {
                _ = pinyin.changePage(backward: true)
                notifyStateChanged()
                return .handled
            }
            return .passThrough

        case .pageDown:
            if isComposingPinyin {
                _ = pinyin.changePage(backward: false)
                notifyStateChanged()
                return .handled
            }
            return .passThrough
        }
    }

    // MARK: - Pure Chinese Mode (Standard Rime 雾凇拼音)

    private func handleChineseOnlyMode(_ event: NiapKeyEvent) -> StateMachineResult {
        let snap = pinyin.currentSnapshot()
        let isComposing = snap.isComposing

        switch event {
        case .letter(let ch):
            guard let ascii = ch.asciiValue else { return .passThrough }
            let (handled, committed) = pinyin.processKey(keycode: Int32(ascii), modifiers: 0)
            notifyStateChanged()
            if let committed, !committed.isEmpty { return .commit(committed) }
            return handled ? .handled : .passThrough

        case .uppercaseLetter(let ch):
            if isComposing {
                let committed = pinyin.commitComposition() ?? ""
                notifyStateChanged()
                return .commit(committed + String(ch))
            }
            return .passThrough

        case .digit(let n):
            guard isComposing else { return .passThrough }
            if n >= 1 && n <= 9 && (n - 1) < snap.candidates.count {
                let committed = pinyin.selectCandidateOnPage(index: n - 1)
                notifyStateChanged()
                if let committed, !committed.isEmpty { return .commit(committed) }
                return .handled
            }
            let committed = pinyin.commitComposition() ?? ""
            notifyStateChanged()
            return .commit(committed + "\(n)")

        case .space(let shift):
            guard isComposing else { return .passThrough }
            if shift {
                let raw = Self.extractRawAscii(from: snap.preedit)
                pinyin.clearComposition()
                notifyStateChanged()
                return raw.isEmpty ? .handled : .commit(raw)
            }
            let (_, committed) = pinyin.processKey(keycode: 0x0020, modifiers: 0)
            notifyStateChanged()
            if let committed, !committed.isEmpty { return .commit(committed) }
            return .handled

        case .enter(let shift):
            guard isComposing else { return .passThrough }
            if shift {
                // Commit raw preedit ascii
                let raw = snap.preedit.replacingOccurrences(of: " ", with: "")
                pinyin.clearComposition()
                notifyStateChanged()
                return .commit(raw)
            }
            let committed = pinyin.commitComposition() ?? snap.commitPreview
            notifyStateChanged()
            return committed.isEmpty ? .handled : .commit(committed)

        case .backspace:
            guard isComposing else { return .passThrough }
            _ = pinyin.processKey(keycode: 0xff08, modifiers: 0)
            notifyStateChanged()
            return .handled

        case .escape:
            guard isComposing else { return .passThrough }
            pinyin.clearComposition()
            notifyStateChanged()
            return .handled

        case .punctuation(let ch):
            if isComposing && ch == "-" {
                _ = pinyin.changePage(backward: true)
                notifyStateChanged()
                return .handled
            }
            if isComposing && ch == "=" {
                _ = pinyin.changePage(backward: false)
                notifyStateChanged()
                return .handled
            }
            guard let ascii = ch.asciiValue else { return .passThrough }
            let (handled, committed) = pinyin.processKey(keycode: Int32(ascii), modifiers: 0)
            notifyStateChanged()
            if let committed, !committed.isEmpty { return .commit(committed) }
            return handled ? .handled : .passThrough

        case .arrowDown:
            guard isComposing else { return .passThrough }
            _ = pinyin.processKey(keycode: 0xff54, modifiers: 0)
            notifyStateChanged()
            return .handled

        case .arrowUp:
            guard isComposing else { return .passThrough }
            _ = pinyin.processKey(keycode: 0xff52, modifiers: 0)
            notifyStateChanged()
            return .handled

        case .arrowLeft:
            guard isComposing else { return .passThrough }
            _ = pinyin.processKey(keycode: 0xff51, modifiers: 0)
            notifyStateChanged()
            return .handled

        case .arrowRight:
            guard isComposing else { return .passThrough }
            _ = pinyin.processKey(keycode: 0xff53, modifiers: 0)
            notifyStateChanged()
            return .handled

        case .pageUp:
            guard isComposing else { return .passThrough }
            _ = pinyin.changePage(backward: true)
            notifyStateChanged()
            return .handled

        case .pageDown, .tab:
            guard isComposing else { return .passThrough }
            _ = pinyin.changePage(backward: false)
            notifyStateChanged()
            return .handled
        }
    }

    // MARK: - Live English Preview Scheduling

    private func buildEffectiveChinese(snapshot: RimeSnapshot) -> String {
        let active: String
        if snapshot.isComposing {
            active = !snapshot.commitPreview.isEmpty
                ? snapshot.commitPreview
                : (snapshot.candidates.first?.text ?? "")
        } else {
            active = ""
        }
        return (sentenceBuffer + active).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func scheduleLivePreview(immediate: Bool) {
        guard mode == .zhToEn else { return }

        let snap = pinyin.currentSnapshot()
        let chinese = buildEffectiveChinese(snapshot: snap)

        if chinese.isEmpty {
            previewTask?.cancel()
            previewTask = nil
            lastTranslatedChinese = ""
            currentEnglishPreview = ""
            translationStatus = .idle
            return
        }

        // If already up-to-date, no need to re-request
        if chinese == lastTranslatedChinese && translationStatus == .ready && !currentEnglishPreview.isEmpty {
            return
        }

        // Instant cache hit
        if let cached = translator.cachedTranslation(for: chinese, style: style) {
            previewTask?.cancel()
            previewTask = nil
            lastTranslatedChinese = chinese
            currentEnglishPreview = cached
            translationStatus = .ready
            if pendingCommitEnglish {
                pendingCommitEnglish = false
                let commitText = cached
                resetAll()
                onAsyncCommit?(commitText)
            }
            return
        }

        // Cancel previous pending request and start a new debounced one
        previewTask?.cancel()
        previewGeneration &+= 1
        let gen = previewGeneration
        let targetStyle = style
        let delay = immediate ? 0 : debounceNanoseconds

        if immediate {
            translationStatus = .translating
        }

        previewTask = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
            if Task.isCancelled { return }
            guard let self else { return }

            await MainActor.run {
                guard self.previewGeneration == gen else { return }
                self.translationStatus = .translating
                self.notifyStateChanged()
            }

            do {
                let translated = try await self.translator.translate(chinese: chinese, style: targetStyle)
                if Task.isCancelled { return }
                await MainActor.run {
                    guard self.previewGeneration == gen else { return }
                    self.lastTranslatedChinese = chinese
                    self.currentEnglishPreview = translated
                    self.translationStatus = .ready

                    if self.pendingCommitEnglish {
                        self.pendingCommitEnglish = false
                        self.resetAll()
                        self.onAsyncCommit?(translated)
                    } else {
                        self.notifyStateChanged()
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                await MainActor.run {
                    guard self.previewGeneration == gen else { return }
                    let msg = error.localizedDescription
                    self.translationStatus = .error(msg)
                    NiapLogger.shared.log("Translation failed for '\(chinese)': \(msg)", level: "WARN")

                    if self.pendingCommitEnglish {
                        // Fallback gracefully: commit raw Chinese so user never loses typed text
                        self.pendingCommitEnglish = false
                        let fallback = chinese
                        self.resetAll()
                        self.onAsyncCommit?(fallback)
                    } else {
                        self.notifyStateChanged()
                    }
                }
            }
        }
    }

    private func notifyStateChanged() {
        onStateChanged?(currentHUDState(), currentMarkedText())
    }

    private func appendEnglishToken(_ token: String, addLeadingSpaceIfAfterCJK: Bool) {
        if addLeadingSpaceIfAfterCJK && Self.endsWithCJK(sentenceBuffer) {
            sentenceBuffer.append(" ")
        }
        sentenceBuffer += token
    }

    private static func extractRawAscii(from preedit: String) -> String {
        preedit.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "'", with: "")
    }

    private static func isCJKChar(_ ch: Character) -> Bool {
        for scalar in ch.unicodeScalars {
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) {
                return true
            }
        }
        return false
    }

    private static func endsWithCJK(_ s: String) -> Bool {
        guard let last = s.last else { return false }
        return isCJKChar(last)
    }

    private static func endsWithASCIIWord(_ s: String) -> Bool {
        guard let last = s.last else { return false }
        return last.isASCII && (last.isLetter || last.isNumber)
    }

    private static func shouldKeepAsciiPunctuation(_ ch: Character, after buffer: String) -> Bool {
        guard let last = buffer.last else { return false }
        if last.isASCII && (last.isLetter || last.isNumber) {
            // Keep technical/numeric ASCII punctuation right after English letters or digits (e.g. 3.14, README.md, http:, a_b, a-b)
            switch ch {
            case ".", ":", "-", "_", "/", "@", "#":
                return true
            default:
                return false
            }
        }
        return false
    }

    private static func mapPunctuationForChineseSentence(_ ch: Character) -> Character {
        switch ch {
        case ",": return "，"
        case ".": return "。"
        case "?": return "？"
        case "!": return "！"
        case ";": return "；"
        case ":": return "："
        case "(": return "（"
        case ")": return "）"
        default: return ch
        }
    }
}
