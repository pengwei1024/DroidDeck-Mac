import Foundation

struct TouchPoint: Hashable {
    let x: Int, y: Int
}

@MainActor
protocol MultiTouchDriving {
    var isRunning: Bool { get }
    func swipe(_ client: Client, paths: [[TouchPoint]], durationMs: Int, width: Int, height: Int, holdMs: Int) async throws
    func longPress(_ client: Client, points: [TouchPoint], durationMs: Int, width: Int, height: Int, rotation: Int) async throws -> String
    func stop()
}

/// Own the input session until all contacts have been released.
@MainActor
final class MultiTouch: MultiTouchDriving {
    private var current: Task<String, Error>?
    var isRunning: Bool { current != nil }

    func stop() { current?.cancel() }

    private func perform(_ action: @escaping @Sendable () async throws -> String) async throws -> String {
        try Task.checkCancellation()
        guard current == nil else { throw Failure("多指操作进行中，请稍后重试。") }
        let task = Task.detached(priority: .userInitiated, operation:action)
        current = task
        defer { current = nil }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    func longPress(_ client: Client, points: [TouchPoint], durationMs: Int, width: Int, height: Int, rotation: Int) async throws -> String {
        guard !client.serial.isEmpty, (1...65535).contains(width), (1...65535).contains(height),
              (0...3).contains(rotation), (100...5000).contains(durationMs), (2...10).contains(points.count),
              Set(points).count == points.count, points.allSatisfy({ (0..<width).contains($0.x) && (0..<height).contains($0.y) })
        else { throw Failure("请提供 2–10 个不同的屏幕坐标和有效的长按时长。") }
        return try await perform {
            // HyperOS recognizes system gestures from a touchscreen, but ignores
            // the virtual pointer events used by scrcpy for ordinary swipes.
            let available = try await client.text(["sh","-c","if [ -x /system/bin/uinput ] && [ -w /dev/uinput ]; then echo ready; fi"])
            try Task.checkCancellation()
            if available == "ready" {
                let press = AndroidLongPress(points:points, width:width, height:height, rotation:rotation)
                try await press.run(client, durationMs:durationMs)
                return "uinput"
            }
            // Pick the fallback before DOWN. Never replay a partially delivered gesture.
            let gesture = ScrcpyGesture(paths:points.map { [$0] }, duration:0, holdMs:durationMs,
                                        width:UInt16(width), height:UInt16(height))
            try await gesture.run(client)
            return "scrcpy"
        }
    }

    func swipe(_ client: Client, paths: [[TouchPoint]], durationMs: Int, width: Int, height: Int, holdMs: Int = 0) async throws {
        guard !client.serial.isEmpty, (1...65535).contains(width), (1...65535).contains(height),
              (2...10).contains(paths.count), (10...5000).contains(durationMs), (0...5000).contains(holdMs),
              paths.allSatisfy({ (2...32).contains($0.count) }),
              paths.joined().allSatisfy({ (0..<width).contains($0.x) && (0..<height).contains($0.y) })
        else { throw Failure("无效的设备、屏幕尺寸或滑动参数。") }
        let gesture = ScrcpyGesture(paths: paths, duration: durationMs * 1_000_000, holdMs:holdMs, width: UInt16(width), height: UInt16(height))
        _ = try await perform {
            try await gesture.run(client)
            return "scrcpy"
        }
    }
}

private struct ScrcpyGesture {
    let paths: [[TouchPoint]]
    let duration: Int  // nanoseconds
    let holdMs: Int
    let width: UInt16, height: UInt16

