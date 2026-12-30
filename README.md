# gdblood

[![CI](https://github.com/mrkordell/gdblood/actions/workflows/ci.yml/badge.svg?branch=dev)](https://github.com/mrkordell/gdblood/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

gdblood lets you write Godot nodes in [Blood](https://github.com/anomalyco/blood), a new compiled language. Your
code becomes a library that Godot loads as an extension. Your classes then sit beside Godot's own: you can add them
to a scene, and call them from GDScript.

It is an experiment, for Godot 4.7 and newer on Linux. This version is a
[fork](#where-it-comes-from), and AI agents wrote its code.

## Is it for you?

**Try gdblood if** you are curious about Blood and want to use it for something you can see. It suits prototypes,
small tools and one self-contained part of a game. Two things are pleasant already: the compiler
checks that a signal and the function it calls fit together, and you can test your game's rules without opening Godot.

**Use GDScript if** you want to change a line and see it at once, or if you are new to Godot. It needs no build
step, and nearly every tutorial uses it.

**Use C# if** you want a compiled language for a game you plan to release. It has mature editors, many
libraries, and support from Godot itself.

You can also mix them. Blood can hold one part while GDScript or [C#](docs/CSHARP.md) does the rest.

We have not measured gdblood against GDScript or C# in a whole game. If you came for speed, try your own case before you
move code.

## What it looks like

This is a whole class, which counts the clicks on a button and shows them. Every new project starts with it, in
[`main.blood`](starter/my_game/main.blood), and you put your own game in its place:

```blood
namespace my_game

/// The root of `godot/main.tscn`, where the game starts. This one counts clicks: put your own game here instead.
@derive(gdblood.Class)
pub struct Main.State {
    pub node: gdblood.CenterContainer
    pub clicks: i64 = 0
    @gdblood.Class(node: "Box/Label") pub label: gdblood.Label
    @gdblood.Class(node: "Box/Button") pub button: gdblood.Button
}

/// A rule: it changes the state `s`, and has no Godot.
///
/// @handler
pub fn Main.State.clicked(mut s: Main.State) { s.clicks += 1 }

/// Shows the state. gdblood runs this after `_ready`, and then before the next frame is drawn whenever the state changed.
pub fn Main.changed(_me: Main, s: Main.State) needs { gdblood.Godot } {
    s.label.set_text(click_text(s.clicks))
}

pub fn Main._ready(me: Main) needs { gdblood.Godot } {
    me.button().on_pressed(me, Main.CLICKED)
}

pub fn click_text(clicks: i64) -> str {
    match clicks {
        0 => "No clicks yet"
        1 => "Clicked once"
        _ => "Clicked $clicks times"
    }
}

test "a click counts, and one is not `1 times`" {
    let s = Main.State.blank()
    assert click_text(s.clicks) == "No clicks yet"
    s.clicked()
    assert click_text(s.clicks) == "Clicked once"
}
```

- `@derive(gdblood.Class)` makes the struct a Godot class. `node` says which class it extends.
- `/// @handler` marks a function that a signal can call, and gives you the constant `Main.CLICKED` to connect it with.
  Godot calls `_ready`, `_process` and its other methods by their names.
- A function of the state, `Main.State.clicked`, is a rule. The compiler keeps the engine out of it, so a test can call it.
- `changed` shows the state. It runs before the next frame is drawn if the state has changed, so nothing on the screen is left out of date.
- `me` is the object, like `self` in GDScript, and `needs { gdblood.Godot }` says that a function uses the engine.

## Try it

You need a Linux PC (x86-64) and:

- [Blood](https://github.com/anomalyco/blood#get-started) 0.0.28. Other versions may not build gdblood.
- Clang 16 or newer. Blood uses it, and so does a small piece of C inside gdblood. You write no C yourself.
- Godot 4.7 or newer, as `godot` on your `PATH`. Or put its full path in the variable `GODOT`.

```sh
git clone https://github.com/mrkordell/gdblood.git
gdblood/gdblood new my-game
```

Open `my-game/godot/project.godot` in Godot and press Play. The first build is the slowest. Then a window opens with a
button in it. Change `"No clicks yet"` in `my_game/main.blood` and press Play again. If your change does not compile, Godot
shows the mistake and starts nothing.

For a Godot project that you already have, `gdblood/gdblood add my-game` puts Blood
[beside what is there](docs/GETTING_STARTED.md#adding-blood-to-a-game-you-already-have).

Without the editor, start `gdblood/gdblood watch` in the game's folder: it builds again and restarts the game whenever you
save. `gdblood/gdblood` is a command in the copy of gdblood that `new` puts into your game. For numbers you want to
[tune while the game runs](docs/GETTING_STARTED.md#tuning-numbers-while-the-game-runs), use a resource. If your
change does not compile, you see the error and the old game stays open. Ctrl-C ends both.

To run the test, use `gdblood/gdblood test`.

**Next:** [Getting started](docs/GETTING_STARTED.md) explains the other commands, shows how to
[add Blood to a game you already have](docs/GETTING_STARTED.md#adding-blood-to-a-game-you-already-have), and has examples
to copy: movement with input, a screen with signals, and a list.

## What works today

- **Godot's classes.** Every class a running game has, under Godot's own names, with its methods and signals. GDScript's
  global functions, such as `lerp` and `randf`, are there too.
- **Your own classes**, with methods, signals, and properties you can edit in the Inspector.
- **Heavy work on several threads**, with progress, cancelling and the result on the main thread. The compiler refuses engine
  calls in it.
- **The build.** One command makes, builds, tests and runs a game. You keep no lists of classes or methods.
- **Mistakes.** An ordinary runtime error, such as a bad list index, ends that call and goes to Godot's log. The game keeps running.

![A panel with a title, a meter filled to 7 of 10 and an "Add one" button](docs/hello_ui.png)

*[`examples/hello_ui`](examples/hello_ui): the panel, its styling and the meter are all written in Blood.*

## What to expect

**Things will change.** Blood is in early development and changes often, and so does gdblood. An update to either can
mean changes to your code. `gdblood new` puts a copy of gdblood in your game, so it changes only when you
replace it. Keep the Blood version that goes with it. We would not build a release on this yet.

**Only Linux is tested.** We run it on Linux x86-64 with Godot 4.7, 4.7.2 and 4.8. We have not run it on Windows or
macOS; [Platforms](docs/PLATFORMS.md) says how far each one gets. Our automatic checks on GitHub run the
example scenes, the check for memory leaks, a new game and the live reload tests on Godot 4.7.2 and 4.8, without a
window. The C# example is not among them: we run it on our own PC.

**A normal build is for your own PC.** It does not run in Steam's Linux runtime, nor on CPUs without AVX2, which
most made before 2013 lack. Platforms shows how to build for [Steam](docs/PLATFORMS.md#glibc) and for
[older CPUs](docs/PLATFORMS.md#cpu).

**Live reload is off, and experimental.** `watch` restarts the game, which is the safe way. On Linux the Godot
editor can also swap in a new build while your scenes stay open. During such a swap, scripts that called scene
objects from their own threads have crashed the editor. Save your work and
[read this first](docs/PLATFORMS.md#reloading-in-the-editor) if you want to turn it on.

These you may meet while you write code:

| Limit | What to do |
|---|---|
| Vectors have no operators, so `position + step` does not compile | Write `position.add(step)` and `step.scale(2.0)`, and `tug.add_position_x(way)` for `tug.position.x += way`. Godot's methods and constants, such as `Vector2.length` and `Vector2.UP`, are all there. [Examples](docs/GETTING_STARTED.md#vectors-and-other-value-types) |
| There is no `await` | [`after` and steps](docs/GETTING_STARTED.md#waiting) |
| A Blood class cannot extend another Blood class | Share functions and plain structs. GDScript can extend a Blood class, C# cannot |
| Endless recursion ends the whole game, not only the call | Give recursion a limit |

[Rules and limits](docs/RULES.md) has the rest: where not to call the engine, slower builds after some changes, a crash in
Godot's import, names that clash with Godot's, threads, and resources.

## Documentation

- [A small game, whole](docs/SMALL_GAME.md): all its files on one page
- [Getting started](docs/GETTING_STARTED.md): commands, markers, fields, screens and lists
- [Sharing an engine](docs/SHARED_ENGINE.md): several games with one gdblood, or one engine of your own
- [Rules and limits](docs/RULES.md): what to watch for, and what happens when something goes wrong
- [Using a Blood extension from C#](docs/CSHARP.md)
- [Platforms](docs/PLATFORMS.md): Linux, Steam, Windows, macOS and live reload
- [Code generation](docs/CODEGEN.md): what each Godot type becomes in Blood, and choosing classes
- [Architecture](docs/ARCHITECTURE.md): how gdblood works inside

More code to read: [signals, threads and errors](examples/callback_checks), [a spinning node](examples/hello_gdblood)
and [Blood called from C#](examples/csharp_interop).

## Help and contributing

Something broken or unclear? [Open an issue](https://github.com/mrkordell/gdblood/issues). For a security problem,
please use the [private form](https://github.com/mrkordell/gdblood/security/advisories/new) instead, as
[Security](SECURITY.md) explains.

Contributions are welcome, written by hand, with AI, or both. Just say which.
[Contributing](CONTRIBUTING.md) has the setup and the checks, and there is a [Code of Conduct](CODE_OF_CONDUCT.md).

## Where it comes from

gdblood was started by [Den1zz](https://github.com/Den1zzDev/gdblood). The C layer, the generator that
reads Godot's API and the first runtime come from there. This fork has its own maintainer.
Den1zz has not reviewed or endorsed it, so please report problems with it here.

**AI wrote most of this.** AI agents (Claude) wrote the code and documentation added in this fork. The fork's
maintainer directed them, and other AI agents reviewed the work. The original project says that most of its first code
and documentation was written with AI help too.

gdblood is not affiliated with the Godot Foundation or the makers of Blood.

## License

[MIT](LICENSE), like the original. See also [NOTICE](NOTICE) and [the licenses of other work included here](THIRD_PARTY_LICENSES.md).
