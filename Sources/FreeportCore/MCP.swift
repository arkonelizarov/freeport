import Darwin
import Foundation

// The Model Context Protocol for the Superdone apps written in Swift. The same file in every app, like `Unpack.swift`: an
// app gives it only its own tools, through `MCPApp`, and this file knows nothing about any app.
//
// The app's own program is started by the assistant with the single argument `--mcp` and talks over standard input and
// output, one JSON-RPC message per line. No port, no socket, no new rights. Since 2026-07-28 every request says by itself
// which version it speaks; before that, a client introduced itself once with `initialize`. Both are spoken.

// MARK: - What an app gives

/// A value of JSON, which can be handed from one task to another.
public enum MCPValue: Equatable, Sendable {
    case null, bool(Bool), int(Int), double(Double), string(String), array([MCPValue]), object([String: MCPValue])

    /// What `JSONSerialization` read. In Objective-C `true` is a number too, so the type of the number decides.
    public init?(json: Any) {
        switch json {
        case is NSNull: self = .null
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { self = .bool(number.boolValue) }
            else if let whole = Int(exactly: number) { self = .int(whole) }
            else if number.doubleValue.isFinite { self = .double(number.doubleValue) }
            else { return nil }
        case let text as String: self = .string(text)
        case let list as [Any]:
            var values: [MCPValue] = []
            for item in list {
                guard let value = MCPValue(json: item) else { return nil }
                values.append(value)
            }
            self = .array(values)
        case let object as [String: Any]:
            var values: [String: MCPValue] = [:]
            for (key, item) in object {
                guard let value = MCPValue(json: item) else { return nil }
                values[key] = value
            }
            self = .object(values)
        default: return nil
        }
    }

    var json: Any {
        switch self {
        case .null: NSNull()
        case .bool(let value): value
        case .int(let value): value
        case .double(let value): value
        case .string(let value): value
        case .array(let values): values.map(\.json)
        case .object(let values): values.mapValues(\.json)
        }
    }

    /// The longest text in an answer, such as a file name.
    static let textLimit = 2_000

    public var string: String? { if case .string(let value) = self { value } else { nil } }
    public var int: Int? { if case .int(let value) = self { value } else { nil } }
    public var array: [MCPValue]? { if case .array(let values) = self { values } else { nil } }

    /// The same, with every text cleaned: no control, invisible or direction characters, and at most `limit` characters.
    /// What an app gives back may come from file names, and the assistant must see them as names.
    func cleaned(limit: Int = MCPValue.textLimit) -> MCPValue {
        switch self {
        case .string(let text): .string(Self.clean(text, limit: limit))
        case .array(let values): .array(values.map { $0.cleaned(limit: limit) })
        case .object(let values): .object(Dictionary(values.map { (Self.clean($0.key, limit: 64), $0.value.cleaned(limit: limit)) }, uniquingKeysWith: { first, _ in first }))
        default: self
        }
    }

    static func clean(_ text: String, limit: Int) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars where !Self.isHidden(scalar) {
            guard scalars.count < limit else { return String(scalars) + "…" }
            scalars.append(scalar)
        }
        return String(scalars)
    }

    private static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned: true
        default: false
        }
    }
}

