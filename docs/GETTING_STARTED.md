# Getting started

Install the gdblood CLI and Blood 0.0.30 toolchain in one command, then open your project in Godot 4.7 or newer. You
write no C, and need no Visual Studio, Bash (on Windows), Homebrew, or build system besides Blood.

**Windows 10/11 (PowerShell, x64)** — downloads and SHA-256-verifies `gdblood.exe`, `gdblood-clang.exe`, Blood 0.0.30,
and `llvm-mingw` into `%LOCALAPPDATA%\gdblood\tools`, installs the `gdblood` agent skill into `%USERPROFILE%\.agents\skills\gdblood`
(pass `-NoSkill` to skip), and adds the tools to your User `PATH` (pass `-NoPath` to skip `PATH`, or `-Version v0.8.4`
to pin a release):

```powershell
irm https://raw.githubusercontent.com/mrkordell/gdblood/dev/scripts/install.ps1 | iex
```

**macOS (Apple Silicon) and Linux (`x86_64`)** — downloads and SHA-256-verifies `gdblood` and Blood 0.0.30 into
`~/.local/share/gdblood/tools`, symlinks `~/.local/bin/gdblood` and `~/.local/bin/blood` (and links
`~/Library/Caches/gdblood/tools` on macOS for Godot's editor plugin), installs the `gdblood` agent skill into
`~/.agents/skills/gdblood` (pass `--no-skill` to skip), and checks for Apple's Command Line Tools (Apple Clang 17+ on
macOS arm64) or Clang 16+ (Linux `x86_64`, Clang 18+ on Linux `arm64`):

```sh
curl -fsSL https://raw.githubusercontent.com/mrkordell/gdblood/dev/scripts/install.sh | sh
```

Both installers are idempotent and safe to re-run to upgrade. To pin a release on macOS/Linux, pass
`| sh -s -- --version v0.8.4`. See [Platforms](PLATFORMS.md) for details and offline/manual setup.

## Start with an AI agent

Paste one sentence into **Claude Code**, **Codex**, or **Antigravity**:

```text
Install gdblood from https://github.com/mrkordell/gdblood and build me a Godot 4 game in ./my-game.
```

You can also add the skill directly via `npx skills add mrkordell/gdblood`. The installer bundles the skill
automatically, and `gdblood new` works standalone with zero manual cloning.

### Create your first game

```sh
gdblood new my-game                    # 2D starter (default)
gdblood new --template 3d my-3d-game   # 3D Forward+ starter (Node3D, CharacterBody3D, Camera3D, HUD)
cd my-game && gdblood check && gdblood play run tests/smoke.play
```