    func run(_ client: Client) async throws {
        let server = client.tools.assets.appendingPathComponent("scrcpy-server")
        guard FileManager.default.isReadableFile(atPath: server.path) else { throw Failure("缺少 scrcpy 服务组件。") }
        let adb = ["-s", client.serial]
        let path = "/data/local/tmp/droiddeck-\(UUID().uuidString).jar"
        let id = String(format: "%08x", Int32.random(in: 1...Int32.max))
        var port: UInt16?
        func cleanup() async {
            // Cancellation must never interrupt removal of this session's forward and jar.
            let number = port
            await Task {
                if let number {
                    _ = try? await client.tools.run(adb + ["forward", "--remove", "tcp:\(number)"], timeout: 2)
                }
                _ = try? await client.tools.run(adb + ["shell", "-T", "rm -f \(Client.quoted(path))"], timeout: 2)
            }.value
        }
        do {
            _ = try await client.tools.run(adb + ["push", server.path, path], timeout: 15)
            try Task.checkCancellation()
            // Always collect the allocated port, even if the selection changes during forward.
            let raw = try await Task {
                try await client.tools.run(adb + ["forward", "tcp:0", "localabstract:scrcpy_\(id)"], timeout: 5)
            }.value
            guard let number = UInt16(String(decoding: raw, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)),
                  number != 0 else { throw Failure("无法创建多指控制的 ADB 端口转发。") }
            port = number
            try Task.checkCancellation()
            let command = "chmod 0444 \(path) && CLASSPATH=\(path) exec app_process / com.genymobile.scrcpy.Server 5.1 "
                + "scid=\(id) tunnel_forward=true video=false audio=false control=true send_device_meta=false "
                + "send_dummy_byte=true clipboard_autosync=false power_on=false cleanup=false log_level=debug"
            try await control(client, args: adb + ["shell", "-tt", command], port: number)
        } catch {
            await cleanup()
            try Task.checkCancellation()
            throw error
        }
        await cleanup()
        try Task.checkCancellation()
    }

