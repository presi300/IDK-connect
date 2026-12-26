# The phone's files in Finder

Date: 2026-12-26. Status: approved by the owner on 2026-12-26. Adds to the [version 1 design](2026-12-24-idk-connect-mac-design.md), whose priorities and rules still apply.

Lines marked **[call]** are the builder's choice. What is said about the phone comes from reading its app's current source, and what is said about Finder from Apple's headers, unless marked **[tried]**.

## Intent

Today a file reaches the Mac only if someone picks up the phone and sends it. The owner wants to get at the phone's files from the Mac, in Finder, where files belong.

## Scope

- The device appears in Finder's sidebar under its own name, with its storage inside
- Open files, also from other apps' Open dialogs, and copy in both directions
- Save changed files back, make folders, rename, move and delete
- It works for every paired device that offers its files

**Not included:** previews of pictures without downloading them, searching the whole phone, the phone's files while IDK Connect isn't running, and files of apps that Android keeps private.

**It would be a failure if** a file on the phone was damaged or lost, if Finder hung because the phone left, if something looked saved on the phone but wasn't, or if a problem here disturbed the rest of IDK Connect.

## Approaches considered

1. **A window in IDK Connect.** Simplest and least dependent on Apple. Other apps can't open the phone's files directly. The fallback if macOS ever stops allowing 3.
2. **A network drive in Finder,** served by a small server on the Mac. Finder can hang when the phone leaves, and leaves its hidden files on the phone.
3. **A File Provider extension, as iCloud Drive uses it. Chosen by the owner.** Finder knows that such files may be away, and downloads them when they are needed. More work, and each user has to switch it on once.

### What was tried for 3

With small test apps on macOS 26.6.2, signed like IDK Connect and without an Apple account **[tried]**:

- macOS accepts the extension, also from a downloaded copy after "Open Anyway"
- It starts switched off. The user switches it on in System Settings, General, Login Items & Extensions. System Settings may show an old list until it is opened again
- App and extension reach each other, without the shared folder that would need an Apple account
- The switch survives an update if the app is swapped in one step. If the app is gone for a moment, macOS forgets the extension and its switch
- Right after the first start, macOS may not know the extension for a moment, so adding a device has to be tried again

Not tried: macOS 15.

## What the user sees

- **Settings,** under the device: a switch **Show files in Finder**, off by default. It is there only if the device says that it offers files. **[call]**
- Below the switch is one line with what is missing, if anything, and one button that leads there:

| Situation | Line | Button |
|---|---|---|
| Extension is off | "Switch on IDK Connect in System Settings, under Login Items & Extensions." | Open Settings |
| Phone lacks the permission | "Allow KDE Connect to access all files on <device>." | Try Again |
| Phone gives another reason | The phone's own words | Try Again |
| macOS refuses the extension | "macOS doesn't allow this on this Mac." | – |
| All is well | "<device> is in Finder's sidebar." | Show in Finder |

