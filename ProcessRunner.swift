import Darwin
import Foundation

/// Serializes cancellation, child registration, and the final publication boundary.
final class DownloadCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var processGroup: pid_t?

    func cancel() {
        let group = lock.withLock { () -> pid_t? in
            cancelled = true
            if let processGroup { kill(-processGroup, SIGTERM) }
            return processGroup
        }
        guard let group else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(400)) { [self] in
            lock.withLock {
                if processGroup == group { kill(-group, SIGKILL) }
            }
        }
    }

    func check() throws {
        try lock.withLock {
            if cancelled { throw CancellationError() }
        }
    }

    func register(_ group: pid_t) {
        let wasCancelled = lock.withLock {
            processGroup = group
            return cancelled
        }
        if wasCancelled { cancel() }
    }

    func finish(_ group: pid_t) {
        lock.withLock {
            if cancelled { kill(-group, SIGKILL) }
            processGroup = nil
        }
    }

    func publish<T>(_ action: () throws -> T) throws -> T {
        try lock.withLock {
            if cancelled { throw CancellationError() }
            return try action()
        }
    }
}

enum ProcessRunner {
    static func run(
        _ executable: URL, arguments: [String], workingDirectory: URL,
        cancellation: DownloadCancellation, onLine: (String) -> Void
    ) throws -> Int32 {
        try cancellation.check()
        let task = Process()
        task.executableURL = executable
        task.arguments = arguments
        task.currentDirectoryURL = workingDirectory
        task.standardInput = FileHandle.nullDevice

        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = ToolPaths.searchDirectories.joined(separator: ":")
        environment.removeValue(forKey: "PYTHONPATH")
        environment.removeValue(forKey: "PYTHONHOME")
        environment["PYTHONNOUSERSITE"] = "1"
        task.environment = environment

        let output = Pipe()
        task.standardOutput = output
        task.standardError = output
        let reader = output.fileHandleForReading
        defer { try? reader.close() }

        try task.run()
        let pid = task.processIdentifier
        // Darwin Foundation launches Process in its own group. Verify before signaling it.
        let group = getpgid(pid)
        if group != pid && !(group == -1 && errno == ESRCH) {
            task.terminate()
            task.waitUntilExit()
            throw DownloadError.message("Couldn’t start an isolated downloader process.")
        }
        cancellation.register(pid)
        defer { cancellation.finish(pid) }

        // availableData returns a pipe chunk without waiting for a full buffer.
        // Keep at most one bounded line, even if an extractor emits malformed output.
        let maxLineBytes = 16 * 1024 * 1024
        var line = Data()
        var discardingLine = false
        while true {
            let chunk = reader.availableData
            if chunk.isEmpty { break }
            var start = chunk.startIndex
            while start < chunk.endIndex {
                let newline = chunk[start...].firstIndex(of: 10)
                let end = newline ?? chunk.endIndex
                if !discardingLine && line.count + (end - start) <= maxLineBytes {
                    line.append(contentsOf: chunk[start..<end])
                } else {
                    discardingLine = true
                }
                if newline != nil {
                    if !discardingLine { onLine(String(decoding: line, as: UTF8.self)) }
                    line.removeAll(keepingCapacity: true)
                    discardingLine = false
                }
                start = newline.map { $0 + 1 } ?? end
            }
        }
        if !discardingLine && !line.isEmpty { onLine(String(decoding: line, as: UTF8.self)) }
        task.waitUntilExit()
        try cancellation.check()
        return task.terminationReason == .exit ? task.terminationStatus : -1
    }
}