    private func control(_ client: Client, args: [String], port: UInt16) async throws {
        let state = Progress(totalUnitCount: 1)
        // This unstructured task owns the PTY until the controller has consumed the final UPs.
        let process = Task {
            defer { state.completedUnitCount = 1 }
            return try await client.tools.run(args, timeout: 16 + Double(holdMs) / 1000)
        }
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    DispatchQueue.global(qos: .userInitiated).async {
                        continuation.resume(with: Result { try play(port: port, state: state) })
                    }
                }
            } onCancel: { state.cancel() }
        } catch {
            process.cancel()
            _ = await process.result
            throw error
        }
        // scrcpy has no per-touch ACK. EOF ends its receive loop. Wait for normal exit
        // and check the controller log, including errors from Android input injection.
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            process.cancel()
        }
        defer { timeout.cancel() }
        let log: String
        do { log = String(decoding: try await process.value, as: UTF8.self) }
        catch is CancellationError { throw Failure("等待多指控制服务退出超时，无法确认滑动完成。") }
        guard log.contains("[server] DEBUG: Controller stopped"), !log.contains("[server] ERROR:") else {
            throw Failure("未确认多指滑动完成，请检查设备连接和 USB 调试输入权限。")
        }
    }

    private func play(port: UInt16, state: Progress) throws {
        // adb accepts local connections before the Android socket exists. Only retry
        // until the dummy byte arrives. Reconnecting after DOWN could repeat a gesture.
        let deadline = DispatchTime.now() + 6
        while DispatchTime.now() < deadline && !state.isFinished {
            if state.isCancelled { throw CancellationError() }
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { throw Failure("无法打开多指控制连接。") }
            defer { close(fd) }
            var yes: Int32 = 1, timeout = timeval(tv_sec: 0, tv_usec: 500_000)
            let size = socklen_t(MemoryLayout<Int32>.size)
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, size)
            setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, size)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = port.bigEndian
            addr.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
            let status = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            var dummy: UInt8 = 0
            if status == 0, recv(fd, &dummy, 1, 0) == 1, dummy == 0 {
                // The server sends the dummy byte just before constructing Controller.
                Thread.sleep(forTimeInterval: 0.08)
                try stream(fd, state: state)
                shutdown(fd, SHUT_WR)
                return
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        throw Failure("无法连接设备上的 scrcpy 多指控制服务。")
    }

    private func stream(_ fd: Int32, state: Progress) throws {
        // Sample every path at the same instants. Preserve all vertices, even on
        // very short gestures, and fill the gaps at about 120 Hz.
        if state.isCancelled { throw CancellationError() }
        if state.isFinished { throw Failure("设备上的多指控制服务已退出。") }
        var points = paths.map { $0[0] }
        try sendFrame(fd, points, action: 0)
        let until = DispatchTime.now() + .milliseconds(holdMs)
        while !state.isCancelled && DispatchTime.now() < until {
            Thread.sleep(forTimeInterval:0.01)
        }
        guard duration > 0, !state.isCancelled else {
            try sendFrame(fd, points, action: 1)
            return
        }
        let knots = Set(paths.flatMap { path in path.indices.map { $0 * duration / (path.count - 1) } }).sorted()
        let start = DispatchTime.now()
        for (a, b) in zip(knots, knots.dropFirst()) {
            let count = max(1, (b - a) * 120 / 1_000_000_000)
            for step in 1...count {
                let t = a + (b - a) * step / count
                let target = start + .nanoseconds(t)
                let now = DispatchTime.now()
                if target > now { Thread.sleep(forTimeInterval: Double(target.uptimeNanoseconds - now.uptimeNanoseconds) / 1e9) }
                if state.isCancelled {
                    try sendFrame(fd, points, action: 1)
                    return
                }
                points = paths.map { path in
                    let position = Double(t * (path.count - 1)) / Double(duration)
                    let i = min(Int(position), path.count - 2)
                    let p = path[i], q = path[i + 1], u = position - Double(i)
                    return TouchPoint(x: Int((Double(p.x) + Double(q.x - p.x) * u).rounded()),
                                      y: Int((Double(p.y) + Double(q.y - p.y) * u).rounded()))
                }
                try sendFrame(fd, points, action: 2)
            }
        }
        try sendFrame(fd, points, action: 1)
    }

    /// scrcpy 5.1 INJECT_TOUCH_EVENT, 32 bytes per finger in network order.
    /// The server derives ACTION_POINTER_DOWN/UP from stable pointer IDs.
    private func sendFrame(_ fd: Int32, _ points: [TouchPoint], action: UInt8) throws {
        var data = Data(capacity: 32 * points.count)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) }
        }
        for i in points.indices {
            let id = action == 1 ? points.count - 1 - i : i
            data.append(2)
            data.append(action)
            append(UInt64(id))
            append(Int32(points[id].x))
            append(Int32(points[id].y))
            append(width)
            append(height)
            append(action == 1 ? UInt16(0) : UInt16.max)
            append(UInt64(0)) // actionButton, buttons
        }
        try data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let n = Darwin.send(fd, bytes.baseAddress! + sent, bytes.count - sent, 0)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw Failure("多指滑动期间设备连接中断。") }
                sent += n
            }
        }
    }
}

/// Android's uinput test command reads JSON records from stdin. It owns the
/// temporary touchscreen and unregisters it at EOF. No app or driver is installed.
private struct AndroidLongPress {
    let points: [TouchPoint]
    let width: Int, height: Int, rotation: Int

    private var registration: String {
        let w = rotation % 2 == 0 ? width : height
        let h = rotation % 2 == 0 ? height : width
        // Type B multitouch axes: slot, X, Y, tracking id, pressure and touch major.
        let axes = [(47,9),(53,w-1),(54,h-1),(57,65535),(58,255),(48,255)]
        let info = axes.map { code, maximum in
            #"{"code":\#(code),"info":{"minimum":0,"maximum":\#(maximum)}}"#
        }.joined(separator:",")
        // The Android parser requires "type" before "data" in each configuration.
        return """
        {"id":1,"command":"register","name":"DroidDeck Touch","bus":"usb","vid":6353,"pid":4660,
        "configuration":[{"type":100,"data":[1,3]},{"type":101,"data":[330]},
        {"type":103,"data":[47,53,54,57,58,48]},{"type":110,"data":[1]}],"abs_info":[\(info)]}
        """.replacingOccurrences(of:"\n",with:"")
    }

