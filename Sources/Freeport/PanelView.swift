import FreeportCore
import SwiftUI

enum FooterItem { case folder, shortcut, claude, launch, update, quit }

struct PanelView: View {
    @ObservedObject var model: AppModel
    /// The footer icon under the pointer.
    @State var hovered: FooterItem?
    /// After a click on the robot, until the pointer leaves it.
    @State private var isClaudeTipHidden = false
    @State var isPointerInside = false
    @FocusState private var isMoreChosen: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).font(.headline).lineLimit(1)
                Spacer()
                more.font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary).padding(.trailing, 14)
                IconButton(icon: "xmark", label: "Close") { model.close() }.font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            }
            content
                .frame(maxWidth: .infinity)
                .frame(height: Self.contentHeight)
                .overlay(alignment: .bottom) {
                    if let message = model.message { MessageLabel(text: message) { model.message = nil } }
                }
            // Above the icons, so that nothing in the window is covered: the window grows by its height.
            if model.offersClaudeHelp && model.claudeAccess { ClaudeHelp { model.openClaudeHelp() } }
            footer
        }
        .padding(14)
        .frame(width: 360)
        .background(Color(nsColor: .windowBackgroundColor))
        .onHover { isPointerInside = $0 }
        .contextMenu { unpair }
    }

    /// Also for a paired Mac that is not around and so has no tile.
    @ViewBuilder private var unpair: some View {
        if !model.paired.isEmpty {
            Menu("Unpair") { ForEach(model.paired, id: \.id) { mac in Button(mac.name) { model.unpair(mac.id) } } }
        }
    }

    /// What a right-click offers, for everyone. Seen with the pointer in the window or when chosen with the keyboard; its
    /// place is always kept.
    private var more: some View {
        Image(systemName: "ellipsis").hidden().overlay {
            Menu {
                Button("Change Folder…") { model.changeFolder() }
                if model.claudeAccess { Button("Clear History") { model.clearHistory() } }
                unpair
            } label: {
                Image(systemName: "ellipsis").opacity(isPointerInside || isMoreChosen ? 1 : 0).frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .focused($isMoreChosen)
            .accessibilityLabel("More")
        }
    }

    /// Always the same, so the window never changes its size.
    private static let contentHeight: CGFloat = 220

    @ViewBuilder private var content: some View {
        if let request = model.pairRequest {
            PairQuestion(request: request) { model.answer(request, allow: $0) }
        } else if let shown = model.pinShown {
            PINLabel(shown: shown)
        } else if let asked = model.pinAsked {
            PINField(asked: asked) { model.enter($0) }.id(asked.id)
        } else if model.rows.isEmpty {
            VStack(spacing: 12) {
                PortalView(state: PortalState(isRunning: model.isWindowOpen)).frame(height: 88).accessibilityHidden(true)
                Text(model.problem ?? (model.isNetworkDenied ? "Turn on \(Program.name) in System Settings → Privacy & Security → Local Network."
                     : "Open \(Program.name) on your other Mac.\nIf macOS asks, allow the local network."))
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { RoundedRectangle(cornerRadius: 14).fill(.primary.opacity(0.04)) }
        } else if model.rows.count > 6 {
            ScrollView { tiles }
        } else {
            tiles
        }
    }

    /// One Mac takes all the space; more share it.
    private var tiles: some View {
        let count = model.rows.count, columns = count == 1 ? 1 : count <= 4 ? 2 : 3, gap: CGFloat = 8
        let height = count <= 2 ? Self.contentHeight : (Self.contentHeight - gap) / 2
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: gap), count: columns), spacing: gap) {
            ForEach(model.rows) { MacTile(model: model, row: $0, isLarge: count <= 2).frame(height: height) }
        }
    }

    private var title: String {
        if model.pairRequest != nil || model.pinShown != nil || model.pinAsked != nil { return "Pair your Macs" }
        if !model.waiting.isEmpty { return "Choose a Mac" }
        if !model.rows.isEmpty { return "Send to" }
        if model.problem != nil { return "\(Program.name) could not start" }
        return model.isNetworkDenied ? "No access to the network" : "Looking for Macs…"
    }

    /// As Apple writes it: the version, and in brackets the build number, which counts every release.
    private var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        return "\(info["CFBundleShortVersionString"] as? String ?? "") (\(info["CFBundleVersion"] as? String ?? ""))"
    }

    private var footer: some View {
        HStack(spacing: 6) {
            FooterButton(icon: .folder) { model.openFolder() }
                .onHover { hover(.folder, $0) }
                .contextMenu { Button("Change Folder…") { model.changeFolder() } }
                .accessibilityLabel(openFolder)
                .accessibilityAction(named: "Change Folder") { model.changeFolder() }
            FooterButton(icon: model.shortcut == nil && !model.isRecording ? .keysOff : .keys, isOn: model.isRecording) { model.isRecording.toggle() }
                .onHover { hover(.shortcut, $0) }
                .accessibilityLabel("Keyboard shortcut")
                .accessibilityValue(model.shortcut?.text ?? "Off")
            Spacer().overlay(alignment: [.folder, .shortcut].contains(hovered) || model.isRecording ? .leading : .trailing) { tip }
            FooterButton(icon: model.claudeAccess ? .claudeOn : .claudeOff, isOn: model.claudeAccess) {
                model.claudeAccess.toggle()
                // Otherwise its tip would cover the strip that now shows how to connect Claude.
                (hovered, isClaudeTipHidden) = (nil, true)
            }
                .onHover { inside in
                    if !inside { isClaudeTipHidden = false }
                    if !isClaudeTipHidden { hover(.claude, inside) }
                }
                .accessibilityLabel("Claude access")
                .accessibilityValue(model.claudeAccess ? "On" : "Off")
                .accessibilityHint("Lets Claude send files to your paired Macs and see your transfers")
            FooterButton(icon: model.autoLaunch ? .launchOn : .launchOff, isOn: model.autoLaunch) { model.autoLaunch.toggle() }
                .onHover { hover(.launch, $0) }
                .accessibilityLabel("Auto-launch")
                .accessibilityValue(model.autoLaunch ? "On" : "Off")
            FooterButton(icon: model.autoUpdate ? .updateOn : .updateOff, isOn: model.autoUpdate) { model.autoUpdate.toggle() }
                .onHover { hover(.update, $0) }
                .accessibilityLabel("Auto-update")
                .accessibilityValue(model.autoUpdate ? "On" : "Off")
                .accessibilityHint([model.updateNote, "Version \(version)"].compactMap { $0 }.joined(separator: ". "))
            FooterButton(icon: .quit) { NSApp.terminate(nil) }
                .onHover { hover(.quit, $0) }
                .accessibilityLabel("Quit \(Program.name)")
        }
        // The space to click is larger than an icon; the icons line up with the window.
        .padding(-5)
    }

    /// Shown at once, unlike the system tooltip, in the free space next to the icons.
    @ViewBuilder private var tip: some View {
        if let tipText {
            Text(tipText)
                .font(.caption)
                // A long one takes two lines, so that it never covers the icons.
                .multilineTextAlignment(.center)
                // A long path keeps one line and loses its middle, so its start and the folder's name stay.
                .lineLimit(isFolderTip ? 1 : nil)
                .truncationMode(.middle)
                // The robot's has two sentences, a line each, and may reach over the icons on the left.
                .fixedSize(horizontal: isClaudeTip, vertical: true)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.12)))
                .shadow(color: .black.opacity(0.18), radius: 4, y: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    /// Where files really land, so it is right after the folder is changed.
    private var openFolder: String { "Open \(ReceivedFolder.shown(AppModel.folder))" }

    private var isFolderTip: Bool { hovered == .folder && !model.isRecording }
    private var isClaudeTip: Bool { hovered == .claude && !model.isRecording && !model.claudeAccess }

    private var tipText: String? {
        if model.isRecording { return "Press new keys · ⌫ turns off" }
        return switch hovered {
        case .folder: openFolder
        case .shortcut: model.shortcut.map { "Open with \($0.text)" } ?? "Shortcut off"
        case .claude: model.claudeAccess ? "Claude access on" : "Turn on Claude access.\nMac and file names go to its AI service."
        case .launch: "Auto-launch \(model.autoLaunch ? "on" : "off")"
        case .update where model.autoUpdate && model.updateNote != nil: model.updateNote
        case .update: "Auto-update \(model.autoUpdate ? "on" : "off"), \(version)"
        case .quit: "Quit"
        case nil: nil
        }
    }

    private func hover(_ icon: FooterItem, _ inside: Bool) {
        if inside { hovered = icon } else if hovered == icon { hovered = nil }
    }
}

