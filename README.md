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

To remove Freeport, turn off Auto-launch, quit, and move it to the Trash. Your settings, paired Macs and key stay, so a new copy goes on where the old one stopped, with the same folder for received files. To remove those too, see [Remove everything](#remove-everything).

## Use with Claude

1. Click the robot at the bottom of the Freeport window to turn on Claude access. It is off until you do.
2. In Terminal, run:

```bash
claude mcp add --scope user freeport -- /Applications/Freeport.app/Contents/MacOS/Freeport --mcp
```

3. With Freeport open on both Macs, ask Claude, for example:
   - "Send the report on my Desktop to the Mac mini."
   - "Which of my Macs are around?"
   - "Did the photos reach the MacBook?"

Claude sends only to Macs you have already paired. The names of your Macs and of the files it reads go to its AI service; the files themselves go straight from one Mac to the other. Claude can make mistakes or follow text it reads in a file name, so let Claude Code keep asking you before it sends anything.

While Claude access is on, Freeport keeps the names of the last 100 transfers from the past 30 days, so Claude can tell you what arrived. To erase them, click **⋯** and choose **Clear History**, or turn the robot off.

Step-by-step help: [superdone.co/freeport#claude](https://superdone.co/freeport#claude).

## Remove everything

This erases your settings, the list of paired Macs, the history of transfers and the key. It cannot be undone: a new copy starts afresh, and you pair your Macs again. Your received files stay.

1. In the Freeport window, turn off Auto-launch.
2. In Terminal, quit Freeport, also where Claude uses it, and remove the app:

```bash
pkill -f 'Freeport.app/Contents/MacOS/Freeport'
rm -rf /Applications/Freeport.app
```

3. Remove what it kept. The names with `catapult` are from the time when Freeport was called Catapult:

```bash
for name in co.superdone.freeport co.superdone.catapult com.arkonelizarov.catapult; do
  rm -rf ~/Library/Application\ Support/"${name:?}"
  defaults delete "${name:?}" 2>/dev/null
  rm -f ~/Library/Preferences/"${name:?}".plist
  rm -rf "$(getconf DARWIN_USER_CACHE_DIR)${name:?}"
  while security delete-generic-password -s "${name:?}" >/dev/null 2>&1; do :; done
done
rm -f ~/Library/Application\ Support/Catapult/paired.json
rmdir ~/Library/Application\ Support/Catapult 2>/dev/null
```

4. If you connected Claude Code, disconnect it:

```bash
claude mcp remove --scope user freeport
```

5. On your other Macs, click **⋯** and choose this Mac under **Unpair**.

Time Machine backs up the settings, the list, the history and the key like other files, so older copies may remain there.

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