    private func native(_ point: TouchPoint) -> (Int, Int) {
        switch rotation {
        case 1: return (height - 1 - point.y, point.x)
        case 2: return (width - 1 - point.x, height - 1 - point.y)
        case 3: return (point.y, width - 1 - point.x)
        default: return (point.x, point.y)
        }
    }

    private func contacts(down: Bool) -> String {
        var events = [1,330,down ? 1 : 0] // BTN_TOUCH
        for (i, point) in points.enumerated() {
            events += [3,47,i, 3,57,down ? i+1 : -1]
            if down {
                let (x,y) = native(point)
                events += [3,53,x, 3,54,y, 3,58,65, 3,48,25]
            }
        }
        events += [0,0,0] // One SYN_REPORT for all fingers together.
        return #"{"id":1,"command":"inject","events":\#(events)}"#
    }

    func run(_ client: Client, durationMs: Int) async throws {
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = client.tools.adb
        process.arguments = ["-s", client.serial, "shell", "-T", "uinput -"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let writer = input.fileHandleForWriting
        let fd = output.fileHandleForReading.fileDescriptor
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        let reset = #"{"id":1,"command":"updateTimeBase"}"#
        @Sendable func send(_ records: [String], token: String) throws {
            let sync = #"{"id":1,"command":"sync","syncToken":"\#(token)"}"#
            let data = (records + [sync,""]).joined(separator:"\n")
            try writer.write(contentsOf:Data(data.utf8))
        }
        @Sendable func waitFor(_ token: String) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            var reply = Data()
            var received = 0
            while .now < deadline && received < 4096 {
                try Task.checkCancellation()
                var request = pollfd(fd:fd, events:Int16(POLLIN), revents:0)
                if poll(&request, 1, 0) > 0 {
                    var bytes = [UInt8](repeating:0,count:1024)
                    let count = Darwin.read(fd,&bytes,bytes.count)
                    if count <= 0 { break }
                    received += count
                    reply.append(contentsOf:bytes.prefix(count))
                    // Cancellation can leave the DOWN acknowledgement in the pipe.
                    // uinput emits flat sync records, sometimes without newlines.
                    while let end = reply.firstIndex(of: 0x7D) {
                        let record = reply[...end]
                        reply.removeSubrange(...end)
                        if let json = try? JSONSerialization.jsonObject(with:record) as? [String:Any],
                           json["syncToken"] as? String == token { return }
                    }
                } else {
                    try await Task.sleep(for:.milliseconds(10))
                }
            }
            throw Failure("设备未确认多指长按（\(token)），请检查 Android 的 uinput 支持和调试权限。")
        }

        try Task.checkCancellation()
        try process.run()
        defer {
            try? writer.close()
            if process.isRunning { process.terminate() }
        }
        // Let Android register the device before sending any contacts.
        try send([registration,#"{"id":1,"command":"delay","duration":500}"#], token:"ready")
        try await waitFor("ready")
        try Task.checkCancellation()
        try send([reset,contacts(down:true)], token:"down")
        let outcome: Result<Void, Error>
        do {
            try await waitFor("down")
            try await Task.sleep(for:.milliseconds(durationMs))
            outcome = .success(())
        } catch { outcome = .failure(error) }
        // Once DOWN has been sent, cancellation or a lost reply must still
        // release every slot on the original device. Never reconnect or replay.
        try await Task {
            try send([reset,contacts(down:false),#"{"id":1,"command":"delay","duration":80}"#], token:"released")
            try writer.close()
            try await waitFor("released")
            let deadline = ContinuousClock.now + .seconds(1)
            while process.isRunning && .now < deadline { try await Task.sleep(for:.milliseconds(20)) }
            guard !process.isRunning, process.terminationStatus == 0 else {
                throw Failure("多指长按结束时未能确认临时触屏已关闭。")
            }
        }.value
        try outcome.get()
        try Task.checkCancellation()
    }
}