/// Takes the space of its picture, but can be clicked in 28 by 28 points around it.
private struct IconButton: View {
    let icon: String, label: String
    let action: () -> Void

    var body: some View {
        Image(systemName: icon).hidden().overlay {
            Button(action: action) { Image(systemName: icon).frame(width: 28, height: 28).contentShape(Rectangle()) }
                .buttonStyle(.plain).fixedSize().accessibilityLabel(label)
        }
    }
}

/// Blue when on, gray otherwise, and darker under the pointer.
private struct FooterButton: View {
    let icon: FooterIcon
    var isOn = false
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) { icon.image.frame(width: 28, height: 28).contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .foregroundStyle(isOn ? Color.accentColor : .primary.opacity(isHovered ? 1 : 0.68))
            .onHover { isHovered = $0 }
    }
}

/// One Mac. Drop files on it, or click it to choose some. They fly through its portal, and it fills up with lime.
private struct MacTile: View {
    @ObservedObject var model: AppModel
    let row: Row
    let isLarge: Bool
    @Environment(\.colorScheme) private var colorScheme
    @State private var isTargeted = false
    @State private var isHovered = false

    var body: some View {
        Button { model.choose(row) } label: {
            VStack(spacing: isLarge ? 8 : 2) {
                PortalView(state: PortalState(isOpen: isTargeted, isActive: row.isActive, progress: row.progress, isDone: row.isDone,
                                              isHovered: isHovered, isRunning: model.isWindowOpen))
                    .frame(height: model.rows.count == 1 ? 105 : isLarge ? 76 : 46)
                    .accessibilityHidden(true)
                VStack(spacing: 2) {
                    Text(row.name).font(isLarge ? .title3.weight(.semibold) : .callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(isLime ? onLime : .primary)
                    Text(isTargeted ? "Let go to send" : row.caption)
                        .font((isLarge ? Font.callout : .caption).monospacedDigit())
                        .foregroundStyle(isLime ? AnyShapeStyle(onLime) : AnyShapeStyle(.secondary))
                        .lineLimit(isLarge ? 2 : 1).truncationMode(.middle).multilineTextAlignment(.center)
                }
            }
            .padding(.horizontal, isLarge ? 12 : 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // The tile is chosen with the keyboard.
        .onDeleteCommand { if model.isPaired(row), !row.isActive { model.unpair(row.id) } }
        .background { fill }
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(isTargeted ? AnyShapeStyle(lime) : AnyShapeStyle(.primary.opacity(isHovered ? 0.4 : 0.22)),
                              style: StrokeStyle(lineWidth: isTargeted ? 2.5 : 1.5, dash: isTargeted || row.isActive || row.isDone ? [] : [6, 5]))
        }
        .overlay(alignment: .topTrailing) { corner.font(.system(size: isLarge ? 17 : 14)).foregroundStyle(.secondary).padding(isLarge ? 10 : 6) }
        .animation(.easeOut(duration: 0.15), value: isTargeted)
        .onHover { isHovered = $0 }
        .dropDestination(for: URL.self) { urls, _ in
            model.send(urls, to: row.id)
            return true
        } isTargeted: {
            isTargeted = $0
            model.isHolding = $0
        }
        .contextMenu { if model.isPaired(row) { Button("Unpair") { model.unpair(row.id) } } }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var corner: some View {
        if row.isActive {
            IconButton(icon: "xmark.circle.fill", label: "Cancel") { model.cancel(row) }
        } else if !row.received.isEmpty {
            IconButton(icon: "magnifyingglass.circle.fill", label: "Show in Finder") { model.reveal(row.received) }
        }
    }

    private var fill: some View {
        GeometryReader { space in
            ZStack(alignment: .leading) {
                if isLime { lime.opacity(0.22) } else { Color.primary.opacity(isHovered ? 0.07 : 0.04) }
                if isTargeted || row.isDone { lime.opacity(strong) }
                if let progress = row.progress {
                    lime.opacity(strong).frame(width: space.size.width * progress).animation(.linear(duration: 0.1), value: progress)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private var isLime: Bool { isTargeted || row.progress != nil || row.isDone }
    private var lime: Color { Color(nsColor: Logo.lime) }
    /// Darker in dark mode, where the text on it is white. Contrast is at least 4.5 to 1 in both.
    private var strong: Double { colorScheme == .dark ? 0.15 : 0.75 }
    private var onLime: Color { colorScheme == .dark ? .white : .black }
}

/// Something the user should know, over the end of the list, until it is closed.
private struct MessageLabel: View {
    let text: String
    let close: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(text).font(.caption).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            IconButton(icon: "xmark.circle.fill", label: "Close", action: close).foregroundStyle(.secondary)
        }
        .padding(8)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.12)))
    }
}

/// After Claude access is turned on: Claude still has to be told about Freeport. Shown until Show How is clicked or
/// access is turned off. It never says that Claude is connected: Freeport cannot know that.
private struct ClaudeHelp: View {
    let open: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text("Now connect Claude.").font(.callout).frame(maxWidth: .infinity, alignment: .leading)
            Button("Show How", action: open)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .accessibilityHint("Opens the instructions on superdone.co")
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
        .accessibilityElement(children: .contain)
    }
}

/// On the receiving Mac, before there is a PIN.
private struct PairQuestion: View {
    let request: PairRequest
    let answer: (Bool) -> Void
    /// Not at once: a click meant for what was here before must not answer.
    @State private var isReady = false

