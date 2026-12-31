# gdblood Traps: Symptom -> Exact Fix

| Symptom | Cause | Exact fix |
|---|---|---|
| Compile error on `a + b`, `a - b`, `v * 2.0` for `Vector2`/`Vector3`/`Color` | Blood value types have no operator overloading | Use `a.add(b)`, `a.sub(b)`, `v.scale(2.0)`, or property helpers `node.add_position_x(dx)`. |
| Compile error: `State` field cannot hold linear `Ref<T>` | `Ref<T>` is `linear` and cannot live directly in `State` | Declare `pub res: gdblood.Keep<T> = gdblood.Keep.none()`; store via `owned.keep()` or `gdblood.Keep.from_option(move opt)`. |
| Linear value not consumed (`Ref<T>`, `FloatBuffer`) | Every `linear` handle must be consumed on all paths | Call `.release()`, `.until_return()`, `.keep()`, `.to_variant()`, or `defer buf.release()`. |
| `gdblood check` rejects Godot call inside `me.edit() { mut s => ... }` | Engine calls are forbidden while a state box is open (re-entrancy & reload safety) | Mutate state and return needed values from `me.edit() { ... }`, then make Godot calls immediately after. |
| Type error mixing `u64` and `i64` in loops/Godot calls | Blood `Vec.len()` and indexing use `u64`; Godot APIs use `i64` | Convert explicitly: `items[i.to_u64()]`, `items.len().to_i64()`. |
| Type error passing `f64` to `Vector2.new`, `Color.rgb`, `rotate` | Godot vectors/colors store `f32`; Blood float literals default to `f64` | Suffix `1.0f32` or call `.to_f32()`. |
| Runtime trap: `Frozen` value cannot be bound with `Handler.with` | Bound signal arguments are stored as Godot `Variant`s that cannot keep `Frozen<T>` alive across frames/reloads | Store `gdblood.Frozen<T>` in a `State` field or pass it as a direct call argument. |
| `LineEdit` caret jumps to start while typing | `set_text` resets Godot's caret to index 0 every time `changed` runs | Call `line.show_text(s.text)` instead of `line.set_text(s.text)`. |
| `/// @handler`, `/// @method`, `/// @script`, or `/// @background` silently ignored | A blank line or non-doc `//` comment broke attachment | Put `/// @...` directly above the function or `@derive(...)` with zero blank lines between. |
| `gdblood check` warns about a silent copy or slow clone in a loop | Passing a large struct or `Vec` by value/clone inside a hot loop | Borrow parameters (bare param mode), use `get_view`, or `move` ownership when transferring. |
| Scene loses exported values or class bindings after rename | Hand-editing class or field names leaves `.tscn`/`.tres` referencing old names | Run `gdblood rename Old New` or `gdblood rename Class.old Class.new` (with `--dry-run` first). |
| Missing generated getter `me.foo()` or missing Godot class | Bindings only generate classes and fields currently referenced | Run `gdblood generate` (or `gdblood check --quick`); never hand-edit `*/gdblood_generated/`. |
| Need a Godot 4.8-only method or class | Workspace defaults to Godot 4.7 bindings | Run `gdblood generate --godot 4.8` (adds `// @godot 4.8` to `workspace.blood`). |
| Tried to write `await` | Blood has no `await` keyword | Use `me.after(seconds, Foo.DONE)`, `/// @steps`, or `me.tween()...callback(me, Foo.DONE)`. |
| Tried to inherit one Blood class from another | Blood classes only extend Godot engine classes (`pub node: gdblood.Node2D`) | Share logic via plain structs, functions, traits, and `gdblood.Callback<A, R>`. |
| `blood` or `gdblood` crash on deep recursion | Unbounded recursion overflows the stack instead of isolating the call | Bound recursion depth explicitly or rewrite iteratively. |
| `rg` returns zero matches in `gdblood/pkg/` | Vendored `gdblood/.ignore` excludes 1,900 generated files by design | Use `gdblood docs <Name>` or `gdblood docs --find <word>` (or `rg --no-ignore` only if debugging gdblood itself). |
| `gdblood play` hangs or leaves a background Godot running | Session not stopped, or `shot` requested with `--headless` | Always finish with `gdblood play stop`; drop `--headless` when taking screenshots (`shot`). |
| Exported field of type `u64` rejected | Godot Inspector properties are signed `i64`, not `u64` | Export `i64` for Inspector fields; convert with `.to_u64()` when indexing Blood containers. |
| `me.changed` called manually causes redundant UI rebuilds | `gdblood` runs `changed` automatically after `_ready` and whenever state mutates | Never call `changed` yourself; mutate state through handlers, setters, or `me.edit()`. |