/// What an argument may be. Checked before a tool is called: anything else turns the whole call away.
public indirect enum MCPSchema: Sendable {
    /// `prefixes` are what it may begin with, such as "/" and "~/" for a path; empty for anything.
    case string(minLength: Int, maxLength: Int, prefixes: [String])

    /// One beginning it must have, such as "/" for a full path, or nil for anything.
    public static func string(minLength: Int, maxLength: Int, prefix: String? = nil) -> MCPSchema {
        .string(minLength: minLength, maxLength: maxLength, prefixes: prefix.map { [$0] } ?? [])
    }
    case integer(minimum: Int, maximum: Int)
    case boolean
    case array(of: MCPSchema, minItems: Int, maxItems: Int)

    func accepts(_ value: Any) -> Bool {
        switch self {
        case .string(let least, let most, let prefixes):
            guard let text = value as? String else { return false }
            let length = text.unicodeScalars.count
            // The system takes a text only up to U+0000: a path with one would name another file than the one checked.
            guard !text.unicodeScalars.contains("\u{0}") else { return false }
            return (least...most).contains(length) && (prefixes.isEmpty || prefixes.contains(where: text.hasPrefix))
        case .integer(let least, let most):
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), let whole = Int(exactly: number) else { return false }
            return (least...most).contains(whole)
        case .boolean:
            guard let number = value as? NSNumber else { return false }
            return CFGetTypeID(number) == CFBooleanGetTypeID()
        case .array(let item, let least, let most):
            guard let list = value as? [Any] else { return false }
            return (least...most).contains(list.count) && list.allSatisfy(item.accepts)
        }
    }

    func json(_ description: String?) -> [String: Any] {
        var json: [String: Any]
        switch self {
        case .string(let least, let most, let prefixes):
            json = ["type": "string", "minLength": least, "maxLength": most]
            func escaped(_ text: String) -> String { text.map { #"\^$.|?*+()[]{}"#.contains($0) ? "\\\($0)" : String($0) }.joined() }
            // One beginning stays "^/", as before; several become "^(/|~/)".
            if prefixes.count == 1 { json["pattern"] = "^" + escaped(prefixes[0]) }
            if prefixes.count > 1 { json["pattern"] = "^(" + prefixes.map(escaped).joined(separator: "|") + ")" }
        case .integer(let least, let most): json = ["type": "integer", "minimum": least, "maximum": most]
        case .boolean: json = ["type": "boolean"]
        case .array(let item, let least, let most): json = ["type": "array", "items": item.json(nil), "minItems": least, "maxItems": most]
        }
        if let description { json["description"] = description }
        return json
    }
}

public struct MCPArgument: Sendable {
    public let name: String
    public let description: String
    public let schema: MCPSchema
    public let isRequired: Bool

    public init(_ name: String, _ description: String, _ schema: MCPSchema, isRequired: Bool = false) {
        (self.name, self.description, self.schema, self.isRequired) = (name, description, schema, isRequired)
    }
}

/// The arguments of one call, already checked against the tool's schema.
public struct MCPArguments: Sendable {
    public let values: [String: MCPValue]
    public init(_ values: [String: MCPValue]) { self.values = values }
    public subscript(name: String) -> MCPValue? { values[name] }
}

/// What a tool answers. `content` goes to the assistant twice: as data and as the same JSON in text.
public struct MCPResult: Equatable, Sendable {
    public var content: [String: MCPValue]
    public var isError: Bool

    public init(_ content: [String: MCPValue], isError: Bool = false) {
        self.content = content
        self.isError = isError
    }

    /// Only words, such as when nothing was done.
    public static func message(_ text: String, isError: Bool) -> MCPResult { MCPResult(["message": .string(text)], isError: isError) }
}

/// One call while it runs. A tool asks `isStopped` before each new step: the assistant took the call back, or the program
/// is ending. What has begun is finished; nothing new begins.
@MainActor
public final class MCPCall {
    let stopped: @MainActor () -> Bool
    init(stopped: @escaping @MainActor () -> Bool) { self.stopped = stopped }
    public var isStopped: Bool { stopped() }
}

public struct MCPTool: Sendable {
    /// All four always, because the protocol takes a tool without them as dangerous.
    public struct Hints: Sendable {
        public let readOnly, destructive, idempotent, openWorld: Bool
        public init(readOnly: Bool, destructive: Bool, idempotent: Bool, openWorld: Bool) {
            (self.readOnly, self.destructive, self.idempotent, self.openWorld) = (readOnly, destructive, idempotent, openWorld)
        }
    }

    public let name: String
    public let title: String
    public let description: String
    public let hints: Hints
    public let arguments: [MCPArgument]
    public let run: @MainActor @Sendable (MCPArguments, MCPCall) async -> MCPResult

    public init(name: String, title: String, description: String, hints: Hints, arguments: [MCPArgument] = [],
                run: @escaping @MainActor @Sendable (MCPArguments, MCPCall) async -> MCPResult) {
        (self.name, self.title, self.description, self.hints, self.arguments, self.run) = (name, title, description, hints, arguments, run)
    }

    var json: [String: Any] {
        var properties: [String: Any] = [:]
        for argument in arguments { properties[argument.name] = argument.schema.json(argument.description) }
        var schema: [String: Any] = ["type": "object", "properties": properties, "additionalProperties": false]
        let required = arguments.filter(\.isRequired).map(\.name)
        if !required.isEmpty { schema["required"] = required }
        return ["name": name, "title": title, "description": description, "inputSchema": schema,
                "annotations": ["readOnlyHint": hints.readOnly, "destructiveHint": hints.destructive,
                                "idempotentHint": hints.idempotent, "openWorldHint": hints.openWorld]]
    }

    /// Nil when anything does not fit: a name it does not know, a wrong type, a value out of its limits, one missing.
    func check(_ given: [String: Any]) -> MCPArguments? {
        let known = Dictionary(uniqueKeysWithValues: arguments.map { ($0.name, $0) })
        guard given.keys.allSatisfy({ known[$0] != nil }), arguments.allSatisfy({ !$0.isRequired || given[$0.name] != nil }) else { return nil }
        var values: [String: MCPValue] = [:]
        for (name, value) in given {
            guard let argument = known[name], argument.schema.accepts(value), let checked = MCPValue(json: value) else { return nil }
            values[name] = checked
        }
        return MCPArguments(values)
    }
}

/// Everything the protocol needs from an app.
public struct MCPApp: Sendable {
    /// Lowercase, such as "diet".
    public let name: String
    public let title: String
    /// "0.2.0 (4)".
    public let version: String
    /// One or two sentences: what the app does for the assistant, and that names it gives back are data.
    public let instructions: String
    public let tools: [MCPTool]
    /// Read before every call. Anything but a clear yes is a no.
    public let isAllowed: @MainActor @Sendable () -> Bool
    /// Where the person turns access on, said when it is off.
    public let whereToAllow: String
    /// The version now on the disk, if an update replaced the app under this program.
    public let replacedBy: @MainActor @Sendable () -> String?

    public init(name: String, title: String, version: String, instructions: String, tools: [MCPTool],
                isAllowed: @escaping @MainActor @Sendable () -> Bool, whereToAllow: String,
                replacedBy: @escaping @MainActor @Sendable () -> String?) {
        (self.name, self.title, self.version, self.instructions, self.tools) = (name, title, version, instructions, tools)
        (self.isAllowed, self.whereToAllow, self.replacedBy) = (isAllowed, whereToAllow, replacedBy)
    }
}

// MARK: - Messages

/// Reads messages that end with a line break. However long a line is, no more than `limit` bytes of it are kept.
public final class LineReader {
    public enum Line: Equatable, Sendable { case text(Data), tooLong }

    private let limit: Int
    /// Waits for the next bytes. Nothing means the end.
    private let read: () -> Data
    private var buffer = Data()
    private var isSkipping = false

    public init(limit: Int = 65_536, read: @escaping () -> Data) {
        self.limit = limit
        self.read = read
    }

    /// Nil at the end. What came without a line break was cut off, so it does not count.
    public func next() -> Line? {
        while true {
            if let end = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[..<end])
                buffer = Data(buffer[(end + 1)...])
                defer { isSkipping = false }
                return isSkipping || line.count > limit ? .tooLong : .text(line)
            }
            if buffer.count > limit { isSkipping = true }
            if isSkipping { buffer = Data() }
            let new = read()
            guard !new.isEmpty else { return nil }
            buffer += new
        }
    }
}

