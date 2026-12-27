import XCTest
@testable import Vellum

final class PolicyTests: XCTestCase {
    func testAcceptsWordAndRejectsBlankOrHugeSelection() {
        XCTAssertEqual(TextPolicy.acceptable("  索引 "), "索引")
        XCTAssertNil(TextPolicy.acceptable("   "))
        XCTAssertNil(TextPolicy.acceptable("..."))
        XCTAssertNil(TextPolicy.acceptable(String(repeating: "词", count: 1501)))
    }

    func testCopyFallbackSkipsConfirmedEmptySelection() {
        XCTAssertFalse(TextPolicy.shouldCopyFallback(
            gesture: .drag, axText: nil, rangeLength: 0, secure: false, sourceUnchanged: true, trusted: true
        ))
        XCTAssertFalse(TextPolicy.shouldCopyFallback(
            gesture: .click, axText: nil, rangeLength: nil, secure: false, sourceUnchanged: true, trusted: true
        ))
        XCTAssertFalse(TextPolicy.shouldCopyFallback(
            gesture: .drag, axText: "索引", rangeLength: 2, secure: false, sourceUnchanged: true, trusted: true
        ))
        XCTAssertFalse(TextPolicy.shouldCopyFallback(
            gesture: .drag, axText: nil, rangeLength: 4, secure: true, sourceUnchanged: true, trusted: true
        ))
        XCTAssertTrue(TextPolicy.shouldCopyFallback(
            gesture: .drag, axText: nil, rangeLength: 4, secure: false, sourceUnchanged: true, trusted: true
        ))
        XCTAssertTrue(TextPolicy.shouldCopyFallback(
            gesture: .hotkey, axText: "", rangeLength: nil, secure: false, sourceUnchanged: true, trusted: true
        ))
    }

    func testUnchangedClipboardIsNotASelection() {
        XCTAssertNil(TextPolicy.interpretCopy(changeBefore: 3, changeAfter: 3, copied: "KEEP"))
        XCTAssertNil(TextPolicy.interpretCopy(changeBefore: 3, changeAfter: 5, copied: "NEW"))
        XCTAssertEqual(TextPolicy.interpretCopy(changeBefore: 3, changeAfter: 4, copied: " FRESH "), "FRESH")
        XCTAssertFalse(TextPolicy.shouldRestoreClipboard(changeBefore: 3, changeAfter: 5))
        XCTAssertTrue(TextPolicy.shouldRestoreClipboard(changeBefore: 3, changeAfter: 4))
    }

    func testTranslateOmitsContextAndExplainKeepsIt() {
        let translate = TextPolicy.userPrompt(action: .translate, selection: "索引", context: "书末索引用于查页码")
        XCTAssertEqual(translate, "索引")
        XCTAssertFalse(translate.contains("书末"))
        let explain = TextPolicy.userPrompt(action: .explain, selection: "索引", context: "书末索引用于查页码")
        XCTAssertTrue(explain.contains("书末索引用于查页码"))
        XCTAssertTrue(explain.contains("选中文字"))
    }

    func testContextStaysOnTheMatchingLine() {
        let raw = "数据库索引能加快查询\n翻到书末的索引"
        XCTAssertEqual(TextPolicy.contextWindow(raw, selection: "索引"), "数据库索引能加快查询")
        let later = "先说别的\n翻到书末的索引才能查页码"
        XCTAssertEqual(TextPolicy.contextWindow(later, selection: "索引"), "翻到书末的索引才能查页码")
    }

    func testCompletionsURLJoinsOnce() {
        XCTAssertEqual(
            TextPolicy.completionsURL(from: "https://api.deepseek.com/")?.absoluteString,
            "https://api.deepseek.com/chat/completions"
        )
        XCTAssertEqual(
            TextPolicy.completionsURL(from: "https://api.deepseek.com/chat/completions")?.absoluteString,
            "https://api.deepseek.com/chat/completions"
        )
    }

    func testAntigravityJSONKeepsOnlyTheReply() {
        let raw = #"{"conversation_id":"x","status":"SUCCESS","response":"OK\n","duration_seconds":1,"usage":{"input_tokens":1}}"#
        XCTAssertEqual(CLIRegistry.text(from: raw, mode: .jsonLines), "OK")
    }

    func testJSONLinesKeepEachReply() {
        let raw = """
        {"type":"message","content":"分段一"}
        {"type":"message","content":"分段二"}
        """
        XCTAssertEqual(CLIRegistry.text(from: raw, mode: .jsonLines), "分段一\n分段二")
    }

    func testAnotherToolsPathIsNotUsedForAntigravity() {
        let invocation = CLIRegistry.command(id: "agy", prompt: "hi", path: "/usr/bin/false")
        let name = invocation.map { URL(fileURLWithPath: $0.path).lastPathComponent }
        XCTAssertEqual(name, "agy")
        XCTAssertFalse(invocation?.path.hasSuffix("/false") ?? true)
        XCTAssertEqual(invocation?.arguments.first, "--sandbox")
    }

