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

## 9. Pure-Blood math & background threads

- `Vector2`, `Vector3`, `Quaternion`, `Basis`, `Transform2D`, `Transform3D`, `Rect2`, and `AABB` methods run in pure Blood without `needs { gdblood.Godot }` (except 3 version-divergent `Quaternion` methods).
- Offload heavy work with `/// @background` functions taking immutable `gdblood.Frozen<T>` snapshots and tracking active jobs in a `gdblood.Run` field (`gdblood docs heavy-work-on-other-threads`).

## 10. Debug-only trace ring buffer (`gdblood.trace` / `gdblood.trace_decision`)

Record structured runtime events and AI/gameplay decisions in gdblood's fixed-capacity, zero-allocation ring buffer. Both calls compile to zero-cost no-ops in release builds (`-O2`):

```blood
pub fn Guard.choose_action(me: Guard, actor_id: i64, dist: f64) needs { gdblood.Godot } {
    gdblood.trace("ai", actor_id, "evaluating target distance=$dist")
    if dist < 4.0 {
        gdblood.trace_decision("ai", actor_id, "attack", "in melee range")
    } else {
        gdblood.trace_decision("ai", actor_id, "chase", "closing gap")
    }
}
```

Query or clear events live from a running session with `gdblood play "trace --tag ai --actor 1"` / `gdblood play "trace --clear"` (or read in-process via `gdblood.trace_count()`, `gdblood.trace_json()`, and `gdblood.trace_clear()`).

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
