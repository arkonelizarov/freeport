# Development

You need Xcode and `brew install xcodegen`.

| Command | What it does |
| --- | --- |
| `scripts/build.sh --local` | Builds Freeport without a developer account. |
| `scripts/build.sh --test` | Runs the tests: two complete Macs on localhost, also with random data. `TEST_RUNNER_FREEPORT_SEED=123` in front repeats a run. |
| `scripts/build.sh --screenshots` | Draws the window and the logo into `docs`, without opening the app. |
| `scripts/build.sh --install` | Builds a signed copy and puts it in Applications. |
| `scripts/build.sh --release` | Makes signed and notarized apps for any Mac, in three files: `build/Freeport.dmg` to download, `build/Freeport.zip`, from which installed copies update, and `build/Catapult.zip` for copies that still have the former name. All three belong to every release under these names. Everything must be committed first. |

The last two need `Config/Local.xcconfig`:

```
DEVELOPMENT_TEAM = ABCDE12345
FREEPORT_UPDATE_REPOSITORY = your-name/your-repo
```

**Versions** are written as Apple does: `1.0.2 (12)`, the version and in brackets the build number (`MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml`). The version follows semver. The build number grows by exactly one with every release, never starts again and went on from Catapult, so an old build can never pass for a new one. Tags and file names have no brackets: `v1.0.2`, `Freeport.zip`. A release is named "Freeport 1.0.2 (12)".

## Architecture

```mermaid
flowchart LR
    subgraph app["Freeport, one process"]
        Window["Window and menu bar icon<br>PanelView, FreeportApp"] --> Model["AppModel"]
        Model --> Node["Node<br>finds, sends, receives"]
        Model --> Updater["Updater"]
        Node --> Store["DeviceStore, MacKey"]
        Node --> Arrivals["Arrivals"]
        Node --> Outbox["Outbox"]
    end
    Other["Another Mac"] <-->|"encrypted, local network"| Node
    GitHub["GitHub releases"] -->|HTTPS| Updater
    Store --- Disk[("Keychain, paired.json")]
    Arrivals --> Folder[("Folder for received files")]
```

**Parts.** `Sources/Freeport` is the app: the window, the menu bar icon, the shortcut and the login item. `Sources/FreeportCore` is everything that can be tested without it: the protocol, pairing, transfers, stored data, updates, and when Auto-launch is turned on, and the change of the name. The app knows the core; the core knows nothing of the app.

**Processes.** One, with the rights of the user who opened it: no helper, no administrator rights, no App Sandbox. macOS starts it at login if Auto-launch is on. During an update `ditto` unpacks the download, and a short `/bin/sh` script opens the new copy after the old one has ended. If Freeport crashes, nothing restarts it; what was half received is removed at the next start.

**From start to end.** Quit any copy that was opened earlier or has a former name, or this one if another was opened later → take over the data of a former name → read the key and the paired Macs → listen and look for other Macs → a minute later, look for an update. Quitting ends all transfers.

**Data.** Each has one owner. Only `FormerName` also writes the list and the choices, once, before their owners read them.

| What | Where | Owner |
| --- | --- | --- |
| This Mac's private key | Login keychain, `co.superdone.freeport` | `MacKey` |
| Names and public keys of paired Macs, JSON | `~/Library/Application Support/co.superdone.freeport/paired.json`, mode 600 in a folder with mode 700 | `DeviceStore` |
| A list that could not be read, set aside | `paired.json.damaged` next to it, replaced by the next one | `DeviceStore` |
| Choices: Auto-update, shortcut, folder | `UserDefaults` | `Choices` |
| What has been done once: `started`, `tookOver`, `closedFolder`. What the window still has to say: `notice`. Which Mac the key was made for: `mac`, `mayHaveTwin` | `UserDefaults` | `AutoLaunch`, `FormerName`, `ReceivedFolder`, `AppModel`, `MacKey` |
| Received files | `~/Freeport`, or `~/Catapult` for those who had it, or the chosen folder; at first in a hidden `.catapult-…` folder there | `Arrivals` |
| A downloaded update | The temporary folder, until it is installed | `Updater` |

The key, the list and the choices stay until the user removes them, also when Freeport is removed. A Mac leaves the list when it is unpaired.

