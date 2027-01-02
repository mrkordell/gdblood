# Modern gdblood Idioms

## 1. Pure `State` + direct `State._process` fast path

Put game data and frame logic on `Foo.State` whenever it needs no engine calls. `State._process` compiles through gdblood's direct plain-state tick path and is directly testable without Godot:

```blood
namespace my_game

@derive(gdblood.Class)
pub struct TimerHud.State {
    pub node: gdblood.Control
    pub label: gdblood.Label
    pub elapsed: f64 = 0.0
    pub running: bool = true
}

pub fn TimerHud.State._process(mut s: TimerHud.State, delta: f64) {
    if s.running { s.elapsed += delta }
}

pub fn TimerHud.changed(_me: TimerHud, s: TimerHud.State) needs { gdblood.Godot } {
    s.label.set_text("${s.elapsed}")
}

test "elapsed advances while running" {
    let s = TimerHud.State.blank()
    s._process(0.5)
    assert s.elapsed == 0.5
}
```

## 2. Keeping Godot resources in `State` (`gdblood.Keep<T>`)

Never put raw linear `Ref<T>` in a `State` struct. Wrap `RefCounted` resources (`ImageTexture`, `DPITexture`, `Font`, `StyleBoxFlat`, `Tween`) in `gdblood.Keep<T>`:

```blood
@derive(gdblood.Class)
pub struct Badge.State {
    pub node: gdblood.TextureRect
    pub icon: gdblood.Keep<gdblood.ImageTexture> = gdblood.Keep.none()
}

pub fn Badge.set_image(me: Badge, img: gdblood.Image) needs { gdblood.Godot } {
    let tex = gdblood.Keep.from_option(gdblood.ImageTexture.create_from_image(img))
    me.set_icon(tex)
    if tex.get() is .Some(t) { me.node().set_texture(t) }
}
```

- `owned.keep()` converts `Ref<T>` -> `Keep<T>`.
- `gdblood.Keep.from_option(move maybe)` converts `Option<Ref<T>>` -> `Keep<T>`.
- `kept.get()` returns `Option<T>`; `kept.to_variant()` passes cleanly to `Variant` APIs; `kept.retain()` returns a newly retained owned `Option<Ref<T>>`.

## 3. Fluent zero-leak tweens (`gdblood.TweenBuilder`)

Chain tweens with typed `@handler` callbacks and zero manual `Ref` releases:

```blood
/// @handler
pub fn Card.pop_done(me: Card) needs { gdblood.Godot } {
    me.node().set_scale(gdblood.Vector2.ONE)
}

pub fn Card.pop(me: Card) needs { gdblood.Godot } {
    let _ = me.tween()
        .property(me.node(), "scale", .Vector2(gdblood.Vector2.new(1.15f32, 1.15f32)), 0.12)
        .trans(.QUAD)
        .ease(.OUT)
        .parallel()
        .property(me.node(), "modulate", .Color(gdblood.Color.rgb(1.0f32, 0.95f32, 0.8f32)), 0.12)
        .chain()
        .interval(0.05)
        .callback(me, Card.POP_DONE)
}
```

Call `.keep()` on the `TweenBuilder` if you need to store the `Tween` in `State` (for example to call `.kill()` later).

## 4. Zero-copy `FloatBuffer` for `MultiMesh` and `Image`

Avoid copying a `Vec<f32>` every frame when uploading transforms or pixel floats:

```blood
pub fn Crowd.upload(me: Crowd, transforms: Vec<gdblood.Transform3D>) needs { gdblood.Godot } {
    let count = transforms.len()
    let buf = gdblood.FloatBuffer.new(count * 12)
    defer buf.release()
    buf.set_identity_transforms3d(count)
    for i in 0..count {
        buf.set_transform3d(i, transforms[i])
    }
    me.multimesh().set_float_buffer(buf)
}
```

`FloatBuffer` is `linear`: always `defer buf.release()` (or `buf.release()`). If a callback traps early, the runtime frees it automatically.

## 5. Payload enum signals

Mark payload enums `@derive(gdblood.GodotType)` and signal structs `@derive(gdblood.Signal)`:

```blood
@derive(Copy, Eq, gdblood.GodotType)
pub enum HitKind {
    Grazed
    Direct { damage: i64 }
}

@derive(gdblood.Signal)
pub struct Ship.Hit { pub kind: HitKind }

/// @handler
pub fn Hud.State.on_hit(mut s: Hud.State, kind: HitKind) {
    if kind is .Direct { damage } { s.hp -= damage }
}

// Connect & emit:
// ship.on_hit(hud, Hud.ON_HIT)
// me.emit(Ship.Hit { kind: .Direct { damage: 10 } })
```

## 6. Class-erased typed callbacks (`gdblood.Callback<A, R>`)

Pass callbacks across decoupled classes without coupling to concrete types:

```blood
@derive(gdblood.Class)
pub struct Dialog.State {
    pub node: gdblood.Control
    pub on_confirm: gdblood.Callback<i64, ()> = gdblood.Callback.none()
    pub validate: gdblood.Callback<str, bool> = gdblood.Callback.none()
}

// Bind on caller:
// dialog.set_on_confirm(Shop.BUY_ITEM.on(me))

// Invoke on receiver:
// if cb.is_alive() { cb.call(item_id) }
// let ok = validate.ask(text) ?? false
```

`Callback.ask*` checks `is_alive()` and returns `.None` if the target was freed.

## 7. Attachable `.blood` scripts (`/// @script`)

Attach a Blood script directly to any Godot node (even a Blood node class) with independent per-instance state:

```blood
namespace my_game

/// @script
@derive(gdblood.Class)
pub struct Spinner.State {
    pub node: gdblood.Node2D
    @gdblood.Class(export) pub speed: f64 = 2.0
}

pub fn Spinner._process(me: Spinner, delta: f64) needs { gdblood.Godot } {
    me.node().rotate((me.speed() * delta).to_f32())
}
```

Use `/// @script global` to register a `class_name` visible in Godot's Create Node dialog and GDScript.

## 8. Keyed UI lists (`show_rows`) & `LineEdit`

```blood
pub fn Roster.changed(me: Roster, s: Roster.State) needs { gdblood.Godot } {
    s.search.show_text(s.query)  // preserves caret position
    gdblood.show_rows(s.list, s.items, { item => item.id },
        { id => let b = gdblood.Button.new(); b.on_pressed(me, Roster.PICK.with(id)); b },
        { b, item => b.set_text(item.label) })
}
```

## 9. Pure-Blood math, background threads, and `Frozen<T>` live reload

- `Vector2`, `Vector3`, `Quaternion`, `Basis`, `Transform2D`, `Transform3D`, `Rect2`, and `AABB` methods run in pure Blood without `needs { gdblood.Godot }` (except 3 version-divergent `Quaternion` methods).
- Offload heavy work with `/// @background` functions taking immutable `gdblood.Frozen<T>` snapshots and tracking active jobs in a `gdblood.Run` field (`gdblood docs heavy-work-on-other-threads`).
- **`Frozen<T>` fields are saved across live reload** whenever the inner type `T` is saveable (plain structs, `Vec`, `Map`, `std.BTreeMap`, `std.OrderedMap`, etc.). Two nuances to keep in mind:
  - If two fields shared the same `Frozen<T>` handle before reload, each receives its own copy afterwards.
  - If `T` contains an unsaved type (or a background job that did not stop still holds a reference during reload), the field starts from `Frozen.none()` and gdblood logs a reload note naming the inner field.

## 10. Pure-Blood decision tracing (`gdblood_state.Trace`) & Godot trace ring buffer

For pure rules and AI (zero Godot dependency), ask for `needs { gdblood_state.Trace }` and build records lazily inside `gdblood_state.Trace.record_with() { ... }`. It defaults to `gdblood_state.Trace.Off`, which `@inline(always)` eliminates completely at `-O2` (zero runtime overhead and zero heap allocations when off):

```blood
pub fn choose_action(tick: i64, actor: i64, dist: f64) -> str needs { gdblood_state.Trace } {
    let choice = if dist < 4.0 { "attack" } else { "chase" }
    gdblood_state.Trace.record_with() {
        gdblood_state.DecisionTrace {
            tick
            actor
            tag: "ai"
            seen: "dist=$dist"
            options: [
                gdblood_state.TraceOption { name: "attack", score: 10.0 - dist, note: "melee" }
                gdblood_state.TraceOption { name: "chase", score: 5.0, note: "close gap" }
            ]
            choice: choice.clone()
            reason: if dist < 4.0 { "in melee range" } else { "closing gap" }
        }
    }
    choice
}

// Unit tests & `gdblood game run`: capture and query without Godot
test "decision trace captures scored options" {
    provide { gdblood_state.Trace.Buffer } {
        assert choose_action(1, 7, 3.0) == "attack"
        let ai = gdblood_state.TraceBuffer.by_tag("ai")
        assert ai.len() == 1 && ai[0].actor == 7 && ai[0].choice == "attack"
    }
}

// Godot node callback: forward into `gdblood play trace` (keep `provide` outside `me.edit { ... }`)
pub fn Guard.decide(me: Guard, tick: i64, actor_id: i64, dist: f64) needs { gdblood.Godot } {
    let choice = provide { gdblood.GodotTrace } { choose_action(tick, actor_id, dist) }
    me.set_stance(choice)
}
```

In a game package (not just a rules package), add `Dep { name: "gdblood_state" }` to `package.blood`. In pure `State._process` or hot simulation ticks, wrap the outer boundary once with `provide { gdblood_state.Trace.Off } { w.tick_traced() }` instead of re-providing inside inner loops. Pass `--lto off|thin|full` to `gdblood game` (use `--lto full` for deterministic release simulation and benchmark builds to avoid cross-shard inlining variance `anomalyco/blood#15138`; treat `@inline` on hot leaf math helpers as something to measure rather than assuming a win under `--lto off`), and use `gdblood game run/compare --trace` (with `--with` or `--set` counterfactuals) to pinpoint the first differing decision.

