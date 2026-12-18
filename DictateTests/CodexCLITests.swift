import DictateKit
import Foundation
import Testing

@testable import Dictate

struct CodexCLILocatorTests {
    private let home: URL

    init() throws {
        home = FileManager.default.temporaryDirectory.appending(path: "codex-locator-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    private func makeExecutable(_ relativePath: String, body: String = "#!/bin/sh\n") throws -> URL {
        let url = home.appending(path: relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(body.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    @Test func returnsNilWhenNothingInstalled() {
        let locator = CodexCLILocator(home: home, systemDirectories: [])
        #expect(locator.locate(override: nil) == nil)
    }

    @Test func prefersOverrideThenLocalThenNewestNVM() throws {
        _ = try makeExecutable(".nvm/versions/node/v20.1.0/bin/codex")
        let newestNVM = try makeExecutable(".nvm/versions/node/v22.5.0/bin/codex")
        let locator = CodexCLILocator(home: home, systemDirectories: [])
        #expect(locator.locate(override: nil) == newestNVM)

        let local = try makeExecutable(".local/bin/codex")
        #expect(locator.locate(override: nil) == local)

        let custom = try makeExecutable("custom/codex")
        #expect(locator.locate(override: custom.path) == custom)
    }

    @Test func parsesVersionAndLoginStatus() {
        #expect(CodexCLILocator.parseVersion("codex-cli 0.177.4\n") == "0.177.4")
        #expect(CodexCLILocator.parseVersion("v0.180.0") == "0.180.0")
        #expect(CodexCLILocator.parseVersion("not a version") == nil)

        #expect(CodexCLILocator.parseSignedIn("Logged in using ChatGPT\n", succeeded: true) == true)
        #expect(CodexCLILocator.parseSignedIn("Not logged in\n", succeeded: false) == false)
        #expect(CodexCLILocator.parseSignedIn("", succeeded: false) == nil)
    }

    @Test func readsVersionAndStatusFromBinary() async throws {
        let script = try makeExecutable(
            "codex",
            body: """
                #!/bin/sh
                if [ "$1" = "--version" ]; then echo "codex-cli 0.177.4"; exit 0; fi
                if [ "$1" = "login" ] && [ "$2" = "status" ]; then echo "Logged in using ChatGPT"; exit 0; fi
                exit 1
                """
        )
        #expect(await CodexCLILocator.version(of: script) == "0.177.4")
        #expect(await CodexCLILocator.isSignedIn(script) == true)
    }
}

struct CodexModelSelectionTests {
    @Test func prefersFastLightweightModelAndLowestEffort() {
        let entries: [[String: Any]] = [
            [
                "id": "gpt-6.3-astra",
                "isDefault": true,
                "hidden": false,
                "supportedReasoningEfforts": [["reasoningEffort": "low"], ["reasoningEffort": "medium"]],
            ],
            [
                "id": "gpt-6-luna",
                "isDefault": false,
                "hidden": false,
                "supportedReasoningEfforts": [["reasoningEffort": "none"], ["reasoningEffort": "low"]],
            ],
        ]
        let pick = CodexModelSelection.pick(from: entries)
        #expect(pick == CodexModelSelection.Pick(model: "gpt-6-luna", effort: "none"))
    }

    @Test func fallsBackToDefaultWhenNoFastTokenMatches() {
        let entries: [[String: Any]] = [
            ["id": "gpt-other", "isDefault": false, "hidden": false],
            [
                "id": "gpt-main",
                "isDefault": true,
                "hidden": false,
                "supportedReasoningEfforts": [["reasoningEffort": "low"], ["reasoningEffort": "high"]],
            ],
        ]
        let pick = CodexModelSelection.pick(from: entries)
        #expect(pick == CodexModelSelection.Pick(model: "gpt-main", effort: "low"))
    }
}

@MainActor
struct CodexCLIEnhancerTests {
    @Test func eventReadingExtractsAgentMessageAndFailsFastOnAuthError() throws {
        var reading = CodexCLIProcess.EventReading()
        #expect(try reading.read(["method": "turn/started", "params": [:]]) == nil)
        let reply = try reading.read([
            "method": "item/completed",
            "params": ["item": ["type": "agentMessage", "text": "<cleaned>Bonjour.</cleaned>"]],
        ])
        #expect(reply == "<cleaned>Bonjour.</cleaned>")

        // Non-fatal retryable error is ignored.
        #expect(
            try reading.read([
                "method": "error",
                "params": ["willRetry": true, "error": ["message": "Reconnecting... 1/5"]],
            ]) == nil)

        // 401 fails immediately even when willRetry is true.
        #expect(throws: SubscriptionCLIError.self) {
            _ = try reading.read([
                "method": "error",
                "params": [
                    "willRetry": true,
                    "error": [
                        "message": "Reconnecting... 1/5",
                        "additionalDetails": "unexpected status 401 Unauthorized",
                        "codexErrorInfo": ["responseStreamDisconnected": ["httpStatusCode": 401]],
                    ],
                ],
            ])
        }
    }

    @Test func runsAnEndToEndTurnAgainstAFakeAppServer() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "codex-fake-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let script = dir.appending(path: "codex")
        let body = """
            #!/usr/bin/env python3
            import sys, json
            for line in sys.stdin:
                msg = json.loads(line)
                method = msg.get("method")
                mid = msg.get("id")
                if method == "initialize":
                    print(json.dumps({"id": mid, "result": {}}), flush=True)
                elif method == "model/list":
                    print(json.dumps({"id": mid, "result": {"data": [{"id": "gpt-6-luna", "hidden": False, "supportedReasoningEfforts": [{"reasoningEffort": "low"}]}]}}), flush=True)
                elif method == "thread/start":
                    print(json.dumps({"id": mid, "result": {"thread": {"id": "t-1"}}}), flush=True)
                elif method == "turn/start":
                    print(json.dumps({"id": mid, "result": {"turn": {"id": "turn-1"}}}), flush=True)
                    print(json.dumps({"method": "item/completed", "params": {"item": {"type": "agentMessage", "text": "<cleaned>Je vais faire un push.</cleaned>"}}}), flush=True)
                    print(json.dumps({"method": "turn/completed", "params": {"turn": {"id": "turn-1", "status": "completed"}}}), flush=True)
                    break
            """
        try Data(body.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let enhancer = CodexCLIEnhancer(locate: { script }, systemPrompt: { "Clean up." })
        defer { enhancer.shutdown() }
        let cleaned = try await enhancer.enhance(transcript: "euh je vais faire un pouche", context: DictationContext())
        #expect(cleaned == "Je vais faire un push.")
    }
}
