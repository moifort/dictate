import DictateKit
import Foundation
import Testing

@testable import Dictate

struct GeminiCLILocatorTests {
    private let home: URL

    init() throws {
        home = FileManager.default.temporaryDirectory.appending(path: "gemini-locator-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    private func makeExecutable(_ relativePath: String, body: String = "#!/bin/sh\n") throws -> URL {
        let url = home.appending(path: relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(body.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    @Test func locatesOverrideThenStandaloneThenNewestNVM() throws {
        let locator = GeminiCLILocator(home: home, systemDirectories: [])
        #expect(locator.locate(override: nil) == nil)

        _ = try makeExecutable(".nvm/versions/node/v20.0.0/bin/gemini")
        let newest = try makeExecutable(".nvm/versions/node/v22.9.0/bin/gemini")
        #expect(locator.locate(override: nil) == newest)

        let local = try makeExecutable(".local/bin/gemini")
        #expect(locator.locate(override: nil) == local)

        let custom = try makeExecutable("custom/gemini")
        #expect(locator.locate(override: custom.path) == custom)
    }

    @Test func parsesVersionAndOAuthFiles() throws {
        #expect(GeminiCLILocator.parseVersion("0.25.0\n") == "0.25.0")
        #expect(GeminiCLILocator.parseVersion("gemini-cli v0.30.1") == "0.30.1")
        #expect(GeminiCLILocator.parseVersion("error") == nil)

        let locator = GeminiCLILocator(home: home, systemDirectories: [])
        #expect(!locator.isSignedIn())

        let geminiDir = home.appending(path: ".gemini", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: geminiDir, withIntermediateDirectories: true)
        try Data(#"{"active": "user@example.com"}"#.utf8).write(to: geminiDir.appending(path: "google_accounts.json"))
        #expect(locator.isSignedIn())

        try FileManager.default.removeItem(at: geminiDir.appending(path: "google_accounts.json"))
        #expect(!locator.isSignedIn())

        try Data(#"{"refresh_token": "tok-123"}"#.utf8).write(to: geminiDir.appending(path: "oauth_creds.json"))
        #expect(locator.isSignedIn())
    }
}

@MainActor
struct GeminiCLIEnhancerTests {
    @Test func streamReadingAccumulatesDeltasAndMapsErrors() throws {
        var reading = GeminiCLIProcess.StreamReading()
        #expect(try reading.read(["type": "init", "session_id": "s-1"]) == nil)
        #expect(try reading.read(["type": "message", "role": "user", "content": "ignored"]) == nil)
        #expect(try reading.read(["type": "message", "role": "assistant", "content": "<cleaned>Bon", "delta": true]) == nil)
        #expect(try reading.read(["type": "message", "role": "assistant", "content": "jour.</cleaned>", "delta": true]) == nil)
        #expect(try reading.read(["type": "result", "status": "success"]) == "<cleaned>Bonjour.</cleaned>")

        do {
            _ = try reading.read(["type": "error", "message": "RESOURCE_EXHAUSTED: quota exceeded", "code": 429])
            Issue.record("expected rate limit error")
        } catch let error as SubscriptionCLIError {
            #expect(error.isUsageLimit)
            #expect(ReviewFailure(error) == .rateLimited)
        }
    }

    @Test func runsHeadlessGeminiPassingSystemPromptAndStrippingAPIKeys() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "gemini-fake-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let script = dir.appending(path: "gemini")
        let body = """
            #!/usr/bin/env python3
            import os, sys, json
            prompt_path = os.environ.get("GEMINI_SYSTEM_MD", "")
            assert prompt_path and os.path.isfile(prompt_path), "missing GEMINI_SYSTEM_MD"
            assert "GEMINI_API_KEY" not in os.environ, "GEMINI_API_KEY should be stripped"
            assert "GOOGLE_API_KEY" not in os.environ, "GOOGLE_API_KEY should be stripped"
            user_input = sys.stdin.read()
            assert "pouche" in user_input
            print(json.dumps({"type": "init", "session_id": "s-1"}), flush=True)
            print(json.dumps({"type": "message", "role": "assistant", "content": "<cleaned>Je vais faire ", "delta": True}), flush=True)
            print(json.dumps({"type": "message", "role": "assistant", "content": "un push.</cleaned>", "delta": True}), flush=True)
            print(json.dumps({"type": "result", "status": "success"}), flush=True)
            """
        try Data(body.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let enhancer = GeminiCLIEnhancer(locate: { script }, systemPrompt: { "Clean up French dictation." })
        let cleaned = try await enhancer.enhance(transcript: "euh je vais faire un pouche", context: DictationContext())
        #expect(cleaned == "Je vais faire un push.")
    }
}
