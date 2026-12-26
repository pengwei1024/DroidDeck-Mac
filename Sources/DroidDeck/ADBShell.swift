import Foundation

struct ADBShellResult {
    let stdout, stderr: String
    let exitCode: Int?
    let timedOut, stdoutTruncated, stderrTruncated: Bool
    var truncated: Bool { stdoutTruncated || stderrTruncated }
}

extension Client {
    /// Run a command through the selected device's shell. Unlike shell(_:), a
    /// nonzero exit is a result, and both streams are captured independently.
    func adbShell(_ command: String, timeoutMs: Int = 10000, maxOutputBytes: Int = 65536) async throws -> ADBShellResult {
        guard !serial.isEmpty, !serial.utf8.contains(0),
              command.utf8.count <= 16384, !command.utf8.contains(0),
              !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Failure("无效的设备或 Shell 命令。命令不能为空或包含 NUL，最长 16384 个 UTF-8 字节。")
        }
        guard (1...60000).contains(timeoutMs), (1...262144).contains(maxOutputBytes) else {
            throw Failure("Shell 超时或输出上限超出范围。")
        }
        let cancellation = Progress(totalUnitCount: 1)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let result: ADBShellResult = try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result {
                        try runShell(command, timeoutMs: timeoutMs, limit: maxOutputBytes, cancellation: cancellation)
                    })
                }
            }
            try Task.checkCancellation()
            return result
        } onCancel: { cancellation.cancel() }
    }

    private func runShell(_ command: String, timeoutMs: Int, limit: Int, cancellation: Progress) throws -> ADBShellResult {
        let adb = Process(), stdout = Pipe(), stderr = Pipe()
        adb.executableURL = tools.adb
        // The fixed prefix keeps leading dashes out of adb's option parser.
        // Only Android interprets the quoted command. Never invoke a host shell.
        adb.arguments = ["-s",serial,"shell","-T","sh -c " + Self.quoted(command)]
        adb.standardInput = FileHandle.nullDevice
        adb.standardOutput = stdout
        adb.standardError = stderr
        let exited = DispatchSemaphore(value: 0)
        adb.terminationHandler = { _ in exited.signal() }
        if cancellation.isCancelled { throw CancellationError() }
        try adb.run()
        defer {
            if adb.isRunning {
                adb.terminate()
                if exited.wait(timeout: .now() + .milliseconds(200)) == .timedOut, adb.isRunning {
                    kill(adb.processIdentifier, SIGKILL)
                    _ = exited.wait(timeout: .now() + .milliseconds(200))
                }
            }
        }

        // Drain both pipes even after reaching the byte cap. Poll with a short
        // deadline so cancellation also works during silent or continuous output.
        let deadline = DispatchTime.now() + .milliseconds(timeoutMs)
        var fds = [stdout, stderr].map { pollfd(fd: $0.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0) }
        var streams = [Data(), Data()]
        var chunk = [UInt8](repeating: 0, count: 16384)
        var exitCode: Int?
        while true {
            if cancellation.isCancelled { throw CancellationError() }
            let now = DispatchTime.now()
            if now >= deadline { break }
            if fds.allSatisfy({ $0.fd < 0 }) {
                if exited.wait(timeout: min(deadline, now + .milliseconds(25))) == .success {
                    exitCode = Int(adb.terminationStatus)
                    break
                }
                continue
            }
            let remainingMs = (deadline.uptimeNanoseconds - now.uptimeNanoseconds + 999999) / 1000000
            let ready = poll(&fds, 2, Int32(min(remainingMs, 25)))
            if ready < 0 {
                if errno == EINTR { continue }
                throw Failure("无法监听 ADB Shell 输出。")
            }
            if ready == 0 { continue }
            for i in fds.indices where fds[i].fd >= 0 && fds[i].revents != 0 {
                let count = Darwin.read(fds[i].fd, &chunk, chunk.count)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw Failure("无法读取 ADB Shell 输出。")
                }
                if count == 0 { fds[i].fd = -1; continue }
                // Keep at most three extra bytes so a four-byte UTF-8 scalar
                // crossing the cap can be decoded before applying the limit.
                let kept = min(count, limit + 3 - streams[i].count)
                if kept > 0 { streams[i].append(contentsOf: chunk.prefix(kept)) }
            }
        }
        let out = Self.shellText(streams[0], limit: limit)
        let err = Self.shellText(streams[1], limit: limit)
        return ADBShellResult(stdout: out.text, stderr: err.text, exitCode: exitCode, timedOut: exitCode == nil,
                              stdoutTruncated: out.truncated, stderrTruncated: err.truncated)
    }

    private static func shellText(_ data: Data, limit: Int) -> (text: String, truncated: Bool) {
        let text = String(decoding: data, as: UTF8.self)
        // Enforce the byte cap even when malformed input expands to replacement characters.
        guard text.utf8.count > limit else { return (text, false) }
        var end = text.utf8.index(text.startIndex, offsetBy: limit)
        while end.samePosition(in: text.unicodeScalars) == nil { end = text.utf8.index(before: end) }
        return (String(text.unicodeScalars[..<end]), true)
    }
}