- **Panel:** a button **Show files** while the device is connected and the switch is on. It opens the device in Finder. **[call]**
- **Finder:** if the device has one storage, its folders are right there. If it has several, such as an SD card, there is a folder for each. **[call]**
- **Device away:** Finder says "<device> isn't connected". What was already downloaded stays readable. Changes made meanwhile wait and are sent when it is back.
- **Errors** of copying are shown by Finder. **Progress** is shown in the panel and on the icon, because Finder shows none. (Changed with the owner's approval on 2026-12-26.)

## Rules for files

- Nothing is downloaded until it is opened or copied. Downloaded copies stay on the Mac until macOS needs the space or the user chooses Remove Download.
- **Sending a file:** it goes to a hidden temporary name in the same folder, and gets its real name once it is complete and has the right size. So a lost connection never leaves half a file under the real name. Temporary names begin with `.idk-connect-` and an ID that the app has noted, and only noted ones are ever removed as leftovers. **[call]**
- **Replacing a file:** the old one is never deleted first. The new one takes its place in one step. If the phone's server can't do that, the device stays read-only. (Changed with the owner's approval on 2026-12-26: a way around it was the riskiest part, and by its source the current app doesn't need it.)
- **Between two storages,** such as an SD card, files can be copied but not moved. (Added with the owner's approval on 2026-12-26.)
- **Changed on both sides:** before an existing file is replaced, its size and date on the phone are compared with those the Mac knew. If they differ, the phone's file stays, and the Mac's version is added beside it as "name (from <Mac>)". The phone tells dates only in whole seconds, so a change within the same second that keeps the size goes unnoticed. If the file was renamed, moved or deleted on the phone meanwhile, the Mac's version is made again under the old name. macOS would otherwise delete it. **[call]**
- **Deleting is final,** since the phone offers no trash. Items don't allow trashing, so Finder should ask before deleting. This is to be checked in the trial before deleting is released.
- If a file has changed on the phone since the Mac last saw it, it isn't deleted and comes back in Finder. (Added with the owner's approval on 2026-12-26.)
- A folder is deleted with what is in it only if the user deletes that folder.
- Finder's own files (`.DS_Store`, names beginning with `._`) aren't sent to the phone.
- Names that the phone can't store are refused with a reason, not changed.
- Links on the phone aren't followed or shown. **[call]**

## How it works

```
Finder ── extension (sandboxed) ══ XPC ══ IDK Connect ── ssh ── the phone's file server
```

**The phone.** The Mac sends `kdeconnect.sftp.request` with `startBrowsing: true`. The answer, `kdeconnect.sftp`, has either `errorMessage` or `port`, `user`, `password`, `multiPaths` and `pathNames`. The server speaks SFTP over SSH.

**Connection to the phone,** in KDEConnectKit:

- IDK Connect runs macOS's own `/usr/bin/ssh` for the encrypted connection and speaks SFTP version 3 over its input and output. No new library, and no encryption of our own. **[call]**
- **Address:** always the one the main connection uses. The `ip` in the answer is ignored, so nobody can point the Mac elsewhere.
- **Is it the phone?** The server uses the same key as the phone's certificate. The Mac gives `ssh` exactly that key and refuses any other, so nothing is asked and nothing is trusted on first sight.
- **Logging in:** with the password, which is new each time. The phone also accepts the Mac's key, but only from the computer that started its server first. The password is handed over in a file that only the user can read and that is deleted at once. It is never in a command line or a log.
- `ssh` ignores the user's own SSH settings, keys and known hosts.
- One connection per device. It opens when a file is first needed, and closes after 5 minutes without use. **[call]**
- At most 4 requests run at a time, so that a big file doesn't hold up listing folders. **[call]**

**The extension** is thin: it passes on what Finder asks and answers with what the app says.

- The app connects to it with Finder's official channel (`NSFileProviderServicing`) and hands it an object to ask. If the connection breaks, the app makes a new one. Without the app, the extension tells Finder that the server can't be reached.
- File contents travel as open files, so neither side needs access to the other's folders.
- That the extension can ask the app over this channel is the first thing to build. Only the other direction was tried. If it fails, a port on this Mac's own network with a secret is the fallback, which was tried.

**Identity of files.** The phone knows files only by path. The app gives each one a lasting ID and keeps the ID, its folder, name, size and date in a small database per device. So renaming or moving in Finder keeps the ID. A file renamed on the phone looks like one deleted and one new.

**Changes on the phone.** The phone doesn't report them. The app lists a folder again when Finder opens it, every 10 seconds while it is open in Finder, and once after a reconnect for folders that Finder knows. **[call]** Whether macOS tells the extension reliably that a folder is open is to be checked; otherwise the folders used in the last 5 minutes are taken.

**Switching off, unpairing.** The device disappears from Finder, and its downloaded copies are deleted. Changes that weren't sent yet are kept in a folder, which IDK Connect shows. Quitting IDK Connect only makes the device look away.

## Safety and privacy

- Paths come from the phone and from Finder. Names with `/`, `.` or `..` are refused, and nothing outside the storages that the phone named is touched.
- The device can't reach files on the Mac this way.
- File names, paths, sizes and contents are never logged, nor the password. The log says only that files are available, not available and why.
- While the switch is off, the Mac never asks the phone to share its storage.
- Known and accepted: once asked, the phone keeps its file server running until KDE Connect stops there. That is how its app works.

## If it stops working

If a macOS version refuses the extension, the switch says so, and everything else goes on. The connection to the phone doesn't depend on the extension, so a window (approach 1) could be added on top of it.

An update must never leave a moment without the app. Whether the installed updater always swaps in one step is checked before the release, by updating to it with the switch on.

## Tests

- **SFTP:** against macOS's own `/usr/libexec/sftp-server` in a temporary folder, plus a fake server for errors, wrong sizes, nonsense and breaking off at every step.
- **SSH:** against a small server that the test plays with Apple's SSH library, which isn't part of the app: right key, wrong key, wrong password, not answering. RSA keys against `/usr/sbin/sshd`, started by the test on this Mac only, with temporary keys. It lets nobody in when it runs without admin rights, but shows its key first.
- **The extension's logic** (IDs, conflicts, what Finder is told) sits in ordinary code and is tested without Finder.
- **Nothing in the tests** touches the real phone, Finder's sidebar or the user's SSH files.
- **Losing the connection** at every step of sending and replacing, with the check that one complete version of the file is always left.
- **By hand, by the owner:** the extension in Finder, with a folder made for the trial. No other files are changed until that has worked.

## Order of building

1. Connection to the phone, with tests
2. Extension that lists and opens files, then a trial. Nothing on the phone can be changed yet
3. Sending, renaming, deleting, then a trial in the trial folder
4. Settings, guide and texts, then the release as 0.9

Reading alone isn't released, because a phone in Finder that refuses changes would look broken. **[call]**