`gdblood new` automatically downloads and caches the SHA-256-verified starter bundle once (in
`~/.cache/gdblood/sources/` on Unix or `%LOCALAPPDATA%\gdblood\sources\` on Windows), vendors `gdblood/` inside
`my-game/`, installs `.agents/skills/gdblood/`, and writes a passing `tests/smoke.play`. *(Offline from a local
checkout? Pass `--gdblood /path/to/gdblood` or run `./gdblood/gdblood new my-game`.)*

Every new project ships with `.agents/skills/gdblood/` pre-installed (kept fresh by `gdblood upgrade`) and a passing
`tests/smoke.play` (`cd my-game && gdblood play run tests/smoke.play`). Open `my-game/godot/project.godot` in Godot and
press Play: a window opens with a button that counts its clicks.

## Pressing Play

You never build by hand. Godot does it when you press Play, and starts the game with your new code.

- **The first time you open a game,** it builds before the scenes open. That takes seconds for a small game, and can take
  minutes for a large one. A first-launch progress banner in the editor (and the **Blood** panel) shows **Step 1/2**
  (toolchain probe) and **Step 2/2** (first compile), live elapsed time, a rolling build log tail, and a clickable
  **Cancel** button. The same happens when you open it after `git pull`.
- **After a change,** returning to Godot starts a build in the background, and Play finishes or starts one if needed. One changed line in a small game took a second. Without a change, it takes a tenth of a second.
- **Esc or the banner's Cancel button stops a build.** Then nothing starts. The editor waits for the build, so you cannot work in it meanwhile.
- **If the code has a mistake,** nothing starts. The panel **Blood** below shows the first mistake with the code around it. Click its
  place to open the file: in the editor that you named in Godot's settings (Text Editor > External), or in VS Code
  or one like it if it is on your PATH, or else in a small window of Godot.
- **The editor itself keeps the classes it started with.** The game you play has the new ones. To see a new class or field in
  the Inspector, choose Project > Reload Current Project.
- **Scenes keep their values and your edits.** If a text scene or resource (`.tscn`, `.tres`) has a class or field that the
  editor does not know yet, gdblood saves your edits and puts back what Godot dropped. Where that is not possible (binary
  `.scn`/`.res` files, or an edit that conflicts with dropped values), the file stays as it was, your edits go into a
  `NAME.your-edits.EXT` copy beside it, and the panel **Blood** and the close dialog warn you. Saving under a new name writes
  the file without those unknown values and says so.
- **Do not commit `.dll`, `.dylib`, or `.so` files.** Just like a Godot .NET or `gdext` Rust project, games keep `godot/bin/` out of git (`starter/.gitignore` already ignores it). Every developer opens the project in Godot, installs the local toolchain once, and lets Play build natively on Windows, macOS, or Linux.
- **Guided local setup inside Godot (no restart needed).** If `gdblood`, Blood, or the platform C compiler is missing or out of date when you open a project or press Play, the editor opens the **Set up GDBlood** dialog with a live 3-row status checklist (`gdblood CLI`, `Blood`, `C Compiler / SDK`), a copyable one-step install command, an **Install Now** button, and **Check Again & Build** — which detects freshly installed tools on disk without restarting Godot, builds the library locally, loads the extension, and launches Play.
- **Prebuilt binaries remain optional for playtester drops.** If a machine has an up-to-date prebuilt library in `bin/` whose `.made-from` note matches the `.blood` files on disk, pressing Play runs immediately without installing Blood.

All ways to play work, F6 for the open scene too. This is done by the plugin `gdblood` in `godot/addons/gdblood`, which is on in
new games. An older game gets it from [`upgrade`](#moving-to-a-newer-gdblood).

## The command line

`gdblood/gdblood watch` works without the editor.

[A small game, whole](SMALL_GAME.md) is one page with all files of one: rules, tests, a menu, a saved file and the scene.

`watch` builds the game and starts it. When you save a file it builds again and restarts the game. **To tune a number
while the game runs, [put it in a resource](#tuning-numbers-while-the-game-runs)**: the running game takes the values of
a changed `.tres` file. If the build fails, you see the error and the running game stays. Ctrl-C ends both.

`gdblood/gdblood` is the command `gdblood` in the folder `gdblood`. `new` puts a copy of that folder in your game, so
you can delete the first one.

The editor can also [take each new build](PLATFORMS.md#reloading-in-the-editor) while it is open, on Linux. That is experimental and off by
default, because it can crash the editor when scripts call scene objects from threads of their own.

| | |
|---|---|
| `gdblood/gdblood add PROJECT` | Give Blood to [a Godot project you already have](#adding-blood-to-a-game-you-already-have) |
| `gdblood/gdblood setup` | Make [a fresh clone](#a-fresh-clone-a-second-worktree) ready (hydrates `.godot/imported` automatically from a cross-worktree CoW cache with `.md5` sidecars) |
| `gdblood/gdblood watch` | As above. With `--build-only` it starts no game, for work in the Godot editor |
| `gdblood/gdblood run` | Build and start the game once |
| `gdblood/gdblood build` | Build only. Play in the editor does it too, and an export makes [a library of its own](PLATFORMS.md#exporting) |
| `gdblood/gdblood generate` | Only write the generated files. A plain `blood check`, `blood test` or an editor needs them |
| `gdblood/gdblood test [--affected[=BASE]]` | Check all of the extension's code and run its tests (`--affected[=BASE]` scopes to git-changed packages and reverse dependents) |
| `gdblood/gdblood check [--affected[=BASE]] [--targets LIST]` | Say whether the game is good: [code, tests, static `play_lint`, scenes, `.tres` / `[sub_resource]` properties, cross-targets, and a short run](#is-it-good) |
| `gdblood doctor [--json]` | Check Blood version, C compiler/linker, Godot version, `libblood_host`, project imports, and cross-compile SDKs |
| `gdblood/gdblood docs Button.pressed` | Signature, description and an example of [any name](#finding-the-engines-methods). `docs --find as_node` searches helpers & methods, `docs building-a-list` shows a guide section, and `docs guides` lists them |
| `gdblood/gdblood play "press Start"` | Use the game [without a screen](#playing-without-a-screen): Forward+ renderer honesty (`--renderer`, `--display`), parallel `.play` runs (`--jobs`, `--perf`, `--sheet`, `expect max_frame_ms`), `play lint`, `play reload [--replay]` (`/// @save_state`), `play diff-shots BASE..HEAD FILE.play`, `start --close`, `--ui-only` & `.gdblood-play-ignore`, 3D/2D `click-world`/`hover-world`/`drag-world`, `group:<name>`, `hold`/`release`, `mouse-delta`, `call`/`/// @query`, Blood enum `expect`, `camera`/`camera2d`, `overlay`, 1-line `audit`, `@N` handles, Turn Deltas, `zoom`, `record --shots`/`replay`, `say`, Human Pins (`--to-test`/`--from-file`), and `state`/`diff`/`trace` |
| `gdblood/gdblood game` | [Run, diff, and profile pure `/// @command` rules](#game-commands) without Godot: `run`, `compare [--stats] [--trace]`, `--lto off\|thin\|full`, and `profile` (`--max-us`, `--max-allocs`, `--max-bytes`) |
| `gdblood/gdblood rename Old New` | Rename a class in the code, the scenes, the resources and the scripts, or a field: `rename Hero.health Hero.life`. `--dry-run` only shows the changes. Commit to git first. If it is interrupted, run it again |
| `gdblood/gdblood upgrade` | Change what [a newer gdblood](#moving-to-a-newer-gdblood) needs changed. `--dry-run` only shows it |
| `gdblood update [--check]` | Self-update an installed `gdblood` binary and `libblood_host` from SHA-256-verified GitHub Releases (`--version vX.Y.Z` pins a release) |
| `gdblood skill install [--project\|--global]` | Install gdblood's version-matched agent skill (`skills/gdblood/`) into `.agents/skills/gdblood` or `~/.agents/skills/gdblood` for coding agents |
| `gdblood/gdblood source godot.log` | Say which source [a player's log](#a-log-from-a-player) belongs to |
| `... run -- --headless` | What follows `--` goes to Godot |

The variables `GODOT` and `BLOOD` name the programs, if they are not on your `PATH`. `gdblood` gives each build of Godot
a [cache folder of its own](RULES.md#when-godots-import-crashes); `GODOT_CACHE` names another, and Godot's usual one if it is empty.

`GODOT` may also be a launcher: a script of yours that starts Godot, for example when it is its turn on a busy machine.
It gets Godot's arguments and the environment, and has to hand on both, Godot's output and its exit code. When the
launcher is ended, so must its Godot be: gdblood sends it `SIGTERM`, also when somebody ends gdblood. While it waits, it
makes the file that `GDBLOOD_WAITING` names, and removes it right before it starts Godot. One that gives up leaves the
file there or ends with code 75, and gdblood says that no Godot started. The wait counts against no limit of
`check` and `play`. The file may hold one
line for the author, such as `number 4 in line`, with a line break at its end; gdblood shows it, and the newest one
again every 30 seconds. Write each beside the file and rename it over the old one. Without the file, `play` gives up
after 120 seconds and `check` after 20 minutes. `check`, `play`, `run` and `watch` start Godot, while `check --quick`,
`build` and `test` do not.

`GDBLOOD_MAX_FPS=10` keeps every game that these commands start at 10 frames in a second, for a machine that others work on
too. Without it, `check` runs its first 120 frames at 60 in a second and those after at 10, `play` runs at 10, and `run` and
`watch` have no limit. `--max-fps` goes before the variable. Set it where you start `gdblood`: a launcher in `GODOT` comes too late for it.

| | |
|---|---|
| `my_game/main.blood` | The class at the root of the main scene. Put your own game in its place |
| `AGENTS.md` | One page with all that an AI agent needs to begin: the commands, a whole class, and how Blood writes what other languages write differently |
| `my_game/gdblood_generated/` | Written by every build: the lists Godot needs, and `me.clicks()` for each field. Do not edit or commit it |
| `godot/` | The Godot project. `my_game.gdextension` names the library |
| `workspace.blood` | Lists your packages, and gdblood's three in `.gdblood/engine`, which every build writes. Do not edit or commit those |
| `gdblood/` | A copy of gdblood |

To follow gdblood with git instead of keeping a copy, delete the folder and run
`git submodule add https://github.com/mrkordell/gdblood.git gdblood`. A game can also do without: `../gdblood/gdblood build` works
from any folder, and [several games can share a gdblood, or an engine of your own](SHARED_ENGINE.md).

Of Godot's 954 classes, a build only compiles those your code names, and finds them itself. When you use another one, the
next build has it.

## What goes where

**Keep the game in plain structs and functions.** Players, matches, rows and prices are plain structs, and what happens to them is
functions without `needs`. Make a Godot class, a struct with `@derive(gdblood.Class)`, only when

1. Godot must call it: `_process`, `_draw`, input,
2. a scene, the Inspector or GDScript must name it, or
3. it must outlive a call and receive signals.

A screen is one class, not one for each row. Every class more takes time in each build, puts its name into scenes, and
is one more thing that can go wrong when you rename or reload it.

**A class has two types.** `Shop.State` is the struct with the fields, which you write. `Shop` is the object, which gdblood adds:
functions receive it as `me`, other objects keep it in a field, and Godot knows the class by this name. **Write the rules
first, then `changed`, and the rest last:**

| | | |
|---|---|---|
| A rule | `Shop.State.bought(mut s: Shop.State, ..)` | Changes the state, and has no engine. Most handlers are rules |
| `changed` | `Shop.changed(me: Shop, s: Shop.State)` | Shows the state: sets texts, builds rows, emits signals |
| A function of the object | `Shop.open(me: Shop, ..)` | Everything else: `_ready`, input, saving, starting other things |

```blood
@derive(gdblood.Class)
pub struct Shop.State {
    pub node: gdblood.Control
    pub stock: Stock = Stock {}
    /// The node `Coins` of the scene.
    pub coins: gdblood.Label
}

/// @handler with item
pub fn Shop.State.bought(mut s: Shop.State, item: i64) { s.stock.sell(item) }

pub fn Shop.changed(_me: Shop, s: Shop.State) needs { gdblood.Godot } {
    s.coins.set_text("${s.stock.coins} coins")
}
```

**Build the screen in the scene**, and name its nodes in fields, as `coins` here. Then `changed` can use them and `_ready` only
connects signals. Make nodes in code when their number depends on the state, such as the [rows of a list](#building-a-list).

A test makes a state without Godot: `let s = Shop.State.blank()` has every field as in a new object, and `node` is `none()`. Then
`s.bought(3)` runs the rule. Write a `blank` of your own to begin with something else.

### Rules in a package

When there are many rules, give them a package of their own. Their tests then run without checking Godot's classes, and they
cannot call Godot by accident. Make a folder `my_game_rules/` with your files, which begin with `namespace my_game_rules`, and
this `package.blood`:

```blood
Package {
    name: "my_game_rules"
    deps: [Dep { name: "gdblood_state" }]
}
```

`gdblood_state` saves its types when the editor reloads your code. It also has GDScript's functions for numbers without the
engine: `gdblood_state.move_toward(x, 1.0, 0.1)`, `gdblood_state.pow(x, 0.75)`, [`sin` and its like](#angles-in-rules), and
[`hash_of`](#hashes-in-rules). Then add `"my_game_rules"` to the `members` in `workspace.blood`, and
`Dep { name: "my_game_rules" }` to the `deps` in `my_game/package.blood`. The game writes `my_game_rules.Stock`.

`assert got == wanted` says nothing about where two large values differ. `@derive(gdblood_state.Difference)` on the outermost type
does, with the types inside it. Unlike for `==`, `0.0` is not `-0.0`, and NaN is the same as NaN:

```blood
@derive(Eq, gdblood_state.Difference)
pub struct Plan { pub add: Vec<House> = [] }

test "the plan is the recorded one" { assert plan_street(town()).difference(recorded()) == "" }
```

A failed test then shows `"add[37].door: Out, wanted Auto, and 1 more" != ""`, or that `only the order differs`, which `==` allows in a `Map` or a `Set`. `std.BTreeMap` (sorted by key) and `std.OrderedMap` (preserving insertion order across `.remove()`) are supported alongside `Map` in both `gdblood_state.Difference` and live-reload state saving. A field of a type
that it cannot read, such as a node, is named and never counts as the same.

For structured logging inside pure rules without Godot, ask for `needs { std.Log }` (which defaults to `std.Log.Null` at zero cost), route records into Godot from node callbacks with `provide { gdblood.GodotLog } { ... }` (outside `me.edit { ... }`, since logging calls into Godot's sink), and assert captured records in unit tests with `provide { std.Log.Sim } { ...; let events = std.sim.Log.events(); ... }`.

For structured AI or rule **decision tracing** without Godot, ask for `needs { gdblood_state.Trace }` and build records lazily inside `gdblood_state.Trace.record_with() { ... }` (if copying this into a game package like `my_game/` rather than a pure-rules package, add `Dep { name: "gdblood_state" }` to its `package.blood`). It defaults to `gdblood_state.Trace.Off`, which `@inline(always)` eliminates completely at `-O2` (zero overhead and zero heap allocations when off). Capture and query decisions in `blood test` or `gdblood game run` with `provide { gdblood_state.Trace.Buffer }`, keep pure `State._process` ticks effect-free with `provide { gdblood_state.Trace.Off }`, and forward decisions into Godot's debug ring buffer (`gdblood play trace`) from node callbacks with `provide { gdblood.GodotTrace }` (outside `me.edit { ... }`):

```blood
pub fn choose_stance(tick: i64, actor: i64, dist: f64) -> str needs { gdblood_state.Trace } {
    let choice = if dist < 5.0 { "attack" } else { "hold" }
    gdblood_state.Trace.record_with() {
        gdblood_state.DecisionTrace {
            tick
            actor
            tag: "ai"
            seen: "dist=$dist"
            options: [
                gdblood_state.TraceOption { name: "attack", score: 10.0 - dist, note: "close" }
                gdblood_state.TraceOption { name: "hold", score: 5.0, note: "safe" }
            ]
            choice: choice.clone()
            reason: if dist < 5.0 { "in range" } else { "too far" }
        }
    }
    choice
}

test "decision trace captures scored options without Godot" {
    provide { gdblood_state.Trace.Buffer } {
        assert choose_stance(1, 7, 3.0) == "attack"
        let ai = gdblood_state.TraceBuffer.by_tag("ai")
        assert ai.len() == 1 && ai[0].actor == 7 && ai[0].choice == "attack"
    }
}
```

When an error ends a test, Blood names only its type: `returned error std.sys.IoError (tag 1)`. For now, write `dbg(path.clone())` where
the file is read, as in `std.sys.Fs.read_text(dbg(path.clone()))?`. The failed test then prints the line and the path above that, and
the last path is the one. For an error of your own write `fail dbg(..)`, with `@derive(Show)` above its type. A path without `/` in
front starts in the folder of the game's `workspace.blood`, wherever you type `gdblood/gdblood test`. With `blood test` it starts where you are.

### Large data in rules

Points of a shape, a table of prices: a long list of numbers, texts and plain structs is data, wherever it is written, and 100,000 numbers
build in 3 seconds. But when the items call a function, Blood makes code for each, unless the list is a constant with a `Vec` type:

```blood
pub const PRICES: Vec<Price> = [Price.new(1, 5), Price.new(2, 9)]
```

| Items that call a function | In a constant | In a function | In a function, release build |
|---|---|---|---|
| 5,000 | 1 s | 1 s | 3 s |
| 10,000 | 1 s | 2 s | 8 s |
| 30,000 | 3 s | 9 s and 1.1 GB of memory | more than a minute |

Those timings are from `blood test` after an edit in a package with nothing else. `gdblood check` warns of a function with 20,000 numbers and
texts in calls.

If Godot runs anyway, let it give the triangles once at the start, and hand them to the rule as a list: `mesh.get_faces()` has three `Vector3`
for each, also for the letters of a `TextMesh`. A rule cannot open
`res://` files itself: an exported game has them inside its `.pck`.

### How much memory a value takes

`gdblood_state.bytes_of(town)` is what a copy of any value takes with everything it owns, such as one step of an undo. To see where it
goes, write `@derive(gdblood_state.MemoryByField)` on the struct and show `town.memory_use().text()`. The package needs
`Dep { name: "gdblood_state" }`:

```text
58.1 KB, and 25.5 KB that its lists keep free
  plan.streets  40.0 KB  2500 items, and room for 1596 more: 25.5 KB
  houses        18.0 KB  120 items
```

A list that grew keeps room for more, also after you moved it into the undo. A `clone()` has no such room. What a `gdblood.Frozen` has is
not counted, because others have it too: `me.league().read() { league => gdblood_state.bytes_of(league) }`.

This is the size of a value. What a rule needs while it runs is the peak that [`gdblood game run`](#game-commands) shows. An object in
a running game also keeps free room that is not named here, in maps and in lists within lists: a map that was emptied counted 1.3 MB
and held 4.6 MB.

### Numbers that do not fit

Blood's `to_u32()` and its like cut off silently what does not fit: -1 becomes 4294967295, and `to_u64()` makes 18446744073709551615 of it.
`gdblood_state` has two for each of `u8`, `u16`, `u32`, `i16`, `i32` and `u64`:

- `gdblood_state.fit_u32(x)?` fails with `DoesNotFit`. For numbers from outside, such as a save.
- `gdblood_state.must_fit_u32(x)` stops the call. For numbers that only a mistake in the code can make wrong, such as a key made of several.

They take any number, also a float; only `fit_u64` wants one with a sign and no float. Both name the number: `-2 does not fit, only whole numbers from 0 to 4294967295 do`. A fraction or a `nan` does not fit either. Asking costs next
to nothing where a key is then looked up: 0.60 ns instead of 0.55. A loop that only makes keys goes from 0.07 to 0.40 ns for each.

`gdblood check` warns of a key made of several numbers, where two different things can get the same one: `x.to_u32() << 5`, and
`(x.to_u64() << 32) | z.to_u64()` with an `i32`, whose sign sets all upper bits. `z.to_u32().to_u64()` is right there. `@overflow(wrap)`
above the function says that this is wanted, as in a hash; `+` and `*` in it do not stop either then.

It only warns if it knows the type, from a parameter, a field, a `let` or `for c in cells`, and if no `assert` or `if` before asks about
the number. So it misses:

- keys of what a function returned, of an item such as `cells[i].x`, and those made with `*` or `+`
- `let a = x.to_u32()` with `a << 5` later
- a bare `.to_u64()` of a number below 0, which only `must_fit_u64` finds

There is no `fit_i64`: `1e30.to_i64()` cuts silently, too.

Untyped integer range literals like `for i in 1..=3` or `for i in 0..8` default to unsigned `u64` in Blood. Subtracting below zero (such as `i - 1` when `i == 0`) traps on underflow, and passing the loop variable to Godot APIs expecting `i64` or `i32` produces a type mismatch. Type the start bound explicitly (`for i in 1i64..=3` or `for i in 0i32..8`) whenever you need signed arithmetic.

### Angles in rules

New rules take `std.f64.sin`, `std.f64.cos` and `std.f64.atan2`. They are written in Blood, need nothing, and do not depend on
the system's library. Their last bit can differ from GDScript's. For rules that replace GDScript, or are compared with it:

`gdblood_state.Libm` has GDScript's `sin`, `atan2`, `exp`, `log` and their like without the engine, for rules and
`@background` functions. They call the C library, as Godot does, and Blood wants a function to say so:

```blood
pub fn height_at(angle: f64) -> f64 needs { gdblood_state.Libm } { gdblood_state.Libm.sin(angle) * 3.0 }

test "a wave starts level" {
    provide { gdblood_state.Libm } { assert height_at(0.0) == 0.0 }
}
```

What calls `height_at` needs the same words, unless it has `needs { gdblood.Godot }`, which includes them. The package lists
`Dep { name: "gdblood_state" }`.

Once a test provides `Libm`, Blood also wants `allow_ffi: true` in two places, and `gdblood upgrade` writes it there. One is
the package with the test: `Dep { name: "gdblood_state", allow_ffi: true }`. The other is the way to it from the game:
`Dep { name: "my_game_rules", allow_ffi: true }` in `my_game/package.blood`. If the game does not list the package itself, each
`Dep` on one way to it needs the word. Packages whose tests do not provide `Libm` need nothing.
`gdblood/gdblood check` names a missing line. Plain `blood check` does not if the package has an `ffi`: then `blood test` ends
with `undefined reference to gdblood_state_sin`.

A test that provides a layer of your own over `Libm`, such as `layer LikeGodot: Trig needs { gdblood_state.Libm }`, needs one more
line in the `package.blood` of that layer, after the `deps`: `ffi: Ffi { symbols: [] }`. `gdblood upgrade` writes this too. The
empty list is enough, although Blood's error asks for symbols.

A [`@background` function](#heavy-work-on-other-threads) that calls `height_at` says so among its own needs, and the package
of the game lists `Dep { name: "gdblood_state" }` beside `my_game_rules`:

```blood
/// @background
pub fn make_waves(count: u64) -> Vec<f64> needs { std.tasks.Tasks, gdblood.Progress, gdblood_state.Libm } {
    [my_game_rules.height_at(i.to_f64() * 0.1) for i in 0..count]
}
```

Nobody has to provide it: the job gets `Libm` from gdblood.

On Linux the results are GDScript's to the last bit. Like GDScript's, they can differ between computers with different C
libraries, and on Linux between a processor made since about 2013 and an older one. So two players who must see the same cannot
rely on them, and a recording that is compared to the last bit holds for the kind of computer it was made on.

### Hashes in rules

The type of the numbers decides what is hashed. Two `i32` are a `Vector2i`, and `hash_of` does not say that you may have meant a
list:

| GDScript | Blood |
|---|---|
| `hash(5)`, `hash("oak")` | `gdblood_state.hash_of(5i64)`, `gdblood_state.hash_of("oak")` |
| `hash(Vector2i(1, 2))` | `gdblood_state.hash_of((1i32, 2i32))` |
| `hash(Vector3(x, y, z))` | `gdblood_state.hash_of((x, y, z))`, with all three in `f32` |
| `hash([1, 2])` | `gdblood_state.hash_of_list((1i64, 2i64))` |
| `hash([Vector3i(x, y, z), i])` | `gdblood_state.hash_of_list(((x, y, z), i))`, with `x`, `y` and `z` in `i32` and `i` in `i64` |
| `hash(points.to_byte_array())` | `gdblood_state.hash_of_bits(points)`, for a list of `f32`, `f64`, `i32`, `i64`, `Vector2`, `Vector3`, `Vector4` or `Color` |

The last one compares two long lists by one number, and by their bits: `-0.0` is not `0.0`. GDScript's `hash(points)` takes those for the same.

### Random numbers in rules

`gdblood_state.RandomNumberGenerator` is Godot's class without Godot: from the same seed, the same numbers. It is a plain value,
so it can be in the state, and a test can choose the seed:

```blood
pub fn roll_twice(mut rng: gdblood_state.RandomNumberGenerator) -> i64 { rng.randi_range(1, 6) + rng.randi_range(1, 6) }

test "the same seed gives the same rolls" {
    let rng = gdblood_state.RandomNumberGenerator.with_seed(5)
    let first = roll_twice(mut rng)
    rng.set_seed(5)
    assert roll_twice(mut rng) == first
}
```

It has `randi`, `randf`, `randi_range` and `randf_range`, and `get_state` and `set_state` for a saved game. It never seeds itself:
take a seed from outside, such as `gdblood.randi()`. GDScript's `randf_range` without a generator gives other numbers than
`rng.randf_range`, in Godot too.

### Rules without a game

Rules can also begin in a repository of their own, with nothing but Blood:

```sh
gdblood/gdblood new --rules prices
cd prices
blood test
```

Your packages are the folders in `blood/`. Beside them is `gdblood_state/`, a copy of gdblood's, because Blood takes no package from
outside the repository. Commit it, and do not edit it: `~/gdblood/gdblood --in prices upgrade` replaces it with a newer one.

**When a package moves into a game,** move its folder and nothing else. In a game from [`gdblood add`](#adding-blood-to-a-game-you-already-have)
it goes to `blood/`, and in one from `gdblood new` beside `my_game/`, with a line in the `members`. Then the class package lists it in its
`deps`, and `gdblood/gdblood upgrade` adds [what its tests may need there](#angles-in-rules). No line of the package changes: it finds the `gdblood_state` of the game, and the copy stays behind.

If the game is there already, skip all this. `blood test prices` in the game runs only that package's tests, without Godot.

### More about classes

`my_game/main.blood` is a whole class like this. [Rules and `changed`](RULES.md#rules-and-changed) says when `changed`
runs. When several classes need the same rule, [make it a trait](#sharing-behaviour-between-classes).

## Moving to a newer gdblood

Commit your game, get the newer gdblood into a folder of its own, and start `upgrade` from there:

```sh
~/gdblood/gdblood --in my-game upgrade
```

It puts a copy of itself in place of `gdblood/` in your game. Then it adds the lines that `workspace.blood` and the `package.blood`
of your rules lack, and changes names in your code that have moved. It turns on the plugin that
builds when you press Play; restart Godot if it is open. It shows each line first, and `--dry-run` only shows them.
Your own lines and comments stay as they are, and a second run changes nothing. If `gdblood/` is a submodule, move that, and run
`gdblood/gdblood upgrade`. Other commands never edit these files, but say when an upgrade is due.

A manifest that is written in an unusual way stays as it is, and `upgrade` says what to add. The rest is for you too:
generic code that hands on what a call returned may need `+ std.Storable` on its type, and a function of yours that is called
`changed` needs another name, unless it is meant to [show the state](RULES.md#rules-and-changed). `gdblood/gdblood check` says
where.

One call may do something else than before: if you have a `Hero.State.set_health(mut s, health: i64)`, `me.set_health(5)` now runs it, where
gdblood's own setter only stored the 5. The same goes for `add_`, `toggle_`, `push_` and `insert_`. A warning names each of them.

## Adding Blood to a game you already have

Close Godot, commit your game, and name the folder with `project.godot`:

```sh
gdblood/gdblood add my-game/client farm --root my-game
cd my-game
gdblood/gdblood check
```

It replaces none of your files, and adds lines to `.gitignore` and `project.godot`, for the plugin that builds your code when you
press Play or export. The rest is new:

| | |
|---|---|
| `blood/farm/` | The package with your classes. All packages together become one library, `client/bin/libfarm.debug.so` |
| `blood/farm_rules/` | A first package [without Godot](#rules-in-a-package), with a test |
| `workspace.blood` | Lists every folder in `blood/`, and names the version of Blood |
| `gdblood/` | A copy of gdblood. Commit it, so that every clone has the one that the game needs |
| `BLOOD.md` | One page with all that an AI agent needs to begin. Name it in your own `AGENTS.md` |

These are in the folder of your git repository. If that is the Godot project itself, they are in there, and Godot is told not to look
into them for assets. Without a name, the package is named after that folder.

`--root` names the folder of your git repository. You can leave it out if you start `add` in that folder, or if it is the Godot project
itself. `add` says where it writes before it does, and stops before that if the folder has files that are not committed. A copy of a
project in a folder that git ignores, a worktree and a submodule are projects of their own: nothing is written around them. Where such a
copy has no `.git` of its own, nothing tells how far it goes. Then everything goes into the Godot project, unless `--root` names the copy.

If your project has a command of its own that starts gdblood, such as `./gd`, name it with `--command ./gd`: BLOOD.md and every message then
call it so. `add` and `upgrade` find a script beside `workspace.blood` that hands on what it gets, with `gdblood/gdblood "$@"`. The name stands in the
first line of `workspace.blood`, where you can change it: `// @command ./gd`.

**For another package of rules** make a folder in `blood/` with a `package.blood`, and add it to the `deps` in `blood/farm/package.blood`.

### Rewriting a script in Blood

Compare the results with those of the script for the same input, to the last bit and not within a tolerance. If you recorded the
script's, compare on the kind of computer the recording was made on: elsewhere `sin`, `pow` and their like
[can differ](#angles-in-rules) with nothing wrong. These two are easy to miss:

**A number in a vector is an `f32`.** A plain `float` of GDScript has 64 bits, but a number out of a `Vector2`, `Vector3`,
`Color` or `PackedFloat32Array` has only 32, also when a script reads it back. So keep the pair as it is, and not the number alone:

| GDScript | Blood |
|---|---|
| `const GATE = Vector2(0.3, 2.1)` | `const GATE: (f32, f32) = (0.3, 2.1)` |
| `GATE.x * 0.5` | `GATE.0.to_f64() * 0.5` |

With `const GATE_WIDE: f64 = 0.3` the result is a little off, and nothing tells you.

**The files of a package share their names.** A `priv fn` belongs to the package: another file can call it, and two files
cannot both have a `priv fn top_of`. The same goes for types and constants. So make one type for each script, and put its
functions and constants on it. There `priv` means this file only:

```blood
pub struct Fence {}

priv const Fence.HEIGHT: f64 = 1.2

priv fn Fence.top_of(ground: f64) -> f64 { ground + Fence.HEIGHT }
```

A type needs a name of its own in the package.

## A fresh clone, a second worktree

Open it in Godot and press Play. Compiled files are not in git, so Godot builds them first. Messages about unknown classes from before
that build are cleared from Output.

Without the editor,

```sh
gdblood/gdblood setup
```

builds the library and lets Godot import the project. You do not even need to run `setup` or `generate` first in a fresh
clone or worktree: `check`, `test`, `build`, `play`, and `game` automatically bootstrap `.gdblood/engine` on demand
before invoking Blood. `gdblood/gdblood run` also imports before starting the game, so this alone is enough to try
somebody's branch: `gdblood/gdblood run -- res://fields/field.tscn`.
`run`, `watch`, `check` and `play` import again when a file or a class of a script is missing, as after a change of the branch.

- **Blood:** if the `blood` on your PATH is older than the one gdblood needs, gdblood takes the right one, if any copy of gdblood has
  used it on this computer or it is in `~/.blood/toolchains`. Otherwise Blood downloads it to there. Your `blood` stays what it was.
  `BLOOD_TOOLCHAIN_AUTO=0` keeps gdblood from downloading.
- **Tests in GDScript** run with `gdblood/gdblood run -- --headless --script ../tests/crop_test.gd`, from the project's folder as Godot
  takes them. The library is up to date then.
- **A Godot that has to be started in a special way,** as through a queue on a shared computer: name that program in `GODOT`. A
  small script in your repository that sets it and then starts `gdblood/gdblood "$@"` does so for everybody who uses the script.
- **Several people or agents** each need a folder of their own, a clone or a worktree: in one folder, everybody's build has the
  others' half-finished code. Let them write packages of rules, and one of them the package with the classes. Commands that meet in
  one folder take turns through a unified, re-entrant `.gdblood/turn` lock (so nested `gdblood` invocations in the same process tree
  never deadlock). The second says for whom it waits, and gives up after 15 minutes, or after `GDBLOOD_WAIT` seconds. A
  command that was killed holds up nobody. A plain `blood check` or `blood test` does not acquire `.gdblood/turn`; if concurrent
  Blood `0.0.30` K2 store writes collide anyway, `gdblood` automatically retries with jittered backoff and exits with code `2` and a
  clear store-contention diagnosis if contention persists.
- **Library ownership safety:** every gdblood-built `.so`/`.dylib`/`.dll` embeds a `GDBLOOD_OWNED_LIBRARY_V1` marker, so `gdblood`
  never refuses to replace a prebuilt gdblood binary pulled via `git pull` while still refusing to overwrite an unknown foreign library.
- **What is shared:** a library of source that is committed, once it is built, is copied for every other clone and worktree on this
  computer with the same source and Blood. So is gdblood's own command. After your first change Blood goes through the whole game once in
  a new folder, but a debug build compiles only what differs from what another folder has compiled. Keep a worktree and change its
  branch, and Blood goes only through what differs. What `build --for-debugger` makes is not shared, because a debugger looks for
  the source in the folder where it was built. The libraries and the compiled files take up to 1 GB each; the oldest go first.
  `GDBLOOD_SHARED=0` turns this off, and `~/.cache/gdblood` can be deleted at any time.
- **Cross-worktree `.godot/imported` cache:** `setup` and automatic imports (`run`, `watch`, `check`, `play`) maintain a
  content-addressed cache of self-contained imported assets (textures, audio, fonts, `.glb`) and their `.md5` sidecars under
  `~/.cache/gdblood/imports` (2 GiB LRU cap; override with `GDBLOOD_IMPORT_CACHE` or disable with `GDBLOOD_NO_IMPORT_CACHE=1`).
  Fresh worktrees hydrate `.godot/imported/` via Copy-on-Write reflinks (or atomic copy) before Godot regenerates
  `.godot/uid_cache.bin`, avoiding full asset re-imports.
- **Many builds at once:** each uses 4 threads. `BLOOD_JOBS` sets another number; more need more memory and are hardly faster.

## Giving functions to Godot

Godot calls its own methods, such as `_ready`, `_process`, `_draw`, `_gui_input` and `_notification`, if the class has them:

```blood
pub fn Main._ready(me: Main) needs { gdblood.Godot } { .. }
```

One that needs nothing of Godot can be a rule, which a test can call: `pub fn Main.State._process(mut s: Main.State, delta: f64) { s.time += delta }`.
The arguments are Godot's too, and the build says how to write them. A `pub fn` of the class whose name begins with `_` and
is not one of Godot's is an error, so that `_raedy` does not go unnoticed.

For any other function, a line above it says what Godot does with it. It may be a function of the object, or a rule, as
[above](#what-goes-where). Then `Main.State.clicked` is `clicked` for Godot, `Main.CLICKED` for a signal and
`me.clicked()` for you:

| | |
|---|---|
| `/// @handler` | A signal can be connected to it. `Main.clicked` becomes the constant `Main.CLICKED` |
| `/// @handler with row` | The same, and `row`, its last argument, is given where the signal is connected |
| `/// @method` | GDScript, C# and scenes can call it |
| `/// @query` | Read-only method (no `mut`, returns a value) callable from `gdblood play` `expect`/`wait` expressions |
| `/// @static` | The same for a function without an object: `Main.with_clicks(3)` in GDScript |
| `/// @steps` | It waits between its steps. See [Waiting](#waiting) |
| `/// @background` | It runs on another thread. See [Heavy work](#heavy-work-on-other-threads) |
| `/// @pointed`, `/// @places` | It tells `gdblood play` what is where. See [Playing](#playing-without-a-screen) |
| `/// @load_save` | `gdblood play` can start from a save |
| `/// @save_state` | `gdblood play` pins and warm-restart `play reload` can snapshot the current state to a save file |
| `/// @property` | Above `get_fill`, with a `set_fill` beside it: the property `fill`, which scripts use by that name. `/// @property range 0,10,0.1` adds a slider |

An argument may be `move`: `pub fn League.set_names(me: League, move names: Vec<str>)`. The list is then yours, to keep in
a field or give to a job without another copy. Without `move` you can only read it, or `clone()` it.

`/// @tool` stands above the struct instead. Its code then runs in the editor too, for nodes in the open scene, as
with GDScript's `@tool`. Without it the editor only shows and saves the exported fields.

`/// @constant` stands above a `const` of the class, and an enum named after the class needs no marker:

```blood
/// @constant
pub const Main.MOST: i64 = 100

@derive(gdblood.GodotType, Copy)
pub enum Main.Mode { Up, CountDown }

/// @method
pub fn Main.State.add(mut s: Main.State, by: i64 = 1, mode: Main.Mode = .Up) { .. }
```

Each marker is a `///` line of its own. One that is nearly right, such as `/// @Tool`, stops the build, and `// @tool` in a plain comment is a warning. In a sentence
or a fenced example it is only text.

GDScript finds `Main.MOST` and `Main.Mode.COUNT_DOWN`, and may call `counter.add()`.
Godot keeps the names of all constants and enum values of a class together, so two enums of a class cannot both have a `None`.

A signal is a struct named after its class, and `me.emit(Main.Counted { count })` sends it:

```blood
@derive(gdblood.Signal)
pub struct Main.Counted { pub count: i64 }
```

A rule has no `me`, so `changed` sends it. GDScript can call `reset`:

```blood
/// @method
pub fn Main.State.reset(mut s: Main.State) { s.clicks = 0 }

pub fn Main.changed(me: Main, s: Main.State, was: Option<view Main.State>) needs { gdblood.Godot } {
    s.label.set_text(click_text(s.clicks))
    if was is .Some(old) && old.clicks != s.clicks { me.emit(Main.Counted { count: s.clicks }) }
}
```

Compare with `was`, the state shown last. `changed` also runs at the start, where `was` is empty and nobody has clicked, and
after a change to any other field. A label can be set again without harm, but whoever hears `Counted` would count too often.

`changed` runs before the next frame is drawn, once for all changes until then. So `counter.reset()` gives the new state at once, while
the label is still the old one: read the state, and not the label. A game can end in between, so
[do not save in `changed`](RULES.md#rules-and-changed).

The `///` comments above a class, its methods, signals, properties and `export` fields appear in the editor: in
the built-in help, and as tooltips in the Inspector and where you add a node. An `icons/Main.svg` in the
Godot project becomes the icon of that class. The editor reads both when it opens, and again when it reloads the library.

In GDScript, a Blood class looks like any other:

```gdscript
var main: Main = $Main
main.counted.connect(func(count: int): print(count))
main.reset()
```

### Many values at once

A function that gives or takes more than one value has a struct for them:

```blood
@derive(gdblood.GodotType) @gdblood.GodotType(by_name)
pub struct Loot {
    pub coins: Vec<i32>
    pub gems: Vec<i32>
    pub note: Option<str>
    pub weight: f64 = 1.0
}

/// @static
pub fn Barrel.loot() -> Loot { Loot { coins: [5, 5], gems: [1], note: .None } }

/// @static
pub fn Barrel.worth(loot: Loot) -> i64 { (loot.coins.len() * 5 + loot.gems.len() * 100).to_i64() }
```

GDScript and C# get a `Dictionary` with the names of the fields, and give one:

```gdscript
var loot := Barrel.loot()
print(loot.coins, loot.gems)
Barrel.worth({ "coins": [5, 5], "gems": loot.gems })
```

A list may be an ordinary `Array`, an `Array[int]` or a `PackedInt32Array`, as long as every item fits.

Fields may change places and new ones may come, and scripts still read the right one. After you rename `gems`, `loot.gems` is an
error on the line that says it. `loot.get("gems")` is not: it gives null, so write `loot.gems` or `loot["gems"]`.
In the other direction a name that `Loot` does not have is an error, and so is a missing field, unless it is an `Option` or has a
default. The error says where, and what is there: `[3].gems[0]: expected an int from -2147483648 to 2147483647, got String "ruby"` for the
fourth of a list.

Records that a script already has in a `Dictionary`, with a cell as the key, need no script that takes them apart:

```blood
@derive(gdblood.GodotType) @gdblood.GodotType(by_name, ignore_others)
pub struct Tile { pub kind: str, pub turn: Option<i64>, pub step: i64 = 0 }

/// @static
pub fn Barrel.count_gates(tiles: Map<gdblood.Vector3i, Tile>) -> i64 {
    let count: i64 = 0
    tiles.for_each { _cell, tile => if tile.kind == "gate" { count += 1 } }
    count
}
```

`ignore_others` leaves out what a record has more than the struct. An error names the cell and the field, as in
`[(4, 0, 2)].kind: ..`.

Without `(by_name)` Godot gets an `Array`, and scripts read `loot[1]`. By name takes 3 to 5 times as long and twice the memory. That
matters for thousands of structs in one frame, and not for the few that most calls hand over:

| | by name | by place |
|---|---|---|
| one struct with 25 fields, to Godot | 8.5 µs | 2.4 µs |
| the same, from Godot | 6.5 µs | 2.2 µs |
| 3000 structs with 5 fields, to Godot | 4.2 ms | 0.8 ms |
| the same, from Godot | 4.4 ms | 0.8 ms |

Take names for a struct with three or more fields of one type. By place, `loot[0]` and `loot[1]` are both a list of numbers: if `gems`
moves in front of `coins`, scripts go on with the wrong one, and nothing says so. By place is right for a pair whose order is
clear, as `min` and `max`, and for thousands of structs at a time. For those, one struct with a list for each field is better still.

An enum whose variants carry values also takes `@derive(gdblood.GodotType)` and can cross in methods, signals, and `Handler.with`.
Where an enum without payloads is a number to Godot, an enum with payloads is an `Array` starting with the variant's name followed
by its fields in order: `["Nothing"]`, `["Paint", 0]`, or `["Move", 4, 5]`. Scripts can pass either a `String` or a `StringName`
as the first item, and an unknown variant, wrong length, or wrong field type is refused with an error naming the place.

### When you change something

`gdblood` reads the source before each build and writes the lists of all this for Godot. It stops at a marked
function that Godot cannot call, at a marker it does not know, and at a constant whose function is not marked. It warns about an
unmarked function with the name of a Godot method, about one that nothing calls, and about a rule for a signal in a class without
`changed`.

A method, property or signal needs a name of its own. Godot 4.8 also counts what the class inherits: it leaves
out a method called `name` and logs `already has member 'name'`. `gdblood` refuses a name of yours used twice, and warns about a
function with the name of a method that the engine class has, such as `rotate` in a `Node2D`.

After you add, rename or delete a class, a marker or a field, use `gdblood/gdblood check`. It writes the generated files
first. `blood check`, `blood test` and your editor work on your files too, with what the last command wrote. Run
`gdblood/gdblood generate` before them in a fresh clone, on another branch, and after a new marker, field, or class of Godot.
These are the errors when it is missing:

| Blood says | |
|---|---|
| `.gdblood/engine/gdblood_sys: is not a directory inside the checkout` | Nothing has been generated yet |
| `gdblood.Timer is not bound; did you mean gdblood.run_gdblood_generate.Timer` | Your code did not name `Timer` before. Generate, and leave the code as it is |
| `rejected unbound_name: gdblood.AudioServer.SpeakerMode.STEREO` | The same for an enum of a class |
| ``struct `gdblood.Control` needs `{ ... }` `` for `gdblood.Control.Anchor.BEGIN` | The same for an enum of a class that your code did name. If the enum does not exist, `gdblood check` says so, with those the class has |
| ``no method `.get_groups` on `gdblood.Label` ``, `dot_call: get_groups`, ``no trait impl providing `get_groups` for `gdblood.Label` ``, or ``struct `gdblood.Label` needs `{ ... }` `` for `gdblood.Label.get_groups` as a value | Your code did not use this inherited method before, of any class. Or it does not exist, and then `gdblood check` says so |

A class comes with all methods of its own and every class they name, but with an inherited method only once its name occurs in
your code. The usual ones, such as `add_child` and `queue_free`, are there from the start. `build` and `test` generate first, so when they
do not find a method, the mistake is in your code.

`watch --build-only` generates after every save. Classes and inherited methods stay when your code stops using them, so that you can switch back and
forth. That costs a little time in each check and nothing in the library; `generate --clean` removes them.

`blood lint` reads gdblood's packages too. `blood-lint.json` turns off one rule, `bool_param_flag`, because of Godot's own
methods. That turns it off for your code as well, since Blood has no setting for one package. Copy that file from `gdblood/starter` if your game is older. A class with only plain fields gets the advice to add
`@derive(Copy)`. List its state under `affine` in that file instead, like the starter's `Main.State`.

A build skips functions that nothing uses yet, mistakes included. `gdblood/gdblood test` finds those too: it checks all
of your code before it runs the tests. With arguments after `--`, such as `-- -k score`, it only runs the tests you picked.

## Is it good?

`gdblood/gdblood check` looks at everything it can without a player: the markers, the types, your tests, static
`play_lint` checks on any discovered `tests/*.play` scripts (zero Godot), the build,
whether each scene and script opens and has the methods it connects, and 2 seconds of the main scene. It names the
mistakes in the code together, each with its line and what to change. Blood itself does not look at types while it misses
a name, so there `check` looks further with a declaration in place of that name, for a moment and in a file of its own.
It then says that there may be more, because what depends on a missing name cannot be judged. After the code it stops at
the first step that finds something.

A good result lists what was *not* checked, such as handlers that nothing called. `--json` is for programs and has one
form for every problem: `file`, `line`, `message`, `fix`, `kind`, `stage`. An error that Blood found has Blood's own text
as its `message`; `fix` only adds what is about gdblood. The exit code is 0 for good, 1 for not good and 2
if it could not check (for example, a missing cross-compile SDK or persistent Blood `0.0.30` K2 store contention after
automatic retry).

Pass `--affected` (uncommitted changes vs `HEAD`) or `--affected=BASE` (for example `--affected=origin/dev`) to `check`
or `test` to scope Blood tests to packages touched by git changes plus their transitive reverse dependents (`deps` and
`test_deps`); full `check` still runs scene and runtime verification and reports skipped packages under `NOT CHECKED`.

To verify cross-platform compilation from Linux, pass `--targets linux,macos,windows` (or `--targets all`). Each target
builds in isolation under `.gdblood/cross/<target>/` without disturbing your local `godot/bin/` library, and `check`
exits with code `2` naming the missing SDK if a requested target's toolchain is not installed.

The run never opens a window, and makes a debug build. If your `.gdextension` names one file for `linux.debug` and
`linux.release`, it makes a release build, whose fields nobody can read.

## Playing without a screen

`gdblood/gdblood play` runs the game in a window that nobody sees, for agents, scripts and tests. The game stands still
between commands:

```sh
gdblood/gdblood play start "look" "press Click me" "get Main"
gdblood/gdblood play "action ui_right --frames 30" 'wait $Player.score >= 3' "shot now.png"
gdblood/gdblood play again            # build, start over, and repeat all of that
gdblood/gdblood play stop
```

`press` finds a button, menu item, tab or row of an `ItemList` by its text (or stable `@N` session handle from `look`), scrolls to it, and clicks it as a player
would, or reports structured `blocked` / `ambiguous` diagnostics (with the occluding blocker or `--index N` candidates). Every
mutating action automatically returns what `changed` during it plus a per-turn delta (`visible_modals`, Blood `Node.field` state changes prioritized scalars-first within a 25 ms / 4 KB budget, new errors, and debug traces). Pass `--quiet` to omit turn deltas, `--ui-only` (global, per-command, sticky `start --ui-only`, or `GDBLOOD_PLAY_UI_ONLY=1`) to skip Blood state reads while keeping UI/modals/errors/traces, or list glob patterns in `.gdblood-play-ignore` (repo root) / `.gdblood/play-ignore` (local) to skip noisy fields before FFI reads. Use `start --close ...` for isolated one-shot runs that always stop Godot on pass, failure, or signal. What also changes without input, such as a
clock, is listed apart, under `meanwhile` (and smart settle skips known ambient movers). `look` and `tree` accept `--interactive`, `--filter TEXT`, and `--max-depth N`. `hover` says a tooltip. `again` goes on after a command that failed.

In 3D and 2D scenes, `click-world`, `hover-world`, and `drag-world <from> <to> [right|middle] [steps N]` project 3D (`x,y,z`) or 2D (`x,y`) coordinates, `Node3D`/`Node2D` paths, `@N` handles, `@places` targets, or `group:<name>` (`--index N`, sorted deterministically by node path) through the active `Camera3D` or `Camera2D` (reporting `no_camera`, `behind_camera`, `off_screen`, or `blocked` with `camera look-at` hints). `camera` inspects or aims the `Camera3D` (`camera`, `camera look-at TARGET`, `camera set x,y,z`, `camera turn yaw,pitch`), and `camera2d [inspect | set x,y [zoom z]]` inspects or positions the active `Camera2D` (reporting if game code overrides it on the next frame). Use `mouse-delta dx,dy [steps N]` for captured-mouse or freelook camera motion, and `call $Node.method(args...)` to invoke a Godot or Blood `@method` explicitly.

For visual inspection, structural audits, and human-agent collaboration, `play` also includes:

- **Unified `audit [NODE] [--ui] [--scene] [--geometry] [--clearance] [--errors] [--max-nodes N] [--ignore KIND] [--fail-on error|warning]`** (alongside `ui-audit` and `scene-audit`):
  - `--ui` catches clipped, overflowing, or overlapping UI (including `LineEdit` text overflow, `clip_text` checks, and custom `_draw()` text boxes reported via `gdblood_text_boxes` node metadata).
  - `--geometry` runs a 12k-mesh spatial-hash pass detecting `duplicate_mesh`, `z_fighting`, `mirrored_scale`, and `alpha_opaque_clash`.
  - `--clearance` sweeps a `CapsuleShape3D` along `Path3D` nodes in group `gdblood_clearance_path` (or paths declared via `gdblood_clearance_paths` node metadata) to flag blocked walkways and doorways.
  - Both `--geometry` and `--clearance` run headlessly automatically — no display or `Xvfb` required.
- **Zero-code debug overlays:** `overlay <wireframe,overdraw,collisions,bounds,ui-boxes,clearance|custom|off>` toggles built-in 2D/3D visual overlays or custom game overlays implemented as `gdblood_overlay(name, enabled)` on any node in group `gdblood_overlay_provider` (or the scene root), without showing up in `look`, `changed`, or `audit`.
- **Named shots, contact sheets, and cross-ref visual diffs:** capture named screenshots with `shot <name>` (e.g. `shot overview`), compose every named shot in a `.play` script into one labeled contact sheet with `gdblood/gdblood play run --sheet OUT.png FILE.play`, or compare screenshots across git revisions with `gdblood/gdblood play diff-shots BASE..HEAD FILE.play [--sheet OUT.png] [--threshold N] [--headless] [--json]` (builds `BASE` in an isolated worktree, runs `FILE.play` on both refs, and writes a Before/After/Diff sheet sorted by visual delta).
- **Visual rigs, callouts, Native Human-to-Agent Pins, and warm reload:** `filmstrip`, standalone `diff-shot`, pure-Godot `zoom` (`IN.png WxH+X+Y --out OUT.png` or `--from-diff A.png B.png --out OUT.png`), visual checkpoints in `record NAME --shots` + `replay <take> [--diff] [--visual-threshold N]`, target-aware callouts (`say "MSG" --at @N --arrow @N`), Native Human-to-Agent Pins (`F9`, `Cmd+Shift+P`, or `Ctrl+Shift+P` in any interactive debug or `playtest` build — including Godot `F5`, `gdblood run`, `gdblood watch`, and exported playtest builds — freezes the game, captures a clean screenshot, lets you sketch pen/arrow/box markup and add a note, and atomically writes a `pin.json` v1 bundle to `.gdblood/pins/` locally, `user://gdblood_pins/` in standalone exports, or `GDBLOOD_PIN_OUTBOX` for external playtest launchers; set `GDBLOOD_INSPECT=1` when launching a plain local debug export or `F5` run if you want pins to include `/// @save_state` snapshots and internal Blood `State` fields in addition to exported properties (`gdblood play` and external launchers set it automatically); `GDBLOOD_PINS=0` disables the overlay, pure release exports strip it completely, and `gdblood/gdblood play pins --to-test <pin-id> [OUT.play]` or `--from-file <pin.json> [OUT.play]` converts any pin into a reusable `.play` regression test), and build-first warm-restart `gdblood/gdblood play reload [--replay]` (compiles before stopping the live session so compile errors never kill it, then restores state via `/// @save_state` + `/// @load_save` or replays session commands with `--replay`). CLI commands share the exact same parser as `.play` scripts.

A button that the game draws itself has no text. `play` calls it by its `accessibility_name` or its tooltip, so set one:
a screen reader needs it too. `click`, `drag` and `wheel` take a node, anything by its words, or a place, and at the end the
mouse button and keys: `"drag 700,400 900,400 right shift"`.

`get` shows every field of a Blood object, exported or not. Only a debug build can do that, and only in a game that
`play` started: what you export has no way to read its fields. With `--json`, `get` and `tree` give it as JSON values. Errors are shown with the command they happened in.
A tile of the ground or a part that a Control draws has no node to name. Mark the rule that your own mouse goes by, and
`play` points at such a thing by its words: `click "tile 3,1"`, `drag "tile 3,1" "tile 5,1"`, `look` lists them.

```blood
/// @pointed
pub fn Board.pointed(me: Board, at: gdblood.Vector2) -> gdblood.Pointed needs { gdblood.Godot } {
    let cell = me.cell_at(at) ?? return gdblood.Pointed {}
    gdblood.Pointed { text: "tile ${cell.x},${cell.y}", kind: "tile", key: "${cell.x},${cell.y}" }
}
```

`play places` draws a map of the window in letters, 12 x 8 points, with a line for each sort of thing: what is there and where to
click. Without the marker it names nodes. `places hover` also moves the mouse over the points, waits at each until the
game has answered, reads what it says there with the tool in hand, and puts the mouse back. A game that already tells
its player what a click would do needs nothing more. If yours knows that sentence without the mouse, give it as `does`.

In a 3D world the rule takes a ray, `from: gdblood.Vector3, along: gdblood.Vector3`. In GDScript and C# it is a method `_play_pointed` that
returns a dictionary with the same four. The names begin with `_play_` because a game may well
have a `_places` of its own. For small things, and for those on another floor or page, add
`/// @places` (`_play_places`), which returns a `Vec<gdblood.Place>`: `at` is where the mouse would meet it. That it is behind
something or outside the window, `play` finds out itself. `first` may say what a player does to see it, such as `press "2"`.
`look` shows what such a list names and nothing else of that node, so name all of it there.

To look at a drag before it does anything, hold the button over several commands. In games where Escape cancels a drag:

```sh
gdblood/gdblood play "hold 700,450" "hover 900,450" look "key Escape" release
```

Pressing is a real press, and in some games it already does something. Only your game knows whether Escape cancels, so
`look` afterwards. `hold W` and `hold shift` keep keys down (in `.play` scripts, `hold`/`release` chord proofs verify held
inputs across `step`/`mouse-delta` frames without false no-op failures). Every answer says what is held. Only `release`
and `stop` let go, not a command that failed. `Left` and `Right` are also arrow keys: `release mouse left` and `release key Left`. Note that holding a mouse button with explicit coordinates (`hold x,y right anywhere`) moves the cursor to `(x, y)` before pressing, which produces a large synthetic mouse-motion delta when the game uses `MOUSE_MODE_CAPTURED` (such as 3D freelook cameras). Use `mouse-delta dx,dy [steps N]` (or `action` / keyboard inputs) when mouse capture is active; bare `hold right` holds the Right Arrow key, not the right mouse button.

`play` honors `[rendering]` `renderer/rendering_method` from `project.godot` (defaulting to `forward_plus` when omitted) and reports the active `renderer`, `driver`, `adapter`, `requested_renderer`, and `renderer_mismatch` on `status`, every `shot`, `play run --json`, and `diff-shots`. Override with `--renderer auto|forward_plus|mobile|gl_compatibility` (or `GDBLOOD_PLAY_RENDERER`): `--renderer auto` falls back loudly with `[gl_compatibility != project forward_plus!]` if Vulkan is unavailable under Linux Xvfb, while an explicit `--renderer` exits `2` on launch failure or mismatch (and cannot be combined with `--headless`). Linux keeps Xvfb as the default so windows never hijack your desktop; pass `--display inherit` (or `GDBLOOD_PLAY_DISPLAY=inherit`) to opt in to a GPU display or wrapper such as `godot-stage`.

`play` turns vsync off, and the game reads it like that. A settings screen shows it as off, and may save that.

What you played can stay as a check. Every new project starts with a working `tests/smoke.play` (`expect`, `audit --fail-on error`, and `shot`) that you can run immediately with `gdblood/gdblood play run tests/smoke.play`. Write additional sequences into `.play` files, one command per line, with what has to be true:

```
start res://main.tscn --seed 1 --save old.save
keep before = $Shop.stock
press "Buy"
expect $Shop.stock == before - 1
expect still $Shop.is_open
```

`gdblood/gdblood play run shop.play` (or simply `gdblood/gdblood play shop.play`) plays it, windowless unless it takes a picture, and `gdblood/gdblood play lint [FILE.play ..] [--json]` validates `.play` scripts statically in milliseconds with zero Godot (also run automatically inside `gdblood check`). Multiple `.play` files run in parallel by default (`min(files, 4)` isolated workers after building once; override with `--jobs N` / `-j N` or `GDBLOOD_PLAY_JOBS`). Pass `--perf` for per-script CPU frame-time summaries, gate hitches directly inside scripts with `expect max_frame_ms < 25` (`p95_frame_ms`, `avg_frame_ms`, `step_max_frame_ms`, ...), and add a one-line `audit` (defaults to `--fail-on error` in `.play`, with `--ignore KIND` or `gdblood_audit_ignore` metadata for intentional exceptions). Turn Deltas stay off in `play run` unless you pass `--turn-deltas`. It is made so that it cannot pass
while it shows nothing: an input that did nothing fails, and so does an `expect` that was already true before the last
input. Blood enum fields work directly in `expect` (`expect $Player.stance == "Attacking"` and `$Player.stance._variant`). An `expect` may call a read-only rule of the state (`pub fn Shop.State.is_full(state: Shop.State) -> bool` with `/// @method`) or a standalone read-only `/// @query` method (no `mut`, returns a value, guarded against mutation at compile time and runtime),
but nothing that mutates state (use `call $Node.method(args...)` to invoke mutating methods explicitly). For the same reason `keep` and `wait` only
look, and `get` calls such a method only before the first input.

For `--save`, mark how your game loads one (`/// @load_save`). To let Human Pins (`F9` / `play pins --to-test`) and warm-restart `gdblood play reload` snapshot the live state to a save file, add a companion `/// @save_state` method with the same `path: str -> Result<str, str>` signature (in GDScript and C#: `_play_save_state`). Both get the path of a file and return a remark or the reason why not:

```blood
/// @load_save
pub fn Shop.load_save(me: Shop, path: str) -> Result<str, str> needs { gdblood.Godot } {
    let saved = read_save(path) ?? return .Err("it is of a newer version")
    me.open(saved)
    .Ok("")
}
```

Let it be the whole way that your own Load button takes, with the screen and the tool in hand reset. Otherwise a check
starts where no player ever is. In GDScript and C# it is `_play_load_save`, which returns the remark, or a dictionary
with `remark` and `problem`. Godot cannot call the three markers' methods in a game that you export. Their names and texts
may still be in the file, so write no secret there. What you name `_play_..` yourself, in GDScript or C#, stays.

Any other Godot project can be played too, without a line of Blood in it: run `gdblood play` in its folder, or from
elsewhere with `gdblood play --in FOLDER start`.
`gdblood/gdblood play help` lists core commands (`gdblood/gdblood play help more` shows advanced commands and `.play` syntax). Runs natively on Linux, Windows, and macOS over loopback TCP (on Linux, non-headless pictures use `Xvfb`).

## Game commands

A rule that computes a lot, such as how a whole town walks home, can run by itself: no Godot, no scene, a release build. Write
`@command` above a function that gets everything as arguments:

```blood
/// Everybody walks to the gate, at the same time.
///
/// @command
pub fn walk(town: Town, tuning: Tuning = Tuning {}, at: Vec<f64> = [60.0, 300.0]) -> Walk fails { NoTown } { walk_home(town, tuning, at)? }
```

```sh
gdblood/gdblood game                                                   # the commands of this game
gdblood/gdblood game run walk towns/north.json --at 60,120             # the result, its time and memory
gdblood/gdblood game run walk towns/north.json --set gap=0.5 --show moments[1]
gdblood/gdblood game run walk towns/north.json --trace --out results   # capture Trace decisions alongside JSON
gdblood/gdblood game compare walk towns/*.json                         # does it still give what the last commit gave?
gdblood/gdblood game compare walk towns/*.json --with results --only times,ends
gdblood/gdblood game compare walk towns/north.json --trace --set gap=0.5  # counterfactual first differing Trace decision
gdblood/gdblood game compare walk seeds.jsonl --stats --top 5 --json   # multi-seed mean/median/std, delta_in_sds, top movers
```

A struct is read from a file with its JSON, so it has `@derive(std.Json)`. Numbers, texts, enums without values and lists of them are written in the
command. `mut` first arguments work too: their value afterwards is the result. The program is kept, and an unchanged game
starts at once. Pass `--lto off|thin|full` (default `off`) to control link-time optimization for the command build (`--lto full` removes cross-shard inlining variance for deterministic benchmarks). `--out FOLDER` keeps results, which can be the input of the next command. With `--trace`, `game run` captures pure-Blood `gdblood_state.Trace` decisions (writing `<out>.trace.json` alongside `<out>.json`), and `game compare --trace` pinpoints the first differing decision across `--with` commits/checkouts or `--set` counterfactuals (when `--set` is passed without `--with`, `compare` diffs your `--set` run against the un-overridden `HEAD` baseline). The memory is the peak of a
process, so with more than 8 cases, which then share some, it is not measured, and is `null` in `--json`.
`--memory` measures it for any number, and `compare --memory` shows the most and what changed the most.

**Time a rule the way the game calls it.** A rule that runs once per frame starts slower than the same rule in a loop, because the processor
has worked on other things since. A loop can make it look 1.5 to 4 times faster than it is. So wait 16 ms before each call, leave the wait
out of the time, and take the middle of a hundred calls or more. A loop without a pause is still good for comparing two versions of the
calculation itself, but check the winner with the pause before you believe the gain.

`compare` names the first difference, and exits with 0 for the same, 1 for a difference and 2 if it could not compare:

```
against 7131dca, the last commit (The town)
towns/north.json: times[16260] (person 88, step 1): 1.9 -> 1.95, and 29132 more in 3 fields
```

Without `--with` it is the last commit, whose code is built apart from yours. It can also be another commit, the folder of another checkout, or
a folder of results: `results/north.walk.json`, or `results/north.json`. Every bit of a float counts. `--tolerance 0.001`
allows a difference between floats, and the answer says so. NaN equals NaN, `5` equals `5.0`, and `0.0` is not `-0.0`. A field that is
missing on one side is a difference: leave it out with `--skip`, which takes `moments[].time` too. What was not compared is always named,
and a file that gdblood does not fully understand is refused. So is a command with a result that it cannot write in full, such as a struct with `priv` fields.
Pass `--stats` (optionally with `--top K`, default `5`, and/or `--json`) when comparing across many seeds or cases to print an aligned per-metric distribution table (`n`, `old_mean`, `new_mean`, `delta_mean`, `old_median`, `new_median`, `old_std`, `new_std`, and `delta_in_sds = delta_mean / max(old_std, 1e-9)`) plus the top-K largest moving cases per metric so you can see immediately whether a tuning change exceeds natural seed-to-seed spread.

The person and the step come from your own type, and `moment` makes the first difference the one that happened first, wherever it is in the list:

```blood
impl gdblood_state.CasePlaces for Walk {
    fn place_name(walk: Walk, path: str, index: u64) -> str { if path == "times" { "person ${walk.person_at(index)}" } else { "" } }
    fn moment(walk: Walk, path: str, index: u64) -> Option<f64> { if path == "times" { .Some(walk.times[index]) } else { .None } }
}
```

`profile` says how long a command takes, in which of your functions and lines, and what it allocates:

```sh
gdblood/gdblood game profile walk towns/north.json               # where does the time go?
gdblood/gdblood game profile walk towns/north.json --with HEAD   # what did my change make slower or faster?
gdblood/gdblood game profile step --max-us 500 --max-allocs 0 --max-bytes 0 --json   # hard CI budget gate
```

To enforce hard performance or zero-allocation budgets in CI or agent loops, pass `--max-us N` (median time in microseconds),
`--max-allocs N` (heap allocations per run; `0` enforces zero allocations), or `--max-bytes N` (allocated heap bytes per run).
When a budget is exceeded, `profile` exits with code `1`, prints the hottest offending functions or allocation `file:line` sites,
and emits a machine-readable `budget` verdict under `--json` (exit code `2` if allocations cannot be measured).

```
walk towns/north.json, against 7131dca, the last commit (The town)
SLOWER by 27.8%, between +17.2% and +33.0% in 27 runs of each
93 ms, was 75 ms; 80 MB of memory at most, was 80 MB

own time that changed
   +9.05 ms  next_tile  town_rules/walking.blood:174: 19 ms, was 10 ms
```

The time is without waiting for a core, and with `--with` both versions run in turns, so other programs disturb it less. If they
still disturb it too much, the answer is `CANNOT TELL on this machine now` and the exit code 2: try again later or with `--seconds 60`.
Within 1% counts as the same. Without `--with`, `own` is the time in a function's own lines, `with calls` that of what it called too, and `longest`
its longest stretch in one run. Functions and lines need Linux, clang and addr2line; elsewhere you get the time.

Below 10 ms you get two times: `0.5 ms again at once` and `2.3 ms once per frame`. The input is read once for all runs, and before each
run of the second kind the program sleeps 16 ms. Meanwhile the core rests and other programs use its cache, so the rule must fetch its data
from slow memory again. In your game it can take longer still, since there the rest of the frame, Godot's work included, pushes that data
out. `--pause 100` sleeps longer, and `--pause 0` leaves this time out.

A file that is not JSON, such as a save, is read by `impl gdblood_state.CaseInput for Town`, whose `read_case` gets its text.

### Results from GDScript

Recorded results hold for the kind of computer they were made on: elsewhere `sin` and its like
[can differ in the last bit](#angles-in-rules) with nothing wrong.

To compare with what GDScript computes, write the same fields as JSON. Long lists of numbers can go into a `.bin` of the same name
instead, one after the other, each starting at a multiple of 8 bytes:

```gdscript
func write_result(path: String, fields: Dictionary, lists: Dictionary) -> void:
	var about := {}
	var bytes := PackedByteArray()
	for key: String in lists: # "times", or "walk.times" for a list in the field `walk`
		var raw: PackedByteArray = lists[key].to_byte_array()
		var type: String = {TYPE_PACKED_INT32_ARRAY: "i32", TYPE_PACKED_INT64_ARRAY: "i64", TYPE_PACKED_FLOAT32_ARRAY: "f32", TYPE_PACKED_FLOAT64_ARRAY: "f64"}[typeof(lists[key])]
		var sum := HashingContext.new()
		sum.start(HashingContext.HASH_SHA256)
		if raw: sum.update(raw)
		about[key] = {"at": bytes.size(), "type": type, "length": lists[key].size(), "sha256": sum.finish().hex_encode()}
		bytes.append_array(raw)
		bytes.resize((bytes.size() + 7) / 8 * 8)
	fields["lists"] = about
	FileAccess.open(path + ".json", FileAccess.WRITE).store_string(JSON.stringify(fields, " ", true, true))
	FileAccess.open(path + ".bin", FileAccess.WRITE).store_buffer(bytes)
```

The last `true` of `stringify` keeps every digit. A list can also have `"order": "times"`, the list that says when each of its
numbers happened. `gdblood` checks every checksum, and an `f32` list in a `.bin` is only equal to another `f32` list. No field can be called `lists`.
An `OrderedMap`, and a map whose keys are neither texts nor whole numbers, is a list of pairs: `[[key, value], ..]`. What the outer of two `Option`s has is in a list: `[null]`.

### Many cases in one file

A `.jsonl` has a case in each line, with the arguments in `input` and the result in `want`:

```json
{"columns": {"house": {"names": ["cell.x", "cell.y", "kind"], "key": 2}}, "rows": {"want.built": "house"}, "values": {"kind": ["Farm", "Mill"]}, "none": {"*": -1}, "maps": []}
{"case": 4812, "town": "towns/north", "input": {"day": 3}, "want": {"built": [[4, 2, 1], [5, 2, 0]], "cost": 12}}
```

```sh
gdblood/gdblood game compare build cases.jsonl        # all cases against their `want`
gdblood/gdblood game run build cases.jsonl:4812       # only this one
```

```
cases.jsonl:4812: built[1].kind (cell.x 5, cell.y 2): "Farm" -> "Mill"
```

An argument with a text in the line itself, such as `town`, is a file that many cases can share. If a rule takes no such argument, gdblood says so and goes on. The first line is only needed for rows of numbers that are
structs in Blood: `columns` names their fields, and the first `key` of them say which row it is. In `rows`, `[]` is any place in a list and `[1]` only that one. `values` has the names of the numbers from 0 up,
and `none` the number for "there is none", by column or by path. For a `bool`, that number is `false`. A path begins with `want` or `input`, as in `want.weather`. A number without a name is an error, and so is a column without a field.

Rows can be in the arguments too, as in `"rows": {"input.built": "house"}`. Then every field of the struct needs a column, also one with a default.

A field that `want` lacks is named as not compared. With `maps`, the paths of all objects whose names are data, it is an error, unless its path is in `unrecorded`.
Long lists can be in a `.bin` that all lines of a file share: `lists` is then in each line, its paths begin with `want.`, and `wide` says how many numbers make a row.
`cases_2.jsonl` goes on where `cases.jsonl` ends, and each needs the other. A line can have 20 MB. With `"parts": 2` in each first line gdblood notices a lost file, with `"cases": 500` a lost line, and with `"recording": "May 3"` a part of another recording. A case with `"marks": {"order_may_differ": true}` is compared like any other, and a difference shows the mark.

## Finding the engine's methods

Every class of a running game is bound, with Godot's own names. `gdblood docs` shows the signature, Godot's description
and an example that compiles:

```sh
gdblood/gdblood docs Button.pressed   # a signal, a method or a property, inherited ones too
gdblood/gdblood docs Button           # what a class has itself; --all adds what it inherits
gdblood/gdblood docs _process         # how to override it
gdblood/gdblood docs Player.take_hit  # your own classes, functions and fields, with their place
gdblood/gdblood docs std.json.decode  # Blood's standard library; also Vec.retain, or all of std.text
gdblood/gdblood docs Ship.add_speed   # a name that is in no file: the field, function or signal it comes from, with its line
gdblood/gdblood docs await            # how to do here what GDScript or C# does with it
gdblood/gdblood docs --find timer     # every name with that in it (e.g. `docs --find as_node` finds node conversions)
```

The descriptions are Godot's own and part of gdblood, so `docs` starts no Godot. Blood can search the signatures
too, more slowly. Your workspace has only the classes and inherited methods your code uses, so ask in the folder `gdblood`,
which has all of them:

```sh
cd gdblood
blood map --sig 'gdblood.Tree.*'          # a Tree's methods, inherited ones included, except Object's
blood map --sig 'gdblood.Object.*'        # what every object has: get_meta, call, connect, ...
blood map --sig 'gdblood.Tree.on_*'       # its signals, with the arguments a handler gets
blood map --sig 'gdblood.*.get_children'  # which classes have a method
grep _gui_input pkg/gdblood/generated/overrides.tsv   # what an override receives
```

`Object`'s methods need `as_object()` on any other class: `tree.as_object().set_meta("stock", .Int(3))`.

[Code generation](CODEGEN.md#how-godot-types-map-to-blood) says what each Godot type becomes. Godot's
class reference has the descriptions.

## Godot's global functions

GDScript's global functions have the same names in `gdblood`:

```blood
let angle = gdblood.deg_to_rad(90.0)
let roll = gdblood.randi_range(1, 6)
let place = gdblood.lerp(from, to, 0.5)      // numbers, vectors, colors, transforms
gdblood.print([.String("rolled "), .Int(roll)])
```

[Code generation](CODEGEN.md#utility-functions) says which of them call Godot.

### Vectors and other value types

`Vector2`, `Color` and the others are plain structs with the fields that Godot documents, and all of Godot's methods
and constants under Godot's names, such as `gdblood.Vector2.UP` and `gdblood.Color.RED`:

```blood
pub fn step_to(from: gdblood.Vector2, target: gdblood.Vector2, speed: f32) -> gdblood.Vector2 {
    if from.distance_to(target) < speed { return target }
    from.add(from.direction_to(target).scale(speed))
}
```

`==` compares two of them. The other operators are methods, because Blood has none for structs:

| GDScript | Blood |
|---|---|
| `a + b`, `a - b`, `-a` | `a.add(b)`, `a.sub(b)`, `a.neg()` |
| `a * 2.0`, `a / 2.0` | `a.scale(2.0)`, `a.div(2.0)` |
| `a * b`, `a / b`, each part by itself | `a.mul_each(b)`, `a.div_each(b)` |
| `a % 2`, `a % b` of whole vectors | `a.rem(2)`, `a.rem_each(b)` |
| `parent * child` of transforms, bases or quaternions | `parent.mul(child)` |
| `transform * point`, `point * transform` | `transform.xform(point)`, `transform.xform_inv(point)` |
| `transform * rect`, and an `AABB` or a `Plane` | `transform.xform_rect(rect)`, `xform_aabb`, `xform_plane` |
| `Vector2(3, 4)` | `gdblood.Vector2.new(3.0, 4.0)` |
| `Vector2i(position)`, `Vector2(cell)` | `position.to_vector2i()`, `cell.to_vector2()` |
| `Basis(Vector3.UP, 0.5)` | `gdblood.Basis.from_axis_angle(gdblood.Vector3.UP, 0.5)` |

The numbers are `f32`, as in the fields, and `i32` in whole vectors. Dividing a whole vector by 0 ends the call with an
error, as it does for a plain whole number. Godot's log then names your method, `Vector2i.div` and the line in your code.
[Code generation](CODEGEN.md#methods-of-value-types) says which methods call Godot, and which accept wrong input
without the error that GDScript logs.

### Changing a property, or one part of it

| GDScript | Blood |
|---|---|
| `tug.position.x += way` | `tug.add_position_x(way)` |
| `tug.position += step` | `tug.add_position(step)` |
| `tug.position.x = 5` | `tug.set_position_x(5.0)` |
| `sprite.modulate.a = 0.5` | `sprite.set_modulate_a(0.5)` |
| `if tug.position.x > 9:` | `if tug.get_position_x() > 9.0 {` |
| `bar.value += 1` | `bar.add_value(1.0)` |

Every property of the engine that has a number, a vector or a color has these, for `x`, `y` and `z` or `r`, `g`, `b` and `a`.
One part takes and gives `f64`, as `delta` and most numbers of Godot's are, or `i32` for a `Vector2i` or `Vector3i`. `gdblood generate` writes the ones that
your code calls.

Blood takes the last line of a function for what it returns. So a call that answers something, and whose answer you do not want, needs
`let _ =` as the last line and nowhere else: `let _ = body.move_and_slide()`.

### A grid of tiles

`Vector2i`, `Vector3i`, `Vector4i`, `Rect2i` and `RID` can be keys of a `Map` or a `Set`. Vectors with decimals cannot, because `NAN`
is not equal to itself. Rather than a struct of your own with numbers in it, take one of these or a tuple as the key, such as
`(tile, floor)`: with negative numbers, a derived `@derive(Hash)` on a custom struct can make a large `Map` significantly slower.

```blood
let roof = blocks.contains(tile.moved(0, 1, 0))                     // cells.has(tile + Vector3i(0, 1, 0))
let left = blocks.contains(tile.add(gdblood.Vector3i.LEFT))         // cells.has(tile + Vector3i.LEFT)
for place in corner.up_to(corner.moved(4, 1, 3)) { free.insert(place) }     // a loop for each axis
```

Tiles count in `i32`, and so does `for side in 0i32..4`. Plain `0..4` counts in `u64`, as places in a list do.
`gdblood docs grid` shows a whole example, with the neighbours of a tile and the change of one block.

### Godot's enums and flags

Godot's enums are enums in Blood. The method says which one it takes, so the name of the value is enough:

```blood
label.set_focus_mode(.NONE)                                // Control.FOCUS_NONE
label.set_h_size_flags([.EXPAND, .SHRINK_CENTER])          // flags are a list
if event.get_button_index() == .LEFT { fire() }            // MOUSE_BUTTON_LEFT
let sizes = label.get_h_size_flags()                       // a method returns them as a set
if sizes.contains(.EXPAND) { label.set_h_size_flags(sizes.without(.EXPAND).list()) }
```

In full it is `gdblood.Control.FocusMode.NONE` and `gdblood.MouseButton.LEFT`: Godot's name, without the words that all
values of the enum begin with. Write a name as in GDScript and the build tells you the right one. A `match` needs an arm `_`,
because a newer Godot may have values that gdblood does not know. [Code generation](CODEGEN.md#enums-and-flags) has the rules.

Constants that belong to no enum are whole numbers, under the class that Godot's documentation has them in. Notifications are such:

```blood
pub fn Walker._notification(me: Walker, what: i64) needs { gdblood.Godot } {
    match what {
        gdblood.Node.NOTIFICATION_PAUSED => me.set_speed(0.0)
        gdblood.Node.NOTIFICATION_UNPAUSED => me.set_speed(200.0)
        _ => {}
    }
}
```

## Moving with input, and finding a node

Each example from here on is a whole file. Put a new file in `my_game/`, next to `main.blood`, and start it with
`namespace my_game`. The next build finds it. If your game has another name, use that for both.

This is `my_game/walker.blood`. It moves with the arrow keys and writes its place into a label:

```blood
namespace my_game

@derive(gdblood.Class)
pub struct Walker.State {
    pub node: gdblood.Node2D
    /// Pixels per second. `export` shows it in the Inspector.
    @gdblood.Class(export) pub speed: f64 = 200.0
    /// The node `Label` below the walker, as `@onready var label: Label = $Label` in GDScript.
    pub label: gdblood.Label
}

pub fn Walker._process(me: Walker, delta: f64) needs { gdblood.Godot } {
    let input = gdblood.Input.get_vector("ui_left", "ui_right", "ui_up", "ui_down")
    let step = input.scale((me.speed() * delta).to_f32())
    let position = me.node().get_position().add(step)
    me.node().set_position(position)
    me.label().set_text("${position.x}, ${position.y}")
}
```

After a build, restart the Godot editor. Add a `Walker` to a scene, and a `Label` named `Label` as its child.

- **There is only one `Input`, so its methods need no object.** So it is with `OS`, `Engine`, `ResourceLoader` and every other class that
  Godot has one object of. For a signal of theirs, or to pass one on, take the object: `gdblood.Input.singleton()`.
  To handle a single key or mouse event in `_input` / `_gui_input`, downcast `event.as_object()` with `gdblood.InputEventKey.downcast(event.as_object())` (or `gdblood.InputEventMouseButton.downcast(...)`).
- **A field for a node, without a default, is the node of that name** below the object, wherever it is: `add_button` is `AddButton`,
  and `collision_shape_2d` is `CollisionShape2D`. It is filled just before `_ready`. `gdblood check --quick` compares it with your
  `.tscn` files: if a node was renamed, has another class, or two have the name, that is an error, which names what is there.
- **Only nodes of the same scene count.** What is inside an instance of another scene belongs to that one. For
  this, and if two nodes have the name, give the path: `@gdblood.Class(node: "Panel/Bar") pub bar: gdblood.ProgressBar`. Only if the scene has no
  node of the name, one that code added before counts too, so a row that you copy with `row.duplicate()` finds the nodes of the copy.
  It takes the same paths as `get_node` in GDScript, also `%Bar` for a unique name and `..` for the parent.
- **For a node that your code makes,** give the field the default `gdblood.Label.none()`, and set it when you have the node.
- **The type says what has to be there:** an engine class, or `Gauge` for a class of yours. If the node is missing or
  of another class, the log names the line of the field and what is there instead. An `Option` may stay `.None` when there
  is no node.
- **`gdblood build` and `gdblood check` warn about a path that your `.tscn` files do not have.** They only read the files,
  so a node that code adds or renames can be there all the same. The running game is what counts, and its log names the
  line.
- **For a node that you don't keep,** write `me.node().get_node_as<gdblood.Label>("Panel/Name")`. If there is no such `Label`,
  the callback ends there, and the error says what is there instead. The build compares such a path with your scenes too.
  For a node that may be missing, `get_node_or_null` gives an `Option`.

## Building a screen

This is `my_game/team_screen.blood`: a screen with a search field, and a chart that is a Blood class of its own. The
chart is only a button here, to keep it short:

```blood
namespace my_game

@derive(gdblood.Signal)
pub struct RatingsChart.Picked { pub number: i64 }

@derive(gdblood.Class)
pub struct RatingsChart.State { pub node: gdblood.Button }

pub fn RatingsChart._pressed(me: RatingsChart) needs { gdblood.Godot } {
    me.emit(RatingsChart.Picked { number: 7 })
}

@derive(gdblood.Class)
pub struct TeamScreen.State {
    pub node: gdblood.VBoxContainer
    pub chart: RatingsChart = RatingsChart.none()
}

pub fn TeamScreen._ready(me: TeamScreen) needs { gdblood.Godot } {
    let screen = me.node()
    let search = gdblood.LineEdit.new()
    search.set_placeholder("Search")
    search.on_text_changed(me, TeamScreen.SEARCH_CHANGED)
    screen.add_child(search)

    let chart = RatingsChart.new()
    screen.add_child(chart)
    chart.on(me, TeamScreen.PLAYER_PICKED)
    me.set_chart(chart)
}

/// @handler
pub fn TeamScreen.search_changed(me: TeamScreen, text: str) needs { gdblood.Godot } {
    gdblood.print_godot("Searching for $text")
}

/// @handler
pub fn TeamScreen.player_picked(me: TeamScreen, picked: RatingsChart.Picked) needs { gdblood.Godot } {
    gdblood.print_godot("Picked ${picked.number}")
}
```

- **Signals.** A handler's constant knows its class and its arguments. A misspelled one, one for other
  arguments, and one of another class do not compile. The handler of a Blood class's signal gets the
  signal's struct. Never call `reload_current_scene()` synchronously inside a `Button` `pressed` handler — tearing down
  the scene tree mid-signal dispatch can error or trap when the handler unwinds; defer it instead (for example via
  `me.after(0.0, ...)` or `tree.as_object().call_deferred("reload_current_scene", [])`).
- **Other Blood classes.** `RatingsChart.new()` creates one, and its functions are called as they are, without going
  through Godot: `chart.show(ratings)`. `RatingsChart.none()` is no object yet. `RatingsChart.downcast(object)` finds
  the Blood object behind an engine object, and `chart.as_object()` goes the other way. Where the engine wants a node, a
  Blood object is one.
- **Resources** made in a method: `gdblood.StyleBoxFlat.new().until_return()`. To keep a `RefCounted` resource
  (such as a `DPITexture`, `ImageTexture`, `Font`, or `StyleBoxFlat`) in a class's `State` without linear `Ref<T>`
  fields, declare `pub glyph: gdblood.Keep<gdblood.DPITexture> = gdblood.Keep.none()`, fill it with
  `ref.keep()`, `gdblood.Keep.take(move owned)`, or `gdblood.Keep.from_option(move maybe)`, and read it with `.get()`.
- **Tweens.** On any `Node`-based Blood class, `me.tween()` returns a fluent, zero-leak `gdblood.TweenBuilder`:
  chain `.property(...)`, `.property_value(...)`, `.trans(.QUAD)`, `.ease(.OUT)`, `.parallel()`, `.chain()`,
  `.interval(...)`, and typed `.callback(me, MyNode.DONE)` without manually releasing `Ref` handles. Call `.keep()`
  to store the running `Tween` in `State`.
- **Translations and Godot enums.** Every Blood class handle forwards `me.tr("KEY")` and `me.tr_n("ONE", "MANY", n)`,
  and every generated Godot enum and `Flags<T>` implements `std.Show` (so `"$err"` formats `gdblood.Error` directly).
- **Changing several fields at once** is done with `me.edit() { .. }`, which the
  [next section](#reading-and-changing-fields) shows. Do not call the engine inside its braces, and do it after them.
  `gdblood check` refuses such a call, also one that a function of yours makes. A plain `blood check`, `build`, `run` and `watch` do not, and
  then it is an error when the game gets there. The fields of another object, as in `other.load()`, are no engine call. But `me` itself is
  locked in there, and `check` refuses `me.load()` too: use `s.load`.
  `print`, `print_godot` and `str_to_var` of gdblood count too, since they can run a script; `gdblood.lerp` and its like do not.
  The other rules are in [Rules and limits](RULES.md).

## Reading and changing fields

A rule uses the fields of `s` like any struct's. With `me`, every field of a class has methods:

| Field | Methods |
|---|---|
| any | `me.title()`, `me.set_title("Roster")` |
| a number | `me.add_clicks(1)` |
| `bool` | `me.toggle_open()` |
| `Vec` | `me.rows_len()`, `me.rows_at(i)`, `me.push_rows(row)`, `me.set_rows_at(i, row)`, `me.set_rows([])` |
| `Map` | `me.totals_len()`, `me.totals_lookup(key)`, `me.insert_totals(key, value)`, `me.set_totals(..)` |
| a list, a map, or a struct of your own that is not `Copy` | `me.rows_copy()` in place of `me.rows()`, because it copies all of it |
| the same, with a default | `me.take_rows()` returns the value without a copy and leaves an empty one |
| `node` | `me.node()` |
| `priv` | none |

- **Several fields together, or a list without copying rows:** `me.read() { s => .. }` and
  `me.edit() { mut s => .. }` lend the whole struct.
  ```blood
  let best = me.read() { s => s.best_player() }
  me.edit() { mut s => s.cut_player(number); s.cuts += 1 }
  ```
  In the head of an `if`, `while`, `for` or `match` the call needs parentheses: `if (me.read() { s => s.is_full() }) { .. }`.
  A value from outside goes in as a copy: `me.edit() { mut s => s.title = title.clone() }`.
- **If something in an `edit` goes wrong, none of it happened.** For that, `edit` works on a copy of the
  struct. You will not notice, except with thousands of rows of text or structs.
  `push_rows` and the other methods copy nothing. For many changes put the loop inside one `edit`. Godot's
  log warns about a class that spends 10 ms of a second on such copies, and names the field that takes the time. If you
  mostly read it, [freeze it](#large-data-that-jobs-only-read): a `gdblood.Frozen` is not copied. `edit_in_place` makes no
  copy either, but an error in it puts the object back to its default values.
- **An `if`, a `match`, `??`, a `catch` or a `loop` that hands on a list copies it.** `let from = s.parts` lends the list, but
  `let from = if is_far { s.rough } else { s.parts }` copies all of it, each time, and Blood says nothing. Write what it is, and
  it is lent: `let from: view Vec<Part> = if is_far { s.rough } else { s.parts }`. With `??` that does not help. Take the value
  apart: `if s.kept is .Some(parts) { .. }`. `gdblood check` warns of such lines where it knows the type and that the value is
  only read, and names the line to write if one is certain to lend. It does not know how long the list is. If you want the copy,
  write `.clone()` in each branch, and it is silent. Copies that are written, such as `.clone()`, `get`, `lookup` or `filter` in a
  loop, it leaves to you: `gdblood game profile` shows what they cost.
- **To use up what a list holds**, such as the results of a job, take it: `for row in me.take_rows() { .. }`. The field has the
  default of its type afterwards, `[]` or `.None`, not the one you declared. A struct of your own needs
  `@derive(Default)` for it. Resources in the value live until the method returns. If that goes wrong afterwards, the field stays
  empty. In a class whose `changed` has `was`, the first change after each `changed` copies the state, and so does this one.
  Inside an `edit`, write `std.mem.take(mut s.rows)`. Take resources with `me.take_icons()` before the `edit`: those that only
  the field kept are gone after it.
  Do not hand a job the only copy of what cannot be made again: a job that is cancelled or goes wrong does not bring it back.
- **Your own `set_fill` replaces the written one.** With a marked rule `Meter.State.set_fill(mut s, fill)` that keeps to a limit, or
  a function `Meter.set_fill(me, fill)`, there is no `me.set_fill` or `me.add_fill` that would go around it.
- **Threads.** `me.add_clicks(1)` counts right when several threads do it, `me.set_clicks(me.clicks() + 1)`
  does not. A thread that needs an object which another is editing waits, and gives up with an error after
  five seconds.
- **A sum that does not fit its type** changes nothing and ends the call with an error.
- **Names.** `gdblood` refuses a field whose methods cannot exist, and names its line: `rows` beside
  `rows_len`, or `on`, `edit` and `clone`, which every object has already. Rename it or make it `priv`. A field and a
  function cannot share a name either, since both would be `me.level(..)`: call the function `get_level`. An exported
  field or a property cannot have the name of a property, method or signal of the engine class, such as `theme`.
- **A rule needs no marker** if only your own code calls it: `pub fn Roster.State.cut(mut s: Roster.State, number: i64)` is
  `s.cut(number)` in another rule or inside an `edit`.

## Fields in the Inspector

`export` shows a field in the Inspector and saves it in scenes and resource files. The type says what fits:

```blood
namespace my_game

@derive(gdblood.GodotType, Copy)
pub enum Rarity { Common, Rare, Epic }

@derive(gdblood.Class)
pub struct Item.State {
    pub node: gdblood.Resource
    @gdblood.Class(export) pub title: str = ""
    @gdblood.Class(export) pub rarity: Rarity = .Common
}

@derive(gdblood.Class)
pub struct Hero.State {
    pub node: gdblood.Node2D
    @gdblood.Class(export) pub weapon: Item = Item.none()
    @gdblood.Class(export) pub icons: Vec<gdblood.Texture2D> = []
    @gdblood.Class(export) pub target: Option<gdblood.Node2D> = .None
    @gdblood.Class(export, group: "Fighting", range: "0,100") pub health: i64 = 100
    @gdblood.Class(export, flags: "Fire,Water") pub elements: i64 = 0
}
```

No export is a `u64`: Godot has no such number, and would lose a large one when it saves the scene. Methods and handlers may take
and return one, for places in a list. A negative number from Godot is refused, and one that is too large for Godot ends the call.

The enum is a list of names, and `weapon` only takes an `Item`. An `Item` can be saved as a `.tres` file, as in GDScript.

| GDScript | Blood |
|---|---|
| `@export var speed := 200.0` | `@gdblood.Class(export) pub speed: f64 = 200.0` |
| `@export var rarity: Rarity` | the same, with `@derive(gdblood.GodotType)` on the enum |
| `@export var side: Side`, or another enum of Godot's | `pub side: gdblood.Side = .LEFT` |
| `@export var sizes: Control.SizeFlags` | `pub sizes: gdblood.Flags<gdblood.Control.SizeFlags> = gdblood.Flags.of([.FILL])` |
| `@export var bag: Array[Item]` | `pub bag: Vec<Item> = []` |
| `@export_range(0, 1, 0.05)` | `range: "0,1,0.05"` |
| `@export_enum("Easy", "Hard")` | `options: "Easy,Hard"` |
| `@export_flags("Fire", "Water")` | `flags: "Fire,Water"` |
| `@export_flags_2d_physics` | `layers: "2d_physics"` |
| `@export_file("*.json")`, `@export_dir` | `file: "*.json"`, `dir` |
| `@export_multiline`, `@export_placeholder("Name")` | `multiline`, `placeholder: "Name"` |
| `@export_color_no_alpha` | `no_alpha` |
| `@export_group("Fighting")`, `@export_subgroup("Magic")` | `group: "Fighting"`, `subgroup: "Magic"` |

A group goes on until the next field that begins one. An `Option` can only hold an object here: the Inspector has no
empty number or text.

### Tuning numbers while the game runs

Speeds, damage, prices and colors belong in a resource. When its `.tres` file changes, the running game takes the new
values without a build or a restart, on Linux. Make a class for them, and give it to whatever uses them:

```blood
@derive(gdblood.Class)
pub struct HeroTuning.State {
    pub node: gdblood.Resource
    @gdblood.Class(export) pub speed: f64 = 200.0
}

@derive(gdblood.Class)
pub struct Hero.State {
    pub node: gdblood.Node2D
    @gdblood.Class(export) pub tuning: HeroTuning = HeroTuning.none()
}

pub fn Hero._process(me: Hero, delta: f64) needs { gdblood.Godot } {
    me.node().rotate(me.tuning().speed() * delta / 100.0)
}
```

The numbers go into `godot/hero_tuning.tres`:

```
[gd_resource type="HeroTuning" format=3]

[resource]
speed = 260.0
```

And the scene hands them to the hero:

```
[gd_scene format=3]

[ext_resource type="HeroTuning" path="res://hero_tuning.tres" id="1"]

[node name="Hero" type="Hero"]
tuning = ExtResource("1")
```

- **Read the number where you use it**, as `_process` does here. A copy made in `_ready` stays old. If you need one,
  make it again when the resource sends `changed`.
- A value in a scene, or the default of a field in the code, does not do this. Only `.tres` files do.
- [What the running game takes](PLATFORMS.md#a-running-game) has the details.

### Properties you only know at run time

These are Godot's own methods:

```blood
pub fn Backpack._get_property_list(me: Backpack) -> Vec<gdblood.PropertyInfo> needs { gdblood.Godot } {
    let list: Vec<gdblood.PropertyInfo> = []
    for i in 0..me.slots() { list.push(gdblood.PropertyInfo.of<i64>("slot_$i")) }
    move list
}
```

- **`_get(me, property: str) -> Option<gdblood.Variant>`** gives `.None` for a property it does not know, and
  **`_set(me, property: str, value: gdblood.Variant) -> bool`** gives `false`. Godot does not ask them for exported fields.
- **`_validate_property(me, property: gdblood.PropertyInfo) -> gdblood.PropertyInfo`** returns the property as the Inspector
  is to show it now. Return it unchanged for all but the ones you mean. Its name cannot change.
  `property.usage = property.usage.without(.EDITOR)` hides it and still saves it.
- **`_property_can_revert`** and **`_property_get_revert`** give the Inspector its button for the default value.
- **`_to_string(me) -> str`** is what `print` and `str` show.
- **Never set a property by its own name in its `_set`**, such as `me.as_object().set("slot_0", value)`. Godot asks `_set` again, and
  so on, until the call fails with "Stack overflow" in the log. Change a field of the struct instead.
- **In the editor they need `/// @tool`**, as all code does. Without it, saving a scene in the editor drops the values that
  only `_set` knows, as with GDScript. `notify_property_list_changed` makes the Inspector ask again.

[`backpack.blood`](../examples/inspector/backpack.blood) has all of them.

## Building a list

A button in a row has to say which row it is in. Name that argument after `with`, and give the value
where you connect the handler. It arrives after the signal's own arguments. This is `my_game/roster.blood`:

```blood
namespace my_game

pub struct Player { pub name: str, pub number: i64 }

@derive(gdblood.Class)
pub struct Roster.State {
    pub node: gdblood.VBoxContainer
    pub players: Vec<Player> = [Player { name: "Ada", number: 7 }, Player { name: "Bo", number: 12 }]
}

/// @handler with number
pub fn Roster.State.cut_player(mut s: Roster.State, number: i64) { s.players.retain() { player => player.number != number } }

pub fn Roster.changed(me: Roster, s: Roster.State) needs { gdblood.Godot } {
    gdblood.show_rows(s.node, s.players, { player => player.number },
        { number => let row = gdblood.Button.new(); row.on_pressed(me, Roster.CUT_PLAYER.with(number)); row },
        { row, player => row.set_text("Cut ${player.name}") })
}
```

`show_rows` gives a node one row for each item, in their order. It takes three functions:

- **The key** tells the items apart: an id or a unique name, not the place in the list.
- **The second makes a row** that is not there yet, and connects its signals. It only gets the key, because it does not run again
  when the item changes. `TeamRow.new()` or a scene's `instantiate` does as well as `Button.new()`.
- **The third fills a row**, each time. It may use the rest of the state too, as in `row.set_disabled(player.price > s.coins)`.

A text key is borrowed from the item, so give the handler a `.clone()` of it, which it keeps:

```blood
/// @handler with name
pub fn Roster.State.cut_named(mut s: Roster.State, name: str) { s.players.retain() { player => player.name != name } }

pub fn Roster.changed(me: Roster, s: Roster.State) needs { gdblood.Godot } {
    gdblood.show_rows(s.node, s.players, { player => player.name.clone() },
        { name => let row = gdblood.Button.new(); row.on_pressed(me, Roster.CUT_NAMED.with(name.clone())); row },
        { row, player => row.set_text("Cut ${player.name}") })
}
```

A row whose key is still there stays the same node, so it keeps the keyboard, the scroll position and running tweens. The others
are freed for you. The rows are always the first children of the node, and whatever else it has comes after them, such as an
"Add" button. A heading needs a place outside: a `VBoxContainer` with the heading and the node of the rows. Rows in rows are a
`show_rows` in the third function. Two `show_rows` for one node would take each other's rows away, which is an error. For thousands of rows use an `ItemList` or a `Tree`, which draw them without a node for each.

A row to type in is a `LineEdit`, and shows its text with `show_text`. `set_text` puts the caret at the start, which would turn
every "abc" into "cba":

```blood
/// @handler with number
pub fn Roster.State.name_typed(mut s: Roster.State, text: str, number: i64) {
    for i in 0..s.players.len() { if s.players[i].number == number { s.players[i].name = text.clone() } }
}

pub fn Roster.changed(me: Roster, s: Roster.State) needs { gdblood.Godot } {
    gdblood.show_rows(s.node, s.players, { player => player.number },
        { number => let row = gdblood.LineEdit.new(); row.on_text_changed(me, Roster.NAME_TYPED.with(number)); row },
        { row, player => row.show_text(player.name) })
}
```

`Roster.CUT_PLAYER` without `with`, or with a value of another type, does not compile. If you free rows
yourself, use `queue_free`: one of them holds the button whose signal is still running.

- **Up to four values:** `/// @handler with number, direction` and `Roster.MOVE.with2(number, "up")`, or `with3`
  and `with4`.
- **Which values:** numbers, text, engine objects, and a small struct of your own with
  `@derive(gdblood.GodotType)`, for more than four. A Blood object is a `Player`, here and
  in every method and signal.
- **A resource** given as a value stays alive as long as the connection. A node does not, and the
  handler gets null once it has been freed.
- **Connections end by themselves** when the button or the receiver is freed. To end one early:
  `Roster.CUT_PLAYER.disconnect(me, button, gdblood.SIGNAL_BASE_BUTTON_PRESSED)`.
- **Many buttons can share a handler**, each with its value, as above. But one signal of one object connects to a
  handler once, whatever the value, and a second time is an error. So `disconnect` never needs the value. If one
  button is to do something for several values, give it all of them: `/// @handler with numbers`, where `numbers` is a
  `Vec<i64>`, and `Roster.CUT_PLAYERS.with([7, 9])`. If it is to do two different things, connect two handlers.
- **Flags** come last: `button.on_pressed(me, Roster.CUT_PLAYER.with(7), [.DEFERRED])`.
  One-shot and deferred connections keep their value. Do not use
  `.APPEND_SOURCE_OBJECT`: it adds an argument that the handler does not have.

## Heavy work on other threads

A function marked `@background` runs beside the game. It gets one value and returns one, of any Blood type:

```blood
/// @background
pub fn play_season(season: Season) -> Table needs { std.tasks.Tasks, gdblood.Progress } {
    gdblood.Progress.total(season.games.len())
    let results = std.tasks.par_map(season.games, { game =>
        if gdblood.Progress.step() { play(game) } else { Score.none() }
    })
    make_table(results)
}
```

An object starts it, watches it, and gets the result in a handler:

```blood
/// @handler
pub fn League.play_pressed(me: League) needs { gdblood.Godot } {
    me.set_run(me.start_job(PLAY_SEASON, me.season_copy(), League.SEASON_DONE))
}

pub fn League._process(me: League, _delta: f64) needs { gdblood.Godot } {
    me.bar().set_value(me.run().progress())
}

/// @handler
pub fn League.cancel_pressed(me: League) needs { gdblood.Godot } { me.run().cancel() }

/// @handler
pub fn League.season_done(me: League, move result: gdblood.JobResult<Table>) needs { gdblood.Godot } {
    if move result is .Done(table) { me.set_table(move table) }
}
```

`run` is a field: `pub run: gdblood.Run = gdblood.Run.none()`. It has room for one job: once it gets another, the one that was in it is
asked to stop and its handler is never called.

- **A job cannot touch the scene.** An engine call in it, or in anything it calls, does not compile. Give it
  the values it needs: an input or a result with a node, a resource or an object of a class anywhere in it does not compile
  either. The handler runs on the main thread, between two frames.
- **It can use the rest of the system.** Name what it needs: `std.tasks.Tasks` for `par_map`, `std.sys.Fs` for files, or
  `gdblood.System` for everything.
- **An old answer never comes after a new one**, so press the button as often as you like. The job in the field may have
  ended already: if its handler has not run yet, it never will. `me.set_run(gdblood.Run.none())` lets go of a job without
  another.
- **To hear from every job**, as when each saves a file, keep them out of the field: `let _ = me.start_job(..)`. To watch
  two at once, give each a field.
- **Stopping is up to the job.** `cancel` only asks. `Progress.step()` and `Progress.is_cancelled()` tell the job, and
  then its result does not matter. The handler gets `.Cancelled`.
- **`Progress.total` takes a `u64`**, which is what `len()` gives. For an `i64` write `count.to_u64()`.
- **If something goes wrong in it**, the handler gets `.Failed`, and Godot's log says what. Endless recursion is the
  exception: it ends the game, in a job as in a method.
- **It is the same if the job could not even start**, because there was no room for its input or no thread to have.
  Two mistakes only show in the log, `start_job` returns `Run.none()`, and no handler is called: the handler is unknown to
  Godot, or the extension is being unloaded.
- **If the object is freed**, as when the scene changes, its jobs are asked to stop and no handler is called. If the
  game quits, it waits for them, five seconds at most.
- **The handler can keep the result.** With `move result` nothing is copied, however large it is. Without `move` the
  handler only looks at it.
- **Sixteen jobs run at once**, and the others start in their order as soon as there is room. A cancelled job that
  still waits never runs. For many small pieces of work start one job, and use `par_map` in it.
- **Jobs give way to the game** on Linux, so that they do not make frames late. A thread of your own does too, unless you say
  [that it is urgent](RULES.md#background-jobs).
- **Jobs that never end do not block the others**, but a job waits about a second for each of them ahead of it, from the
  sixteenth on: five seconds behind twenty. So write one job that listens to all connections, and not one for each.
- **In a test**, call the function itself:
  `provide { std.tasks.Tasks.Deterministic, gdblood.Progress.Quiet } { play_season(season) }`.

### Large results for GDScript

A result that Blood uses is best as it is: with `move result` in the handler, and kept in a field or a [`Frozen`](#large-data-that-jobs-only-read),
nothing large is copied. Keep it there if you can, and give scripts the few numbers they show. A large one that a script has to read is made into Godot's `Array` or packed array when a method
returns it, on the main thread. The job can do that too:

```blood
/// @background
pub fn find_paths(count: i64) -> gdblood.GodotValue<Vec<Vec<gdblood.Vector2i>>> needs { gdblood.ForGodot } {
    gdblood.GodotValue.new([[gdblood.Vector2i { x: 0, y: 0 }] for i in 0..count])
}

/// @handler
pub fn League.paths_found(me: League, result: gdblood.JobResult<gdblood.GodotValue<Vec<Vec<gdblood.Vector2i>>>>) needs { gdblood.Godot } {
    if result is .Done(paths) { me.set_paths(paths) }
}

/// @method
pub fn League.take_paths(me: League) -> gdblood.GodotValue<Vec<Vec<gdblood.Vector2i>>> needs { gdblood.Godot } {
    let paths = me.paths()
    me.set_paths(gdblood.GodotValue.none())
    paths
}
```

`paths` is a field: `pub paths: gdblood.GodotValue<Vec<Vec<gdblood.Vector2i>>> = gdblood.GodotValue.none()`. `take_paths` takes microseconds,
whatever the size, and so does a signal with such a value. Blood cannot look into it, so a job whose result both need returns a struct with
both. In a test of the job, provide `gdblood.ForGodot.Quiet`.

The field and every script that got the value have the same list, so a script that calls `clear()` on it empties the field too. A live reload
does not keep a `GodotValue`, and says so.

### Large data that jobs only read

`me.season_copy()` copies the season for every job. If nobody changes the data any more, freeze it. The object and any
number of jobs then read the same one:

```blood
/// The last parameter is the job's input. What comes before it is lent to the job.
///
/// @background
pub fn tell_game(teams: Teams, move game: i64) -> str { "game $game of ${teams.names[0]}" }

/// @method
pub fn League.set_names(me: League, move names: Vec<str>) needs { gdblood.Godot } {
    me.set_teams(gdblood.Frozen.new(Teams { names: move names }))
    let count = me.teams().read() { teams => teams.names.len() }
    me.bar().set_max(count.to_f64())
    let _ = me.start_job_sharing(TELL_GAME, me.teams(), 1, League.GAME_TOLD)
}

/// @handler
pub fn League.game_told(me: League, move result: gdblood.JobResult<str>) needs { gdblood.Godot } {
    if move result is .Done(told) { me.bar().set_tooltip_text(told) }
}
```

`teams` is a field: `pub teams: gdblood.Frozen<Teams> = gdblood.Frozen.none()`. `Teams` is a plain struct.

A job can be lent up to three values. Write them as a tuple, in the order of the
parameters: with two of the same type, nobody notices when they are swapped. Each may be in the fields of any object, also of another class:

```blood
/// @background
pub fn tell_length(teams: Teams, rules: Rules, move game: i64) -> str { "game $game of ${teams.names[0]}: ${rules.minutes} minutes" }

/// @method
pub fn League.ask_office(me: League, office: Office) needs { gdblood.Godot } {
    let _ = me.start_job_sharing(TELL_LENGTH, (me.teams(), office.rules()), 1, League.GAME_TOLD)
}
```

To change a value, make another and keep that in the field. Jobs that still read the old one are not disturbed, and it
goes when the last of them has ended. A live reload keeps `Frozen<T>` fields whenever `T` itself can be saved (fields that
shared one handle get separate copies afterwards); if `T` contains an unsaved type or an unstopped job still holds a
reference, the field resets to `Frozen.none()` and logs a reload note naming why.

**Do not give jobs many short texts or small lists as input, over and over.** Lend them, or let the job make them. In Blood's
allocator, about an eighth of the small pieces that the main thread allocates and a background job drops can remain retained
until the game ends (observed as ~160 KiB each time for 20,000 short texts; see [issue #2670](https://github.com/anomalyco/blood/issues/2670)).
Long lists of numbers do not have this fault, nor does a job's result.

### A large state with undo

**Keep what changed, and not a whole state for each step.** A hundred steps with a state of 3 MB are 300 MB. What a step
changed is mostly a few bytes, and with both sides of it, before and after, it goes both ways. The state itself is there once,
in a `Frozen`: every change makes the next one, a job reads it while the game goes on, and saving disturbs nobody.

```blood
@derive(std.Json)
pub struct City { pub day: i64 = 1, pub houses: Vec<str> = [] }

pub enum Change { Day { from: i64, to: i64 }, Built { name: str } }

pub fn City.apply(mut city: City, change: Change) {
    match change {
        .Day { to, .. } => city.day = to
        .Built { name } => city.houses.push(name.clone())
    }
}

pub fn City.take_back(mut city: City, change: Change) {
    match change {
        .Day { from, .. } => city.day = from
        .Built { .. } => { let _ = city.houses.try_remove(city.houses.len() - 1) }
    }
}

/// A change, and the state after it.
pub struct Step { pub change: Change, pub city: City }

pub fn City.step(city: City, move change: Change) -> Step {
    let next = city.clone()
    next.apply(change)
    Step { change: move change, city: move next }
}

priv const LONGEST_HISTORY: u64 = 1000

@derive(gdblood.Class)
pub struct CityDesk.State {
    pub node: gdblood.Node
    pub now: gdblood.Frozen<City> = gdblood.Frozen.none()
    pub past: Vec<Change> = []
    pub future: Vec<Change> = []
    pub run: gdblood.Run = gdblood.Run.none()
}

pub fn CityDesk._ready(me: CityDesk) needs { gdblood.Godot } { me.set_now(gdblood.Frozen.new(City {})) }

/// Every new change ends here.
priv fn CityDesk.go_on(me: CityDesk, move step: Step) needs { gdblood.Godot } {
    let Step { change, city } = move step
    let next = gdblood.Frozen.new(move city)
    me.edit() { mut s =>
        s.past.push(change.clone())
        if s.past.len() > LONGEST_HISTORY { let _ = s.past.try_remove(0) }
        s.future.clear()
        s.now = next
        s.run = gdblood.Run.none()  // A job that began with the state before is of no use now.
    }
}

/// A quick change.
///
/// @method
pub fn CityDesk.build_house(me: CityDesk, name: str) needs { gdblood.Godot } {
    me.go_on(me.now().read() { city => city.step(.Built { name: name.clone() }) })
}

/// A slow one, in a job.
///
/// @background
pub fn pass_days(city: City, move days: i64) -> Step { city.step(.Day { from: city.day, to: city.day + days }) }

/// @method
pub fn CityDesk.wait_days(me: CityDesk, days: i64) needs { gdblood.Godot } {
    me.set_run(me.start_job_sharing(PASS_DAYS, me.now(), days, CityDesk.DAYS_PASSED))
}

/// @handler
pub fn CityDesk.days_passed(me: CityDesk, move result: gdblood.JobResult<Step>) needs { gdblood.Godot } {
    if move result is .Done(step) { me.go_on(move step) }
}

/// @method
pub fn CityDesk.undo(me: CityDesk) needs { gdblood.Godot } {
    if me.past_len() == 0 { return }
    let change = me.past_at(me.past_len() - 1)
    let city = me.now().read() { city => city.clone() }
    city.take_back(change)
    let next = gdblood.Frozen.new(move city)
    me.edit() { mut s =>
        s.past.truncate(s.past.len() - 1)
        s.future.push(change.clone())
        s.now = next
        s.run = gdblood.Run.none()
    }
}

/// @method
pub fn CityDesk.redo(me: CityDesk) needs { gdblood.Godot } {
    if me.future_len() == 0 { return }
    let change = me.future_at(me.future_len() - 1)
    let city = me.now().read() { city => city.clone() }
    city.apply(change)
    let next = gdblood.Frozen.new(move city)
    me.edit() { mut s =>
        s.future.truncate(s.future.len() - 1)
        s.past.push(change.clone())
        s.now = next
        s.run = gdblood.Run.none()
    }
}

/// @background
pub fn city_text(city: City, move _unused: i64) -> str { std.json.encode(city) }

/// @method
pub fn CityDesk.keep(me: CityDesk) needs { gdblood.Godot } {
    // Not in the field: what happens next must not stop it.
    let _ = me.start_job_sharing(CITY_TEXT, me.now(), 0, CityDesk.TEXT_MADE)
}

/// @handler
pub fn CityDesk.text_made(me: CityDesk, move result: gdblood.JobResult<str>) needs { gdblood.Godot } {
    if move result is .Done(text) { let _ = gdblood.write_text("user://city.json", text) }
}
```

- **Whole states are fine while they are small**: up to about 100 KB, where a hundred steps are 10 MB. Then `past` and `future`
  are lists of the type `Vec<gdblood.Frozen<City>>`, an undo only swaps handles, and nobody has to write `take_back`.
- **The rules know nothing of `Frozen`.** `pass_days` takes a plain `City`, so a test needs no engine:
  `assert pass_days(City {}, 2).city.day == 3`. Only the class has handles.
- **Test that each change can be taken back**: after `apply` and `take_back` the city is what it was.
- **A change copies the state once**, which takes milliseconds for a large one. Make such a change in a job, as `pass_days` does.
  The job in the field `run` ends when anything else changes the state, so its answer never overwrites a newer change.
- **A list keeps the room it grew into**, up to twice what is in it. Clone one that you fill once and keep for long: the clone
  has only the room it needs.
- **An error in a read or in a job changes nothing**: `now` is what it was.

### A mesh from a job

`add_surface_from_arrays` packs what it gets into other bytes, on the main thread, and with a large mesh the game waits for that.
`gdblood_state.pack_surface` makes the same bytes in a job, and `ArrayMesh.from_surfaces` only hands them to Godot. This
is `my_game/hills.blood`:

```blood
namespace my_game

@derive(gdblood.Class)
pub struct Hills.State {
    pub node: gdblood.MeshInstance3D
    /// Squares along each side.
    @gdblood.Class(export) pub size: i64 = 200
}

/// @background
pub fn make_hills(size: i64) -> Result<gdblood_state.PackedSurface, gdblood_state.SurfaceError> {
    let parts = gdblood_state.SurfaceParts {}
    let indices: Vec<i32> = []
    let row = (size + 1).to_i32()
    for z in 0..row {
        for x in 0..row {
            let height = std.f32.sin(x.to_f32() * 0.1) * std.f32.cos(z.to_f32() * 0.1)
            parts.positions.push((x.to_f32() * 0.1, height, z.to_f32() * 0.1))
            // The slope to both sides. The length does not matter.
            parts.normals.push((
                -std.f32.cos(x.to_f32() * 0.1) * std.f32.cos(z.to_f32() * 0.1), 1.0
                std.f32.sin(x.to_f32() * 0.1) * std.f32.sin(z.to_f32() * 0.1)
            ))
            parts.colors.push((0.2, 0.6 + height * 0.3, 0.3, 1.0))
            if x == 0 || z == 0 { continue }
            let corner = z * row + x
            for index in [corner - row - 1, corner - row, corner, corner - row - 1, corner, corner - 1] { indices.push(index) }
        }
    }
    parts.indices = .Some(move indices)
    try gdblood_state.pack_surface(parts)
}

pub fn Hills._ready(me: Hills) needs { gdblood.Godot } {
    let _ = me.start_job(MAKE_HILLS, me.size(), Hills.HILLS_MADE)
}

/// @handler
pub fn Hills.hills_made(
    me: Hills, move result: gdblood.JobResult<Result<gdblood_state.PackedSurface, gdblood_state.SurfaceError>>,
) needs { gdblood.Godot } {
    let .Done(answer) = move result else { return }
    match move answer {
        .Ok(surface) => {
            let material = gdblood.StandardMaterial3D.new().until_return()
            material.set_flag(.ALBEDO_FROM_VERTEX_COLOR, true)
            me.node().set_mesh(gdblood.ArrayMesh.from_surfaces([move surface], [material.as_material()]).until_return())
        }
        .Err(error) => gdblood.push_error([.String(error.message())])
    }
}
```

`package.blood` needs `Dep { name: "gdblood_state" }` for it. Add a `Hills` to a 3D scene with a camera and a light.

- **The parts are lists**, with one item for each vertex: `positions`, `normals`, `colors`, `uv`, `uv2`, `custom0` and `custom1`. An
  empty list leaves its part out. The surface is made of triangles, with `indices` or without.
- **The mesh is like any other.** Every byte is the one that `add_surface_from_arrays` makes, so colors and normals are rounded the same.
  As there, a mesh with normals gets tangents that Godot makes up. The custom parts are `ARRAY_CUSTOM_RGBA_FLOAT`. There are
  no tangents of your own, bones, blend shapes or compression.
- **`from_surfaces` takes all surfaces of a mesh**, 256 at most, and a material for each if you like. Without positions or triangles a
  surface is empty, which is no error. The mesh leaves it out, and those after it move up. An empty list makes an empty mesh.
- **`mesh.set_surfaces([surface], [material])` replaces all surfaces of a mesh** that is shown already, so its nodes stay as they are. No frame
  shows an empty or a half mesh, and Godot frees the old surfaces at once. If the list is wrong, the callback ends with an error
  and the old mesh stays whole. A box from `set_custom_aabb` stays too, and so does a `shadow_mesh`: set them again if they no longer fit. A mesh with blend shapes is an error.
- **A wrong part is an error that names it**: ``"`uv` has 3 items for 4 positions"``, and the same for an index
  without a vertex, and a number that is infinite or not a number.
- **Nothing is copied on the way out of the job**, and once on the way into Godot. To use a surface for two meshes, `clone()` it.

### Many copies of a mesh from a job

A `MultiMesh` takes all its places in one list of numbers, and a job can make that list. This is `my_game/forest.blood`:

```blood
namespace my_game

@derive(gdblood.Class)
pub struct Forest.State {
    pub node: gdblood.MultiMeshInstance3D
    @gdblood.Class(export) pub trees: i64 = 5000
}

pub struct Trees { pub buffer: Vec<f32>, pub around: gdblood.AABB }

/// @background
pub fn plant(trees: i64) -> Trees {
    let buffer: Vec<f32> = Vec.with_capacity(trees.to_u64() * 12)
    for i in 0..trees {
        let x = (i * 37 % 100).to_f32()
        let z = (i * 91 % 103).to_f32()
        // The three rows of a `Transform3D`: a row of the basis, and then x, y or z of the origin.
        for number in [1.0f32, 0.0, 0.0, x, 0.0, 1.0, 0.0, 0.5, 0.0, 0.0, 1.0, z] { buffer.push(number) }
    }
    // All places, and half a tree more on each side.
    Trees { buffer: move buffer, around: gdblood.AABB { position: gdblood.Vector3.new(-0.5, 0.0, -0.5), size: gdblood.Vector3.new(100.0, 1.0, 103.0) } }
}

pub fn Forest._ready(me: Forest) needs { gdblood.Godot } {
    let _ = me.start_job(PLANT, me.trees(), Forest.PLANTED)
}

/// @handler
pub fn Forest.planted(me: Forest, move result: gdblood.JobResult<Trees>) needs { gdblood.Godot } {
    let .Done(trees) = move result else { return }
    let multimesh = gdblood.MultiMesh.new().until_return()
    multimesh.set_transform_format(.TRANSFORM_3D)
    multimesh.set_custom_aabb(trees.around)
    multimesh.set_mesh(gdblood.BoxMesh.new().until_return())
    multimesh.set_instance_count((trees.buffer.len() / 12).to_i64())
    multimesh.set_buffer(trees.buffer)
    me.node().set_multimesh(multimesh)
}
```

With `set_use_colors(true)` each copy has four numbers more, and with `set_use_custom_data(true)` another four after them. Both go before
`set_instance_count`. The list leaves the job without a copy, and `set_buffer` makes one. Three things would make it slow:

- **No box.** Without `set_custom_aabb` Godot goes through all copies on the main thread to find it. The job knows it. It has to
  have the whole mesh of every copy in it, or Godot hides them all when the box is out of view. With colors or custom data Godot
  goes through all copies anyway, to store those in half the bytes.
- **The mesh after the buffer.** Godot may then read the buffer back from the graphics card, for the same box.
- **Lists collected with `me.edit()`.** That copies the state of the object, with every list that is in it already. Use the list in the
  handler as here, or keep it with `me.set_trees(move ..)`.

### Many meshes from a job, without a long frame

A few hundred meshes are too many for one frame, even when a job has packed them. So make the new nodes unseen, a few in each frame, below a
parent of their own. At the end hide the old parent and show the new one. This is `my_game/town.blood`:

```blood
namespace my_game

@derive(gdblood.Class)
pub struct Town.State {
    pub node: gdblood.Node3D
    /// Counts the towns that were asked for. An older one that comes late is not wanted any more.
    pub order: i64 = 0
    pub waiting: Vec<gdblood_state.PackedSurface> = []
    /// The parent of the houses that the player sees, and of those that are being made.
    pub shown: gdblood.Node3D = gdblood.Node3D.none()
    pub next: gdblood.Node3D = gdblood.Node3D.none()
    /// Hidden for good.
    pub old: Vec<gdblood.Node3D> = []
}

pub struct Houses { pub order: i64, pub surfaces: Vec<gdblood_state.PackedSurface> }

/// @background
pub fn build_houses(order: i64) -> Result<Houses, gdblood_state.SurfaceError> {
    try {
        let surfaces: Vec<gdblood_state.PackedSurface> = []
        for i in 0..300i64 {
            let x = (i % 20).to_f32() * 2.0
            let z = (i / 20).to_f32() * 2.0
            let height = ((i + order) % 5).to_f32() + 1.0
            let parts = gdblood_state.SurfaceParts { positions: [(x, 0.0, z), (x + 0.5, height, z), (x + 1.0, 0.0, z)] }
            surfaces.push(gdblood_state.pack_surface(parts)?)
        }
        Houses { order, surfaces: move surfaces }
    }
}

/// @method
pub fn Town.build(me: Town) needs { gdblood.Godot } {
    me.add_order(1)
    let _ = me.start_job(BUILD_HOUSES, me.order(), Town.HOUSES_BUILT)
}

/// @handler
pub fn Town.houses_built(me: Town, move result: gdblood.JobResult<Result<Houses, gdblood_state.SurfaceError>>) needs { gdblood.Godot } {
    let .Done(.Ok(houses)) = move result else { return }
    if houses.order != me.order() { return }
    // One that was not finished yet.
    me.give_up(me.next())
    let next = gdblood.Node3D.new()
    next.hide()
    me.node().add_child(next)
    me.set_next(next)
    let waiting = houses.surfaces
    // `_process` takes them from the end.
    waiting.reverse()
    me.set_waiting(move waiting)
}

fn Town.give_up(me: Town, houses: gdblood.Node3D) needs { gdblood.Godot } {
    if houses.is_null() { return }
    houses.hide()
    me.push_old(houses)
}

pub fn Town._process(me: Town, _delta: f64) needs { gdblood.Godot } {
    let start = std.perf.now_ns()
    // One step at least, and then until two milliseconds are over.
    while std.perf.now_ns() - start < 2000000 {
        if (me.edit_in_place() { mut s => s.waiting.try_pop() }) is .Some(surface) {
            let house = gdblood.MeshInstance3D.new()
            house.set_mesh(gdblood.ArrayMesh.from_surfaces([move surface]).until_return())
            me.next().add_child(house)
        } else if !me.next().is_null() {
            // All are there: the whole town changes in this frame.
            me.next().show()
            me.give_up(me.shown())
            me.set_shown(me.next())
            me.set_next(gdblood.Node3D.none())
        } else if me.old_len() > 0 {
            let old = me.old_at(0)
            // `queue_free` would leave all of them for the end of the frame, where no clock looks.
            if old.get_child_count() > 0 {
                if old.get_child(-1) is .Some(house) { house.as_object().call("free").release() }
            } else {
                old.queue_free()
                me.edit() { mut s => let _ = s.old.try_remove(0) }
            }
        } else {
            return
        }
    }
}
```

- **When this pays:** if everything changes at once. Two calls change all nodes, where a `set_mesh` on each takes about 10 microseconds, or 10
  milliseconds for a thousand. The price is new nodes, and both towns in memory for a while.
- **If only a few nodes change**, keep them: hand each its new mesh with `set_mesh`, all in the last frame. If they may come one by one, call
  `set_surfaces` in the loop on the mesh that is shown.
- **Free the old nodes a few at a time too.** Each takes 10 to 20 microseconds.
- **The clock sees only your calls**, and not what the graphics driver does at the first drawing, so leave room. One surface cannot be divided:
  many small meshes spread better than one large.
- **`edit_in_place` takes the surface out without a copy.** An `edit` would copy all that are waiting, for each one.
- **For a `MultiMesh`** it is the same: keep the buffers, and make the nodes with a new `MultiMesh` each.

### Threads in a method

A method can also use several threads and wait for them, if it is quick:
`needs { gdblood.Godot, std.tasks.Tasks }`. Then no closure in it can call the engine, not even one given to `read`.
Move the parallel part to a function without `gdblood.Godot`.

## Waiting

Blood has no `await`. To do one thing later, give its handler to `after`:

```blood
me.after(1.5, Door.CLOSE)
```

For several waits in a row, mark a function `@steps`. It is called once for each step, and returns what to wait for:

```blood
/// @steps
pub fn Door.cycle(me: Door, step: i64) -> gdblood.Wait needs { gdblood.Godot } {
    let player = me.player()
    match step {
        0 => { player.play("open"); gdblood.Wait.signal(player, "animation_finished") }
        1 => gdblood.Wait.seconds(1.5)
        2 => { player.play("close"); gdblood.Wait.signal(player, "animation_finished") }
        _ => { me.node().queue_free(); gdblood.Wait.done() }
    }
}
```

`me.start_steps(Door.CYCLE)` runs it. In GDScript this would be one function with three `await`s.

- **If the object is freed while it waits**, nothing more happens, as in GDScript.
- **A local variable does not last** from one step to the next. Use a field.
- **For a loop or a branch**, say which step is next: `gdblood.Wait.seconds(0.2).then(1)`.
- **Starting again ends the run that waits.** `me.stop_steps(Door.CYCLE)` ends it too, and
  `me.is_waiting(Door.CYCLE)` asks.
- **A copy does not wait.** After `duplicate()`, or in a scene saved meanwhile, start the steps again.
- **If the object with the signal is freed first**, the next step never comes.
- **The signal's name is not checked by the compiler.** A wrong one logs an error and ends the run.

To animate, a `Tween` with `tween_interval` and `tween_callback` is often shorter.

## Callables

A method can receive a `Callable`, a lambda too, and call, keep, connect or return it:

```blood
/// @method
pub fn Roster.count(me: Roster, filter: gdblood.Callable) -> i64 needs { gdblood.Godot } {
    let count: i64 = 0
    for player in me.players_copy() {
        if filter.call([.String(player.name.clone())]).until_return().to<bool>() ?? false { count += 1 }
    }
    count
}
```

```gdscript
roster.count(func(player: String): return player.begins_with("K"))
```

A lambda in a field stays alive as long as it is there. `Roster.CUT_PLAYER.with(7).callable(me)` makes a callable of a
handler. Blood cannot make one of a closure.

## Sharing behaviour between classes

**When different things can be hit**, list them in an enum. Each class keeps its own `hit`, and the compiler says when a variant
has no line. Blood has no type for "whatever is `Hittable`":

```blood
@derive(Copy, gdblood.OneOf)
pub enum Target {
    Barrel(Barrel)
    Gate(Gate)
}

pub fn Target.hit(target: Target, power: i64) needs { gdblood.Godot } {
    if !target.as_object().is_alive() { return }
    match target {
        .Barrel(barrel) => barrel.hit(power)
        .Gate(gate) => gate.hit(power)
    }
}
```

`gdblood.OneOf` writes `Target.of(object)`, which is the object as a `Target` or `.None`, and `target.as_object()`. The first
variant that fits counts, so a narrower class has to stand above a wider one. A variant can also hold an engine class, such as
`Wall(gdblood.StaticBody2D)`.

**When the classes would repeat the same rule**, write it once, as a method of a trait for their states. Like every rule it has no engine, and a test can call it.
Each class calls it where it changes its state, in a rule of its own or in an `edit`, and `changed` shows what came of it:

```blood
pub trait Hittable {
    fn weaken(mut s: Self, power: i64)
    fn is_broken(s: Self) -> bool
}

impl Hittable for Barrel.State {
    fn weaken(mut s: Barrel.State, power: i64) { s.strength -= power }
    fn is_broken(s: Barrel.State) -> bool { s.strength <= 0 }
}

/// @method
pub fn Barrel.State.hit(mut s: Barrel.State, power: i64) { s.weaken(power) }

pub fn Barrel.changed(_me: Barrel, s: Barrel.State) needs { gdblood.Godot } {
    show_damage(s.node, s.strength.to_f32() / 2.0)        // a function for any gdblood.Node2D
    if s.is_broken() { s.node.queue_free() }
}

test "a barrel breaks" {
    let barrel = Barrel.State.blank()
    barrel.weaken(2)
    assert barrel.is_broken()
}
```

Godot cannot call a method of a trait, so the marker is on the rule `hit`. The two have different names, because Blood would take
the wrong one without a word.
[Rules and limits](RULES.md#traits) says what else to know.

For whatever has a method `hit`, in GDScript too, ask Godot by name, which nothing checks before the game runs:
`if object.has_method("hit") { object.call("hit", [.Int(power)]).release() }`.

[`shared_behaviour.blood`](../examples/callback_checks/shared_behaviour.blood) has all of it. Often a child node with a class
of its own, such as `Health`, is simpler.

## Saving a game

```blood
priv const SAVE_FILE: str = "user://save.json"

pub fn Game._ready(me: Game) needs { gdblood.Godot } {
    let problem = match gdblood.read_text(SAVE_FILE) {
        .Missing => ""                                  // a new player
        .Unreadable(reason) => reason
        .Text(text) => {
            let found: Option<Save> = try std.json.decode<Save>(text)
            if found is .Some(save) { me.set_save(save); "" } else { "it is damaged" }
        }
    }
    if problem != "" {
        // Out of the way, or the next `keep` would replace what the player still has.
        let _ = gdblood.DirAccess.rename_absolute(SAVE_FILE, "$SAVE_FILE.damaged")
        me.notice().set_text("Your game could not be loaded: $problem. The file is now $SAVE_FILE.damaged")
    }
}

pub fn Game.keep(me: Game) needs { gdblood.Godot } {
    if !gdblood.write_text(SAVE_FILE, std.json.encode(me.save_copy())) { me.notice().set_text("Your game could not be saved") }
}
```

- **`write_text` replaces the old file only when the new one is complete.** Written with `FileAccess`, a save can be lost: on
  a full disk `store_string` may still say true, and closing the file reports nothing.
- **`false` means that nothing changed**, and the reason is in Godot's log. The folder has to exist:
  `gdblood.DirAccess.make_dir_recursive_absolute("user://saves")` makes it.
- **Start anew only on `.Missing`.** `.Unreadable` is a file that is there, perhaps with years of play in it. Its reason is in
  Godot's log too.
- **After a power cut** it depends on the file system whether the old or the new file is there: Godot has no call that waits for the disk.

## Arrays and dictionaries

A `Map` is a `Dictionary` with one type of key and value, as an argument, a result or a field. For values of
several types there is a list of entries:

```blood
/// @method
pub fn Hero.save(me: Hero) -> Vec<gdblood.DictionaryEntry> needs { gdblood.Godot } {
    [gdblood.entry("name", me.name()), gdblood.entry("hp", me.hp())]
}

/// @method
pub fn Hero.restore(me: Hero, saved: Vec<gdblood.DictionaryEntry>) needs { gdblood.Godot } {
    me.set_name(saved.value_of("name").to<str>() ?? "Nobody")
    me.set_hp(saved.value_of("hp").to<i64>() ?? 10)
    me.set_spells(saved.value_of("spells").to_list<str>() ?? [])
}
```

- **`.to<T>()` gives `.None`** for a missing key and for a value of another type, and converts nothing: numbers
  read from JSON are `f64`. `has_key` tells a missing key from a null.
- **`.to<Map<str, i64>>()`** is `.None` if a single entry does not fit, so `?? Map.new()` drops the others too.
  It is also `.None` if the same text is there as a `String` and as a `StringName` key.
- **A container that contains itself**, or is nested over 100 deep, reads as null and logs an error. Blood values
  nested that deep are not passed to Godot either.
- **An object has to be of the class** you ask for, also inside a list, a map or a struct: `.to<gdblood.Texture2D>()`
  gives `.None` for a node. That takes the engine, so `.to` and `.to_list` need `gdblood.Godot`.
- **An object that has been freed** reads as null: `.to<gdblood.Object>()` gives one that is not `is_alive()`.
- **These are copies.** To change a container that Godot has, use the `Held` value it came in:
  ```blood
  let stock = shop.get_meta("stock")
  stock.set("rope", 5i64)
  stock.erase("lamp")
  stock.call("merge", [.Dictionary([gdblood.entry("nail", 40i64)])]).release()
  stock.release()
  ```
  `push`, `set`, `erase` and `clear` have their own functions; `call` reaches the rest. An index that is not
  there, a freed object, or a type that a typed array refuses logs an error and changes nothing.

## When something goes wrong

Errors go to Godot's log under the class and method that was running, with your file and line. An error of Godot's
own, such as a node that is not there, shows the Blood code that led to it below:

```text
ERROR: Node not found: "Nope" (relative to "/root/Shop").
   at: get_node (scene/main/node.cpp:1975)
   Blood backtrace (most recent call first):
       [0] Shop.find_till (shop/shop.blood:32)
       [1] Shop._ready (shop/shop.blood:12)
```

An error without a Blood backtrace happened before or after your code ran, such as a wrong argument from a script.
Then the line is where the method or the class starts. [Rules and limits](RULES.md#when-something-goes-wrong)
says what happens to the object, and [Debug and release builds](PLATFORMS.md#debug-and-release-builds) when lines are missing.

An error in `gdblood_generated/` is about a function or field of yours. The line below it says which one. A
second line also follows "no method `.rows`": it says which methods the field has.

### A log from a player

A release export keeps its last logs in `user://logs/`, on Linux `~/.local/share/godot/app_userdata/<name>/logs/`. Errors in
them name your lines, as above, and near the top is the build:

```text
gdblood: my_game is build 58fc1e8f3aaec703
```

The lines are those of the source it was built from, which may not be what you have now. `gdblood/gdblood source godot.log` says
whether it is, or which commit had it. So commit before you export: only git can bring back the source of an old build.

Without the setting `application/run/flush_stdout_on_print`, Godot writes what an exported game prints only now and then, or
at an error, and a crash loses the lines that lead up to it. `gdblood new` turns it on; a game you already had needs it in
Project Settings (with Advanced Settings on) under Application > Run. Then every `print` waits for a write to the log file. A few
prints now and then do not matter. Turn it off if your exported game prints in every frame, or better, stop
printing there.

A function that calls itself without an end uses up the stack, which ends the game at once. On Linux the log then says so,
with the functions that were running. After a crash in Godot or another library, or an `abort()`, it says only which class
was running. On a thread that never ran Blood code it names no class, and an overflow there leaves nothing. In a game with
C#, .NET turns an overflow of the main thread into an abort or a crash. A game that hung until the player ended it leaves
nothing.

### Stopping at a line

In VS Code with Microsoft's C/C++ extension and gdb installed, set a breakpoint in a `.blood` file and press F5. The
`.vscode/` folder that `gdblood new` makes has all the settings. `godot`, or the path in `GODOT`, has to be Godot itself: gdb
cannot start a script around it.

F5 makes a build of its own, `gdblood/gdblood build --for-debugger`. It is not optimized, so every variable is there at
every line. In a normal debug build the debugger stops at your lines too, but shows many variables as `<optimized out>` or
not at all. If one is missing, make the build with `--for-debugger`. The next `run`, `check` or `build` makes a normal one again.

Text and lists are shown as such, and `me` with the fields of the object. The value of an enum, `Option` included, is
missing, because Blood does not describe it to debuggers. For gdb on its own, start with
`source gdblood/scripts/gdb_blood_values.py`.

## Several games in one workspace

Name the one you mean: `gdblood/gdblood build my_game`. Each game has its own library and its own generated files.

A package belongs to a game when the game's `package.blood` depends on it. The classes of both are in the
library. The `ffi` lines are only needed in the package of a game.