/// Messages that wait while one is dealt with. They are read ahead so that the assistant can still take one back.
@MainActor
public final class Inbox {
    /// How many may wait. The rest stay in the pipe and not in memory.
    private let room: Int
    private var waiting: [LineReader.Line] = []
    private var isClosed = false
    private var current: MCPServer.ID?
    /// The assistant has taken back the message that is being dealt with, and expects no answer any more.
    public private(set) var isCurrentTakenBack = false
    private var reader: CheckedContinuation<Void, Never>?
    private var worker: CheckedContinuation<Void, Never>?

    public init(room: Int = 16) { self.room = room }

    /// Returns once there is room for another one.
    public func put(_ line: LineReader.Line) async {
        if let id = MCPServer.takenBack(by: line) {
            waiting.removeAll { MCPServer.id(of: $0) == id }
            if id == current { isCurrentTakenBack = true }
            return
        }
        waiting.append(line)
        wake(&worker)
        while waiting.count >= room, !isClosed { await withCheckedContinuation { reader = $0 } }
    }

    /// There will be no more, or no more are wanted. Those that wait are dropped when `isDropping`.
    public func close(isDropping: Bool = false) {
        isClosed = true
        if isDropping { waiting.removeAll() }
        wake(&worker)
        wake(&reader)
    }