For quick Godot-side node events that already have `needs { gdblood.Godot }`, you can also write directly to the same debug-only ring buffer (`gdblood.trace` / `gdblood.trace_decision` compile to no-ops in release builds):

```blood
pub fn Guard.note_target(me: Guard, actor_id: i64, dist: f64) needs { gdblood.Godot } {
    gdblood.trace("ai", actor_id, "evaluating target distance=$dist")
    gdblood.trace_decision("ai", actor_id, if dist < 4.0 { "attack" } else { "chase" }, "dist=$dist")
}
```

Query or clear events live from a running session with `gdblood play "trace --tag ai --actor 7"` / `gdblood play "trace --clear"` (or read in-process via `gdblood.trace_count()`, `gdblood.trace_json()`, and `gdblood.trace_clear()`).

## 11. Downcasting `InputEvent` in `_input` / `_gui_input`

Downcast `event.as_object()` to the concrete event subclass (`InputEventKey`, `InputEventMouseButton`, etc.):

```blood
pub fn Player._input(_me: Player, event: gdblood.InputEvent) needs { gdblood.Godot } {
    let .Some(key) = gdblood.InputEventKey.downcast(event.as_object()) else { return }
    if event.is_pressed() && !event.is_echo() && key.get_keycode() == .SPACE {
        gdblood.print_godot("jump")
    }
}
```

## 12. Structured pure-rule logging with `std.Log`, `gdblood.GodotLog`, & `std.Log.Sim`

Log from pure game rules without depending on Godot by asking for `needs { std.Log }` (which defaults to `std.Log.Null` when no sink is wired). In Godot callbacks, bridge those logs into Godot with `provide { gdblood.GodotLog }` (`Error` -> `push_error` + `trace`, `Warn` -> `push_warning` + `trace`, `Info` -> `print_godot` + `trace`, `Debug`/`Trace` -> `trace`); keep `provide { gdblood.GodotLog }` outside `me.edit { ... }` since `std.Log` calls into Godot's sink. In unit tests, capture and assert structured events in memory with `provide { std.Log.Sim }` and `std.sim.Log.events()`:

```blood
pub fn apply_xp(mut hero: Hero, gained: i64) needs { std.Log } {
    hero.xp += gained
    if hero.xp >= 100 {
        hero.xp -= 100
        hero.level += 1
        std.Log.info("level up", [.Int("level", hero.level), .Int("xp", hero.xp)])
    }
}

pub fn HeroNode.award_xp(me: HeroNode, gained: i64) needs { gdblood.Godot } {
    provide { gdblood.GodotLog } {
        let hero = me.hero()
        apply_xp(mut hero, gained)
        me.set_hero(hero)
    }
}

test "apply_xp logs level up" {
    provide { std.Log.Sim } {
        let hero = Hero { level: 1, xp: 40 }
        apply_xp(mut hero, 80)
        let events = std.sim.Log.events()
        assert events.len() == 1 && events[0].msg == "level up"
    }
}
```

`std.sim.Log` also exposes `.records()`, `.spans()`, `.drain()`, `.clear()`, `.len()`, and `.set_min_level(...)`, with zero clock or filesystem dependencies.

## 13. Deterministic maps (`std.BTreeMap` & `std.OrderedMap`)

When map iteration order must stay deterministic across removals or sorted by key (leaderboards, turn queues, deterministic simulations), prefer `std.BTreeMap<K, V>` (always ascending key order; `K: std.Ord`) or `std.OrderedMap<K, V>` (preserves insertion order even after `.remove()`). Both are supported by `gdblood_state` live-reload serialization (`StateCode`), `StateComparison`, and `@derive(gdblood_state.Difference)` state diffing:

```blood
@derive(gdblood_state.Difference)
pub struct TurnBoard {
    pub initiative: std.BTreeMap<i64, str> = std.BTreeMap.new()
    pub queue: std.OrderedMap<str, i64> = std.OrderedMap.new()
}
```

## 14. Read-only playtest queries (`/// @query`) & state snapshots (`/// @save_state`)

- Mark read-only inspection methods with standalone `/// @query` (no `mut`, returns a non-unit value) so `gdblood play` `expect`/`wait` expressions can call them safely while guarding against accidental mutation at compile time and runtime (`gdblood_state_version`). Use `call $Node.method(args...)` in `.play` scripts for mutating `/// @method` calls.
- Add `/// @save_state` (`fn Foo.save_state(me: Foo, path: str) -> Result<str, str> needs { gdblood.Godot }`) beside `/// @load_save` so F9 Human Pins (`gdblood play pins --to-test`) and build-first warm-restart `gdblood play reload` can snapshot and restore live scenes directly (both markers are debug-only and stripped from release exports).
