import AppKit
import FreeportCore
import ServiceManagement
import SystemConfiguration

struct PairRequest: Equatable { let transfer: UUID; let name: String }
struct PINShown: Equatable { let transfer: UUID; let name: String; let pin: String }
struct PINAsked: Equatable { let id = UUID(); let peerID: String; let name: String; let isRetry: Bool }

@MainActor
final class AppModel: ObservableObject {
    @Published private var peers: [Peer] = []
    @Published private var transfers: [Transfer] = []
    @Published private(set) var pairRequest: PairRequest?
    @Published private(set) var pinShown: PINShown?
    @Published private(set) var pinAsked: PINAsked?
    /// Dropped on the menu bar icon while there are several Macs to choose from.
    @Published private(set) var waiting: [URL] = []
    @Published var message: String?
    /// macOS does not let Freeport use the local network.
    @Published private(set) var isNetworkDenied = false
    /// Why Freeport cannot work at all.
    @Published private(set) var problem: String?
    @Published private(set) var updateNote: String?
    /// On from the first start. After that it shows what macOS says, because it can also be turned off in System Settings.
    @Published var autoLaunch = true {
        didSet { if autoLaunch != oldValue { chooseAutoLaunch() } }
    }
    /// Install new versions by itself. Turning it on checks at once.
    @Published var autoUpdate: Bool {
        didSet {
            Self.choices.autoUpdate = autoUpdate
            if autoUpdate, !oldValue { Task { await updater.check() } }
        }
    }

    /// Claude may send files to the paired Macs and see them and the history of transfers. Only this switch allows it.
    var claudeAccess: Bool {
        get { letsClaudeIn }
        set {
            guard let access = claude.access else { return message = "Claude access needs this Mac's key. \(problem ?? "")" }
            do {
                try access.set(newValue)
            } catch { message = error.localizedDescription }
            // What is really written, also when that failed.
            letsClaudeIn = access.isOn
            // Access alone does nothing yet: Claude does not know of Freeport until the person connects it.
            offersClaudeHelp = newValue && letsClaudeIn
            claude.accessChanged()
        }
    }
    @Published private var letsClaudeIn = false
    /// The window says how to connect Claude, from turning access on until the help is opened or access is turned off.
    /// Also after Freeport starts again.
    @Published private(set) var offersClaudeHelp = UserDefaults.standard.bool(forKey: "offersClaudeHelp") {
        didSet { UserDefaults.standard.set(offersClaudeHelp ? true : nil, forKey: "offersClaudeHelp") }
    }

    func openClaudeHelp() {
        offersClaudeHelp = false
        NSWorkspace.shared.open(Program.claudeHelp)
    }
    private let claude = ClaudeDesk(dataFolder: AppModel.dataFolder)

    /// Opens the window for something the person at this Mac has started. Typing goes there.
    var onNeedsWindow: () -> Void = {}
    /// Opens it for a question from another Mac: typing stays where it was.
    var onQuestion: () -> Void = {}
    var close: () -> Void = {}
    @Published var isWindowOpen = false {
        didSet {
            lastUsed = .now
            readLoginItem()
            if isWindowOpen, letsClaudeIn != claude.isOn { letsClaudeIn = claude.isOn }
            if isWindowOpen, isOnReadOnlyVolume, message == nil, problem == nil { message = "Move \(Program.name) to Applications." }
            if !isWindowOpen { isRecording = false }
        }
    }
    private var lastUsed = ContinuousClock.now
    /// When Claude last asked for an update.
    private var lastAskedUpdate: ContinuousClock.Instant?
    /// A window for choosing files or a folder is open.
    private var isChoosing = false
    /// Files are held over a Mac.
    var isHolding = false { didSet { touch() } }
    private let loginItem = MainAppLogin()
    private let isOnReadOnlyVolume = AutoLaunch.isOnReadOnlyVolume(Bundle.main.bundleURL)

    /// Opens and closes the window from any app; nil when turned off.
    @Published private(set) var shortcut: Shortcut?
    /// The next keys pressed become the shortcut.
    @Published var isRecording = false {
        didSet { if isRecording != oldValue { listen() } }
    }
    let listener = ShortcutListener()