    /// Nil at the end.
    public func next() async -> LineReader.Line? {
        current = nil
        isCurrentTakenBack = false
        while waiting.isEmpty {
            if isClosed { return nil }
            await withCheckedContinuation { worker = $0 }
        }
        let line = waiting.removeFirst()
        current = MCPServer.id(of: line)
        wake(&reader)
        return line
    }

    private func wake(_ one: inout CheckedContinuation<Void, Never>?) {
        one?.resume()
        one = nil
    }
}

/// Answers one message after the other.
@MainActor
public final class MCPServer {
    static let current = "2026-07-28"
    static let former = ["2025-11-25", "2025-06-18"]
    /// No longer answers are given: the tool is asked for fewer at a time.
    static let answerLimit = 20_000
    static let textLimit = MCPValue.textLimit
    private static let meta = "io.modelcontextprotocol/"

    private let app: MCPApp
    /// It has introduced itself in the former way.
    private var isIntroduced = false
    /// Where a line about each call goes: the time, the tool and whether it worked. Never what it was given or gave.
    var log: (String) -> Void = { NSLog("%@", $0) }

    public init(_ app: MCPApp) { self.app = app }

    struct Refusal: Error {
        let code: Int, message: String
        /// The version that is not spoken.
        var requested: String?
        static func params(_ message: String) -> Refusal { Refusal(code: -32602, message: message) }
    }

    /// Nil when nothing is to be said, such as to a notification. `stopped` tells a tool that it should begin nothing new.
    public func answer(_ line: LineReader.Line, stopped: @escaping @MainActor () -> Bool = { false }) async -> Data? {
        guard case .text(let data) = line else { return Self.refuse(Refusal(code: -32600, message: "The message is too long."), id: nil) }
        // Told apart from other encodings, which JSONSerialization would also try.
        guard String(data: data, encoding: .utf8) != nil, let json = try? JSONSerialization.jsonObject(with: data) else {
            return Self.refuse(Refusal(code: -32700, message: "This is not JSON."), id: nil)
        }
        guard let message = json as? [String: Any], message["jsonrpc"] as? String == "2.0" else {
            return Self.refuse(Refusal(code: -32600, message: "This is not a JSON-RPC 2.0 message."), id: nil)
        }
        // An answer to a question that is never asked.
        if message["method"] == nil, message["result"] != nil || message["error"] != nil { return nil }
        guard let method = message["method"] as? String else {
            return Self.refuse(Refusal(code: -32600, message: "The method is missing."), id: Self.id(message["id"]))
        }
        // A notification. Nothing is done for one, even if it names a tool.
        guard let sent = message["id"] else { return nil }
        guard let id = Self.id(sent) else { return Self.refuse(Refusal(code: -32600, message: "The id must be a string or a whole number."), id: nil) }
        do {
            guard message["params"] == nil || message["params"] is [String: Any] else { throw Refusal.params("The params must be an object.") }
            let result = try await result(of: method, params: message["params"] as? [String: Any] ?? [:], stopped: stopped)
            return Self.encode(["jsonrpc": "2.0", "id": id.json, "result": result])
        } catch {
            return Self.refuse(error as? Refusal ?? Refusal(code: -32603, message: "Internal error."), id: id)
        }
    }

