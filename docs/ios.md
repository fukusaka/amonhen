# iOS

The iOS app (`apps/ios`) is a prototype. It opens repositories on SSH hosts with the built-in SSH client and the engine
running there; nothing runs git on the device. Japanese: [ja/ios.md](ja/ios.md).

## Pairing with a Mac

Typing an `ssh://` location on a phone is slow, so a Mac running Amon Hen is paired once with a QR code, and after that
its repositories are read again over SSH each time the list is refreshed.

- The device's keys: two keys are made for each paired Mac when it is paired, and one pair for the hosts where the user
  adds a key by hand. They are not shared, so a line without a limit on one machine never opens another. The two are
  `ssh-mldsa44-ed25519` (post-quantum hybrid, accepted by OpenSSH 10.6 or later) and `ssh-ed25519` for hosts that don't
  accept it yet. They are kept in the Keychain on this device only (not synced to iCloud) and tried in that order. Settings > SSH Hosts > This Device's SSH
  Keys shows the public keys of the second pair to copy or share. Forgetting a Mac on the device deletes its keys.
- On the Mac, File > Pair iPhone or iPad… shows a QR code (Remote Login must be on; the window says how otherwise). The
  code holds the Mac's Bonjour name, host name, user and port, a 32-byte secret and an expiry: it works once, for five
  minutes.
- On the device, + > Pair with a Mac… scans it. The device finds the Mac by Bonjour (`_amonhen-pair._tcp`) and connects
  with TLS using the secret as a pre-shared key (TLS-PSK), so only someone who saw the code can talk to the Mac. It sends
  its name and public keys (length-prefixed JSON) and waits.
- The app never writes `~/.ssh/authorized_keys`. The Mac shows the lines to add, for the keys its sshd supports
  (`ssh -Q key`), and a command that adds them; the user adds them, and the window reads the file until they are there
  and Done can be pressed. Both screens show the key fingerprints to compare. The Mac then replies with the user, host,
  port and its host keys, which the device adds to its known hosts.
- A line is `restrict,command="'<engine>' paired <fingerprint>" <type> <key> amonhen:<name>`. `restrict` turns off
  terminals and port and agent forwarding. `command=` makes sshd start the engine in the Mac's Amon Hen whatever the
  device asks for, so the device never sends an engine and can't run a shell. Done stays off until such a line is there,
  and while the file also has a line with the same key but other options (sshd uses the first one that matches), which
  the window asks the user to delete. Another device with the same name gets a number (`iPhone-2`). The name comes from
  the device and ends up in the command, so everything but letters, digits and `-_.` becomes `-`.
- The gate (`amonhen paired`, `crates/daemon/src/paired.rs`) reads what the device asked for from
  `SSH_ORIGINAL_COMMAND` without a shell, and knows two things: `amonhen-paired places` (the repositories the device can
  open) and `amonhen-paired open <path>`. Anything else ends with an error.
- The repositories a device can open are chosen on the Mac, for each device, after pairing or in Settings > Git > Local >
  iPhone & iPad (`amonhen devices` does the same). None is allowed at first. They are kept in `paired.json` next to Amon
  Hen's settings, under the key's fingerprint, by their real paths: submodules and worktrees elsewhere are allowed one by
  one, others look as if they don't exist, and the device can't change the list. A folder that contains `~/.ssh`, Amon
  Hen's settings or the engine can't be allowed. If the file is broken nothing is allowed.
- Inside an allowed repository every request passes `Guard` (`crates/remote/src/guard.rs`). Refused from a device: AI,
  `gh`, environment variables, git settings other than a branch's upstream, changing remotes, submodules and worktrees,
  rewriting across a merge, files in `.git`, and paths that leave the working tree through a link. Fetch, pull and push
  work with the remotes that are already there.
- Hooks, filters and other scripts don't run by default. An operation that would run one stops and says which; it isn't
  skipped silently. This includes the hooks Git LFS installs. "Allow hooks and other scripts to run" on the Mac turns them
  on for one repository. The device can edit files there, so scripts it changed can then run as the user.
- The device and the Mac can run different versions of Amon Hen, as with any SSH host, as long as the Mac's has what the device needs (both newer than 0.5.0); otherwise the error says so.
- A Mac doesn't connect to its own SSH hosts for the device. "Allow an SSH Host…" on the same page lets the device
  connect to such a host directly, with the same limits (`crates/remote/src/ssh/paired_host.rs`):
  - The Mac, over the user's own SSH, copies its engine to `~/.local/share/amonhen/paired/amonhen` on the host (asking
    before it sends one, as when opening a repository there). The path stays the same across versions, because the
    line in `authorized_keys` names it. After Amon Hen is updated, it brings this engine up to date when it starts and
    when it connects to the host: it copies one that is already on the host, and asks before it sends one. Only the app
    that the device's lines on the Mac name does this, so a release and a snapshot don't replace each other's. Until
    then the page says the host has another version, with an Update button.
  - The user adds the lines to `~/.ssh/authorized_keys` on the host; the window shows them and a command that runs over
    `ssh`, reads the file until they are there, and asks to delete lines with the same key and no limit.
  - The host has its own `paired.json`, changed from the Mac (`amonhen devices --host ssh://<host> …`). None is allowed
    at first.
  - The device learns the host's address and host keys from the Mac's gate (`hosts` in `amonhen-paired places`) and uses
    its keys for that Mac there. The host's keys come from the Mac's known hosts, and from `/etc/ssh` on the host for the
    types missing there.
  - The device must be able to reach the host itself: one behind a jump host (`ProxyJump`, `ProxyCommand`) is refused.
    So is a Windows host for now.
  - Remove… takes away the access on the host, which closes open connections, then shows the lines to delete. Removing the
    device does this for each of its hosts. A host that can't be reached stays listed until it is done.
- A host can also be opened with the device's other pair of keys, added there by hand. Such a line has no limit unless the
  user adds one, and the device sends its own engine there.
- Settings > Git > Local > iPhone & iPad lists the devices in `authorized_keys`, and warns about lines without the limit.
  Remove… first takes away the device's repositories, which also closes its open connections within a second or two, then
  shows the lines to delete and a command for it, and sees when they are gone. Pairing several devices with several Macs works
  the same way, one pair at a time. Forgetting the host on the device drops it from the list.
