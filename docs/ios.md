# iOS

The iOS app (`apps/ios`) is a prototype. It opens repositories on SSH hosts with the built-in SSH client and the engine running there; nothing runs git on the device. Japanese: [ja/ios.md](ja/ios.md).

## Pairing with a Mac

Typing an `ssh://` location on a phone is slow. So a Mac running Amon Hen is paired once with a QR code, and its repositories are read again over SSH each time the list is refreshed. Several devices pair with several Macs the same way, one pair at a time.

### Pairing

1. **On the Mac**, File > Pair iPhone or iPad… shows a QR code. Remote Login must be on, and the window says how otherwise.
   - The code holds the Mac's Bonjour name, host name, user and port, a 32-byte secret and an expiry. It works once, for five minutes.
2. **On the device**, + > Pair with a Mac… scans it. The device sends its name and public keys (length-prefixed JSON), and waits.
   - It finds the Mac by Bonjour (`_amonhen-pair._tcp`), and connects with TLS using the secret as a pre-shared key (TLS-PSK). So only someone who saw the code can talk to the Mac.
3. **The user adds the lines** to `~/.ssh/authorized_keys`. The app never writes that file.
   - The Mac shows the lines, for the keys its sshd supports (`ssh -Q key`), and a command that adds them. It reads the file until they are there and Done can be pressed.
   - Both screens show the key fingerprints to compare.
4. **The Mac replies** with the user, host, port and its host keys, which the device adds to its known hosts.

The device and the Mac can run different versions of Amon Hen, as with any SSH host. The Mac's must have what the device needs (both newer than 0.5.0), and the error says so otherwise.

### The device's keys

- **Two for each paired Mac**, made when it is paired, and one more pair for the hosts where the user adds a key by hand. They are not shared, so a line without a limit on one machine never opens another.
- **The two kinds** are `ssh-mldsa44-ed25519` (post-quantum hybrid, accepted by OpenSSH 10.6 or later), and `ssh-ed25519` for hosts that don't accept it yet. They are tried in that order.
- **Where they are**: in the Keychain on this device only, not synced to iCloud. Forgetting a Mac on the device deletes its keys.
- **The pair for adding by hand**: Settings > SSH Hosts > This Device's SSH Keys shows its public keys, to copy or share. Its line has no limit unless the user adds one, and the device sends its own engine to that host.

### The line in `authorized_keys`

```text
restrict,command="'<engine>' paired <fingerprint>" <type> <key> amonhen:<name>
```

- **`restrict`** turns off terminals, and port and agent forwarding.
- **`command=`** makes sshd start the engine in the Mac's Amon Hen, whatever the device asks for. So the device never sends an engine, and can't run a shell.
- **Done stays off** until such a line is there. It also stays off while the file has a line with the same key but other options, as sshd uses the first one that matches. The window asks the user to delete that one.
- **The name** comes from the device and ends up in the command, so everything but letters, digits and `-_.` becomes `-`. Another device with the same name gets a number (`iPhone-2`).

### What a device can do

**The gate** (`amonhen paired`, `crates/daemon/src/paired.rs`) reads what the device asked for from `SSH_ORIGINAL_COMMAND`, without a shell. It knows two things, and anything else ends with an error:

- `amonhen-paired places`: the repositories the device can open
- `amonhen-paired open <path>`, with the path as a JSON string (`open "/Users/me/repo"`)

**The repositories** are chosen on the Mac, for each device: after pairing, in Settings > Git > Local > iPhone & iPad, or with `amonhen devices`. None is allowed at first.

- **They are kept** in `paired.json` next to Amon Hen's settings, under the key's fingerprint, by their real paths. If the file is broken, nothing is allowed.
- **Submodules and worktrees elsewhere** are allowed one by one. Others look as if they don't exist.
- **The device can't change the list.** A folder that contains `~/.ssh`, Amon Hen's settings, its data folder or the engine can't be allowed.

**Inside an allowed repository**, every request passes `Guard` (`crates/remote/src/guard.rs`). Fetch, pull and push work with the remotes that are already there. These, among others, are refused from a device:

- AI, `gh`, and environment variables
- git settings other than a branch's own (`branch.<name>.*`, such as its upstream)
- changing remotes, submodules and worktrees
- rewriting across a merge
- writing files in `.git`, other than Amon Hen's own records, and reading its `config*` files
- paths that leave the working tree through a link

**Hooks, and scripts in the repository that its git settings run** (filters and so on), don't run by default. This includes the hooks Git LFS installs.

- **An operation that would run a hook** stops and says which. It isn't skipped silently.
- **A repository whose git settings can run a script in it** doesn't open until it is allowed.
- **Programs outside the repository**, such as `git-lfs` and `gpg`, still run.
- "Allow hooks and other scripts to run" on the Mac turns them on for one repository. The device can edit files there, so scripts it changed can then run as the user.

### SSH hosts of the Mac

A Mac doesn't connect to its own SSH hosts for the device. "Allow an SSH Host…" on the same page lets the device connect to such a host directly, with the same limits (`crates/remote/src/ssh/paired_host.rs`).

- **The engine**: the Mac copies its engine to `~/.local/share/amonhen/paired/amonhen` on the host, over the user's own SSH. It asks before it sends one, as when opening a repository there. The path stays the same across versions, because the line in `authorized_keys` names it.
- **After Amon Hen is updated**, the Mac brings this engine up to date when it starts, and when it connects to the host. It copies one that is already on the host, and asks before it sends one.
  - Until then the page says the host has another version, with an Update button.
  - Only the app that the device's lines on the Mac name does this, so a release and a snapshot don't replace each other's.
- **The lines**: the user adds them to `~/.ssh/authorized_keys` on the host. The window shows them and a command that runs over `ssh`, and reads the file until they are there. It asks to delete lines with the same key and no limit.
- **The list** is the host's own `paired.json`, changed from the Mac (`amonhen devices --host ssh://<host> …`). None is allowed at first.
- **The address and host keys** come from the Mac's gate (`hosts` in `amonhen-paired places`). The device uses its keys for that Mac there. The host's keys are those in the Mac's known hosts, and from `/etc/ssh` on the host for the types missing there.
- **The device must be able to reach the host itself.** One behind a jump host (`ProxyJump`, `ProxyCommand`) is refused, and so is a Windows host for now.

### Removing a device

Settings > Git > Local > iPhone & iPad lists the devices in `authorized_keys`, and warns about lines without the limit.

- **Remove…** first takes away the device's repositories, which closes its open connections within a second or two. Then it shows the lines to delete and a command for it, and sees when they are gone.
- **For an SSH host**, it takes away the access on the host the same way. Removing the device does this for each of its hosts, and one that can't be reached stays listed until it is done, or until you choose to forget it without checking.
- **Forgetting the Mac on the device** drops it from the device's list, with the SSH hosts it gave. The lines on the Mac stay until they are removed there. An SSH host that is only forgotten on the device comes back at the next refresh.