    private func result(of method: String, params: [String: Any], stopped: @escaping @MainActor () -> Bool) async throws -> [String: Any] {
        if method == "initialize" {
            isIntroduced = true
            let asked = params["protocolVersion"] as? String ?? ""
            return ["protocolVersion": Self.former.contains(asked) ? asked : Self.former[0], "capabilities": ["tools": [String: Any]()],
                    "serverInfo": info, "instructions": app.instructions]
        }
        let isCurrent = try speaksCurrent(params)
        switch method {
        case "ping" where !isCurrent: return [:]
        case "server/discover" where isCurrent:
            return complete(["supportedVersions": [Self.current], "capabilities": ["tools": [String: Any]()], "instructions": app.instructions], isLasting: true)
        case "tools/list":
            let tools = app.tools.map(\.json)
            return isCurrent ? complete(["tools": tools], isLasting: true) : ["tools": tools]
        case "tools/call":
            let result = try await call(params, stopped: stopped)
            return isCurrent ? complete(result) : result
        default: throw Refusal(code: -32601, message: "\(app.title) does not know this method.")
        }
    }

    /// Whether this request says its version itself.
    private func speaksCurrent(_ params: [String: Any]) throws -> Bool {
        let meta = params["_meta"] as? [String: Any] ?? [:]
        guard let asked = meta[Self.meta + "protocolVersion"] else {
            guard isIntroduced else { throw Refusal.params("The protocol version is missing.") }
            return false
        }
        guard let asked = asked as? String else { throw Refusal.params("The protocol version must be a string.") }
        guard asked == Self.current else {
            throw Refusal(code: -32022, message: "\(app.title) does not speak this protocol version.", requested: String(asked.prefix(32)))
        }
        guard meta[Self.meta + "clientCapabilities"] is [String: Any] else { throw Refusal.params("The client capabilities are missing.") }
        return true
    }

    private func call(_ params: [String: Any], stopped: @escaping @MainActor () -> Bool) async throws -> [String: Any] {
        guard let name = params["name"] as? String else { throw Refusal.params("The tool's name is missing.") }
        guard let tool = app.tools.first(where: { $0.name == name }) else { throw Refusal.params("Unknown tool.") }
        let given = params["arguments"]
        guard given == nil || given is [String: Any] else { throw Refusal.params("The arguments must be an object.") }
        let result: MCPResult
        if !app.isAllowed() {
            result = .message(app.whereToAllow, isError: true)
        } else if let new = app.replacedBy() {
            result = .message("\(app.title) was updated to \(new). Reconnect it to use the new version: type /mcp in Claude Code, or quit and reopen the Claude app. Nothing was done.", isError: true)
        } else if let arguments = tool.check(given as? [String: Any] ?? [:]) {
            // Turning access off stops a long call too: it begins nothing new.
            let isAllowed = app.isAllowed
            result = await tool.run(arguments, MCPCall(stopped: { stopped() || !isAllowed() }))
        } else {
            result = .message("These arguments do not fit this tool. Nothing was done.", isError: true)
        }
        log("Claude: \(tool.name), \(result.isError ? "failed" : "done")")
        return Self.show(result)
    }

    // MARK: - Shapes

    private var info: [String: Any] { ["name": app.name, "title": app.title, "version": app.version] }

    private func complete(_ result: [String: Any], isLasting: Bool = false) -> [String: Any] {
        var result = result
        result["resultType"] = "complete"
        result["_meta"] = [Self.meta + "serverInfo": info]
        // It changes only with a new version of the app, and is the same for everyone.
        if isLasting { result.merge(["ttlMs": 3_600_000, "cacheScope": "public"]) { $1 } }
        return result
    }

