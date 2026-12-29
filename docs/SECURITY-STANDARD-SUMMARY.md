# Security of Freeport

## Common to all Superdone apps

- No analytics, no ads, no crash reports sent anywhere.
- The app asks GitHub for its latest release and downloads it from there. You can turn this off with Auto-update.
- An update is installed only if it is signed by the same developer, notarized by Apple, and has both a newer version and a larger build number than the installed copy. The check is repeated right before the app is replaced.
- Passwords, keys and what you type or dictate are never written to the log.
- Every release is reviewed for security before it is published.
- To report a vulnerability privately, see [SECURITY.md](../SECURITY.md).

## 1. What we protect

- 1.1. Your files and their names.
- 1.2. Your Mac from files you did not ask for.

## 2. How it is protected

- 2.1. Files are encrypted on one Mac and decrypted on the other.
- 2.2. Only a Mac that you paired yourself can send you files.
- 2.3. The first time, your yes and a PIN are needed. The PIN is new every time, and after a few wrong ones there is a pause.
- 2.4. Files arrive only in the folder you chose and do not open by themselves.
- 2.5. macOS checks an app that was sent to you before its first start.
- 2.6. Click **Unpair**, and that Mac can send nothing more.
- 2.7. Claude can send files only after you turn on Claude access in the window, and only to Macs you have already paired. It cannot pair Macs or receive files. Turn access off, and what it is sending stops.

## 3. What is stored

- 3.1. The key of your Mac, in the Keychain.
- 3.2. The list of paired Macs.
- 3.3. Received files, in your folder.
- 3.4. While Claude access is on: the last 100 transfers of 30 days, by name only. **Clear History** in the ⋯ menu removes them, and so does turning access off.

## 4. Permissions

- 4.1. Local Network: to find other Macs.

## 5. Network connections

- 5.1. Your other Macs, directly. Files do not go through the internet or anyone's servers.

## 6. What this does not protect from

- 6.1. On the local network others can see the name of your Mac and that Freeport runs on it.
- 6.2. A paired Mac can send any file. Whether to open it is up to you.
- 6.3. With Claude access on, other apps of yours can ask Freeport to send files too. What Claude sees goes to its AI service.

In detail: [SECURITY-STANDARD.md](SECURITY-STANDARD.md)
