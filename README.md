# Dawnwalker Haptics – The Blood of Dawnwalker → SimHub bass shakers

Feel the fight in your seat: your sword hits, hits on you, vampire powers and big story moments each get their own feel and their own shakers.

| Effect | Feel (default) | Default shakers (example: two 5-channel outputs) |
|---|---|---|
| Your hits | punch, 45 Hz, 140 ms | output 1, first 3 channels |
| Hits on you | heavy punch, 30 Hz, 230 ms | output 2, first 3 channels |
| Spells and magic | surge (swells in, rising pitch, tremolo), 38 Hz, 480 ms | last 2 channels of each output |
| Story events | rumble (slow swell, long tail), 26 Hz, 1.1 s | every channel |

Everything (frequency, length, strength, feel, and which shaker plays what) can be changed on the plugin page in SimHub. Each output also has **Move to this card**, which moves its settings to another sound card.

## Parts
| Part | Where it runs | What it does |
|---|---|---|
| `ue4ss/DawnwalkerHaptics` | In the game, via [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) | Hooks the game's own combat code, camera shakes and controller rumble; writes events to `haptics.txt` |
| `plugin/` (C#, .NET Framework 4.8) | In SimHub | Watches `haptics.txt` and plays the effects on the chosen sound card channels |

## Install (automatic)
1. Close the game and SimHub.
2. Download `DawnwalkerHaptics-<version>.zip` from [Releases](../../releases), extract it, and double-click **`Install.bat`**.
3. Start SimHub, enable **Dawnwalker Haptics** if it asks, and try the Test buttons. In game, **F8** sends one of each effect.

The installer:
- finds the game in your Steam libraries and SimHub from its registry entry (it asks if it can't);
- downloads **UE4SS v4.0.0** from the [official UE4SS release](https://github.com/UE4SS-RE/RE-UE4SS/releases/tag/v4.0.0) and applies UE4SS's own settings for this game (skipped if UE4SS is already installed);
- installs the game mod and switches UE4SS's built-in cheat/console mods off in `mods.txt` (they crash this game);
- installs the SimHub plugin and points it at your game folder, keeping any plugin settings you already have;
- asks for administrator rights only if it can't write to the SimHub or game folder.

`Uninstall.bat` removes the mod and the plugin, and asks before removing UE4SS. Your plugin settings are kept.

## Install (by hand)
1. **UE4SS** (tested with v4.0.0): from the [UE4SS releases](https://github.com/UE4SS-RE/RE-UE4SS/releases), extract `UE4SS_v4.0.0.zip` into `<game>\Dawnwalker\Binaries\Win64\` (you get `dwmapi.dll` and a `ue4ss` folder).
   From `zCustomGameConfigs.zip` on the same page, copy the contents of `TheBloodOfDawnwalker\` into that `ue4ss` folder (it holds `UE4SS-settings.ini` and `UE4SS_Signatures` for this game).
2. **The mod:** copy `ue4ss\DawnwalkerHaptics` into `<game>\Dawnwalker\Binaries\Win64\ue4ss\Mods\`.
3. **mods.txt:** in `ue4ss\Mods\mods.txt`, add `DawnwalkerHaptics : 1` and set every built-in mod to `0` except `Keybinds`. The built-in cheat and console mods crash this game.
4. **SimHub:** close SimHub, copy `DawnwalkerHaptics.dll` into the SimHub folder (usually `C:\Program Files (x86)\SimHub`), start SimHub and enable **Dawnwalker Haptics**. It copies your outputs from ShakeIt Bass Shakers the first time.
5. If your game isn't in `D:\SteamLibrary\steamapps\common\The Blood of Dawnwalker`, set the event file path on the plugin page to `<game>\Dawnwalker\Binaries\Win64\ue4ss\Mods\DawnwalkerHaptics\haptics.txt`.

If the game crashes at start-up, check other mods first: memory-patching fixes built for an older game patch (for example camera/FOV fixes) crash after game updates. Deleting `dwmapi.dll` switches UE4SS off.

## Where the effects come from
The mod hooks the game's own functions, listed in `GAME_HOOKS` in `Scripts\main.lua`:

| Effect | Game events |
|---|---|
| Your hits | your weapon's hitbox hitting, enemy killed, finishers, parries, vampire abilities landing |
| Hits on you | enemy weapon hits, enemy attacks that landed, blocked hits |
| Spells and magic | focus/vampire abilities, shadowstep, runes dispelled, ability camera shakes (`AA_…`) |
| Story events | human/vampire form change, your death, new or finished quests, cinematics, combat starting |

## In game
- **F8**: sends one of each effect (tests the whole chain).
- **F7**: writes the hook status to `discovery.log`.
- `Mods\DawnwalkerHaptics\gamehooks.log`: how often each game function fired and how many effects it produced.
- `Mods\DawnwalkerHaptics\discovery.log`: every camera shake and rumble name seen, with the effect it was mapped to. Tune `RULES` in `Scripts\main.lua` from it.
- `SNIFF = true` at the top of `main.lua` turns on a scanner that hooks many of the game's combat functions and reports which fire (`sniff.log`). It's for finding new events; leave it off for normal play.

## Build
`dotnet build -c Release` in `plugin\`, or `make-release.ps1 -Version vX.Y` to build the release zip into `dist\`. The project references the DLLs in `C:\Program Files (x86)\SimHub`; change `SimHubDir` in the `.csproj` if yours is elsewhere.