**Network.** Other Macs on the local network (TCP, found with Bonjour). Macs that are close can also connect directly over Wi-Fi, without a common network. And over HTTPS `github.com`, and the server it sends the download from. Nothing else. `api.github.com` is not used: it answers only 60 questions an hour for everyone behind the same address.

**Trust.** What comes from outside, and the file that checks it:

| From | Checked by |
| --- | --- |
| Anyone on the network, before they show who they are | `Handshake`, `Wire`; `Node` limits how many connections wait |
| Someone who wants to pair | The person at this Mac, then `PINExchange`; `Node` limits the tries |
| A paired Mac: sizes, paths, links, names, reasons | `Arrivals`, `Entry`, `Handshake.shown` |
| GitHub's answer | `Release`: the version, and how large the download may be; `Redirects`: only HTTPS. The address of the download is not taken from it |
| The downloaded archive, before its signature can be checked | `Unpack`: size, time, and nothing but the app in it. Also for the Freeport.zip inside Catapult |
| The downloaded app | `Signature`: team, notarization and identifier; `Updater`: version |

**Decisions that are hard to undo.**

- *Own protocol, version 1, instead of TLS.* Macs know each other by key, without certificates or a server. The version is the fifth byte of every connection; a sending Mac that gets another one asks to update Freeport on both Macs.
- *CPace with a short PIN instead of comparing long codes.* Four digits are quick to type, and the PIN cannot be worked out from what was sent.
- *The login keychain instead of the data protection keychain.* The latter needs a build signed with a developer account, and `--local` builds have none.
- *No App Sandbox.* Freeport replaces itself when it updates, which a sandboxed app may not do.
- *No libraries:* only what comes with macOS.

**Claude access.** `ClaudeAccess` keeps the switch: a random secret in the Keychain and, in the settings, a code made from it with this Mac's key. `ClaudeRequests` is the folder `Outgoing.noindex` through which Freeport --mcp asks the open app: `RequestDraft` writes a request and copies the files with `Tree.Copier`, `RequestDesk` in the app takes it, opens everything without following links and answers. `ClaudeDesk` in the app does the request, and `TransferHistory` keeps the last transfers while access is on. The JSON-RPC part of `--mcp` comes with the common parser of the Superdone apps. `RequestClient` is what Freeport --mcp does with that folder, `ClaudeUpdate` its update, and `FreeportTools` the five tools, which `docs/mcp-tools.json` lists (a test checks they match; `TEST_RUNNER_FREEPORT_WRITE_TOOLS=1` writes it anew). `scripts/test-mcp-process.sh` runs a stand-in of the program for real: killed, interrupted, its input closed, and three at once.

**Not covered by tests.** `AppModel`, the window, the menu bar icon and the shortcut need a running app; what they decide is in the core where possible. `MacKey` and the Keychain item of `ClaudeAccess` are tested up to the Keychain, because a test must not touch the user's. `ClaudeMode` needs a signed app and is not run from a signed build on a Mac that uses Freeport. Taking back a request at the moment the app takes it, and a request folder owned by another user, are not tested. `ClaudeDesk` runs in the app; what it decides is checked through `RequestDesk` and two nodes on localhost. Finding Macs needs a real network, so the tests connect directly on localhost. The change of the name is tested with stand-ins for the Keychain, the login item and the opened app, also cut off after every step; `KeychainHandover` itself needs two signed apps.

**The updater** does the same as in the other Superdone apps and shares `Unpack` with them. `Updater` and `Release` are put together differently: here the updater gets its network, temporary folder and ways to open and quit from outside, so that tests can run all of it.

## How it works

