import Foundation

struct ProcessResult: Sendable {
    let status: Int32
    let stdout: String
    let stderr: String
    /// The process was terminated because it ran past its timeout.
    let timedOut: Bool
}

enum ProcessRunner {
    /// Runs a process and collects stdout and stderr.
    /// - Pipes are drained on a global dispatch queue while the process runs, so a chatty child cannot
    ///   deadlock on a full pipe and the blocking reads never occupy Swift's cooperative thread pool.
    /// - Cancelling the calling task terminates the child.
    /// - Past `timeout`, the child is terminated and the result says `timedOut`.
    /// - A child that ignores the request to terminate is killed after a short grace period.
    static func run(executable: String, arguments: [String], timeout: Duration? = nil) async throws -> ProcessResult {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let control = ProcessControl(process)
        let outputPipe = Pipe(), errorPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = errorPipe

        let reads = DispatchGroup()
        let stdout = DataBox(), stderr = DataBox()
        for (pipe, box) in [(outputPipe, stdout), (errorPipe, stderr)] {
            let reader = pipe.fileHandleForReading
            DispatchQueue.global(qos: .utility).async(group: reads) { box.set(reader.readDataToEndOfFile()) }
        }
        // The reads end once every write end is closed: the child's on exit, the parent's right after launch.
        let closeParentWriteEnds = {
            try? outputPipe.fileHandleForWriting.close()
            try? errorPipe.fileHandleForWriting.close()
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { finished in
                    let status = finished.terminationStatus
                    reads.notify(queue: .global()) {
                        continuation.resume(returning: ProcessResult(
                            status: status, stdout: stdout.string, stderr: stderr.string, timedOut: control.timedOut))
                    }
                }
                do {
                    try control.launch()
                    closeParentWriteEnds()
                    if let timeout {
                        DispatchQueue.global().asyncAfter(deadline: .now() + timeout.timeInterval) {
                            control.terminate(timedOut: true)
                        }
                    }
                } catch {
                    closeParentWriteEnds()
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            control.terminate(timedOut: false)
        }
    }
}

/// Serialises launch and termination: `Process.terminate()` raises if the process never launched.
private final class ProcessControl: @unchecked Sendable {
    private static let killGracePeriod: TimeInterval = 2

    private let lock = NSLock()
    private let process: Process
    private var launched = false
    private var cancelled = false
    private(set) var timedOut = false

    init(_ process: Process) {
        self.process = process
    }

    func launch() throws {
        try lock.withLock {
            guard !cancelled else { throw CancellationError() }
            try process.run()
            launched = true
        }
    }

    func terminate(timedOut: Bool) {
        lock.withLock {
            guard launched else {
                cancelled = true
                return
            }
            guard process.isRunning else { return }
            if timedOut { self.timedOut = true }
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + Self.killGracePeriod) { self.kill() }
        }
    }

    private func kill() {
        lock.withLock {
            guard process.isRunning else { return }
            _ = Darwin.kill(process.processIdentifier, SIGKILL)
        }
    }
}

private final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func set(_ value: Data) { lock.withLock { data = value } }
    var string: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
}

private extension Duration {
    var timeInterval: TimeInterval {
        let (seconds, attoseconds) = components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }
}
