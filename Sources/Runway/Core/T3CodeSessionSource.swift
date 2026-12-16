import AppKit
import Foundation
import SQLite3

protocol SessionSource: Sendable {
    func fetchSessions() async throws -> [AgentSession]
}

enum T3CodeApp {
    static let appURL = URL(fileURLWithPath: "/Applications/T3 Code (Beta).app")
    static let bundleIdentifier = "com.t3tools.t3code"

    @MainActor
    static func open(_ url: URL) {
        guard FileManager.default.fileExists(atPath: appURL.path) else {
            NSWorkspace.shared.open(url)
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: configuration) { _, error in
            if let error {
                NSLog("Runway: open in T3 Code failed: \(error.localizedDescription)")
                DispatchQueue.main.async { NSWorkspace.shared.open(url) }
            }
        }
    }
}

struct T3ProjectRecord: Equatable, Sendable {
    let id: String
    let title: String
    let workspaceRoot: String?
}

/// Read-only T3 Code session source: SQLite project enumeration + `t3 thread list --json` fan-out.
struct T3CodeSessionSource: SessionSource {
    var commandTimeout: TimeInterval = 5
    var maxConcurrentLists: Int = 4
    var stateDatabasePath: String = NSHomeDirectory() + "/.t3/userdata/statev2.sqlite"
    var t3Candidates: [String] = [
        NSHomeDirectory() + "/.local/bin/t3",
        "/opt/homebrew/bin/t3",
        "/usr/local/bin/t3",
    ]

    func fetchSessions() async throws -> [AgentSession] {
        guard let t3Path = locateT3() else { return [] }
        let projects = loadProjects()
        guard !projects.isEmpty else { return [] }

        return await withTaskGroup(of: [AgentSession].self, returning: [AgentSession].self) { group in
            var iterator = projects.makeIterator()
            var inFlight = 0
            var collected: [AgentSession] = []

            func enqueueNext() {
                while inFlight < maxConcurrentLists, let project = iterator.next() {
                    inFlight += 1
                    let path = t3Path
                    let timeout = commandTimeout
                    group.addTask {
                        await Self.listThreads(t3Path: path, project: project, timeout: timeout)
                    }
                }
            }

            enqueueNext()
            for await batch in group {
                inFlight -= 1
                collected.append(contentsOf: batch)
                enqueueNext()
            }
            return collected.sorted { lhs, rhs in
                (lhs.updatedAt ?? .distantPast) > (rhs.updatedAt ?? .distantPast)
            }
        }
    }

    func locateT3() -> String? {
        let fm = FileManager.default
        for path in t3Candidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        if let path = LoginShellEnv.value("PATH") {
            for dir in path.split(separator: ":") {
                let candidate = String(dir) + "/t3"
                if fm.isExecutableFile(atPath: candidate) { return candidate }
            }
        }
        return nil
    }

    func loadProjects() -> [T3ProjectRecord] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(stateDatabasePath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            return []
        }
        defer { sqlite3_close(db) }

        let sql = """
        SELECT project_id, title, workspace_root
        FROM projection_projects
        WHERE deleted_at IS NULL
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            return []
        }
        defer { sqlite3_finalize(statement) }

        var projects: [T3ProjectRecord] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let id = Self.columnText(statement, 0)
            guard !id.isEmpty else { continue }
            let title = Self.columnText(statement, 1)
            let root = Self.columnText(statement, 2)
            projects.append(T3ProjectRecord(
                id: id,
                title: title.isEmpty ? String(id.prefix(8)) : title,
                workspaceRoot: root.isEmpty ? nil : root
            ))
        }
        return projects
    }

    private static func listThreads(t3Path: String, project: T3ProjectRecord, timeout: TimeInterval) async -> [AgentSession] {
        let data: Data
        do {
            data = try await runProcess(
                executable: t3Path,
                arguments: ["thread", "list", "--project", project.id, "--json"],
                timeout: timeout
            )
        } catch {
            return []
        }
        guard !data.isEmpty else { return [] }

        let decoder = JSONDecoder()
        let dtos: [T3ThreadDTO]
        do {
            dtos = try decoder.decode([T3ThreadDTO].self, from: data)
        } catch {
            // Some CLI versions may wrap the array; try a single object as a last resort.
            if let one = try? decoder.decode(T3ThreadDTO.self, from: data) {
                dtos = [one]
            } else {
                return []
            }
        }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return dtos.compactMap { $0.toSession(projectName: project.title, dateParser: formatter) }
    }

    private static func runProcess(executable: String, arguments: [String], timeout: TimeInterval) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            let stdout = Pipe()
            process.standardOutput = stdout
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice

            let box = OutputBox()
            let resumeBox = ResumeBox(continuation: continuation)

            process.terminationHandler = { proc in
                let data = box.data
                resumeBox.finish(.success(data))
            }

            do {
                try process.run()
            } catch {
                resumeBox.finish(.failure(error))
                return
            }

            DispatchQueue.global(qos: .utility).async {
                box.data = stdout.fileHandleForReading.readDataToEndOfFile()
            }

            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
                if process.isRunning {
                    process.terminate()
                    resumeBox.finish(.success(Data()))
                }
            }
        }
    }

    private static func columnText(_ statement: OpaquePointer, _ index: Int32) -> String {
        guard let cString = sqlite3_column_text(statement, index) else { return "" }
        return String(cString: cString)
    }

    private final class OutputBox: @unchecked Sendable {
        var data = Data()
    }

    private final class ResumeBox: @unchecked Sendable {
        private let lock = NSLock()
        private var resumed = false
        private let continuation: CheckedContinuation<Data, Error>

        init(continuation: CheckedContinuation<Data, Error>) {
            self.continuation = continuation
        }

        func finish(_ result: Result<Data, Error>) {
            lock.lock()
            defer { lock.unlock() }
            guard !resumed else { return }
            resumed = true
            continuation.resume(with: result)
        }
    }
}
