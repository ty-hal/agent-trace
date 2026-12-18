import Foundation
import Testing
@testable import AgentTrace

struct SessionModelsTests {
    @Test func testMapsRunningAndWaitingStates() {
        #expect(AgentSessionMapping.state(status: "running", waitingForInput: false) == .working)
        #expect(AgentSessionMapping.state(status: "running", waitingForInput: true) == .waitingForInput)
        #expect(AgentSessionMapping.state(status: "completed", waitingForInput: false) == .completed)
        #expect(AgentSessionMapping.state(status: "error", waitingForInput: false) == .failed)
        #expect(AgentSessionMapping.state(status: "failed", waitingForInput: false) == .failed)
        #expect(AgentSessionMapping.state(status: "interrupted", waitingForInput: false) == .interrupted)
        #expect(AgentSessionMapping.state(status: "canceled", waitingForInput: false) == .interrupted)
        #expect(AgentSessionMapping.state(status: "idle", waitingForInput: false) == .unknown)
        #expect(AgentSessionMapping.state(status: "bogus", waitingForInput: false) == .unknown)
        #expect(AgentSessionMapping.state(status: nil, waitingForInput: false) == .unknown)
    }

    @Test func testNormalizesProviderIDs() {
        #expect(AgentSessionMapping.normalizeProviderID("codex") == "codex")
        #expect(AgentSessionMapping.normalizeProviderID("antigravity") == "antigravity")
        #expect(AgentSessionMapping.normalizeProviderID("claude") == "claude")
        #expect(AgentSessionMapping.normalizeProviderID("opencode") == "opencode")
        #expect(AgentSessionMapping.normalizeProviderID("Gemini") == "antigravity")
        #expect(AgentSessionMapping.normalizeProviderID("custom-foo") == "custom-foo")
        #expect(AgentSessionMapping.normalizeProviderID(nil) == "unknown")
    }

    @Test func testDecodesT3ThreadListFixture() throws {
        let json = """
        [{
          "threadId": "b9fdbf21-2c03-4a96-b0ca-9c789a741860",
          "projectId": "4bd91462-43dd-4cfa-9ab0-f5febdf01859",
          "title": "Desktop Agent Session Monitoring",
          "link": "https://app.t3.codes/threads/26348ff8-3df3-44ec-aa15-fc1f635c37d2/b9fdbf21-2c03-4a96-b0ca-9c789a741860",
          "status": "running",
          "providerInstanceId": "antigravity",
          "model": "gemini-4-neon",
          "waitingForInput": false,
          "pendingBackgroundTasks": [],
          "parentThreadId": null,
          "createdAt": "2026-12-16T02:17:15.616Z",
          "updatedAt": "2026-12-16T02:18:00.230Z",
          "extraFutureKey": true
        }]
        """.data(using: .utf8)!

        let dtos = try JSONDecoder().decode([T3ThreadDTO].self, from: json)
        #expect(dtos.count == 1)

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let session = try #require(dtos[0].toSession(projectName: "code", dateParser: formatter))
        #expect(session.id == "b9fdbf21-2c03-4a96-b0ca-9c789a741860")
        #expect(session.providerID == "antigravity")
        #expect(session.model == "gemini-4-neon")
        #expect(session.projectID == "4bd91462-43dd-4cfa-9ab0-f5febdf01859")
        #expect(session.projectName == "code")
        #expect(session.title == "Desktop Agent Session Monitoring")
        #expect(session.state == .working)
        #expect(session.isSubagent == false)
        #expect(session.openURL?.absoluteString.contains("b9fdbf21") == true)
        #expect(session.startedAt != nil)
        #expect(session.updatedAt != nil)
    }

    @Test func testDecodesWaitingAndMissingFields() throws {
        let json = """
        [{
          "threadId": "abc",
          "status": "running",
          "waitingForInput": true,
          "providerInstanceId": "codex",
          "parentThreadId": "parent-1"
        }, {
          "status": "completed"
        }]
        """.data(using: .utf8)!

        let dtos = try JSONDecoder().decode([T3ThreadDTO].self, from: json)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let waiting = try #require(dtos[0].toSession(projectName: "AgentTrace", dateParser: formatter))
        #expect(waiting.state == .waitingForInput)
        #expect(waiting.isSubagent == true)
        #expect(waiting.title == "Untitled session")
        #expect(dtos[1].toSession(projectName: "x", dateParser: formatter) == nil)
    }

    @Test func testDecodesLatestRunIdAndNonFractionalTimestamp() throws {
        let json = """
        [{
          "threadId": "t-1",
          "projectId": "p-1",
          "status": "interrupted",
          "providerInstanceId": "codex",
          "latestRunId": "run-42",
          "createdAt": "2026-12-16T02:17:15Z",
          "updatedAt": "2026-12-16T02:18:00Z"
        }]
        """.data(using: .utf8)!

        let dtos = try JSONDecoder().decode([T3ThreadDTO].self, from: json)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let session = try #require(dtos[0].toSession(projectName: "agenttrace", dateParser: formatter))
        #expect(session.state == .interrupted)
        #expect(session.latestRunID == "run-42")
        #expect(session.startedAt != nil)
        #expect(session.updatedAt != nil)
    }

    @Test func testDefaultStateDatabasePathHonorsT3CodeHome() {
        let custom = T3CodeSessionSource.defaultStateDatabasePath(environment: ["T3CODE_HOME": "/tmp/custom-t3"])
        #expect(custom == "/tmp/custom-t3/userdata/statev2.sqlite")
    }

    @Test func testRunProcessReadsFullStdoutAndHandlesNonZeroExit() async throws {
        let data = try await T3CodeSessionSource.runProcess(
            executable: "/usr/bin/python3",
            arguments: ["-c", "print('x' * 32768)"],
            timeout: 5
        )
        #expect(data.count == 32769)

        do {
            _ = try await T3CodeSessionSource.runProcess(
                executable: "/usr/bin/false",
                arguments: [],
                timeout: 5
            )
            Issue.record("Expected nonZeroExit error")
        } catch T3CodeSessionSource.ProcessError.nonZeroExit(let code) {
            #expect(code != 0)
        }
    }
}
