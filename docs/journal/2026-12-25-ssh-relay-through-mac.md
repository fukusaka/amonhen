# Opening a Mac's SSH hosts through the Mac

[日本語](../ja/journal/2026-12-25-ssh-relay-through-mac.md)

**Built, then taken out** of the iOS app: in 0.4.1 on 2026-12-19, out in 0.4.3 on 2026-12-25.

## What was built

A paired iPhone or iPad listed the Mac's bookmarks on other SSH hosts and opened them through the Mac. The Mac connected with its own SSH settings and keys, so the device needed no key on those hosts.

## Why it was taken out

Whoever held the device could use the Mac's keys to reach every host the Mac could. Access could be taken away only for the Mac as a whole, not for one host. It didn't fit [the limits set on paired devices](2026-12-24-pairing-limits.md).

## What replaced it

The device connects to the host directly, with its own key. The Mac sets the host up: it puts the engine there and keeps the list of repositories the device can open. The same limits apply as on the Mac.

## What was lost

- Hosts that only the Mac can reach, such as those behind a jump host, can't be opened from the device.
- Windows hosts can't be allowed for a device yet.

## What is left of it

The engine still understands `ssh://host/path?via=relay`. Paired devices no longer use it, and removing it was left for later.

## What would reopen it

Not recorded.

## Sources

- [#1097](https://github.com/fukusaka/amonhen/pull/1097) (built), [#1106](https://github.com/fukusaka/amonhen/pull/1106) (taken out)
- [ios.md](../ios.md), "Pairing with a Mac"