- **Finding.** Macs announce themselves over Bonjour as `_catapult._tcp`, with the fingerprint of their key. That name, and the texts that go into the keys, are from the time when Freeport was called Catapult. They stay, so that old and new versions find and know each other.
- **Encryption.** Each connection has new X25519 keys and AES-256-GCM with numbered messages. Each Mac signs the connection with its permanent Ed25519 key, which is kept in the Keychain.
- **One key, one Mac.** Migration Assistant copies the key to a new Mac, and two Macs with one key could not see each other. So a key that was made for other hardware is replaced at the start. Versions before 1.0.0 did not write down the hardware; if two such Macs find each other, one of them takes a new key. That happens only once, because anyone on the network could claim to have the same key.
- **Pairing.** Unless both Macs know each other's key, the receiving Mac first asks its user, and then shows a four-digit PIN made for that connection. CPace proves that both sides have the same PIN without giving it away: an impostor gets one guess per try, three tries per PIN. Every attempt that does not end in pairing counts, however it ends. After three in a row pairing pauses for a minute, then for twice as long each time, up to an hour.
- **Receiving.** Files are written to a hidden folder next to their destination and moved into place when everything has arrived. Links are made last, so nothing can be written through them, and only if they stay inside the folder that was sent. Everything gets the quarantine mark, so Gatekeeper checks apps.
- **Waiting.** A question about pairing ends after three minutes, or when the other Mac leaves. A transfer in which nothing has moved for ten minutes is given up. A very large file that is still in iCloud may take longer than that to arrive on the Mac that sends it; then it has to be downloaded first.
- **The shortcut.** Freeport asks macOS for the keys for itself alone, and looks through the shortcuts of macOS. An app that took the same keys without asking for them alone is not noticed: macOS does not tell.
- **The portal.** `PortalMotion` in `FreeportCore` knows where everything is at each moment, `PortalView` draws it, and a small Metal shader in `Portal` draws the light. The shader is part of the source and is compiled on the Mac when the window first opens, so building needs no Metal toolchain. Nothing is drawn while nothing moves, in a closed window, or with Reduce Motion, which shows each state as a still picture.
- **Updating.** Freeport asks GitHub for the latest release a minute after it starts and then every hour. A download replaces the app only if it is signed with the same team's Developer ID, notarized, of a newer version and with a larger build number. This is checked when it arrives and again right before the swap, which waits until no files are moving and the window is closed or has not been used for five minutes. The new copy opens without a window, and is opened again if macOS did not start it the first time.
- **The disk image.** `scripts/dmg` makes it, the same for every Superdone app. Opened from there or from another read-only place, Freeport works, asks to be moved to Applications, and neither turns on Auto-launch nor updates itself. Its first start is the first one from an ordinary place. If the user turns on Auto-launch in the image, that start makes a new login item, because the first one may lead to the image; turned off there, it stays off.
- **The menu bar icon.** The portal alone, dimmed while no other Mac is near. While files move, zeros and ones fly through it from left to right; with Reduce Motion they stand still.

## The former name

Until 1.0.0 Freeport was called Catapult, with the bundle identifier `co.superdone.catapult`, and until 0.3.0 `com.arkonelizarov.catapult`.

**Catapult.zip in every release.** Versions 0.2.3 to 0.3.2 update only to an app called Catapult. So the project has a second target, `Catapult`: the same source in the same version, with the released `Freeport.zip` in its resources. At its start, before it goes to the network, `Handover` takes these steps:

1. Unpack Freeport and check its signature, identifier and version, as for an update. Put it next to Catapult in one step. An older Freeport there is replaced, a newer one stays, and something else with that name is not touched.
2. Leave Freeport a copy of the key in the Keychain that both may read. Not if Freeport has been used already: then it has its own key.
3. Write down whether Auto-launch is on, and turn it off for Catapult.
4. Open Freeport and quit.

If anything fails, Catapult turns Auto-launch on again, goes on working as before, and tries again at its next start. Because people may update after many versions, `Catapult.zip` has to stay in all releases; `build.sh --release` always makes it. Versions before 0.2.3 cannot update across a change of the identifier, and need the disk image.

**In Freeport.** `OneCopy` quits a copy with a former name whenever it is opened. `FormerName` takes over the choices, what belongs to the key, and the list of paired Macs. Only when all of it, with the key, has been read does it remove the old data and put `Catapult.app` from the same folder into the Trash, if that is signed by the same team. This is tried once. Received files are never moved: who had no other folder keeps `~/Catapult`.

Who installs Freeport from the disk image over an older Catapult keeps the choices and the list, but gets a new key and has to pair the Macs again: macOS lets no other app read the old one without asking. To macOS Freeport is a new app, so it also asks about the local network again.

**The repository.** Versions up to 0.3.2 ask GitHub's API, which leads them on from `arkonelizarov/catapult` to the new name. That ends if a repository is ever made under the old name, so it must stay free. From 1.0.0 on both apps know only the new name, so the repository has to be renamed before that release is published.
