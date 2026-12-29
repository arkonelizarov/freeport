<div align="center">

<img src="docs/icon.png" width="128" alt="Freeport icon: zeros and ones flying through a portal">

# Freeport

**Stop looking for your Mac in AirDrop.**

Press ⌥⌘S, drop a file, and it is on your other Mac.

### [Download for Mac](https://github.com/arkonelizarov/freeport/releases/latest/download/Freeport.dmg)

<img src="docs/screenshot.png" width="370" alt="The Freeport window: two Macs, with photos on their way to one of them, and the folder, keyboard shortcut, Claude access, Auto-launch, Auto-update and Quit buttons below">

</div>

Freeport is a free, open-source Mac app that sends files and folders between your own Macs over the local network. One shortcut opens it in any app, and your other Mac is always in the same place. Pair two Macs once, and files arrive without questions, encrypted, straight from Mac to Mac.

## What it does

- **Finds your Macs.** Every Mac on your network with Freeport open is in the window, ready for your files.
- **Sends anything.** Files and whole folders, as large as the other Mac has room for.
- **Keeps it safe.** Every file is encrypted and goes straight from one Mac to the other, with no cloud in between. Only Macs you paired with a PIN can send you files.
- **Leaves no mess.** A file appears only when all of it has arrived, and never replaces another.

## Get started

1. [Download Freeport](https://github.com/arkonelizarov/freeport/releases/latest/download/Freeport.dmg) on both Macs, open it and drag Freeport to Applications. Then open Freeport from there.
2. When macOS asks, allow Freeport to find devices on your local network.
3. Press **⌥⌘S** or click the Freeport icon in the menu bar. The window stays open until you close it, so drag files onto the other Mac whenever you like.
4. The first time, click **Show PIN** on the other Mac and type that PIN on this one.

To choose other keys, click the keyboard icon. Files arrive in the Freeport folder in your home folder. To choose another one, click **⋯** at the top of the window, or right-click the folder icon. Freeport needs a Mac with Apple silicon and macOS 14 or later.

To unpair a Mac, click **⋯** and choose it under **Unpair**. It does not have to be around. You can also right-click it.

To remove Freeport, turn off Auto-launch, quit, and move it to the Trash. Your received files stay, and so do the list of paired Macs in `~/Library/Application Support/co.superdone.freeport`, your settings in `~/Library/Preferences/co.superdone.freeport.plist` and the key, which is called `co.superdone.freeport` in Keychain Access. Time Machine backs all of these up, like other files.

## Use with Claude

Claude can send files to your other Macs with Freeport, tell you which Macs are around, list recent transfers and update Freeport. For example: "Send the report on my Desktop to the Mac mini."

1. Click the robot at the bottom of the Freeport window to turn on Claude access. It is off until you do.
2. In Terminal, run:

```bash
claude mcp add --scope user freeport -- /Applications/Freeport.app/Contents/MacOS/Freeport --mcp
```

3. Keep Freeport open on both Macs, then ask Claude.

Claude sends only to Macs you have already paired. It cannot pair Macs, see a PIN or receive files. Claude Code asks you before each send unless you tell it not to; we suggest you let it keep asking. Files still go straight from one Mac to the other; what Claude reads, such as the names of your Macs and of the files, goes to its AI service. While access is on, Freeport keeps a list of the last 100 transfers of 30 days, names only, so Claude can tell you how they went. **Clear History** in the ⋯ menu erases it, and so does turning access off, which also stops what Claude is sending.

After an update, reconnect Freeport to use the new version: type `/mcp` in Claude Code, or quit and reopen the Claude app.

Step-by-step help, with what to do if Claude does not find Freeport: [superdone.co/freeport#claude](https://superdone.co/freeport#claude). What each tool does is listed in [docs/mcp-tools.json](docs/mcp-tools.json).

## Questions

**Where is Catapult?**
Catapult is now called Freeport. Installed copies change by themselves and keep your settings, your folder and your paired Macs. macOS asks once more for the local network. Versions before 0.2.3 cannot do that: download Freeport.

**What do I need?**
Two Macs on the same network, both with Freeport open. It does not work with iPhone, Windows or Linux.

**Does it work without internet?**
Yes. The Macs only need the same local network, by Wi-Fi or cable.

**What does it cost?**
Nothing. There is no trial, no subscription and no account.

**Is it safe?**
Yes. Every transfer is encrypted, and both Macs check each other. A new Mac can send you files only after you click **Show PIN** and the PIN is typed there. Every release passes its tests and a separate security review before it reaches you. See [how Freeport protects your files](docs/SECURITY-STANDARD-SUMMARY.md).

**What does it send?**
Your files, only to the Mac you choose. Freeport also asks GitHub for new versions, unless you turn auto-update off. It has no ads and no tracking.

**Does anything get lost on the way?**
Contents, names, dates and permissions arrive as they are. Finder tags and other extra data that macOS keeps next to a file do not. A few very old files, such as fonts from the 1990s, keep everything there and arrive empty: send those as a ZIP.

**I moved to a new Mac. What now?**
Pair it once with your other Macs, also with the old one. Each Mac has its own key, so the new one gets a new key.

**Why does macOS ask before opening an app I sent?**
Everything that arrives is marked as coming from another Mac, as with AirDrop, so macOS checks apps before their first start.

**Why does it ask for the local network?**
That is how your Macs find each other. It is the only permission Freeport needs.

---

<sub>Icons by [Lucide](https://lucide.dev) · [For developers](docs/DEVELOPMENT.md) · [Security](SECURITY.md) · [MIT License](LICENSE)</sub>
