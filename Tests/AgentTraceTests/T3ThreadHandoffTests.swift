import Foundation
import Testing
@testable import AgentTrace

@Test func handoffRequiresAvailableUnambiguousDestination() throws {
    let data = Data("""
        {"options":[{"environmentId":"primary","projectId":"project"},
                    {"environmentId":"secondary","projectSelectionRequired":true},
                    {"environmentId":"offline","reason":"Not answering right now."}]}
        """.utf8)
    let options = try JSONDecoder().decode(T3ThreadHandoff.Options.self, from: data)
    #expect(try options.destination("primary").projectId == "project")
    #expect(try options.destination("secondary", matchingProject: "local").projectId == "local")
    #expect(throws: (any Error).self) { try options.destination("secondary") }
    #expect(throws: (any Error).self) { try options.destination("offline") }
    #expect(throws: (any Error).self) { try options.destination("missing") }
}
