extends SceneTree
## Runs in a Godot that was opened as an app, and does what an addon would: starts Blood, and looks at what comes out.
##   -- BLOOD WORKSPACE OUT

var log: FileAccess


func _init() -> void:
	var words := OS.get_cmdline_user_args()
	log = FileAccess.open(words[2], FileAccess.WRITE)
	say("PATH=%s" % OS.get_environment("PATH"))
	run("/usr/bin/env", [])
	say("sandboxed: %s" % OS.is_sandboxed())
	var written := words[2] + ".written"
	FileAccess.open(written, FileAccess.WRITE).store_string("x")
	run("/usr/bin/xattr", ["-l", written])

	var library := words[2] + ".dylib"
	# `OS.execute` cannot name a folder. With an output it goes through a shell, which would take double quotes and dollars itself.
	var build := "cd '%s' && exec '%s' build hello_gdblood --emit cdylib --dev --opt=1 -o '%s'" % [words[1], words[0], library]
	var good := run("/bin/sh", ["-c", build]) == 0
	run("/usr/bin/xattr", ["-l", library])
	good = run("/usr/bin/codesign", ["--verify", "--strict", library]) == 0 and good
	say("FROM_FINDER_PASS" if good else "FROM_FINDER_FAIL")
	quit(0 if good else 1)


func say(line: String) -> void:
	log.store_line(line)
	log.flush()


func run(program: String, words: PackedStringArray) -> int:
	var output := []
	var begin := Time.get_ticks_msec()
	var code := OS.execute(program, words, output, true)
	say("%s ended with %d after %d ms" % [program, code, Time.get_ticks_msec() - begin])
	say("".join(output).strip_edges().right(3000).indent("  "))
	return code
