# Menus for choosing how to pull

[日本語](../ja/journal/2026-10-31-pull-menus.md)

**Built, then taken out.** The toolbar menus went on 2026-10-17 and Repository > Pull With on 2026-10-31.

## What was built

On 2026-10-16, with the first full menu bar and toolbar:

- ▾ menus on the toolbar's Pull, Push and Branch buttons
- Repository > Pull With: Merge, Rebase, Fast-Forward Only

Choosing a way to pull ran it at once.

## Why it was taken out

- **The ▾ menus.** One click on a toolbar icon must not send or rewrite anything. Pull and Push now open a sheet that shows the commits first, and the Pull sheet has the choice of how to pull. Without ▾, the icons are also the same size as the others.
- **Pull With.** It stayed two weeks longer, up to 0.2.8. By then it only opened the same sheet with a choice already made, so people chose twice.

## What replaced it

The Pull sheet. It starts from git's settings, and says what each way does.

## What would reopen it

Not recorded.

## Sources

- [ux.md](../ux.md), section 5
- Commits `77bd38b14` (built), `63c39905d` (the ▾ menus taken out), `01da313d5` (Pull With taken out)
