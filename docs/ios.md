# iOS

The iOS app (`apps/ios`) is a prototype. It opens repositories on SSH hosts with the built-in SSH client and the engine
running there; nothing runs git on the device. Japanese: [ja/ios.md](ja/ios.md).

## Pairing with a Mac

Typing an `ssh://` location on a phone is slow, so a Mac running Amon Hen is paired once with a QR code, and after that
its repositories are read again over SSH each time the list is refreshed.

- The device's keys: two keys are made the first time they are needed, `ssh-mldsa44-ed25519` (post-quantum hybrid,
  accepted by OpenSSH 10.6 or later) and `ssh-ed25519` for hosts that don't accept it yet. They are kept in the
  Keychain on this device only (not synced to iCloud) and tried in that order. Settings > SSH Hosts > This Device's SSH
  Keys shows the public keys to copy or share.
- On the Mac, File > Pair iPhone or iPad… shows a QR code (Remote Login must be on; the window says how otherwise). The
  code holds the Mac's Bonjour name, host name, user and port, a 32-byte secret and an expiry: it works once, for five
  minutes.
- On the device, + > Pair with a Mac… scans it. The device finds the Mac by Bonjour (`_amonhen-pair._tcp`) and connects
  with TLS using the secret as a pre-shared key (TLS-PSK), so only someone who saw the code can talk to the Mac. It sends
  its name and public keys (length-prefixed JSON) and waits.
- The Mac asks whether to allow the device, showing its name and key fingerprints. On Allow it adds the keys the Mac's
  sshd supports (`ssh -Q key`) to `~/.ssh/authorized_keys` with the comment `amonhen:<name>`, and replies with the user,
  host, port and the Mac's host keys, which the device adds to its known hosts.
- The device then signs in over SSH and runs `amonhen places` (the engine is sent first, with the usual consent). Its
  bookmarks (favorites first) and recent repositories that still exist are listed in Repositories under
  `user@host`, and searched with the rest.
- `authorized_keys` is the only record on the Mac: Settings > Git > Local > iPhone & iPad lists the devices and
  removes one (its lines), and deleting the lines by hand does the same. Pairing several devices with several Macs works
  the same way, one pair at a time. Forgetting the host on the device drops it from the list.
