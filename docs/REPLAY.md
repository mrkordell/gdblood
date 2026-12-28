# Replaying a session

A debug build keeps a tape of its last minutes. `gdblood replay` plays the tape with your code as it is now and
without Godot, checks that each step is the same, and names your line where a call trapped:

```console
$ gdblood/gdblood replay ~/.local/share/godot/app_userdata/"Coin Run"/tapes/2026-12-28_14-03-11.tape
Coin Run, recorded 2026-12-28 14:03:11 with Godot 4.8.0. The tape has the last minutes of the session.
Trap in event 912, Runner.coin_at of object #26793214, as in the recording:
  trap: bounds_check in coin_run:coin_run.Runner.coin_at at coin_run/runner.blood:47: index 1000 out of bounds for len 299
  its last calls before that:
    frame_arg_i64(0) -> 1000
Played 910 events and 12626 calls into Godot, all as in the recording.
```

Each minute of a tape begins with the state of all your objects. The replay compares them too, so it finds a wrong value
within a minute, long before your code tells Godot about it:

```console
The replay parts from the tape between event 912 and the next, where minute 2 of the game begins: `Runner.coins[3].worth`
of object #26793214 is not as in the recording. An event after 455 changed it in another way
  now:      5
  recorded: 4
```

What changed after the last minute began is only compared where your code tells Godot about it: the tape does not have the
state at the end of the game.

To find out why a call trapped, add `dbg(value)` to your code and replay again. It prints in every event that runs it, with the values of
that session. You can also add fields, functions and classes; the tape still fits.

A tape works because Blood code learns everything from Godot: which function is called, with what, and what each
call into Godot answers. All of that is on the tape. An event is one call from Godot into your code.

[Background jobs](GETTING_STARTED.md#heavy-work-on-other-threads) do not run again. The tape has what each one got and made, and when your handler
heard of it, so its threads, files and clocks do not matter. If your code gives a job another input now, the replay stops
there and names the field. Of an input above 64 KB the tape has hashes, so it names only the outermost field. To look into the job itself, call its function from a test.

## Options

| | |
|---|---|
| `replay TAPE [GAME]` | `GAME` is only needed in a workspace with several |
| `--until N` | Stop before event N |
| `--events` | List the events |
| `--calls` | List the events, and each call into Godot with its answer |
| `--function Player._process` | List only the events of this function |
| `--from N` | Say nothing before event N. That includes `dbg` |
| `--json` | One object for each line of output. The last one has the result |

`dbg` prints to the error output, the rest to the standard output. The exit status says how it ended:

| | |
|---|---|
| 0 | Everything on the tape was compared and is as in the recording, traps and the state at each minute included |
| 1 | The tape cannot be played, or the game cannot be built |
| 3 | The replay parts from the tape. It shows the call your code makes now and the one it made then |
| 4 | An event got past the trap that ended it in the recording. If you fixed that mistake, this is what you want to see. The tape has no answers for what comes after |
| 5 | The replay itself crashed |
| 6 | Nothing differed, but not everything could be compared. The last lines say what, and how much |

A trap is the same if its kind, its message and the function are. The line may differ, as you edit the file. gdblood's own messages, such as the
one about an `edit` inside another, do not name your function. There only the event and the message are compared.

A stack overflow is the same if the replay's stack overflows too, after the same calls. The replay has several times as much
stack as the game had. So if the function now ends, however deep it goes, you get status 4.

Status 6 has these reasons. With `--json` they are in `not_compared`:

- You stopped it with `--until`.
- The tape ends before the game did, because the disk or the tape was full. The game's log has a warning about that too.
- The tape has only the last minutes, and a field could not be saved. It started from its default value.
- A job got an input of a type that a tape cannot hold.
- A field could not be compared at the beginning of a minute: a tape cannot hold its type, or you renamed or removed it.
- A trap was in a generic function that the game's build does not name.
- The stack overflowed in a function that calls into Godot at every level. With more stack it gets to the next call, for which the tape
  has no answer.
- The game died while it wrote the last step.

After a change that makes other calls into Godot, status 3 is normal: the tape has no answer to a new question.

## When there is a tape

`gdblood new` gives your game two libraries, and only the one for debug builds can record:

```ini
linux.debug.x86_64 = "res://bin/libmy_game.debug.so"
linux.release.x86_64 = "res://bin/libmy_game.so"
```

If both lines name one file, as in games made before there were tapes, that file has no recorder, and `build` says so.

The game prints the path of its tape when it starts. Tapes are in the folder `tapes` of Godot's user data folder, the last
five of them. The editor keeps none for itself.

| | |
|---|---|
| `GDBLOOD_RECORD=0` | No tape |
| `GDBLOOD_RECORD=/path/to/file` | Write it there |
| `gdblood build --with-recorder` | Puts the recorder in the release library too. `run` and `watch` take it as well |

A tape is cut into minutes. Each begins with the state of every Blood object, and the last five are kept, or fewer if they
are large. A tape takes at most 160 MB, or up to twice that if Blood code on other threads never pauses. If your
computer is full, the game goes on without one. The log says so, and so does the replay.

The file is complete up to the last call when a game crashes or is killed. A replay then ends in the event that the game died in.
That is also true of a stack overflow, on every thread, and with the .NET build of Godot. The game's log names it, which Godot cannot.

Each block of the file has a checksum. `replay` refuses a tape that is damaged or has a part missing.

## What is on it

**A tape can hold what a player typed.** It has whatever your code asked Godot for or was sent: keys, text from input
fields, names of files, answers from the network, and the values of your objects. It is not encrypted. Its first lines say
this in plain text.

gdblood sends it nowhere. On Linux only the user who ran the game can read the file. If you turn the recorder on in a release, tell your players, and
let them decide whether to give you a tape.

## What is promised

With the gdblood that recorded it and the same source, a replay runs the same functions in the same order with the same
values. It traps where the game did. If anything differs, it stops there and says so; it never goes on with a guess.

This is not promised:

- **What is not Blood.** There is no picture, no sound, and no GDScript or C#. You see what they asked of your code, not why.
- **A tape from another gdblood.** It is refused if the calls into Godot have changed since.
- **Threads that use one object at the same moment.** Events of several threads are played one after another. The order of
  each `edit` is on the tape. That of `me.score()`, `me.set_score(..)`, `me.add_score(..)` and `read` is not, because
  that would slow every one of them down. If it mattered, the replay stops with status 3 or 4 and says that another
  thread was busy. The trap of two threads that wait for each other cannot be replayed.
- **State that cannot be saved.** When a tape has only the last minutes, a field starts with its default value if
  [a reload could not save it](PLATFORMS.md#reloading-in-the-editor) either. The replay names those fields and ends with status 6 at best.
- **Jobs that get or make something a tape cannot hold.** That is a type that contains itself, and most types of `std` other
  than `Vec`, `Map`, `Set`, `Option` and `Result`. For a result, the replay stops at the handler with status 1 and names the
  job. For an input it goes on, and ends with status 6 at best.
- **Your own C libraries.** What code of your own reaches through `extern service` runs again in the replay, and is not on the tape.
- **Clocks and files outside of Godot.** Blood keeps its clock, files and random numbers out of every function that needs only
  `gdblood.Godot`. `std.perf.now_ns()` and a few others in `std.perf` get past that, so `build` warns about them. Use `Time.get_ticks_usec()`.
- **Speed.** The recorder makes each call into Godot slower. Do not measure a build that has it.
- **Windows and macOS.** Both the recorder and `gdblood replay` are for Linux so far. They were tested on x86_64.
