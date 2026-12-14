# VitalOrb

A small player orb for **WoW Forever** (Interface 16001), same family as ShardOrb. Inner disc is your health. Outer ring is your mana. The orbit buttons start empty so you can drop whatever spells or consumables you want on them.

MIT-style. Do what you like with it.

![vitalorb](orb.png)

## Install

Copy the `VitalOrb` folder to:

`World of Warcraft/_forever_/Interface/AddOns/VitalOrb`

You should have:

```
VitalOrb/
  VitalOrb.toc
  VitalOrb.lua
  orb.png
  README.md
```

A **new** addon or a new `.toc` needs a full client quit. Lua-only edits are `/reload`.

Download the attached **VitalOrb.zip** from a GitHub release, not Source code (zip).

## The orb

- Black disc. **Red fill** is remaining health, draining **from the top down** (what's left sits at the bottom).
- **Health percent** in the middle.
- **Mana ring** around that, emptying **from the right, going left** (starts at 3 o'clock, counterclockwise). Classes with no mana use rage/energy on that ring instead.
- Thin black rim outside the ring.
- Drag the orb to move. `/vo lock` to freeze it, `/vo unlock` to drag again, `/vo reset` to recenter.

## Orbit buttons

Eight empty circled slots around the orb. Drop a spell from the spellbook, an item from your bags, or a macro onto a slot.

| Action | What happens |
| --- | --- |
| Drop onto a slot | Binds that spell / item / macro (out of combat) |
| Click | Uses it |
| Drag off a slot | Picks it up (clears the slot) |
| Drop onto another slot | Moves it |
| Alt-click | Clears the slot |

Slots light up on mouseover and flash when you click.

Forever will not change a secure button in a fight. If you drop something during combat, it waits until you leave combat to bind the click.

Consumable slots show a stack count. Icons desaturate when you are out, on cooldown, or can't use the spell.

## Slash

`/vitalorb` and `/vo`:

- `lock` / `unlock` / `reset`
- `scale 1.2` (0.6–2.0)
- `test` — fake 40% health and 25% mana for a few seconds so you can see the fills without taking a hit
- `status`
- `clear` — empty every orbit slot (out of combat)

## Notes

- Same Forever rules as ShardOrb: no `COMBAT_LOG_EVENT`, skip `issecretvalue` numbers, set secure `macrotext` at button creation (slots are rebuilt when you drop something, out of combat only). Player health/power are secret — the fill uses a StatusBar and `UnitHealthPercent` / `UnitPowerPercent` curves, not Lua math on `UnitHealth`.
- Do not Unix-symlink this folder into `_forever_`. Copy it.
