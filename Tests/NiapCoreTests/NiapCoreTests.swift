import XCTest
@testable import NiapCore

// MARK: - Deterministic Mock Translator for fast unit tests

final class MockTranslator: TranslationServiceProtocol {
    var delayNanoseconds: UInt64 = 10_000_000
    var map: [String: String] = [
        "你好": "Hello",
        "我们的输入法有点问题": "There's something wrong with our input method.",
        "今天天气真好。": "The weather is really nice today.",
        "这个API有点慢": "This API is a bit slow."
    ]
    var cache: [String: String] = [:]
    var callCount = 0

    func cachedTranslation(for chinese: String, style: TranslationStyle) -> String? {
        cache["\(style.rawValue)::\(chinese)"]
    }

    func translate(chinese: String, style: TranslationStyle) async throws -> String {
        callCount += 1
        if delayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: delayNanoseconds)
        }
        let result = map[chinese] ?? "[EN:\(chinese)]"
        cache["\(style.rawValue)::\(chinese)"] = result
        return result
    }

    func isServerHealthy() async -> Bool { true }
}

final class NiapCoreTests: XCTestCase {
    static var rimeInitialized = false

    override class func setUp() {
        super.setUp()
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // NiapCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // NiapInput
        let sharedDir = root.appendingPathComponent("vendor/rime-ice").path
        let userDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("niap_test_rime_\(ProcessInfo.processInfo.processIdentifier)").path

        // Ensure default.custom.yaml selects rime_ice
        try? FileManager.default.createDirectory(atPath: userDir, withIntermediateDirectories: true)
        let customYaml = """
        patch:
          schema_list:
            - schema: rime_ice
          menu/page_size: 5
        """
        try? customYaml.write(toFile: "\(userDir)/default.custom.yaml", atomically: true, encoding: .utf8)

        rimeInitialized = RimeRuntime.shared.ensureInitialized(sharedDataDir: sharedDir, userDataDir: userDir)
    }

    func testRealRimePinyinComposition() {
        XCTAssertTrue(Self.rimeInitialized, "librime must initialize cleanly")
        let engine = RimeSessionEngine(schemaId: "rime_ice")

        for ch in "nihao" {
            let (handled, _) = engine.processKey(keycode: Int32(ch.asciiValue!), modifiers: 0)
            XCTAssertTrue(handled)
        }

        let snap = engine.currentSnapshot()
        XCTAssertTrue(snap.isComposing)
        XCTAssertFalse(snap.candidates.isEmpty, "Should produce candidates for 'nihao'")
        XCTAssertEqual(snap.candidates.first?.text, "你好")

        let committed = engine.selectCandidateOnPage(index: 0)
        XCTAssertEqual(committed, "你好")
        XCTAssertFalse(engine.currentSnapshot().isComposing)
    }

    @MainActor
    func testSentenceBufferAndLivePreviewCommit() async throws {
        let engine = RimeSessionEngine(schemaId: "rime_ice")
        let mock = MockTranslator()
        mock.delayNanoseconds = 20_000_000 // 20ms
        let sm = NiapInputStateMachine(pinyin: engine, translator: mock, debounceMilliseconds: 30)

        // 1. Type "nihao" -> still in Pinyin composition
        for ch in "nihao" {
            XCTAssertEqual(sm.handleKey(.letter(ch)), .handled)
        }
        // Select candidate with Space -> accumulates into sentenceBuffer (does NOT commit yet!)
        XCTAssertEqual(sm.handleKey(.space), .handled)
        XCTAssertEqual(sm.sentenceBuffer, "你好")

        // Wait briefly for debounced live preview to populate
        try await Task.sleep(nanoseconds: 150_000_000)

        let hud = sm.currentHUDState()
        XCTAssertTrue(hud.isVisible)
        XCTAssertEqual(hud.englishPreview, "Hello")
        XCTAssertEqual(hud.translationStatus, .ready)

        // 2. Press Enter -> instant 0ms commit of English!
        let enterResult = sm.handleKey(.enter(shift: false))
        XCTAssertEqual(enterResult, .commit("Hello"))
        XCTAssertEqual(sm.sentenceBuffer, "")
        XCTAssertFalse(sm.currentHUDState().isVisible)
    }

    @MainActor
    func testShiftEnterCommitsRawChinese() {
        let engine = RimeSessionEngine(schemaId: "rime_ice")
        let mock = MockTranslator()
        let sm = NiapInputStateMachine(pinyin: engine, translator: mock, debounceMilliseconds: 200)

        for ch in "nihao" {
            _ = sm.handleKey(.letter(ch))
        }
        // Press Shift+Enter directly while Pinyin is still composing
        let res = sm.handleKey(.enter(shift: true))
        XCTAssertEqual(res, .commit("你好"))
        XCTAssertEqual(sm.sentenceBuffer, "")
    }

