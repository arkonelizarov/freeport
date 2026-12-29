# Security of Freeport, in detail

The short version: [SECURITY-STANDARD-SUMMARY.md](SECURITY-STANDARD-SUMMARY.md)

## Common to all Superdone apps

- No analytics, no ads, no crash reports sent anywhere.
- The app asks GitHub for its latest release and downloads it from there. You can turn this off with Auto-update.
- An update is installed only if it is signed by the same developer, notarized by Apple, and has both a newer version and a larger build number than the installed copy. The check is repeated right before the app is replaced.
- Passwords, keys and what you type or dictate are never written to the log.
- Every release is reviewed for security before it is published.
- To report a vulnerability privately, see [SECURITY.md](../SECURITY.md).

## 1. What we protect

- 1.1. The contents and names of files.
- 1.2. The permanent key of this Mac and the list of Macs it is paired with.
- 1.3. The disk of the Mac that receives.

## 2. Who we protect it from

- 2.1. Anyone on the same network, who sees and changes packets, poses as another Mac or opens many connections.
- 2.2. A paired Mac that was taken over.

## 3. Rules

### Encryption

- 3.1. Files, names and sizes are encrypted. In the open are only the protocol version, the temporary keys, and the type and length of each message.
- 3.2. Every connection has new X25519 keys. A permanent key that is stolen later does not reveal past transfers.
- 3.3. AES-256-GCM, a separate key for each direction, numbered messages. Changed, repeated, reordered and cut off messages are noticed.
- 3.4. A Mac is known by its Ed25519 key, not by its name.
- 3.5. A change of the protocol changes its version and needs its own review.

### Pairing

- 3.6. Without a yes from the person at the receiving Mac there is no pairing and no PIN.
- 3.7. The PIN is random, new for every connection and shown only on the screen. A recorded exchange does not help to guess it: CPace.
- 3.8. At most three guesses per PIN. Every attempt that was started and did not end in pairing counts as failed, and the pauses grow.
- 3.9. Trust is mutual: if one Mac has forgotten the other, a new PIN is needed.
- 3.10. **Unpair** works at once, stops what is on its way, and is also there for a Mac that is not around.

### Receiving files

- 3.11. Files are accepted only from paired Macs and only into the chosen folder.
- 3.12. Paths and links cannot lead out of a delivery, and links are made last.
- 3.13. What has not fully arrived does not appear in the folder and is deleted.
- 3.14. Every file and folder gets the `com.apple.quarantine` mark. Nothing opens by itself.
- 3.15. There are limits for the size, which must fit the free space and what was announced, the number of files, the length of paths, the number of connections from Macs that have not shown who they are, and the time to wait: for an answer while connecting and pairing, and for anything to move after that.

### Claude access

- 3.16. Off until the person turns it on with the robot at the bottom of the window. Turning it off stops what Claude is sending, clears its requests and the history of transfers.
- 3.17. Turning it on keeps a new random secret in the Keychain, readable only by Freeport, and writes into the settings a code made from that secret with this Mac's key. Any program of this user can change the settings, and a forged "on" would let it send files from this Mac. Without the key no program can make the code for a secret of its own, and an old "on" put back after turning off does not fit the next secret.
- 3.18. Only the open app sends, because only it may use the local network; a process started by Claude could make macOS ask again on Claude's behalf. Freeport --mcp copies what Claude asks for, with its own rights, into a request in `Outgoing.noindex` in Freeport's data folder, which is closed to other users and left out of Spotlight and backups. A copy on the same disk is a clone and takes no room, otherwise it may be up to 20 GB and must leave 1 GB free. Copies keep no flags, so a locked file can be removed again.
- 3.19. The app checks the permission before every request and once more right before the first file goes. It trusts nothing in the folder: every file is opened without following a link anywhere on its way, only files with one name and folders are taken, and a file is read only if it is still the one that was listed. A link in place of the folder is removed as a link; what it leads to is not touched.
- 3.20. A request that the app has not taken within a minute is not done, so files never go when nobody expects it any more. At most 16 requests wait at once, and one transfer for Claude runs at a time.
- 3.21. Claude may send only to a Mac that is already paired, named exactly, never one picked for it. It cannot pair, see a PIN, receive files, forget a Mac, change the folder or clear the history.
- 3.22. To check for an update or install one while the app is closed, Freeport --mcp looks only at whether a record of access is in the settings, without the Keychain. Forging that record gets nothing but a real update of Freeport, signed and checked as always.

## 4. macOS permissions

- 4.1. Local Network: to find other Macs.

## 5. What is stored

- 5.1. The permanent key, in the Keychain. It belongs to one Mac: moved to another one, it is replaced there.
- 5.2. The list of paired Macs, in a file only for this user.
- 5.3. Received files, in the chosen folder. A folder that Freeport makes is closed to other users of this Mac.
- 5.4. While Claude access is on: the secret of 3.17 in the Keychain, and the last 100 transfers of at most 30 days, with the time, the direction, the name of the Mac, the name of the top file or folder, the number of files and bytes, the result and whether Claude asked for it. Never where the files are. Cleared with **Clear History** in the ⋯ menu and when access is turned off.
- 5.5. Copies of files that Claude asked to send, only until they have gone.

## 6. Network connections beyond the common ones

- 6.1. Other Macs with Freeport, on the local network and directly. There are no servers in between.

## 7. What this does not protect from

- 7.1. On the local network, the name of the Mac, the fingerprint of its key and a number that tells two Macs with the same key apart can be seen, and how much it sends.
- 7.2. A paired Mac can send any file. Whether to open it is up to the person.
- 7.3. While Claude access is on, any program of this user can start Freeport --mcp and send a file that it can read to one of the paired Macs, and see their names and the history. That is what the switch allows. What Claude sees goes to its AI service.

## 8. Checklist

- [ ] 8.1. Pairing that is broken off at any step counts as failed.
- [ ] 8.2. An unknown Mac gets only a refusal.
- [ ] 8.3. A changed, repeated or cut off exchange is rejected.
- [ ] 8.4. Paths, links and names that are taken are covered by tests.
- [ ] 8.5. After **Unpair** a new PIN is needed.
- [ ] 8.6. The description of the protocol matches the code.