    private var store: DeviceStore?
    private var node: Node?
    private var answer: CheckedContinuation<String?, Never>?
    private let updater: Updater
    private nonisolated static let identifier = Bundle.main.bundleIdentifier ?? Program.identifier
    /// The key and the paired Macs are kept under this name.
    private nonisolated static let dataFolder = URL.applicationSupportDirectory.appending(path: identifier)
    /// Catapult had two identifiers. The first one kept the list in a folder with its name.
    static let formerIdentifiers = Program.isFormer ? [Program.formerIdentifiers[1]] : Program.formerIdentifiers
    private let former = FormerName(settings: UserDefaults.standard, places: AppModel.formerIdentifiers.map {
        let folder = $0 == Program.formerIdentifiers[1] ? "Catapult" : $0
        return .init(identifier: $0, settings: UserDefaults.standard.persistentDomain(forName: $0) ?? [:], folder: .applicationSupportDirectory.appending(path: folder))
    }, folder: AppModel.dataFolder, receivedFiles: Program.isFormer ? nil : ReceivedFolder.former)
    private nonisolated static func info(_ key: String) -> String { Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "" }

    init() {
        former.takeSettings()
        autoUpdate = Self.choices.autoUpdate
        shortcut = Self.choices.shortcut(standard: .standard)
        updater = Updater(app: .main, repository: Self.info("FreeportUpdateRepository"), team: Self.info("FreeportTeam"), quit: { NSApp.terminate(nil) })
    }

    /// - Returns: false if this is a Catapult that has just been followed by Freeport, and has to quit.
    func start(isQuiet: Bool) async -> Bool {
        AutoLaunch.atStart(UserDefaults.standard, former: former, isOnReadOnlyVolume: isOnReadOnlyVolume) { step in
            switch step {
            case .turnOn: updateLoginItem()   // `autoLaunch` is on until the login item has been read.
            case .leave: readLoginItem()
            case .leaveAndTell:
                readLoginItem()
                tellOnce("Turn on Auto-launch to receive files after a restart.")
            }
        }
        let store = readData()
        if store != nil, let handover = handover(isQuiet: isQuiet) {
            if await handover.run() { return false }
            readLoginItem()
        }
        updater.onNote = { [weak self] in self?.updateNote = $0 }
        updater.start(isEnabled: { [weak self] in self?.autoUpdate ?? false },
                      canRestart: { [weak self] in self?.isUnused ?? false })
        listen()
        ReceivedFolder.closeOnce(UserDefaults.standard)
        if let store { connect(with: store) }
        startClaude()
        return true
    }