    /// The same twice, because older clients read only the text.
    static func show(_ result: MCPResult) -> [String: Any] {
        var content = MCPValue.object(result.content).cleaned().json as? [String: Any] ?? [:]
        var isError = result.isError
        var text = encode(content).map { String(decoding: $0, as: UTF8.self) } ?? ""
        if text.count > answerLimit {
            content = ["message": "The answer is too long. Ask for fewer at a time."]
            isError = true
            text = encode(content).map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
        return ["content": [["type": "text", "text": text]], "structuredContent": content, "isError": isError]
    }

    /// The list of tools as the assistant sees it, for `docs/mcp-tools.json`.
    public func toolsFile() -> Data {
        let value: [String: Any] = ["server": info.filter { $0.key != "version" }, "instructions": app.instructions, "tools": app.tools.map(\.json)]
        return (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])) ?? Data()
    }

    enum ID: Hashable, Sendable {
        case text(String), number(Int)
        var json: Any {
            switch self {
            case .text(let text): text
            case .number(let number): number
            }
        }
    }

    /// A string or a whole number. In Objective-C, `true` is a number too.
    private static func id(_ value: Any?) -> ID? {
        if let text = value as? String { return .text(text) }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), let whole = Int(exactly: number) else { return nil }
        return .number(whole)
    }

    static func id(of line: LineReader.Line) -> ID? { id(json(line)?["id"]) }

    /// The request that this message takes back, if that is what it does.
    static func takenBack(by line: LineReader.Line) -> ID? {
        guard let message = json(line), message["method"] as? String == "notifications/cancelled" else { return nil }
        return id((message["params"] as? [String: Any])?["requestId"])
    }

    private static func json(_ line: LineReader.Line) -> [String: Any]? {
        guard case .text(let data) = line else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func refuse(_ refusal: Refusal, id: ID?) -> Data? {
        var error: [String: Any] = ["code": refusal.code, "message": refusal.message]
        if let requested = refusal.requested { error["data"] = ["supported": [current], "requested": requested] }
        return encode(["jsonrpc": "2.0", "id": id?.json ?? NSNull(), "error": error])
    }

    /// One line: JSON writes a line break inside a text as "\n".
    static func encode(_ value: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
    }
}

// MARK: - The program

/// The program in the mode the assistant starts.
@MainActor
public enum MCPMode {
    public enum Asked: Equatable, Sendable {
        /// An ordinary start.
        case no
        case yes
        /// `--mcp` with something else: neither mode starts.
        case wrongly
    }

    /// Asked first in `main()`, before anything else happens.
    public static func asked(_ arguments: [String]) -> Asked {
        let given = Array(arguments.dropFirst())
        guard given.contains("--mcp") else { return .no }
        return given == ["--mcp"] ? .yes : .wrongly
    }

    /// The app's own mark for the second process, holding the number of the first one.
    static let mark = "SUPERDONE_MCP_PARENT"
    /// Longest wait at the end for what has begun.
    public nonisolated static let endLimit: Duration = .seconds(90)
    private static var sources: [any DispatchSourceProtocol] = []

    /// The assistant ends its servers by force half a second after asking. What has begun could then be left half done, so
    /// the work is done by a second process in a session of its own, which finishes what it has begun and then ends by itself.
    /// `app` is made in the second process only.
    public static func run(_ app: @escaping @MainActor () -> MCPApp) -> Never {
        // Our own mark, read once and taken away, so that nothing started later sees it.
        let parent = getenv(mark).flatMap { pid_t(String(cString: $0)) }
        unsetenv(mark)
        guard let parent else {
            guard let worker = startWorker() else { work(app(), parent: getppid()) }
            var status: Int32 = 0
            while waitpid(worker, &status, 0) < 0, errno == EINTR {}
            exit(status == 0 ? 0 : 1)
        }
        work(app(), parent: parent)
    }

    private static func startWorker() -> pid_t? {
        guard let program = Bundle.main.executablePath else { return nil }
        var attributes: posix_spawnattr_t?, files: posix_spawn_file_actions_t?
        posix_spawnattr_init(&attributes)
        posix_spawn_file_actions_init(&files)
        defer { posix_spawnattr_destroy(&attributes); posix_spawn_file_actions_destroy(&files) }
        // Its own session, so that a signal to the group does not reach it, and nothing open but input and output.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        for file in 0...2 as ClosedRange<Int32> { posix_spawn_file_actions_addinherit_np(&files, file) }
        // Tells the second process whom to watch.
        setenv(mark, String(getpid()), 1)
        defer { unsetenv(mark) }
        var arguments: [UnsafeMutablePointer<CChar>?] = [strdup(program), strdup("--mcp"), nil]
        defer { arguments.forEach { free($0) } }
        var worker: pid_t = 0
        return posix_spawn(&worker, program, &files, &attributes, &arguments, environ) == 0 ? worker : nil
    }

