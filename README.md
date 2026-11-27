# MafiaFreeRide — gameplay mods for *Mafia: The Old Country*

[Leia em português](README.pt-BR.md)

A set of Lua mods for [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) that make the Free Ride mode
feel more alive and more dangerous: steal cars, rob civilians, get chased by the police, sell hot
cars, repaint them, and watch the city react. All of it is toggled from an in-game menu (F12).

> **Work in progress.** Built and tested on Steam build **24975580** (UE 5.4). A game update can
> stop UE4SS from starting until the signatures in this repo are refreshed. See
> [After a game update](#after-a-game-update).

## Features

| Module | What it does |
|---|---|
| Car theft | Steal parked and moving cars by looking at them and pressing **E** |
| Civilian combat | Civilians take damage, panic and flee; loot bodies with **E**; threaten and run over |
| Police | Wanted level, police response to crimes, bribe a cop with **B** |
| Traffic | Ambient traffic in Free Ride with adjustable density |
| Pedestrians | Ambient pedestrians who react to crime |
| Ambient | Scripted background characters (market vendors, idle NPCs) become real, reactive civilians |
| Voice | Reaction shouts and crowd murmur for civilians |
| AI | Enemies re-acquire you when you crouch, search your last known position and hear gunshots |
| Vehicle damage | Smoke, fire and explosions, including chain explosions |
| World | Day and night cycle and dynamic weather |
| Economy | Sell stolen cars at Pasquali's chop shop (**E** nearby) |
| Bodyshop | Visual customization: paint, interior, engine (**G** on foot) |
| Map markers | Shop icons on the native map |
| Interiors | Opens mission-only interiors in Free Ride |
| Mod menu | **F12** menu to toggle every module and change its options |

## Install

1. **Install UE4SS** (an experimental build; tested with v4.0.0-dev) into
   `Mafia The Old Country\MafiaTheOldCountry\Binaries\Win64\`, so that `dwmapi.dll` and the `ue4ss\`
   folder sit next to the game's executable.
2. **Download `MafiaFreeRide-<version>.zip`** from [Releases](../../releases) and extract it into
   the game folder (`...\steamapps\common\Mafia The Old Country\`), overwriting when asked.
   The zip adds:
   - `ue4ss\Mods\MafiaFreeRide\` — the mod;
   - `ue4ss\UE4SS_Signatures\` and `ue4ss\MemberVariableLayout.ini` — required for UE4SS to
     work at all on this game, which is compiled with Clang. Stock UE4SS fails with
     `PS scan timed out` without them.
3. Start Free Ride and press **F12**.

Settings are saved to `ue4ss\Mods\MafiaFreeRide\config.ini`. You can edit that file while the game
is closed.

### Uninstall

Delete `ue4ss\Mods\MafiaFreeRide\`. To run the game without UE4SS at all, add `--disable-ue4ss` to
the Steam launch options, or remove `dwmapi.dll`.

### After a game update

The UE4SS signatures point at functions inside one specific game executable. If the game updates and
UE4SS no longer starts (check `ue4ss\UE4SS.log`), the signatures need to be found again for the new
build. Watch this repo for a release that names the new build number.
[`notes/ue4ss-signatures.md`](notes/ue4ss-signatures.md) explains how they were found.

## Controls

| Key | Action |
|---|---|
| **F12** | Open and close the mod menu (arrows to navigate, Enter or left/right to change, Esc to close) |
| **E** | Looking at a car: steal it. Near a body: loot it. At Pasquali's: sell the car |
| **B** | Bribe the police |
| **G** | Open the bodyshop (on foot, at a shop) |

## Repository layout

| Path | Contents |
|---|---|
| `mods/lua/<Mod>/Scripts/main.lua` | Source for each module (one mod per folder) |
| `mods/lua/MafiaFreeRide/` | The shipped bundle: every module loaded in one Lua state. **Generated** |
| `mods/lua/MafiaDevTools/` | Developer-only tools (dumps, automation bridge). Not shipped |
| `ue4ss-config/` | UE4SS signatures and member layout for build 24975580 |
| `notes/` | Reverse-engineering notes per system (Portuguese) |
| `scripts/` | Bundle build, release packaging, reverse-engineering helpers |

## Development

See [DEVELOPMENT.md](DEVELOPMENT.md) (Portuguese) for the workflow: live-editing mods with hot reload,
the dev bridge, and how to rebuild the signatures.

Short version:

```powershell
.\link-mod.ps1 MafiaFreeRide           # junction the mod into the game's UE4SS Mods folder
# edit mods/lua/<Mod>/Scripts/main.lua, then:
.\scripts\build-freeride.ps1           # regenerate the bundle (CI fails if you forget)
.\scripts\package-release.ps1 -Version 0.1.0   # local zip in dist/
```

A release is cut by pushing a tag: `git tag v0.1.0 && git push origin v0.1.0`. CI checks that the
Lua compiles and that the bundle is current, builds the zip and opens a **draft** GitHub release.

## License

[MIT](LICENSE). *Mafia: The Old Country* is a trademark of its owners; this project is not affiliated
with or endorsed by them, and contains no game files.
