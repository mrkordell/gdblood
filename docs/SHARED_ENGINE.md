# Several games, one engine

An engine here is a package, or a few, that more than one game uses: rules, a board, a battle system.

| | One workspace above the games | A Git dependency |
|---|---|---|
| Best for | An engine that grows with its games | Games in repositories of their own |
| The engine may use `gdblood` and have Blood classes | Yes | No |
| A change to the engine | Is in the next build of each game | Needs a commit and a new `rev` in each game |
| Each game can stay on an older engine | No | Yes |

## One workspace above the games

```
workspace.blood
engine/board/package.blood
engine/board_view/package.blood
chess/package.blood           checkers/package.blood
chess_godot/project.godot     checkers_godot/project.godot
```

```blood
Workspace {
    members: [
        ".gdblood/engine/gdblood_sys"
        ".gdblood/engine/gdblood_state"
        ".gdblood/engine/gdblood"
        "engine/*"
        "chess"
        "checkers"
    ]
}
```

`chess/package.blood` lists what it uses. A package with Blood classes needs `allow_ffi`, like gdblood itself:

```blood
deps: [
    Dep { name: "gdblood", allow_ffi: true }
    Dep { name: "board" }
    Dep { name: "board_view", allow_ffi: true }
]
```

A package without `gdblood`, such as `board`, cannot call Godot, nor list a package of the workspace that has it. If one of
its types is in the state of a class — or if it uses pure-Blood utilities such as `gdblood_state.Trace` (zero-cost
decision tracing), `gdblood_state.RandomNumberGenerator`, or `gdblood_state.hash_of` — it lists
`Dep { name: "gdblood_state" }`, which carries zero Godot dependency. Without it `gdblood` warns when a class state
holds its types, and fields with those types start fresh after a reload.

`gdblood build chess` builds one game, with the classes of `board_view` in its library. What is compiled for one game is
there for the other.

If each game has a repository of its own, make the engine a Git submodule of each, and list its packages the same way. It
has to be a real folder: Blood refuses a symbolic link, or a member outside the workspace.

## A Git dependency

For packages that do not use `gdblood`. In the game's `package.blood`:

```blood
Dep { name: "board", source: .Git { url: "https://example.com/engine.git", rev: "<commit>", path: "engine/board" } }
```

Then, and again after each new `rev`:

```sh
gdblood generate      # Blood reads the whole workspace, gdblood's packages included
blood pkg lock        # writes package.lock, which belongs in Git
gdblood build
```

In a fresh clone or git worktree, `gdblood check`, `test`, `build`, `play`, and `game` automatically bootstrap
`.gdblood/engine` on demand. When adding or fetching a Git dependency directly with Blood, run `gdblood generate` first
so `.gdblood/engine` exists for `blood pkg fetch` (which takes the place of `blood pkg lock` in a fresh clone).

A package that uses `gdblood` cannot come this way. Blood looks for the `gdblood` it needs in the engine's repository and
not in your workspace, and the `gdblood` command writes its lists only for packages of your workspace.

## One gdblood

The command brings its own gdblood, so games can share a checkout: `../gdblood/gdblood build` in any of them. Note in each
game which commit of gdblood it needs. A copy or a submodule in the game does that for you, which is why `gdblood new`
makes one.
