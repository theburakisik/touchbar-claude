import Foundation

/// State files are a few hundred bytes. Anything that is not a regular file (a FIFO would block the
/// reader forever) or is larger than `limit` is skipped instead of read, so a corrupt or foreign file
/// in the state directory can neither hang nor bloat the app, which reads them four times a second.
func readSmallFile(_ url: URL, limit: Int = 256 * 1024) -> Data? {
    var info = stat()
    guard stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit else { return nil }
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    guard let data = try? handle.read(upToCount: limit + 1), data.count <= limit else { return nil }
    return data
}

/// Appends `line` to the log at `url`, creating it readable only by you (0600; a regular file that
/// already exists is set to 0600 too). With `createFolder` a missing folder is created with 0700.
/// Errors are ignored: a log must never stop the caller.
public func appendPrivately(_ line: String, to url: URL, createFolder: Bool = false) {
    if createFolder {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
    }
    let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
    guard fd >= 0 else { return }
    defer { close(fd) }
    var info = stat()
    if fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG { fchmod(fd, 0o600) }
    Data(line.utf8).withUnsafeBytes { buffer in
        var offset = 0
        while offset < buffer.count {
            let n = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
            if n <= 0 { break }
            offset += n
        }
    }
}

/// One small JSON file per session under `<directory>/sessions/`. Separate files mean concurrent
/// sessions never race on a shared file; each write is atomic (temp file + rename).
public struct StateStore: Sendable {
    public static let environmentKey = "TOUCHBAR_CLAUDE_STATE_DIR"

    public let directory: URL
    public var sessionsDirectory: URL { directory.appendingPathComponent("sessions", isDirectory: true) }

    public init(directory: URL) { self.directory = directory }

    /// `$TOUCHBAR_CLAUDE_STATE_DIR`, else `~/Library/Application Support/TouchBarClaude`.
    public static func defaultDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let override = environment[environmentKey], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/TouchBarClaude", isDirectory: true)
    }

    /// nil for session ids that are not safe as a file name.
    public func fileURL(for session: String) -> URL? {
        let allowed = session.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        guard allowed, !session.isEmpty, session.count <= 128 else { return nil }
        return sessionsDirectory.appendingPathComponent(session + ".json")
    }

    public func read(_ session: String) -> SessionState? {
        guard let url = fileURL(for: session), let data = readSmallFile(url) else { return nil }
        return try? JSONDecoder().decode(SessionState.self, from: data)
    }

    /// Runs `body` while holding an exclusive lock on `<sessions>/.lock`, so hooks that fire at the same
    /// moment (parallel sub-agents) do not overwrite each other's read-modify-write. Waits at most
    /// `timeout` seconds for the lock, then runs `body` anyway: a hook must never hold Claude up.
    public func withLock<T>(timeout: Double = 1, _ body: () -> T) -> T {
        try? FileManager.default.createDirectory(at: sessionsDirectory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let fd = open(sessionsDirectory.appendingPathComponent(".lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return body() }
        defer { close(fd) }  // closing releases the lock
        let deadline = Date().addingTimeInterval(timeout)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR, Date() < deadline else { return body() }
            usleep(2_000)
        }
        return body()
    }

    public func write(_ state: SessionState) throws {
        guard let url = fileURL(for: state.session) else { return }
        try FileManager.default.createDirectory(at: sessionsDirectory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(state).write(to: url, options: .atomic)
    }

    public func remove(_ session: String) {
        if let url = fileURL(for: session) { try? FileManager.default.removeItem(at: url) }
    }

    /// All readable sessions; missing directory or broken files simply yield nothing.
    public func all() -> [SessionState] {
        let files = (try? FileManager.default.contentsOfDirectory(at: sessionsDirectory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap {
            guard let data = readSmallFile($0) else { return nil }
            return try? JSONDecoder().decode(SessionState.self, from: data)
        }
    }

    /// Deletes entries whose Claude process is gone or that have not changed for `maxAge` seconds.
    public func prune(now: Double, maxAge: Double = 24 * 3600, isAlive: (Int32) -> Bool) {
        for state in all() where now - state.updated > maxAge || state.pid.map({ !isAlive($0) }) == true {
            remove(state.session)
        }
    }
}
