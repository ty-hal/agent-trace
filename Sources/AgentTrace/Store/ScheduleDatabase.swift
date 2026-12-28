import Foundation
import SQLite3

/// Private scheduler storage. T3 projection databases are never opened here.
enum ScheduleDatabase {
    private static let marker = Data("{\"migratedToSQLite\":true}".utf8)

    private static func connection<T>(_ url: URL, writing: Bool,
                                      _ body: (OpaquePointer) throws -> T) throws -> T {
        if url.lastPathComponent == "continuations.sqlite" {
            let legacy = url.deletingPathExtension().appendingPathExtension("json")
            if FileManager.default.fileExists(atPath: legacy.path), try Data(contentsOf: legacy) != marker {
                throw ScheduleCLI.invalid("A legacy queue is active alongside SQLite. Quit older copies and reconcile both queues.")
            }
        }
        var handle: OpaquePointer?
        let flags = writing ? SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE : SQLITE_OPEN_READONLY
        let result = sqlite3_open_v2(url.path, &handle, flags, nil)
        defer { if let handle { sqlite3_close(handle) } }
        guard result == SQLITE_OK, let db = handle else { throw ScheduleCLI.invalid("Cannot open schedule database") }
        sqlite3_busy_timeout(db, 2000)
        if writing {
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            try execute(db, "BEGIN IMMEDIATE")
        }
        do {
            let value = try body(db)
            if writing { try execute(db, "COMMIT") }
            return value
        } catch {
            if writing { try? execute(db, "ROLLBACK") }
            throw error
        }
    }

    private static func execute(_ db: OpaquePointer, _ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw ScheduleCLI.invalid(String(cString: sqlite3_errmsg(db)))
        }
    }

    static func read(_ url: URL) throws -> [ScheduledContinuation] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try connection(url, writing: false) { db in
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT payload FROM schedules ORDER BY position", -1, &stmt, nil) == SQLITE_OK,
                  let stmt else { throw ScheduleCLI.invalid("Unreadable schedule database schema") }
            defer { sqlite3_finalize(stmt) }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            var items = [ScheduledContinuation]()
            while true {
                let step = sqlite3_step(stmt)
                if step == SQLITE_DONE { return items }
                guard step == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) else {
                    throw ScheduleCLI.invalid("Cannot read schedule row")
                }
                items.append(try decoder.decode(ScheduledContinuation.self,
                    from: Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))))
            }
        }
    }

    static func write(_ items: [ScheduledContinuation], to url: URL) throws {
        try QueuePersistence.validate(items)
        try connection(url, writing: true) { db in
            try execute(db, """
                CREATE TABLE IF NOT EXISTS schedules(
                    request_id TEXT PRIMARY KEY, position INTEGER UNIQUE NOT NULL,
                    checkout_claim TEXT UNIQUE, payload BLOB NOT NULL);
                DELETE FROM schedules;
                """)
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "INSERT INTO schedules VALUES(?,?,?,?)", -1, &stmt, nil) == SQLITE_OK,
                  let stmt else { throw ScheduleCLI.invalid("Cannot prepare schedule write") }
            defer { sqlite3_finalize(stmt) }
            let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            for (position, item) in items.enumerated() {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                guard sqlite3_bind_text(stmt, 1, item.id.uuidString, -1, copy) == SQLITE_OK,
                      sqlite3_bind_int64(stmt, 2, Int64(position)) == SQLITE_OK else { throw QueuePersistence.Conflict() }
                if item.holdsCheckout == true {
                    guard let path = item.sharedCheckout?.path,
                          sqlite3_bind_text(stmt, 3, path, -1, copy) == SQLITE_OK else { throw QueuePersistence.Conflict() }
                }
                let data = try encoder.encode(item)
                let rc = data.withUnsafeBytes { sqlite3_bind_blob64(stmt, 4, $0.baseAddress, UInt64(data.count), copy) }
                guard rc == SQLITE_OK, sqlite3_step(stmt) == SQLITE_DONE else {
                    throw ScheduleCLI.invalid(String(cString: sqlite3_errmsg(db)))
                }
            }
        }
    }

    static func migrate(_ legacy: URL) throws -> Int {
        let fm = FileManager.default
        let directory = legacy.deletingLastPathComponent()
        let destination = legacy.deletingPathExtension().appendingPathExtension("sqlite")
        guard legacy.pathExtension == "json", let owner = try DispatcherLease(directory: directory) else {
            throw ScheduleCLI.invalid("Quit Agent Trace before migrating the JSON queue.")
        }
        return try withExtendedLifetime(owner) {
            try QueuePersistence.locked(legacy) {
                try QueuePersistence.locked(destination) {
                    guard fm.fileExists(atPath: legacy.path), !fm.fileExists(atPath: destination.path) else {
                        throw ScheduleCLI.invalid("Expected an existing JSON queue and no database.")
                    }
                    let items = try ContinuationStore.read(from: legacy)
                    let staged = directory.appendingPathComponent(UUID().uuidString + ".sqlite")
                    defer { try? fm.removeItem(at: staged) }
                    try write(items, to: staged)
                    guard try read(staged) == items else { throw QueuePersistence.Conflict() }
                    // Preserve original bytes. An incompatible marker prevents old
                    // CLI versions from silently continuing to write the JSON queue.
                    let backup = legacy.appendingPathExtension("pre-migration")
                    try fm.copyItem(at: legacy, to: backup)
                    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
                    try marker.write(to: legacy, options: .atomic)
                    do { try fm.moveItem(at: staged, to: destination) }
                    catch {
                        try Data(contentsOf: backup).write(to: legacy, options: .atomic)
                        throw error
                    }
                    return items.count
                }
            }
        }
    }
}
