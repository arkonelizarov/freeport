import Foundation
import FreeportCore
import notify

/// Does what Claude asks through Freeport --mcp. Checks the permission itself before every request and once more right
/// before files go, and keeps the history of transfers while Claude access is on.
@MainActor
final class ClaudeDesk {
    /// What the app knows at the moment.
    struct World {
        var paired: [Device]
        var peers: [Peer]
    }

    var access: ClaudeAccess?
    var world: () -> World = { World(paired: [], peers: []) }
    /// Starts sending; nil if Freeport cannot send now.
    var send: (_ list: @escaping @Sendable () throws -> Outbox, _ peer: Peer, _ mayStart: @escaping @Sendable () async throws -> Void) async -> UUID? = { _, _, _ in nil }
    /// Stops a transfer.
    var cancel: (UUID) async -> Void = { _ in }
    /// Something Claude did that the person should know about.
    var onProblem: (String) -> Void = { _ in }

    private let desk: RequestDesk?
    private let history: TransferHistory
    /// One transfer for Claude at a time.
    private var current: (taken: RequestDesk.Taken, transfer: UUID?, mac: String, answer: ClaudeAnswer, written: ContinuousClock.Instant)?
    /// Access was turned off while Claude's files were on their way.
    private var isStopped = false
    /// What every transfer is, from the moment it starts, for the history.
    private var started: [UUID: (title: String, files: Int, bytes: Int64)] = [:]
    private var token: Int32 = NOTIFY_TOKEN_INVALID
    private var timer: Timer?
    /// While Claude's files are on their way, the answer is written every 2 seconds even when nothing moves, such as
    /// while the other Mac is still being reached. A longer silence tells Freeport --mcp that the app has stopped.
    private var beat: Timer?

    init(dataFolder: URL) {
        desk = RequestDesk(dataFolder: dataFolder)
        history = TransferHistory(folder: dataFolder)
    }

    var isOn: Bool { access?.isOn ?? false }