    func testAntigravityKeepsTheChosenModelAndSpeed() {
        let invocation = CLIRegistry.command(id: "agy", prompt: "hi", modelID: "gemini-4-neon-high")
        let args = invocation?.arguments ?? []
        XCTAssertEqual(args[args.firstIndex(of: "--effort")! + 1], "high")
        XCTAssertEqual(args[args.firstIndex(of: "--model")! + 1], "gemini-4-neon-high")
        let parts = CLIRegistry.splitModel("claude-opus-5-5-low")
        XCTAssertEqual(parts.base, "claude-opus-5-5")
        XCTAssertEqual(parts.thought, "low")
    }

    func testCodexKeepsTheChosenModelAndSpeed() {
        let invocation = CLIRegistry.command(id: "codex", prompt: "hi", modelID: "gpt-6-luna", effort: "medium")
        let args = invocation?.arguments ?? []
        XCTAssertEqual(args[args.firstIndex(of: "--model")! + 1], "gpt-6-luna")
        XCTAssertEqual(args[args.firstIndex(of: "--effort")! + 1], "medium")
        XCTAssertTrue(args.contains("--service-tier"))
        XCTAssertEqual(args[args.firstIndex(of: "--service-tier")! + 1], "fast")
    }

    func testFastModelIsFirstInThePicker() {
        let agy = CLIRegistry.definitions.first { $0.id == "agy" }
        XCTAssertEqual(agy?.familyTitles.first, "Hydrogen")
        XCTAssertEqual(agy?.fastModel, "gemini-4-hydrogen-low")
    }

    func testJSONLinesIgnoreErrorEventsAndExtractErrorMessage() {
        let raw = """
        {"type":"thread.started","thread_id":"abc"}
        {"type":"turn.started"}
        {"type":"error","message":"You've hit your usage limit."}
        {"type":"turn.failed","error":{"message":"You've hit your usage limit."}}
        """
        XCTAssertEqual(CLIRegistry.text(from: raw, mode: .jsonLines), "")
        XCTAssertEqual(CLIRegistry.errorMessage(from: raw), "You've hit your usage limit.")
    }

    func testCopyFallbackAllowsUnknownRangeInElectronOrWebApps() {
        XCTAssertTrue(TextPolicy.shouldCopyFallback(
            gesture: .drag, axText: nil, rangeLength: nil, secure: false, sourceUnchanged: true, trusted: true
        ))
        XCTAssertTrue(TextPolicy.shouldCopyFallback(
            gesture: .doubleClick, axText: nil, rangeLength: nil, secure: false, sourceUnchanged: true, trusted: true
        ))
    }

    func testSpeechLanguage() {
        XCTAssertEqual(TextPolicy.speechLanguage(for: "apple"), "en-US")
        XCTAssertEqual(TextPolicy.speechLanguage(for: "向量数据库"), "zh-CN")
        XCTAssertEqual(TextPolicy.speechLanguage(for: "インデックス"), "ja-JP")
    }

    func testFastTranslatorResolvesTargetAndAutoFlipsSameLanguage() {
        XCTAssertEqual(
            FastTranslator.resolveTarget(for: "ephemeral", preferredTarget: "中文").googleCode,
            "zh-CN"
        )
        XCTAssertEqual(
            FastTranslator.resolveTarget(for: "划词翻译应该秒出", preferredTarget: "中文").googleCode,
            "en"
        )
        XCTAssertEqual(
            FastTranslator.resolveTarget(for: "fast translation", preferredTarget: "English").googleCode,
            "zh-CN"
        )
        XCTAssertEqual(
            FastTranslator.resolveTarget(for: "向量数据库", preferredTarget: "English").googleCode,
            "en"
        )
        XCTAssertEqual(
            FastTranslator.resolveTarget(for: "選択したテキストを翻訳します", preferredTarget: "日本語").googleCode,
            "zh-CN"
        )
        XCTAssertEqual(
            FastTranslator.resolveTarget(for: "vector database 向量", preferredTarget: "中文").googleCode,
            "zh-CN"
        )
    }

    func testFastTranslatorParsesGoogleAndVolcengineResponses() {
        let googleAuto = Data(#"[["短暂的","en"]]"#.utf8)
        XCTAssertEqual(FastTranslator.parseGoogleResponse(googleAuto), "短暂的")

        let googleMulti = Data(#"[["第一句。","en"],["第二句。","en"]]"#.utf8)
        XCTAssertEqual(FastTranslator.parseGoogleResponse(googleMulti), "第一句。第二句。")

        let googlePlain = Data(#"["矢量数据库"]"#.utf8)
        XCTAssertEqual(FastTranslator.parseGoogleResponse(googlePlain), "矢量数据库")

        let googleHTML = Data("<html><body>Sorry...</body></html>".utf8)
        XCTAssertNil(FastTranslator.parseGoogleResponse(googleHTML))

        let volc = Data(#"{"translation":"短暂的","detected_language":"en","base_resp":{"status_code":0}}"#.utf8)
        XCTAssertEqual(FastTranslator.parseVolcengineResponse(volc), "短暂的")

        let volcEmpty = Data(#"{"translation":"   "}"#.utf8)
        XCTAssertNil(FastTranslator.parseVolcengineResponse(volcEmpty))
    }

    func testExplainPromptForbidsToolCalls() {
        let prompt = TextPolicy.systemPrompt(action: .explain, language: "中文")
        XCTAssertTrue(prompt.contains("不要调用任何工具"))
        XCTAssertTrue(TextPolicy.followUpDirective("举个例子").contains("不要调用任何工具"))
    }
}
