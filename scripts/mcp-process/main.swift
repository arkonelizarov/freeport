// A stand-in for Freeport --mcp, built from the shared MCP file and FreeportCore, to test the processes: what stays after
// SIGKILL, a closed input, signals, and several programs writing requests at once. It never touches Freeport's own
// folders or settings: the data folder comes in the request. Built and run by scripts/test-mcp-process.sh.
import Foundation

@MainActor
func app() -> MCPApp {
    let request = MCPTool(name: "slow_request", title: "Slow request", description: "Waits, copies a file into a request, hands it over, then takes it back.",
                          hints: .init(readOnly: false, destructive: false, idempotent: false, openWorld: false),
                          arguments: [MCPArgument("data", "The data folder.", .string(minLength: 2, maxLength: 1024, prefix: "/"), isRequired: true),
                                      MCPArgument("file", "What to copy.", .string(minLength: 2, maxLength: 1024, prefix: "/"), isRequired: true),
                                      MCPArgument("wait", "Milliseconds before it begins.", .integer(minimum: 0, maximum: 10_000))]) { arguments, call in
        let wait = arguments["wait"]?.int ?? 0
        try? await Task.sleep(for: .milliseconds(wait))
        // A call with a wait is one that may be stopped before it begins; one without has begun already.
        guard wait == 0 || !call.isStopped, let data = arguments["data"]?.string, let file = arguments["file"]?.string else {
            return .message("Stopped before it began.", isError: true)
        }
        do {
            let draft = try RequestDraft(dataFolder: URL(filePath: data))
            defer { draft.remove() }
            // Byte by byte, so that copying takes a while.
            draft.copier.mayClone = false
            try draft.add(file)
            try draft.submit(ClaudeRequest(kind: .send, mac: "Studio"))
            // Nobody takes it here.
            try? await Task.sleep(for: .milliseconds(300))
            return MCPResult(["cancelled": .bool(draft.cancel()), "files": .int(draft.files)])
        } catch {
            return .message("\(error)", isError: true)
        }
    }
    return MCPApp(name: "test", title: "Test", version: "1", instructions: "", tools: [request], isAllowed: { true },
                  whereToAllow: "", replacedBy: { nil })
}

switch MCPMode.asked(CommandLine.arguments) {
case .yes: MCPMode.run { app() }
case .wrongly, .no:
    FileHandle.standardError.write(Data("Usage: mcp-process --mcp\n".utf8))
    exit(64)
}
