# gdblood

[![CI](https://github.com/mrkordell/gdblood/actions/workflows/ci.yml/badge.svg?branch=dev)](https://github.com/mrkordell/gdblood/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

Write Godot nodes in [Blood](https://github.com/anomalyco/blood), a new systems language. gdblood is a
GDExtension binding for Godot 4.7 and newer, without `godot-cpp`.

**This is a fork** of [gdblood by Den1zz](https://github.com/Den1zzDev/gdblood) (MIT), whose original home is
[GitCafe](https://git.cafe/den1zz/gdblood). The C layer, the code generator and the first runtime come from
there. The fork is maintained separately, and Den1zz has not reviewed or endorsed it.
Please report problems with this version [here](https://github.com/mrkordell/gdblood/issues), not there.

![A panel with a title, a meter filled to 7 of 10 and an "Add one" button](docs/hello_ui.png)

*[`examples/hello_ui`](examples/hello_ui) in Godot 4.7.2. The panel, its styling and the meter are written in Blood.*

## Should you use it?

To try Blood in Godot, yes. For a game you need to ship, not yet: gdblood is experimental, Blood is
pre-alpha, and both will break your code.

It has been run on Linux x86-64 with Godot 4.7, 4.7.2 and 4.8, using Blood 0.0.19. It has not been run on
Windows or macOS; [Platforms](docs/PLATFORMS.md) says how far each one gets.

## Get a Blood node on screen

You need Linux x86-64 and:

- [Blood](https://github.com/anomalyco/blood#get-started) 0.0.19
- Clang 16 to 18. Newer versions can [corrupt float arguments](docs/PLATFORMS.md#clang-19-and-newer-can-corrupt-float-arguments) on some systems
- Godot 4.7 or newer, as `godot` on your `PATH`

```sh
git clone https://github.com/mrkordell/gdblood.git my-game/gdblood
cp -r my-game/gdblood/starter/. my-game/
cd my-game
./build.sh
godot --path godot
```

A window opens with a button that counts its clicks. This is the class behind it,
[`my_game/click_counter.blood`](starter/my_game/click_counter.blood):

```blood
namespace my_game

priv const CLICKED: gdblood.Handler<ClickCounter, ()> = gdblood.Handler { name: "clicked" }

/// A button that counts its clicks.
@derive(gdblood.Class)
pub struct ClickCounter {
    pub node: gdblood.CenterContainer
    pub clicks: i64 = 0
    pub button: gdblood.Button = gdblood.Button.none()
}

pub fn ClickCounter.members(mut m: gdblood.Members<ClickCounter>) needs { gdblood.Godot } {
    m.ready(ClickCounter.build)
    m.handler0(CLICKED, ClickCounter.clicked)
}

pub fn ClickCounter.build(me: gdblood.Instance<ClickCounter>) needs { gdblood.Godot } {
    let button = gdblood.Button.new()
    button.set_text("Click me")
    button.on_pressed(me, CLICKED)
    let screen = me.edit() { mut s => s.button = button; s.node }
    screen.add_child(button)
}

pub fn ClickCounter.clicked(me: gdblood.Instance<ClickCounter>) needs { gdblood.Godot } {
    let (button, clicks) = me.edit() { mut s => s.clicks += 1; (s.button, s.clicks) }
    button.set_text(click_text(clicks))
}

pub fn click_text(clicks: i64) -> str {
    if clicks == 1 { "Clicked once" } else { "Clicked $clicks times" }
}
```

After an edit, run `./build.sh` and start the game again.
[Starting an extension](docs/GETTING_STARTED.md) continues from here.

## What this fork adds

Compared with the original at the point where the fork began, commit `e05b783` of 2026-12-23:

- **Godot 4.7.** The original targets 4.8. One build of this fork runs on both.
- **Extensions with no C of their own.** A class is a Blood struct with `@derive(gdblood.Class)`, and a signal is one
  with `@derive(gdblood.Signal)`. The original needs a C file and hand-written callbacks in each extension.
- **Every class of a running game**, with inherited methods, signals and overrides. The original generates six by default.
  Signal handlers and overrides are checked when you compile.
- **Every `Variant` type** in methods, properties and signals.
- **Safer calls.** Godot can call an object back while one of its methods runs. A call on a freed object logs an
  error, and a resource kept in a Blood object stays alive.
- **A starter project and more examples:** [a UI](examples/hello_ui), [callbacks and errors](examples/callback_checks),
  and [Blood called from C#](examples/csharp_interop).
- **Guides** to starting an extension, using it from C#, and building Linux libraries for Steam's runtime.

## Known limits

- **No hot reload.** Restart the game, and the editor if it is open, after each build.
- **Methods are listed by hand** in a `members` function, as above.
- **No engine calls inside `read` or `edit`.** The compiler cannot catch this; gdblood logs an error when it happens.
- **A Blood class cannot extend another Blood class**, and an extension can have 65,535 live objects.
- **Two pieces of fixed code remain:** a C layer inside gdblood, and a `gdblood_entry.blood` copied into each
  extension. [Architecture](docs/ARCHITECTURE.md) explains why Blood 0.0.19 needs them.
- **`godot --headless --import` can crash as it exits**, from two Godot bugs seen on 4.7 and 4.8. Playing the game is not
  affected.
  - The first import of a project whose extension is not in `.godot/extension_list.cfg`
    ([godotengine/godot#111645](https://github.com/godotengine/godot/issues/111645)). The starter's `build.sh` lists it.
  - The first import after a different build of the same Godot version, such as 4.7.0 and then 4.7.2, even without an
    extension ([godotengine/godot#126531](https://github.com/godotengine/godot/pull/126531), fixed for 4.9). Run the import
    again, or give each build its own `XDG_CACHE_HOME`.
- **CI covers only the C layer and repository rules.** The Blood tests and Godot scenes are run by hand with
  `scripts/verify.sh`.

[Rules an author will meet](docs/proposals/no-extension-c.md#rules-an-author-will-meet) has the full list.

## Documentation

- [Starting an extension](docs/GETTING_STARTED.md): the starter, finding engine methods, building a screen
- [Extensions written only in Blood](docs/proposals/no-extension-c.md): how classes work, their rules and costs
- [Using a Blood extension from C#](docs/CSHARP.md)
- [Platforms](docs/PLATFORMS.md): Linux, Windows, macOS and Steam
- [Code generation](docs/CODEGEN.md): type mapping, choosing classes, supported Godot versions
- [Architecture](docs/ARCHITECTURE.md): the layers and the C boundary

## Working on gdblood

`scripts/verify.sh` runs every check, and needs Python 3 as well. Give it Godot to run the example scenes too:

```sh
GODOT=/path/to/godot-4.7:/path/to/godot-4.8 ./scripts/verify.sh
```

See [Contributing](CONTRIBUTING.md), the [agent guide](AGENTS.md), [Security](SECURITY.md) and the
[Code of Conduct](CODE_OF_CONDUCT.md).

## Transparency about AI

The original project says that most of its initial code and documentation was written with AI assistance, with
its maintainer directing the architecture, target version, naming, milestone and live verification.

The work added in this fork was written by AI agents (Claude) under the direction of the fork's maintainer, and
reviewed by separate AI agents.

Contributions are welcome whether they are written by hand, with models, or both. The one rule is to say which
in the pull request.

## License

MIT, as the original. See [LICENSE](LICENSE), [NOTICE](NOTICE) and [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).