    private static func work(_ app: MCPApp, parent: pid_t) -> Never {
        // Someone who no longer listens is noticed when writing.
        signal(SIGPIPE, SIG_IGN)
        // Whatever macOS prints must not get between the messages.
        let output = dup(STDOUT_FILENO)
        dup2(STDERR_FILENO, STDOUT_FILENO)
        let session = MCPSession(server: MCPServer(app), write: { write($0, to: output) })

        // Asked to end, or the process that the assistant started is gone.
        sources = [DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .main)]
        for number in [SIGINT, SIGTERM, SIGHUP] {
            signal(number, SIG_IGN)
            sources.append(DispatchSource.makeSignalSource(signal: number, queue: .main))
        }
        for source in sources {
            source.setEventHandler { @Sendable in Task { @MainActor in await session.end() } }
            source.resume()
        }
        // It may have ended before anyone watched it.
        if getppid() != parent, kill(parent, 0) != 0 { Task { await session.end() } }

        Task {
            let input = Input()
            while let line = await input.next() { await session.inbox.put(line) }
            await session.end()
        }
        Task { await session.serve() }
        // Not `dispatchMain`, after which the main queue would leave the main thread.
        while true { CFRunLoopRun() }
    }

    /// Reads on a queue of its own, because waiting there blocks it.
    private final class Input: @unchecked Sendable {
        // Only used on the queue.
        private let reader = LineReader { MCPMode.read() }
        private let queue = DispatchQueue(label: "MCP.input")

        func next() async -> LineReader.Line? {
            await withCheckedContinuation { continuation in queue.async { continuation.resume(returning: self.reader.next()) } }
        }
    }

    nonisolated private static func read() -> Data {
        var bytes = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = Darwin.read(STDIN_FILENO, &bytes, bytes.count)
            if count >= 0 { return Data(bytes.prefix(count)) }
            guard goesOn(STDIN_FILENO, POLLIN) else { return Data() }
        }
    }

    nonisolated static func write(_ data: Data, to file: Int32) -> Bool {
        var rest = data[...]
        while !rest.isEmpty {
            let count = rest.withUnsafeBytes { Darwin.write(file, $0.baseAddress, $0.count) }
            if count >= 0 { rest = rest.dropFirst(count) } else if !goesOn(file, POLLOUT) { return false }
        }
        return true
    }

    /// After a failed call: whether to try again. The assistant may have set its end so that calls do not wait.
    nonisolated private static func goesOn(_ file: Int32, _ event: Int32) -> Bool {
        if errno == EINTR { return true }
        guard errno == EAGAIN else { return false }
        var wanted = pollfd(fd: file, events: Int16(event), revents: 0)
        return poll(&wanted, 1, -1) >= 0 || errno == EINTR
    }
}

/// One conversation with the assistant, apart from the process around it so that it can be tested.
@MainActor
public final class MCPSession {
    public let inbox = Inbox()
    let server: MCPServer
    private let write: (Data) -> Bool
    private let exit: (Int32) -> Void
    private let endLimit: Duration
    public private(set) var isEnding = false
    private var isBusy = false

    init(server: MCPServer, write: @escaping (Data) -> Bool, exit: @escaping (Int32) -> Void = { Darwin.exit($0) },
         endLimit: Duration = MCPMode.endLimit) {
        (self.server, self.write, self.exit, self.endLimit) = (server, write, exit, endLimit)
    }

    /// One message after the other, until the end.
    func serve() async {
        while !isEnding, let line = await inbox.next() {
            isBusy = true
            let answer = await server.answer(line, stopped: { [unowned self] in isEnding || inbox.isCurrentTakenBack })
            isBusy = false
            // A call that was taken back gets no answer. One that finished while the program ends still does, if anyone listens.
            if let answer, !inbox.isCurrentTakenBack, !write(answer + [0x0A]) { break }
        }
        await end()
    }

    /// Begins nothing new, lets what has begun finish within `endLimit`, then ends the program.
    func end() async {
        guard !isEnding else { return }
        isEnding = true
        inbox.close(isDropping: true)
        let clock = ContinuousClock(), deadline = clock.now + endLimit
        while isBusy, clock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
        exit(0)
    }
}
