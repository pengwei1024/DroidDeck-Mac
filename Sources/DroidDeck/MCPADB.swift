import Foundation

extension MCPService {
    enum ADBPermission: String, CaseIterable {
        case shell = "ADB Shell"
    }

    static var shellTool: Tool {
        Tool("adb_shell",
             "Run a shell command on the selected Android device. Requires ADB Shell access in DroidDeck settings. May change or delete data. Returns stdout, stderr, exitCode, timedOut and truncation flags. Do not retry automatically.",
             ["command":["type":"string","minLength":1,"maxLength":16384,
                         "description":"Android shell command, up to 16384 UTF-8 bytes. Omit the adb shell prefix."],
              "timeoutMs":["type":"integer","minimum":1,"maximum":60000,"default":10000],
              "maxOutputBytes":["type":"integer","minimum":1,"maximum":262144,"default":65536,
                                "description":"Maximum bytes retained per output stream."]],
             required:["command"]) { args in
            guard let command = args["command"] as? String else { return false }
            return !command.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && !command.utf8.contains(0)
        }
    }

    static func runShell(_ args: Object, _ ctx: ActionContext) async throws -> ADBShellResult {
        guard let command = args["command"] as? String else { throw Failure("请提供 Android Shell 命令。") }
        try ctx.check()
        return try await ctx.client.adbShell(command, timeoutMs:integer(args["timeoutMs"]) ?? 10000,
                                             maxOutputBytes:integer(args["maxOutputBytes"]) ?? 65536)
    }
}

extension ADBShellResult {
    var payload: [String:Any] {
        ["stdout":stdout, "stderr":stderr, "exitCode":exitCode.map { $0 as Any } ?? NSNull(),
         "timedOut":timedOut, "truncated":truncated,
         "stdoutTruncated":stdoutTruncated, "stderrTruncated":stderrTruncated]
    }
}
