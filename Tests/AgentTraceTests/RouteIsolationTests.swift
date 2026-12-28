import Foundation
import Testing
@testable import AgentTrace

struct RouteIsolationTests {
    @Test func secondaryAliasNeverReplacesPrimary() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let secondary = root.appendingPathComponent(".codex_secondary")
        try FileManager.default.createDirectory(at: secondary, withIntermediateDirectories: true)
        let alias = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: secondary)
        for path in [secondary.path, alias.path] {
            #expect(CodexAuth.homeURL(environment: ["CODEX_HOME": path], root: root).lastPathComponent == ".codex")
        }
        #expect(CodexAuth.homeURL(environment: ["CODEX_HOME": "/tmp/custom"], root: root).lastPathComponent == "custom")
    }

    @Test func delayedRotationCannotOverwriteNewLogin() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = CodexAuth.authURL(in: root)
        let data = Data(#"{"other":true,"tokens":{"access_token":"new","refresh_token":"two","account_id":"B"}}"#.utf8)
        try data.write(to: url)
        let stale = CodexAuth.Credentials(accessToken: "old", refreshToken: "one", accountId: "A")
        let current = try CodexAuth.load(from: root)
        #expect(throws: (any Error).self) {
            try CodexAuth.writeBack(stale, replacing: stale, newIDToken: nil, to: root)
        }
        #expect(try Data(contentsOf: url) == data)
        var rotated = current
        rotated.accessToken = "updated"
        try CodexAuth.writeBack(rotated, replacing: current, newIDToken: nil, to: root)
        #expect(try CodexAuth.load(from: root) == rotated)
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        #expect(json?["other"] as? Bool == true)
    }
}