    private func startClaude() {
        // The former app only hands over to Freeport.
        guard !Program.isFormer else { return }
        claude.world = { [weak self] in ClaudeDesk.World(paired: self?.store?.paired ?? [], peers: self?.peers ?? []) }
        claude.send = { [weak self] list, peer, mayStart in
            guard let node = self?.node else { return nil }
            return await node.send(list, to: peer, mayPair: false, mayStart: mayStart)
        }
        claude.cancel = { [weak self] transfer in await self?.node?.cancel(transfer) }
        claude.onProblem = { [weak self] in self?.message = $0 }
        claude.start()
        letsClaudeIn = claude.isOn
        // Claude asked for an update. Without content, so nobody can make it install anything but a signed release.
        DistributedNotificationCenter.default().addObserver(forName: ClaudeMode.updateNow, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // GitHub is asked at most once a minute, however often this comes.
                guard let self, self.claude.isOn, self.lastAskedUpdate.map({ .now - $0 >= .seconds(60) }) ?? true else { return }
                self.lastAskedUpdate = .now
                Task { await self.updater.check(evenIfOff: true) }
            }
        }
        if !letsClaudeIn { offersClaudeHelp = false }
    }

    func clearHistory() { claude.clearHistory() }

    /// nil in Freeport itself.
    private func handover(isQuiet: Bool) -> Handover? {
        Handover(app: .main, team: Self.info("FreeportTeam"), settings: UserDefaults.standard, stage: {
            let folder = URL.applicationSupportDirectory.appending(path: Program.identifier)
            return .init(settings: UserDefaults.standard.persistentDomain(forName: Program.identifier) ?? [:],
                         hasList: FileManager.default.fileExists(atPath: folder.appending(path: "paired.json").path))
        }, login: loginItem, open: { app in
            let how = NSWorkspace.OpenConfiguration()
            how.activates = false
            how.addsToRecentItems = false
            how.arguments = isQuiet ? [Updater.quietly] : []
            // Freeport reads these as soon as it starts.
            guard UserDefaults.standard.synchronize(), let freeport = try? await NSWorkspace.shared.openApplication(at: app, configuration: how) else { return false }
            // It quits this copy before it does anything else. If it ends by itself instead, this copy is still needed.
            for _ in 0..<50 {
                if freeport.isTerminated { return false }
                try? await Task.sleep(for: .seconds(0.1))
            }
            return true
        })
    }

    /// Reads the key and the list. Says in the window why, if that is not possible.
    private func readData() -> DeviceStore? {
        do {
            try former.takeList()
            let store = try DeviceStore(folder: Self.dataFolder, keychainService: Self.identifier, settings: UserDefaults.standard,
                                        replacesUnreadableKey: former.isDue)
            if store.wasDamaged { tellOnce("Pair your Macs again: the list of paired Macs was damaged.") }
            if store.hasNewKey, !store.paired.isEmpty { tellOnce("Pair your Macs again: this Mac has a new key.") }
            leaveFormerName()
            return store
        } catch {
            problem = "\(error.localizedDescription) Quit \(Program.name) and open it again."
            return nil
        }
    }

    /// Starts receiving and looking for other Macs.
    private func connect(with store: DeviceStore) {
        let old = node
        peers = []
        if let notice = UserDefaults.standard.string(forKey: "notice") {
            // Auto-launch or the shortcut may have something to say already.
            if message?.contains(notice) != true { message = [message, notice].compactMap { $0 }.joined(separator: " ") }
        }
        let name = SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac"
        let node = Node(store: store, name: name, folder: { Self.folder }, askPIN: { [weak self] peer, attempt in
            await self?.askPIN(peer, isRetry: attempt > 1)
        })
        self.store = store
        self.node = node
        // Made with this Mac's key: a new key turns access off.
        claude.access = ClaudeAccess(store: store, settings: UserDefaults.standard, service: Self.identifier)
        letsClaudeIn = claude.isOn
        Task {
            // Both at once would be two Macs of the same name on the network.
            await old?.stop()
            await node.start()
        }
        Task { [weak self] in for await event in node.events { self?.handle(event) } }
        Task { [weak self] in for await found in node.discovery { self?.handle(found) } }
    }

    private func leaveFormerName() {
        guard former.isDue else { return }
        if !Program.isFormer { tellOnce("Catapult is now called Freeport.") }
        tellOnce("If macOS asks, allow the local network again, so that \(Program.name) finds your Macs.")
        // Still needed then: the first start from Applications asks it about Auto-launch.
        guard !isOnReadOnlyVolume else { return }
        former.finish {
            // What has been taken over must be on the disk first.
            guard UserDefaults.standard.synchronize() else { return }
            for identifier in Self.formerIdentifiers {
                UserDefaults.standard.removePersistentDomain(forName: identifier)
                // Also when this Mac has a new key: other Macs still trust the old one, and nobody needs it any more.
                MacKey.remove(service: identifier)
                for folder in ["Caches", "HTTPStorages"] {
                    // Made by macOS for every app. Usually empty, and of no use now.
                    try? FileManager.default.removeItem(at: .libraryDirectory.appending(path: folder).appending(path: identifier))
                }
            }
            if !Program.isFormer { FormerName.discardApp(nextTo: Bundle.main.bundleURL, team: Self.info("FreeportTeam")) }
        }
    }

    /// Shown until the window has been open once, also after a restart.
    private func tellOnce(_ text: String) {
        let told = UserDefaults.standard.string(forKey: "notice")
        guard told?.contains(text) != true else { return }
        UserDefaults.standard.set([told, text].compactMap { $0 }.joined(separator: " "), forKey: "notice")
    }

    // MARK: - What the window shows

    var rows: [Row] {
        var known = peers.map { (id: $0.id, name: $0.name) }
        for transfer in transfers where !known.contains(where: { $0.id == transfer.peerID }) { known.append((transfer.peerID, transfer.peerName)) }
        return known.map { mac in
            Row(id: mac.id, name: mac.name, isPaired: store?.isPaired(mac.id) ?? false, transfers: transfers.filter { $0.peerID == mac.id })
        }
    }

    /// Everything that VoiceOver should tell once. Without percentages, which would never end.
    var news: [String] {
        let question = pairRequest.map { "\($0.name) wants to send you files" }
        let shown = pinShown.map { "Type this PIN on \($0.name): \($0.pin.map(String.init).joined(separator: " "))" }
        let asked = pinAsked.map { $0.isRetry ? "Wrong PIN. Try again." : "Type the PIN from \($0.name)" }
        let denied = isNetworkDenied && peers.isEmpty ? "No access to the network. Turn on \(Program.name) in System Settings → Privacy & Security → Local Network." : nil
        return [question, shown, asked, problem, denied, message].compactMap { $0 } + peers.map { "\($0.name) is nearby" }
            + rows.compactMap { row in row.news.map { "\(row.name): \($0)" } }
    }

    var hasPeers: Bool { !peers.isEmpty }
    /// The window may stay open all day, so an update waits only until it has not been used for a while.
    private var isUnused: Bool { !isBusy && !isRecording && !isChoosing && !isHolding && (!isWindowOpen || .now - lastUsed > .seconds(300)) }
    /// Something was done in the window.
    func touch() { lastUsed = .now }
    var isBusy: Bool { transfers.contains(where: \.isActive) }
    var isMoving: Bool { transfers.contains { $0.state == .moving } }

    /// What is finished has been seen once the window closes.
    func windowClosed() {
        isWindowOpen = false
        transfers.removeAll { !$0.isActive }
        waiting = []
        message = nil
        isHolding = false
        UserDefaults.standard.removeObject(forKey: "notice")
    }

    // MARK: - Sending

    func send(_ urls: [URL], to id: String) {
        guard let node, let peer = peers.first(where: { $0.id == id }) else { return message = "That Mac is not nearby any more." }
        lastUsed = .now
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return }
        message = nil
        waiting = []
        transfers.removeAll { $0.peerID == id && !$0.isActive }
        Task { await node.send(files, to: peer) }
    }

    /// Dropped on the menu bar icon. With one Mac around there is nothing to choose.
    func drop(_ urls: [URL]) {
        if peers.count == 1 { send(urls, to: peers[0].id) } else { waiting = urls }
    }

    func choose(_ row: Row) {
        if !waiting.isEmpty { return send(waiting, to: row.id) }
        let panel = NSOpenPanel()
        panel.message = "Send to \(row.name)"
        panel.prompt = "Send"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        guard run(panel) else { return }
        send(panel.urls, to: row.id)
        onNeedsWindow()
    }

    /// False if nothing was chosen. Freeport does not update itself meanwhile.
    private func run(_ panel: NSOpenPanel) -> Bool {
        isChoosing = true
        defer {
            isChoosing = false
            touch()
        }
        NSApp.activate(ignoringOtherApps: true)
        return panel.runModal() == .OK
    }

    func cancel(_ row: Row) {
        for transfer in transfers where transfer.peerID == row.id && transfer.isActive {
            Task { await node?.cancel(transfer.id) }
        }
        if pinAsked?.peerID == row.id { enter(nil) }
    }

    func isPaired(_ row: Row) -> Bool { store?.isPaired(row.id) ?? false }

    /// Also those that are not around.
    var paired: [Device] { (store?.paired ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }

    func unpair(_ id: String) {
        Task {
            do { try await node?.unpair(id) } catch { message = "Could not unpair. Try again. \(error.localizedDescription)" }
            objectWillChange.send()
        }
    }

    // MARK: - Shortcut

    /// nil turns it off.
    func use(_ new: Shortcut?) {
        message = nil
        shortcut = new
        Self.choices.setShortcut(new)
        isRecording = false
    }

    private func listen() {
        if !listener.listen(for: isRecording ? nil : shortcut), let shortcut {
            message = "macOS or another app uses \(shortcut.text). Click the keyboard to choose other keys."
        }
    }

    // MARK: - PIN

    /// The answer to a Mac that wants to pair.
    func answer(_ request: PairRequest, allow: Bool) {
        pairRequest = nil
        Task { await node?.answer(request.transfer, allow: allow) }
    }

    private func askPIN(_ peer: Device, isRetry: Bool) async -> String? {
        enter(nil)
        return await withCheckedContinuation {
            answer = $0
            pinAsked = PINAsked(peerID: peer.id, name: peer.name, isRetry: isRetry)
            onNeedsWindow()
        }
    }

    func enter(_ pin: String?) {
        pinAsked = nil
        answer?.resume(returning: pin)
        answer = nil
    }

    // MARK: - Received files

    private nonisolated static var choices: Choices { Choices(UserDefaults.standard) }
    nonisolated static var folder: URL { choices.folder }

    func openFolder() {
        do {
            try ReceivedFolder.make(Self.folder)
            guard NSWorkspace.shared.open(Self.folder) else { throw FreeportError.noFolder }
        } catch { message = "\(error.localizedDescription) Click ⋯ at the top to choose another one." }
    }

    func changeFolder() {
        let panel = NSOpenPanel()
        panel.message = "Choose where received files go"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if run(panel), let url = panel.url { Self.choices.folder = url }
    }

    func reveal(_ urls: [URL]) { NSWorkspace.shared.activateFileViewerSelecting(urls) }

    // MARK: - News from the network

    private func handle(_ found: Node.Discovery) {
        switch found {
        case .peers(let new):
            peers = new
            isNetworkDenied = false
        case .notAllowed: isNetworkDenied = true
        case .twin:
            // With a transfer under way, the new key is made at the next start.
            if MacKey.replaceAfterMove(UserDefaults.standard), !isBusy, let store = readData() { connect(with: store) }
        }
    }

    private func handle(_ event: TransferEvent) {
        lastUsed = .now
        claude.handle(event)
        if pinShown?.transfer == event.transfer { pinShown = nil }
        if pairRequest?.transfer == event.transfer { pairRequest = nil }
        var transfer = transfers.first { $0.id == event.transfer }
            ?? Transfer(id: event.transfer, peerID: event.peerID, peerName: event.peerName, isIncoming: event.isIncoming)
        switch event.step {
        case .showPIN(let pin):
            pinShown = PINShown(transfer: event.transfer, name: event.peerName, pin: pin)
            onNeedsWindow()
        case .wantsToPair:
            pairRequest = PairRequest(transfer: event.transfer, name: event.peerName)
            onQuestion()
        case .connecting: break   // as it begins
        case .waiting: transfer.state = .waiting
        case .paired: break
        case .leftOut(let links): transfer.leftOut = links
        case .started(let title, _, let bytes):
            transfer.title = title
            transfer.total = bytes
            transfer.state = .moving
        case .progress(let bytes): transfer.moved = bytes
        case .finished(let urls):
            transfer.state = .done
            transfer.received = urls
            if event.isIncoming { NSSound(named: "Glass")?.play() } else {
                // Seen by then, and the Mac is ready for the next files.
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(6))
                    self?.transfers.removeAll { $0.id == event.transfer }
                }
            }
        case .failed(.cancelled):
            transfers.removeAll { $0.id == event.transfer }
            return
        case .failed(let error): transfer.state = .failed(error.localizedDescription)
        }
        if !event.isIncoming, !transfer.isActive || transfer.state == .moving, pinAsked?.peerID == event.peerID { enter(nil) }
        transfers.removeAll { $0.id == event.transfer || ($0.peerID == event.peerID && !$0.isActive) }
        transfers.append(transfer)
    }

    private func readLoginItem() {
        let isOn = loginItem.state == .on
        if autoLaunch != isOn { autoLaunch = isOn }
    }

    /// The user turned it on or off. Nothing to do if the icon only follows macOS.
    private func chooseAutoLaunch() {
        guard autoLaunch != (loginItem.state == .on) else { return }
        AutoLaunch.remember(autoLaunch, in: UserDefaults.standard, isOnReadOnlyVolume: isOnReadOnlyVolume)
        updateLoginItem()
    }

    /// Makes macOS do what the icon says, and then the icon say what is true.
    private func updateLoginItem() {
        message = AutoLaunch.set(autoLaunch, loginItem)
        // After this change is done, so that the window notices the second one.
        if message != nil { Task { readLoginItem() } }
    }
}

/// macOS keeps the login item itself, so nothing is written to LaunchAgents.
private struct MainAppLogin: LoginItem {
    var state: LoginItemState {
        switch SMAppService.mainApp.status {
        case .enabled: .on
        case .requiresApproval: .needsApproval
        default: .off
        }
    }
    func turnOn() throws { try SMAppService.mainApp.register() }
    func turnOff() throws { try SMAppService.mainApp.unregister() }
}