    var body: some View {
        VStack(spacing: 22) {
            VStack(spacing: 4) {
                Text(request.name).font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                Text("wants to send you files").font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Button { answer(false) } label: { Text("Not Now").frame(maxWidth: .infinity) }
                Button { answer(true) } label: { Text("Show PIN").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
            .allowsHitTesting(isReady)
        }
        .frame(maxHeight: .infinity)
        .task(id: request) {
            isReady = false
            try? await Task.sleep(for: .seconds(0.8))
            isReady = !Task.isCancelled
        }
    }
}

/// On the receiving Mac.
private struct PINLabel: View {
    let shown: PINShown

    var body: some View {
        VStack(spacing: 6) {
            Text("Type this PIN on \(shown.name)").font(.callout).foregroundStyle(.black.opacity(0.65)).lineLimit(1).truncationMode(.middle)
            Text(shown.pin)
                .font(.system(size: 64, weight: .bold, design: .rounded).monospacedDigit())
                .kerning(10)
                .padding(.leading, 10)   // evens out the space after the last digit
                .foregroundStyle(.black)
                .accessibilityLabel(shown.pin.map(String.init).joined(separator: " "))
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: Logo.lime), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// On the sending Mac. The last digit sends it.
private struct PINField: View {
    let asked: PINAsked
    let enter: (String?) -> Void
    @State private var pin = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 14) {
            Text(asked.isRetry ? "Wrong PIN. Try again." : "Type the PIN from \(asked.name)")
                .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            TextField("PIN", text: $pin)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 40, weight: .semibold, design: .rounded).monospacedDigit())
                .multilineTextAlignment(.center)
                .frame(width: 180)
                .focused($isFocused)
                .onChange(of: pin) {
                    let digits = String(pin.filter { ("0"..."9").contains($0) }.prefix(4))
                    if digits != pin { pin = digits } else if digits.count == 4 { enter(digits) }
                }
            Button("Cancel") { enter(nil) }.keyboardShortcut(.cancelAction)
        }
        .frame(maxHeight: .infinity)
        .onAppear { isFocused = true }
    }
}
