import Foundation
import CRime

public struct RimeCandidateItem: Equatable, Sendable {
    public let text: String
    public let comment: String?

    public init(text: String, comment: String? = nil) {
        self.text = text
        self.comment = comment
    }
}

public struct RimeSnapshot: Equatable, Sendable {
    public let isComposing: Bool
    public let preedit: String
    public let commitPreview: String
    public let cursorPos: Int
    public let pageNo: Int
    public let pageSize: Int
    public let isLastPage: Bool
    public let highlightedIndex: Int
    public let candidates: [RimeCandidateItem]

    public static let empty = RimeSnapshot(
        isComposing: false,
        preedit: "",
        commitPreview: "",
        cursorPos: 0,
        pageNo: 0,
        pageSize: 5,
        isLastPage: true,
        highlightedIndex: 0,
        candidates: []
    )

    public init(
        isComposing: Bool,
        preedit: String,
        commitPreview: String,
        cursorPos: Int,
        pageNo: Int,
        pageSize: Int,
        isLastPage: Bool,
        highlightedIndex: Int,
        candidates: [RimeCandidateItem]
    ) {
        self.isComposing = isComposing
        self.preedit = preedit
        self.commitPreview = commitPreview
        self.cursorPos = cursorPos
        self.pageNo = pageNo
        self.pageSize = pageSize
        self.isLastPage = isLastPage
        self.highlightedIndex = highlightedIndex
        self.candidates = candidates
    }
}

/// Protocol so InputStateMachine can be tested with either real librime or mocks.
public protocol PinyinEngineProtocol: AnyObject {
    func processKey(keycode: Int32, modifiers: Int32) -> (handled: Bool, committed: String?)
    func selectCandidateOnPage(index: Int) -> String?
    func changePage(backward: Bool) -> Bool
    func commitComposition() -> String?
    func clearComposition()
    func currentSnapshot() -> RimeSnapshot
}

/// Thread-safe singleton manager for librime initialization.
public final class RimeRuntime {
    public static let shared = RimeRuntime()
    private let lock = NSLock()
    private var isInitialized = false

    private init() {}

    @discardableResult
    public func ensureInitialized(sharedDataDir: String, userDataDir: String, logDir: String? = nil) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if isInitialized { return true }

        let fm = FileManager.default
        try? fm.createDirectory(atPath: userDataDir, withIntermediateDirectories: true)
        if let logDir, !logDir.isEmpty {
            try? fm.createDirectory(atPath: logDir, withIntermediateDirectories: true)
        }

        let ok = niap_rime_init(sharedDataDir, userDataDir, logDir ?? "")
        if ok {
            isInitialized = true
            NiapLogger.shared.log("librime initialized. shared=\(sharedDataDir) user=\(userDataDir)")
        } else {
            NiapLogger.shared.log("Failed to initialize librime!", level: "ERROR")
        }
        return ok
    }

    public func deploySync() {
        lock.lock()
        defer { lock.unlock() }
        guard isInitialized else { return }
        niap_rime_deploy_sync()
    }

    public func finalize() {
        lock.lock()
        defer { lock.unlock() }
        guard isInitialized else { return }
        niap_rime_finalize()
        isInitialized = false
    }
}

/// Per-controller Rime session wrapper.
public final class RimeSessionEngine: PinyinEngineProtocol {
    private var sessionId: UInt
    private let schemaId: String

    public init(schemaId: String = "rime_ice") {
        self.schemaId = schemaId
        self.sessionId = niap_rime_create_session()
        if self.sessionId != 0 {
            _ = niap_rime_select_schema(self.sessionId, schemaId)
        }
    }

    deinit {
        if sessionId != 0 {
            niap_rime_destroy_session(sessionId)
            sessionId = 0
        }
    }

    private func ensureSession() {
        if sessionId == 0 {
            sessionId = niap_rime_create_session()
            if sessionId != 0 {
                _ = niap_rime_select_schema(sessionId, schemaId)
            }
        }
    }

    public func processKey(keycode: Int32, modifiers: Int32 = 0) -> (handled: Bool, committed: String?) {
        ensureSession()
        guard sessionId != 0 else { return (false, nil) }
        let handled = niap_rime_process_key(sessionId, keycode, modifiers)
        let committed = takeCommit()
        return (handled, committed)
    }

    public func selectCandidateOnPage(index: Int) -> String? {
        ensureSession()
        guard sessionId != 0, index >= 0 else { return nil }
        _ = niap_rime_select_candidate_on_current_page(sessionId, index)
        return takeCommit()
    }

    public func changePage(backward: Bool) -> Bool {
        ensureSession()
        guard sessionId != 0 else { return false }
        return niap_rime_change_page(sessionId, backward)
    }

    public func commitComposition() -> String? {
        ensureSession()
        guard sessionId != 0 else { return nil }
        _ = niap_rime_commit_composition(sessionId)
        return takeCommit()
    }

    public func clearComposition() {
        ensureSession()
        guard sessionId != 0 else { return }
        niap_rime_clear_composition(sessionId)
    }

    public func currentSnapshot() -> RimeSnapshot {
        ensureSession()
        guard sessionId != 0 else { return .empty }
        var raw = NiapRimeContextSnapshot()
        guard niap_rime_get_context(sessionId, &raw) else {
            return .empty
        }
        defer { niap_rime_free_context(&raw) }

        let preedit = raw.preedit.map { String(cString: $0) } ?? ""
        let preview = raw.commit_text_preview.map { String(cString: $0) } ?? ""

        var items: [RimeCandidateItem] = []
        if let ptr = raw.candidates, raw.num_candidates > 0 {
            items.reserveCapacity(Int(raw.num_candidates))
            for i in 0..<Int(raw.num_candidates) {
                let c = ptr[i]
                let text = c.text.map { String(cString: $0) } ?? ""
                let comment = c.comment.map { String(cString: $0) }
                items.append(RimeCandidateItem(text: text, comment: comment?.isEmpty == true ? nil : comment))
            }
        }

        return RimeSnapshot(
            isComposing: raw.is_composing,
            preedit: preedit,
            commitPreview: preview,
            cursorPos: Int(raw.cursor_pos),
            pageNo: Int(raw.page_no),
            pageSize: Int(raw.page_size),
            isLastPage: raw.is_last_page,
            highlightedIndex: Int(raw.highlighted_index),
            candidates: items
        )
    }

    private func takeCommit() -> String? {
        guard let cstr = niap_rime_take_commit(sessionId) else { return nil }
        defer { niap_rime_free_string(cstr) }
        let s = String(cString: cstr)
        return s.isEmpty ? nil : s
    }
}
