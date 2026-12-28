import Darwin
import Foundation

enum QueuePersistence {
    struct Conflict: LocalizedError {
        var errorDescription: String? { "The schedule changed in another process. Reload and retry." }
    }

    // The queue itself is atomically replaced. Lock a stable sibling inode.
    static func locked<T>(_ url: URL, _ operation: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.appendingPathExtension("lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            if errno != EINTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        return try operation()
    }

    static func read(url: URL) throws -> [ScheduledContinuation] {
        try ContinuationStore.read(from: url)
    }

    static func compareAndSwap(expected: [ScheduledContinuation], updated: [ScheduledContinuation], url: URL) throws {
        try locked(url) {
            let current = try read(url: url)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            guard try encoder.encode(current) == encoder.encode(expected) else { throw Conflict() }
            try validate(updated)
            try ContinuationStore.write(updated, to: url)
        }
    }

    static func validate(_ items: [ScheduledContinuation]) throws {
        var edges = [UUID: [UUID]]()
        for item in items {
            guard edges[item.id] == nil else { throw ScheduleCLI.invalid("Duplicate schedule ID") }
            var parents = [item.parentID].compactMap { $0 }
            if case let .sameThreadAs(id) = item.target { parents.append(id) }
            edges[item.id] = parents
        }
        var visiting = Set<UUID>(), done = Set<UUID>()
        func visit(_ id: UUID) throws {
            if done.contains(id) { return }
            guard visiting.insert(id).inserted else { throw ScheduleCLI.invalid("Schedule dependency cycle") }
            for parent in edges[id] ?? [] { try visit(parent) }
            visiting.remove(id)
            done.insert(id)
        }
        for id in edges.keys { try visit(id) }
    }
}
