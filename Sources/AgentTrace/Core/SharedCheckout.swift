import Foundation

struct SharedCheckout: Codable, Equatable, Sendable {
    let path: String
    let branch: String
    let environmentID: String
    let gitDirectoryID: String

    static func canonical(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    static func database(for providerID: String) -> String {
        providerID == CodexAccountSelection.secondaryID ? CodexAccountSelection.secondaryT3Database
            : T3CodeSessionSource.defaultStateDatabasePath()
    }

    static func bind(projectID: String, providerID: String) throws -> Self {
        let db = database(for: providerID)
        guard CodexAccountSelection.home(for: providerID) != nil,
              CodexAccountSelection.identityKey(for: providerID) != nil,
              let environmentID = T3CodeSessionSource.loadEnvironmentID(forDatabasePath: db),
              let root = T3CodeSessionSource.fetchProjects(dbPath: db)
                .first(where: { $0.id == projectID })?.workspaceRoot else {
            throw ContinuationRunnerError.codexRouting("Register this checkout as a T3 project and sign in to the selected Codex account.")
        }
        let path = canonical(root)
        guard let branch = branch(at: path), let gitDirectoryID = gitDirectoryID(at: path) else {
            throw ContinuationRunnerError.codexRouting("Choose the root of a Git checkout with a branch checked out.")
        }
        return Self(path: path, branch: branch, environmentID: environmentID, gitDirectoryID: gitDirectoryID)
    }

    func validate(target: ContinuationTarget, db: String) throws {
        let folder: String?
        switch target {
        case let .t3NewThread(id, _, _, nil, nil):
            folder = T3CodeSessionSource.fetchProjects(dbPath: db).first { $0.id == id }?.workspaceRoot
        case let .t3Thread(id):
            folder = T3CodeSessionSource.threadCheckout(dbPath: db, threadID: id)
        default:
            folder = nil
        }
        guard T3CodeSessionSource.loadEnvironmentID(forDatabasePath: db) == environmentID,
              folder.map(Self.canonical) == path, Self.branch(at: path) == branch,
              Self.gitDirectoryID(at: path) == gitDirectoryID else {
            throw ContinuationRunnerError.codexRouting("The shared checkout, branch or T3 environment changed. Restore \(branch) at \(path), then resume the schedule.")
        }
    }

    static func branch(at path: String) -> String? {
        // An empty prefix means T3's project folder is the checkout root.
        guard git(["rev-parse", "--show-prefix"], at: path) == "" else { return nil }
        return git(["symbolic-ref", "--quiet", "--short", "HEAD"], at: path)?.nonBlank
    }

    static func gitDirectoryID(at path: String) -> String? {
        guard let folder = git(["rev-parse", "--absolute-git-dir"], at: path),
              let attributes = try? FileManager.default.attributesOfItem(atPath: folder),
              let device = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber else { return nil }
        return "\(device):\(inode)"
    }

    private static func git(_ args: [String], at path: String) -> String? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", path] + args
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
    }
}
