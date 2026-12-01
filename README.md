# [FPS] VECTOR – Core Gameplay Systems

Source code for the core systems of **[FPS] VECTOR**, a 10-player retro sniper shooter on Roblox that I designed and built solo. It runs on PC and mobile.

▶ **Play it:** [roblox.com/games/118690958359908](https://www.roblox.com/games/118690958359908)

This repo is a curated selection of the systems I wrote: the round loop, movement, the first-person weapon and server-side combat. It isn't the whole game. Shop, crates, battle pass and UI scripts are left out, so the code won't run on its own. It's here to be read.

## Systems

### Round system: `src/server/RoundScript.server.luau`
The match loop that runs the whole game.
- **Lobby → map vote → mode vote → load → match → victory → results**, each phase on its own timer (10 s votes, 7 s load window for the map intro cinematic)
- **Limited-time modes** (Headshots Only, Speed Demon, Juggernaut) rotate in every N rounds and never repeat back to back
- **Round-over freeze frame**: anchors every living player and bot, then hands off to a cinematic victory scene
- **Placement rewards**: cash and XP for the top 3 plus a participation reward, with progress snapshotted at match start so the results screen can show what each player earned
- Supporting modules: `MapManager` (map loading), `SpawnManager` (spawns with a timed safe-zone), `ModeVoteClient` / `MapVoteGui` (voting UI)

### Movement: `src/client/MovementSystem.client.luau`
A parkour-style movement kit tuned for a sniper game.
- Sprint with an input buffer, slide with momentum, a turn-rate limit and a cooldown, and prone
- Hold or toggle modes for sprint and prone, read from the player's saved settings
- Mobile support through a shared `MobileInput` action layer
- `SlideCooldownEnforcer` watches speed bursts on the server and briefly takes back physics ownership from clients that slide faster than a legit client can

### First-person weapon: `src/client/Weapon/`
- `Shoot`: firing, scoping (FOV tween to 40), and tracers simulated at 3,000 studs/s up to 2,000 studs
- `ForViewModel` / `ViewModelAppearance`: the first-person viewmodel (arms + sniper), its positioning, sway and skins
- `WeaponCFrames`, `VMState`, `CameraUtil`: shared offsets and state

### Server-side combat: `src/server/CombatServer.server.luau`
An excerpt from the server's remote handler, written on the rule that **the client is never trusted**:
- Validates argument types, fire rate (1.5 s cooldown) and shot origin (it must be within 15 studs of the shooter), and rejects shots from dead players or during the round freeze
- **Lag-tolerant hit detection**: characters are tested with a slightly enlarged sphere cast, because the server sees targets about one ping behind the shooter, while walls use an exact ray
- Bullet penetration through up to 10 surfaces, headshot detection (accessories welded to the head count too), and kill credit
- Validated third-person animation sync (an allow-list plus a rate limit)

## Tech
Luau · Roblox Studio · client–server architecture with RemoteEvents · raycasting · TweenService · `default.project.json` for Rojo

## Development notes
I built [FPS] VECTOR from scratch, using my own system design for the round loop, movement, viewmodels, animations, shooting and combat. I used AI tools (Claude and Roblox Assistant) to find and fix bugs, and to help create some of the UI effects and the victory-scene VFX, which aren't included in this repo.

— Shreansh Jain ([GitHub](https://github.com/nightmaretethered) · [LinkedIn](https://www.linkedin.com/in/shreansh-jain-2a3726325))