    /// After the key has been read. Also cleans what an earlier start left behind.
    func start() {
        guard let desk else { return onProblem("Claude access is not available: \(Program.name) could not make its folder for requests.") }
        if isOn {
            for broken in desk.clean() { write(.sent, mac: broken.mac ?? "", name: broken.last.name ?? "", files: broken.last.files ?? 0,
                                               bytes: broken.last.bytes ?? 0, result: .failed, via: .claude) }
        } else { desk.clean(everything: true) }
        if token == NOTIFY_TOKEN_INVALID {
            notify_register_dispatch(ClaudeRequests.requestNote, &token, .main) { [weak self] _ in MainActor.assumeIsolated { self?.process() } }
        }
        // Also after access is turned off, until what was on its way has stopped.
        if beat == nil {
            let beat = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let current = self.current else { return }
                    self.update(current.answer, now: false)
                }
            }
            beat.tolerance = 0.3
            RunLoop.main.add(beat, forMode: .common)
            self.beat = beat
        }
        accessChanged()
    }

    /// The switch in the window changed, or the app starts.
    func accessChanged() {
        timer?.invalidate()
        timer = nil
        if isOn {
            // In case a notification was lost.
            let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.process() } }
            timer.tolerance = 2
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else {
            // Also what is on its way stops. Its folder stays until the answer says so.
            if let transfer = current?.transfer {
                isStopped = true
                Task { await cancel(transfer) }
            }
            desk?.clean(keep: Set([current?.taken.id].compactMap { $0 }), everything: true)
            if !history.clear() { onProblem("Could not clear the history of transfers.") }
        }
        process()
    }

    func clearHistory() {
        if !history.clear() { onProblem("Could not clear the history of transfers.") }
    }

    private func process() {
        guard let desk else { return }
        desk.clean(keep: Set([current?.taken.id].compactMap { $0 }))
        while let taken = desk.next() { handle(taken) }
    }

    // MARK: - Requests

    private func handle(_ taken: RequestDesk.Taken) {
        guard isOn else { return answer(taken, ClaudeAnswer(.accessOff, message: "Claude access is off. Turn it on in \(Program.name)'s window.")) }
        let request = taken.request
        switch request.kind {
        case .listMacs:
            var answer = ClaudeAnswer(.done)
            answer.macs = macs()
            if answer.macs?.isEmpty == true { answer.message = "No Macs are paired yet. Pair them in \(Program.name)'s window." }
            self.answer(taken, answer)
        case .listTransfers:
            let (records, more) = history.recent(min(max(request.limit ?? 20, 1), 50))
            var answer = ClaudeAnswer(.done)
            answer.transfers = records
            answer.more = more
            self.answer(taken, answer)
        case .check:
            switch resolve(request.mac) {
            case .failure(let problem): answer(taken, ClaudeAnswer(.failed, message: problem.text))
            case .success(let found): answer(taken, ClaudeAnswer(.done, message: "\(found.device.name) is on the network."))
            }
        case .send: send(taken)
        }
    }

    private func send(_ taken: RequestDesk.Taken) {
        guard current == nil else {
            return answer(taken, ClaudeAnswer(.failed, message: "\(Program.name) is already sending files for Claude. Try again when that is done."))
        }
        let peer: Peer, mac: String
        switch resolve(taken.request.mac) {
        case .failure(let problem): return answer(taken, ClaudeAnswer(.failed, message: problem.text))
        case .success(let found): (peer, mac) = (found.peer, found.device.name)
        }
        current = (taken, nil, mac, ClaudeAnswer(.sending, message: "Connecting to \(mac)."), .now)
        answer(taken, current!.answer)
        Task { [weak self] in
            guard let self else { return }
            let transfer = await send({ try taken.outbox() }, peer) { [weak self] in
                // Turned off meanwhile: nothing goes. Once files move, they are finished.
                guard await self?.isOn == true else { throw FreeportError.file("Claude access was turned off.") }
            }
            guard current?.taken.id == taken.id else { return }
            if let transfer { current?.transfer = transfer } else { finish(ClaudeAnswer(.failed, message: "\(Program.name) is not connected to the network.")) }
        }
    }

    private enum Problem: Error {
        case unknown(String), twice(String), offline(String)
        var text: String {
            switch self {
            case .unknown(let name): name.isEmpty ? "Say which Mac. Ask for the list of Macs first." : "No paired Mac is called “\(name)”. Ask for the list of Macs."
            case .twice(let name): "Two paired Macs are called “\(name)”. Give one of them another name in System Settings → General → Sharing."
            case .offline(let name): "\(name) is not on the network now. It may be asleep, or \(Program.name) may be closed there."
            }
        }
    }

    /// Exactly one paired Mac of that name, and on the network. Never a guess.
    private func resolve(_ name: String?) -> Result<(device: Device, peer: Peer), Problem> {
        let name = name ?? "", world = world()
        let matches = world.paired.filter { $0.name == name }
        guard !name.isEmpty, let device = matches.first else { return .failure(.unknown(name)) }
        guard matches.count == 1 else { return .failure(.twice(name)) }
        guard let peer = world.peers.first(where: { $0.id == device.id }) else { return .failure(.offline(name)) }
        return .success((device, peer))
    }

    private func macs() -> [ClaudeAnswer.Mac] {
        let world = world()
        let online = Set(world.peers.map(\.id))
        return world.paired.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.map { device in
            ClaudeAnswer.Mac(name: device.name, online: online.contains(device.id),
                             sameName: world.paired.count { $0.name == device.name } > 1 ? true : nil)
        }
    }

    private func answer(_ taken: RequestDesk.Taken, _ answer: ClaudeAnswer) {
        desk?.answer(taken, answer)
    }

    // MARK: - Transfers

    /// Every event of every transfer, for the history and for Claude's answer.
    func handle(_ event: TransferEvent) {
        let isClaude = current?.transfer == event.transfer
        switch event.step {
        case .started(let title, let files, let bytes):
            started[event.transfer] = (title, files, bytes)
            guard isClaude, var answer = current?.answer else { break }
            answer.message = "Sending to \(current!.mac)."
            (answer.name, answer.files, answer.bytes, answer.sentBytes) = (title, files, bytes, 0)
            update(answer, now: true)
        case .progress(let bytes):
            guard isClaude, var answer = current?.answer else { break }
            answer.sentBytes = bytes
            update(answer, now: false)
        case .finished:
            record(event, .done, isClaude: isClaude)
            if isClaude, var answer = current?.answer {
                answer.state = .done
                answer.sentBytes = answer.bytes
                answer.message = "\(current!.mac) has the files."
                finish(answer)
            }
        case .failed(let error):
            record(event, error == .cancelled ? .cancelled : .failed, isClaude: isClaude)
            if isClaude, var answer = current?.answer {
                answer.state = .failed
                answer.message = text(for: error, mac: current!.mac, answer: answer)
                finish(answer)
            }
        default: break
        }
    }

    private func text(for error: FreeportError, mac: String, answer: ClaudeAnswer) -> String {
        let nothingKept = "Nothing was kept on \(mac)."
        switch error {
        case .timedOut where answer.name == nil: return "Could not reach \(mac)."
        case .interrupted, .timedOut:
            guard let bytes = answer.bytes else { return "The connection to \(mac) broke. \(nothingKept)" }
            let size = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
            return "The connection to \(mac) broke after \(size(answer.sentBytes ?? 0)) of \(size(bytes)). \(nothingKept)"
        case .forgotten: return "\(mac) no longer knows this Mac. Pair them again in \(Program.name)'s window."
        case .refused(let reason): return "\(mac) did not take the files: \(reason)"
        case .declined: return "\(mac) did not take the files."
        case .cancelled where isStopped: return "Claude access was turned off in \(Program.name)'s window. \(nothingKept)"
        case .cancelled: return "Cancelled in \(Program.name)'s window. \(nothingKept)"
        default: return error.localizedDescription
        }
    }

    /// Progress is written at most every 2 seconds.
    private func update(_ answer: ClaudeAnswer, now: Bool) {
        guard let current else { return }
        var answer = answer
        self.current?.answer = answer
        guard now || .now - current.written >= .seconds(2) else { return }
        answer.updated = Int64(Date.now.timeIntervalSince1970 * 1000)
        self.current?.written = .now
        self.answer(current.taken, answer)
    }

    private func finish(_ answer: ClaudeAnswer) {
        guard let taken = current?.taken else { return }
        current = nil
        isStopped = false
        var answer = answer
        answer.updated = Int64(Date.now.timeIntervalSince1970 * 1000)
        self.answer(taken, answer)
    }

    private func record(_ event: TransferEvent, _ result: TransferRecord.Result, isClaude: Bool) {
        defer { started[event.transfer] = nil }
        // A transfer that never began, such as a refused pairing, moved nothing.
        guard let what = started[event.transfer] ?? (isClaude ? ("files", 0, 0) : nil) else { return }
        write(event.isIncoming ? .received : .sent, mac: event.peerName, name: what.title, files: what.files, bytes: what.bytes,
              result: result, via: isClaude ? .claude : .window)
    }

    private func write(_ direction: TransferRecord.Direction, mac: String, name: String, files: Int, bytes: Int64,
                       result: TransferRecord.Result, via: TransferRecord.Via) {
        // Kept only while Claude may read it.
        guard isOn else { return }
        do {
            try history.add(TransferRecord(direction: direction, mac: mac, name: name, files: files, bytes: bytes, result: result, via: via))
        } catch { onProblem("Could not write the history of transfers. \(error.localizedDescription)") }
    }
}
