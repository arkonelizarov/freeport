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

## 4. macOS permissions

- 4.1. Local Network: to find other Macs.

## 5. What is stored

- 5.1. The permanent key, in the Keychain. It belongs to one Mac: moved to another one, it is replaced there.
- 5.2. The list of paired Macs, in a file only for this user.
- 5.3. Received files, in the chosen folder. A folder that Freeport makes is closed to other users of this Mac.

## 6. Network connections beyond the common ones

- 6.1. Other Macs with Freeport, on the local network and directly. There are no servers in between.

## 7. What this does not protect from

- 7.1. On the local network, the name of the Mac, the fingerprint of its key and a number that tells two Macs with the same key apart can be seen, and how much it sends.
- 7.2. A paired Mac can send any file. Whether to open it is up to the person.

## 8. Checklist

- [ ] 8.1. Pairing that is broken off at any step counts as failed.
- [ ] 8.2. An unknown Mac gets only a refusal.
- [ ] 8.3. A changed, repeated or cut off exchange is rejected.
- [ ] 8.4. Paths, links and names that are taken are covered by tests.
- [ ] 8.5. After **Unpair** a new PIN is needed.
- [ ] 8.6. The description of the protocol matches the code.
