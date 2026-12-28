import AppKit
import Testing
@testable import AgentTrace

@MainActor
struct ScheduleComposerTests {
    @Test func attachmentCopiesFollowSavedMessage() throws {
        _ = NSApplication.shared
        let composer = ScheduleComposer()
        let editor = ScheduleTextView()
        composer.configure(form: editor, editor: editor, editing: false)
        let bytes = Data([1, 2, 3])
        var audio: URL?
        composer.insert(name: "Voice note.m4a") { url in
            audio = url
            try bytes.write(to: url)
        }
        let file = try #require(audio)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let saved = editor.string
        #expect(saved.contains(file.path))
        editor.attachImage?(bytes)
        let image = try #require(editor.string.components(separatedBy: "Local attachment: ").last)
        let imagePath = image.trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(imagePath.hasSuffix("Image.png"))
        #expect(FileManager.default.fileExists(atPath: imagePath))
        composer.close(keeping: [saved])
        #expect(!FileManager.default.fileExists(atPath: imagePath))
        #expect(try Data(contentsOf: file) == bytes)
    }
}