    @MainActor
    func testEnterBeforePreviewReadyTriggersAsyncCommit() async throws {
        let engine = RimeSessionEngine(schemaId: "rime_ice")
        let mock = MockTranslator()
        mock.delayNanoseconds = 60_000_000 // 60ms
        let sm = NiapInputStateMachine(pinyin: engine, translator: mock, debounceMilliseconds: 500)

        let exp = expectation(description: "async English commit")
        var committedText: String?
        sm.onAsyncCommit = { text in
            committedText = text
            exp.fulfill()
        }

        for ch in "nihao" {
            _ = sm.handleKey(.letter(ch))
        }
        // Immediately press Enter before debounce fires -> should return .handled and then call onAsyncCommit
        let res = sm.handleKey(.enter(shift: false))
        XCTAssertEqual(res, .handled)
        XCTAssertTrue(sm.currentHUDState().pendingCommit)

        await fulfillment(of: [exp], timeout: 2.0)
        XCTAssertEqual(committedText, "Hello")
    }

    @MainActor
    func testBackspaceAndEscapeBehavior() {
        let engine = RimeSessionEngine(schemaId: "rime_ice")
        let mock = MockTranslator()
        let sm = NiapInputStateMachine(pinyin: engine, translator: mock, debounceMilliseconds: 300)

        // Build buffer "你好"
        for ch in "nihao" { _ = sm.handleKey(.letter(ch)) }
        _ = sm.handleKey(.space)
        XCTAssertEqual(sm.sentenceBuffer, "你好")

        // Type more Pinyin "ma"
        for ch in "ma" { _ = sm.handleKey(.letter(ch)) }
        XCTAssertTrue(sm.currentHUDState().activePinyinPreedit.contains("ma"))

        // First Esc clears only active Pinyin, keeps sentenceBuffer!
        XCTAssertEqual(sm.handleKey(.escape), .handled)
        XCTAssertEqual(sm.currentHUDState().activePinyinPreedit, "")
        XCTAssertEqual(sm.sentenceBuffer, "你好")

        // Backspace removes last char from sentenceBuffer
        XCTAssertEqual(sm.handleKey(.backspace), .handled)
        XCTAssertEqual(sm.sentenceBuffer, "你")

        // Second Esc clears remaining sentenceBuffer
        XCTAssertEqual(sm.handleKey(.escape), .handled)
        XCTAssertEqual(sm.sentenceBuffer, "")
        XCTAssertFalse(sm.currentHUDState().isVisible)
    }

    @MainActor
    func testModeSwitching() {
        let engine = RimeSessionEngine(schemaId: "rime_ice")
        let mock = MockTranslator()
        let sm = NiapInputStateMachine(pinyin: engine, translator: mock)

        XCTAssertEqual(sm.mode, .zhToEn)
        sm.toggleQuickMode()
        XCTAssertEqual(sm.mode, .english)
        XCTAssertEqual(sm.handleKey(.letter("a")), .passThrough)

        sm.toggleQuickMode()
        XCTAssertEqual(sm.mode, .zhToEn)

        sm.setMode(.chinese)
        for ch in "nihao" { _ = sm.handleKey(.letter(ch)) }
        // In pure Chinese mode, Space immediately commits Chinese!
        XCTAssertEqual(sm.handleKey(.space), .commit("你好"))
    }

    func testCleanTranslationOutput() {
        XCTAssertEqual(
            HyMTTranslationClient.cleanTranslationOutput("<think>reasoning</think>\nHello world.", source: "你好世界。"),
            "Hello world."
        )
        XCTAssertEqual(
            HyMTTranslationClient.cleanTranslationOutput("\"Good morning!\"", source: "早上好！"),
            "Good morning!"
        )
    }

    func testLiveHyMT3TranslationEndToEnd() async throws {
        guard ProcessInfo.processInfo.environment["NIAP_LIVE_LLM"] == "1" else {
            return
        }
        let manager = LocalLlamaServerManager.discoverDefault()
        let started = await manager.startIfNeeded()
        XCTAssertTrue(started, "Local llama-server with Hy-MT3 1.8B must start cleanly")
        defer { manager.stop() }

        let client = HyMTTranslationClient(serverManager: manager)
        let samples = [
            "我们现在的输入法有点问题。",
            "这个接口响应有点慢，能帮忙排查一下吗？",
            "下午三点开会，记得把最新进度发我。"
        ]
        for cn in samples {
            let t0 = Date()
            let en = try await client.translate(chinese: cn, style: .natural)
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            print("  [Hy-MT3 \(ms)ms] \(cn)  ==>  \(en)")
            XCTAssertFalse(en.isEmpty)
            XCTAssertFalse(HyMTTranslationClient.containsCJK(en), "Output should be clean English without Chinese chars: \(en)")
        }
    }
}
