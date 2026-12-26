import Foundation

@main
struct ADBShellTests {
    static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let adb = root.appendingPathComponent("adb")
        // The fixture only recognizes fixed cases. Echo everything else as
        // received, without interpreting any Android commands on this Mac.
        try #"""
        #!/bin/sh
        set -eu
        cd "$(dirname "$0")"
        test "$#" = 5 && test "$1" = -s && test "$2" = ABC &&
          test "$3" = shell && test "$4" = -T || exit 98
        case "$5" in
          "sh -c 'fail'") printf 'one\ntwo\n'; printf 'error\n' >&2; exit 17 ;;
          "sh -c 'flood'")
            dd if=/dev/zero bs=65536 count=8 2>/dev/null
            dd if=/dev/zero bs=65536 count=8 >&2 2>/dev/null
            exit 3 ;;
          "sh -c 'partial'") printf '12345'; printf '1234' >&2 ;;
          "sh -c 'utf8'") printf '中文🙂'; exec 1>&-; printf '\377\377\377\377' >&2 ;;
          "sh -c 'slow'") printf 'started'; trap '' TERM; exec sleep 10 ;;
          "sh -c 'cancel'") echo $$ > pid; exec 1>&- 2>&-; exec sleep 10 ;;
          *) printf '%s' "$5" ;;
        esac
        """#.write(to: adb, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: adb.path)
        let tools = Tools(adb: adb, scrcpy: root, assets: root)
        let client = Client(tools: tools, serial: "ABC")
        let quoted = try await client.adbShell("-x '你好' | cat\n$(echo test)")
        precondition(quoted.exitCode == 0 && quoted.stdout == "sh -c '-x '\\''你好'\\'' | cat\n$(echo test)'")
        let failed = try await client.adbShell("fail")
        precondition(failed.exitCode == 17 && !failed.timedOut && !failed.truncated)
        precondition(failed.stdout == "one\ntwo\n" && failed.stderr == "error\n")
        print("OK  pinned adb arguments, quoting, separate stdout/stderr and nonzero exit")

        let partial = try await client.adbShell("partial", maxOutputBytes: 4)
        precondition(partial.stdout == "1234" && partial.stderr == "1234")
        precondition(partial.truncated && partial.stdoutTruncated && !partial.stderrTruncated)
        let utf8 = try await client.adbShell("utf8", maxOutputBytes: 9)
        precondition(utf8.stdout == "中文" && utf8.stderr.utf8.count == 9)
        precondition(utf8.stdoutTruncated && utf8.stderrTruncated && utf8.exitCode == 0)
        let flood = try await client.adbShell("flood")
        precondition(flood.exitCode == 3 && flood.stdoutTruncated && flood.stderrTruncated)
        precondition(flood.stdout.utf8.count == 65536 && flood.stderr.utf8.count == 65536)
        print("OK  both output streams drained beyond independent byte limits")

        let start = DispatchTime.now()
        let slow = try await client.adbShell("slow", timeoutMs: 400)
        precondition(slow.timedOut && slow.exitCode == nil && slow.stdout == "started")
        precondition(DispatchTime.now() < start + .seconds(3))
        let pidFile = root.appendingPathComponent("pid")
        let running = Task { try await client.adbShell("cancel") }
        for _ in 0..<100 {
            if fm.fileExists(atPath: pidFile.path) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let pid = Int32(try String(contentsOf: pidFile).trimmingCharacters(in: .newlines))!
        let cancelled = DispatchTime.now()
        running.cancel()
        do {
            _ = try await running.value
            fatalError("Cancelled shell returned normally")
        } catch is CancellationError {}
        precondition(DispatchTime.now() < cancelled + .seconds(2))
        precondition(kill(pid, 0) == -1 && errno == ESRCH)
        print("OK  timeout retains partial output and cancellation stops adb after both pipes close")

        for (serial, command, timeout, bytes) in [
            ("","ok",1,1),("X\0Y","ok",1,1),("ABC"," \n",1,1),("ABC","x\0y",1,1),
            ("ABC",String(repeating: "测", count: 5462),1,1),
            ("ABC","ok",0,1),("ABC","ok",60001,1),("ABC","ok",1,0),("ABC","ok",1,262145)
        ] {
            do {
                _ = try await Client(tools: tools, serial: serial).adbShell(command, timeoutMs: timeout, maxOutputBytes: bytes)
                fatalError("Invalid shell arguments accepted")
            } catch is Failure {}
        }
        print("PASS  ADB shell command, device, timeout and output validation")
    }
}
