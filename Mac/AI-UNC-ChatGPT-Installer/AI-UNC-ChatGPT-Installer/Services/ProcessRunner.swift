import Foundation

struct ProcessResult: Sendable {
    let terminationStatus: Int32
    let standardOutput: String
    let standardError: String

    var succeeded: Bool { terminationStatus == 0 }

    var combinedOutput: String {
        [standardOutput, standardError]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}

enum ProcessRunnerError: LocalizedError {
    case executableMissing(String)

    var errorDescription: String? {
        switch self {
        case .executableMissing(let path):
            return "The executable could not be found at \(path)."
        }
    }
}

final class ProcessRunner: @unchecked Sendable {
    func run(
        executable: String,
        arguments: [String] = [],
        environment: [String: String]? = nil
    ) async throws -> ProcessResult {
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw ProcessRunnerError.executableMissing(executable)
        }

        return try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            if let environment { process.environment = environment }

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            let stdoutBox = LockedBox(Data())
            let stderrBox = LockedBox(Data())
            let statusBox = LockedBox<Int32>(-1)
            let group = DispatchGroup()
            let ioQueue = DispatchQueue.global(qos: .utility)

            group.enter()
            process.terminationHandler = { finished in
                statusBox.set(finished.terminationStatus)
                group.leave()
            }

            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                for handle in [stdoutPipe.fileHandleForReading, stdoutPipe.fileHandleForWriting,
                               stderrPipe.fileHandleForReading, stderrPipe.fileHandleForWriting] {
                    try? handle.close()
                }
                group.leave()
                continuation.resume(throwing: error)
                return
            }

            try? stdoutPipe.fileHandleForWriting.close()
            try? stderrPipe.fileHandleForWriting.close()

            drain(stdoutPipe.fileHandleForReading, into: stdoutBox, group: group, queue: ioQueue)
            drain(stderrPipe.fileHandleForReading, into: stderrBox, group: group, queue: ioQueue)

            group.notify(queue: ioQueue) {
                continuation.resume(returning: ProcessResult(
                    terminationStatus: statusBox.get(),
                    standardOutput: String(data: stdoutBox.get(), encoding: .utf8) ?? "",
                    standardError: String(data: stderrBox.get(), encoding: .utf8) ?? ""
                ))
            }
        }
    }

    private func drain(_ handle: FileHandle, into box: LockedBox<Data>, group: DispatchGroup, queue: DispatchQueue) {
        let boxHandle = SendableHandle(handle)
        group.enter()
        queue.async {
            defer {
                try? boxHandle.handle.close()
                group.leave()
            }
            box.set((try? boxHandle.handle.readToEnd()) ?? Data())
        }
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func set(_ newValue: Value) { lock.lock(); value = newValue; lock.unlock() }
    func get() -> Value { lock.lock(); defer { lock.unlock() }; return value }
}

private final class SendableHandle: @unchecked Sendable {
    let handle: FileHandle
    init(_ handle: FileHandle) { self.handle = handle }
}
