# A paired iPhone or iPad can start only the engine

[日本語](../ja/journal/2026-12-24-pairing-limits.md)

**Adopted**, 2026-12-24. It replaced the first pairing, of 0.4.0.

## What was needed

An iPhone or iPad opens the repositories of a paired Mac over SSH. In 0.4.0, pairing added the device's key to the Mac's `~/.ssh/authorized_keys` with no limit. The device could run any command as the user, and get from the Mac to its SSH hosts. That was far too open.

## Options

For the key:

- **The app writes it**, after showing the line and asking
- **The app never writes it**: it shows the line, and the user adds it

For the way in:

- **SSH, with the key limited** to Amon Hen's engine
- **An entrance of Amon Hen's own**, without SSH: no `authorized_keys`, and permission kept in one place

## Decision

- The app only reads `authorized_keys`. The user adds and deletes the lines.
- The line lets the key start only the engine, not a shell.
- Repositories are allowed one by one, for each device. None is allowed at first.
- Hooks and other scripts don't run until they are allowed for that repository.

## Not adopted

- **An entrance of its own**: keeping one safe costs too much. Signing in and encryption are left to the OS's SSH server.
- **Letting the app write the file**: it decides who can log in, so it stays in the user's hands.

## What it costs

- Pairing takes a step in a terminal.
- Devices paired before had to be paired again.
- AI, `gh` and most git settings can't be used from the device.
- With scripts allowed, a device can still change one that then runs as the user.

## What followed

[The relay through the Mac](2026-12-25-ssh-relay-through-mac.md) was dropped with it.

## What would reopen it

Not recorded.

## Sources

- [#1066](https://github.com/fukusaka/amonhen/pull/1066) (the first pairing), [#1106](https://github.com/fukusaka/amonhen/pull/1106)
- [ios.md](../ios.md), "Pairing with a Mac"
- Notes from the discussion
