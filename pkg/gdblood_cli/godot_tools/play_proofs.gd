extends RefCounted
# A project may make every warning an error, and that would count for this script too.
@warning_ignore_start("untyped_declaration", "inferred_declaration", "unsafe_property_access", "unsafe_method_access")
@warning_ignore_start("unsafe_cast", "unsafe_call_argument", "return_value_discarded", "missing_await", "integer_division")
@warning_ignore_start("narrowing_conversion", "unused_parameter", "unused_signal", "unused_variable", "standalone_ternary")
@warning_ignore_start("shadowed_variable", "shadowed_variable_base_class", "shadowed_global_identifier")
@warning_ignore_start("int_as_enum_without_cast", "int_as_enum_without_match", "incompatible_ternary")
@warning_ignore_start("redundant_await", "unused_private_class_variable", "confusable_local_declaration", "confusable_local_usage")
# What a session in a file proves: values that are kept, whether an input did anything, and what was true before it.

var play: SceneTree
# Longer than a second, so that a clock with seconds moves in it.
const IDLE_FRAMES := 90
const DEEPEST := 5               # So deep the variables of scripts are looked at, and so many values.
const MOST_VALUES := 20000
# What a condition may call. Of an object Godot says itself whether a method only reads, and a number or a text is a copy. Of
# lists and dictionaries, which are the game's own, and of Godot's functions these surely change nothing.
const LIST_READERS := ["size", "is_empty", "has", "has_all", "count", "find", "rfind", "find_key", "front", "back", "get", "keys", "values", "max", "min",
	"slice", "duplicate", "hash", "is_typed", "bsearch", "get_string_from_utf8", "hex_encode"]
const FUNCTIONS := ["abs", "absf", "absi", "ceil", "ceilf", "ceili", "clamp", "clampf", "clampi", "cos", "atan2", "deg_to_rad", "rad_to_deg", "floor", "floorf",
	"floori", "fmod", "fposmod", "posmod", "hash", "is_equal_approx", "is_finite", "is_inf", "is_instance_valid", "is_nan", "is_same", "is_zero_approx",
	"lerp", "lerpf", "max", "maxf", "maxi", "min", "minf", "mini", "pow", "round", "roundf", "roundi", "sign", "signf", "signi", "sin", "snapped", "snappedf",
	"snappedi", "sqrt", "str", "tan", "type_string", "typeof", "var_to_str", "wrap", "wrapf", "wrapi", "bool", "int", "float", "String", "StringName",
	"NodePath", "Vector2", "Vector2i", "Vector3", "Vector3i", "Rect2", "Rect2i", "Color", "Array", "Dictionary"]
const OPENS_VALUE := "([{,:=<>!+-*/%&|^~"       # After one of these a value begins.
const OPENING_WORDS := ["and", "or", "not", "in"]

var eye: Eye = null
var budget := 0
var has_event := false           # The mouse did something since the last frame of the physics.
var kept := {}
var input_line := 0              # Of the last input in the file.
var proven := {}                 # Lines of inputs that surely did something.
var late := {}                   # For other lines, what changed after the input.
var is_asked := false            # Only `play run` asks what an input did. It costs a look at every Blood object.
var did: PackedStringArray = []
var has_no_mouse := false         # The last input was one of the keyboard.
var expected: Array = []         # What the lines after this input expect.
var is_anywhere := false         # A place in the window is meant, and not a name.
var pure: Array = []             # `Main.total` for each function in Blood that can only read.
var name_at_end := RegEx.create_from_string("[A-Za-z_]\\w*$")
var path_at_end := RegEx.create_from_string("\\$[A-Za-z0-9_%@/]*$")
var named := RegEx.create_from_string("^(\"[^\"]+\"|'[^']+')\\s+(enabled|disabled|on|off|gone)$")


func begin(ask: Dictionary) -> void:
	is_asked = ask.get("proves", false)
	if ask.words[0] in ["key", "type", "action", "press", "click", "click-world", "drag", "drag-world", "wheel", "hover", "hover-world", "hold", "release", "mouse-delta", "call"]:
		has_no_mouse = ask.words[0] in ["key", "type", "action"]
	expected = ask.get("expects", [])
	pure = ask.get("pure", pure)
	is_anywhere = ask.get("anywhere", false)
	input_line = int(ask.get("line", 0))
	did = []


# Did it do anything?

# The state of every object in the tree that is Blood's or has a script, as one number each.
func states() -> Dictionary:
	var found := {}
	budget = MOST_VALUES
	play.is_peeking = true
	for node in play.root.find_children("*", "", true, false):
		if node is Eye or node is Ear or (play.dvr != null and play.dvr._in_overlay_tree(node)):
			continue
		if ClassDB.class_get_api_type(node.get_class()) == ClassDB.API_EXTENSION:
			var version: Variant = node.get("gdblood_state_version")
			if version is int:
				found[node.get_instance_id()] = version
		if node.get_script():
			found[node.get_instance_id()] = hash([found.get(node.get_instance_id()), variables_of(node, DEEPEST)])
	play.is_peeking = false
	return found


func variables_of(object: Object, depth: int) -> Array:
	var values := []
	for property in object.get_property_list():
		if property.usage & PROPERTY_USAGE_SCRIPT_VARIABLE:
			values.append(mark(object.get(property.name), depth))
	return values


# A number that changes when the value does. A list may hold itself, and a model a whole world, so both have an end.
func mark(value: Variant, depth: int) -> int:
	budget -= 1
	if value is Object:
		if is_instance_valid(value) and not value is Node and value.get_script() and depth > 0 and budget > 0:
			return hash([value.get_instance_id(), variables_of(value, depth - 1)])
		return value.get_instance_id() if is_instance_valid(value) else 0
	if not (value is Array or value is Dictionary):
		return hash(value)
	var marks := [value.size()]
	if depth > 0:
		for item in value if value is Array else value.keys() + value.values():
			if budget <= 0:
				break
			marks.append(mark(item, depth - 1))
	return hash(marks)


# What is different in the states since `before`.
func note_states(before: Dictionary) -> void:
	var after := states()
	for id in after:
		if before.has(id) and before[id] != after[id] and is_instance_id_valid(id):
			note("the state of %s changed" % play.player.name_of(instance_from_id(id)))


# Gives the game an event, which handles it before this returns. So only what the event itself did is seen, and no clock.
func around(give: Callable, viewport: Viewport, hit: Control) -> void:
	if not is_asked:
		give.call()
		return
	has_event = true
	# Signals of the Control under the mouse that somebody listens to. That it got the click says nothing.
	var signals := heard_of(hit)
	var sent: Dictionary = play.player.listen(hit)
	var before := states()
	var field := play.root.gui_get_focus_owner()
	var ear: Node = null
	if is_instance_valid(viewport) and not play.player.things.stops(hit):
		ear = Ear.new()
		ear.process_mode = Node.PROCESS_MODE_ALWAYS
		# First in the tree is asked last. The game does not find it among the children.
		viewport.add_child(ear, false, Node.INTERNAL_MODE_FRONT)
	give.call()
	note_states(before)
	play.player.stop_listening(sent)
	for one in play.player.told(sent):
		if one in signals:
			note("%s sent `%s`" % [play.player.name_of(hit) if is_instance_valid(hit) else "a Control that is gone", one])
	var now := play.root.gui_get_focus_owner()
	if now != field and (now is LineEdit or now is TextEdit):
		note("%s takes what is typed" % play.player.name_of(now))
	if ear:
		if not ear.has_heard and is_instance_valid(viewport) and viewport.is_input_handled():
			note("the game took the input")
		ear.free()


# The names of its signals that the game has connected.
func heard_of(object: Object) -> Array:
	if not object:
		return []
	return object.get_signal_list().map(func(one): return str(one.name)).filter(func(one):
		return object.get_signal_connection_list(one).any(func(link): return link.callable.get_object() != play.player))


# Hears what nobody has taken. Godot marks a click on empty ground as handled, because it looks for bodies there.
class Ear extends Node:
	var has_heard := false

	func _unhandled_input(_event: InputEvent) -> void:
		has_heard = true


# Godot gives the mouse to a body of the world only in the next frame of its physics, before anything else moves there. This
# looks right before that and right after it.
class Eye extends Node:
	var proofs: RefCounted
	var before := {}

	func _init() -> void:
		process_mode = Node.PROCESS_MODE_ALWAYS
		process_physics_priority = -4096

	func open() -> void:
		if proofs.has_event:
			before = proofs.states()
		proofs.has_event = false

	func _physics_process(_delta: float) -> void:
		if before:
			proofs.note_states(before)
		before = {}
		# The last one that is told of a frame sees nothing of what the others do then.
		get_tree().physics_frame.disconnect(open)
		get_tree().physics_frame.connect(open)


func watch_bodies() -> void:
	if is_asked and not has_no_mouse and play.root.physics_object_picking:
		has_event = false
		eye = Eye.new()
		eye.proofs = self
		play.root.add_child(eye, false, Node.INTERNAL_MODE_FRONT)
		play.physics_frame.connect(eye.open)


func leave_bodies() -> void:
	if eye:
		eye.free()
	eye = null


func note(what: String) -> void:
	if is_asked:
		did.append(what)
		proven[input_line] = true


# What changed on the screen in the frames after the event. It may be a clock that nobody has seen moving yet.
func note_late(key: String, what: String) -> void:
	if is_asked:
		if did.size() < 3:
			did.append(what)
		if not late.has(input_line):
			late[input_line] = {}
		late[input_line][key] = what


# Asked once all is played, so that it costs the session no time: for each line whose input shows only by what also
# moves while nobody does anything, what that is.
func find_clocks() -> void:
	var unsure := late.keys().filter(func(line): return not proven.has(line))
	if unsure:
		# What the last input set going comes to its end first.
		play.player.changes.is_settling = true
		await play.player.changes.pass_time(IDLE_FRAMES)
		play.player.changes.is_settling = false
		await play.player.changes.pass_time(IDLE_FRAMES)
	play.reply.clocks = []
	for line in unsure:
		if late[line].keys().all(func(key): return play.player.changes.moves_by_itself(key)):
			play.reply.clocks.append({"line": line, "text": late[line].values()[0]})


func tell() -> void:
	if is_asked:
		play.reply.did = did


# What is true?

# O(1) per live Blood node: snapshots `gdblood_state_version` to guard against illegal mutation during `@query` evaluation.
func blood_versions() -> Dictionary:
	var found := {}
	for node in play.root.find_children("*", "", true, false):
		if node is Eye or node is Ear or (play.dvr != null and play.dvr._in_overlay_tree(node)):
			continue
		if ClassDB.class_get_api_type(node.get_class()) == ClassDB.API_EXTENSION:
			var version: Variant = node.get("gdblood_state_version")
			if version is int:
				found[node.get_instance_id()] = version
	return found


# {"is"} or {"error"}. `look "Build it"`, `"Undo" enabled`, or an expression. Never moves the mouse. The names that the game
# itself gives take many questions, which `wait` does not ask in each frame.
func truth(condition: String, asks_game := true) -> Dictionary:
	var words: String = condition.trim_prefix("look ").strip_edges()
	if condition.begins_with("look ") and words != "":
		words = play.player.unquoted(words)
		return {"is": play.player.is_called(words) or (asks_game and play.player.things.is_there(words))}
	var said := named.search(condition)
	if said:
		return truth_of(play.player.unquoted(said.get_string(1)), said.get_string(2), asks_game)
	var guard_query := not pure.is_empty() and without_strings(condition, false).contains("(")
	var before_versions := blood_versions() if guard_query else {}
	var found: Variant = play.evaluate(condition)
	if play.reply.has("error"):
		var error: String = play.reply.error
		play.reply.erase("error")
		return {"error": error + (". This is GDScript: `.size()`" if ".len()" in condition else "")}
	if guard_query:
		var after_versions := blood_versions()
		for id in after_versions:
			if not before_versions.has(id) or before_versions[id] != after_versions[id]:
				var who: String = play.player.name_of(instance_from_id(id)) if is_instance_id_valid(id) else "a Blood node"
				return {"error": "@query evaluation in `%s` mutated Blood state on %s during `expect`/`wait`" % [condition, who], "mutated": true}
		if after_versions.size() != before_versions.size():
			return {"error": "@query evaluation in `%s` freed a Blood node during `expect`/`wait`" % condition, "mutated": true}
	if not found is bool:
		return {"error": "`%s` is %s, and has to be true or false" % [condition, play.show(found)]}
	return {"is": found}


func truth_of(words: String, how: String, asks_game: bool) -> Dictionary:
	var found: Array[Node] = play.player.shown_called(words)
	if how == "gone":
		if play.player.is_called(words):
			return {"is": false}
		var things: RefCounted = play.player.things
		if not asks_game and things.askers():
			return {"is": false}
		var is_there: bool = things.is_there(words)
		return {"error": things.cut_line()} if things.is_cut and not is_there else {"is": not is_there}
	# The words on a button may be Labels of their own.
	var buttons := found.filter(func(node): return node is BaseButton)
	if buttons:
		found.assign(buttons)
	if not found:
		return {"error": "nothing on the screen is called \"%s\"" % words}
	if found.size() > 1:
		return {"error": "%d things are called \"%s\"" % [found.size(), words]}
	if not found[0] is BaseButton:
		return {"error": "%s is no button, so it is neither enabled nor on" % play.player.name_of(found[0])}
	match how:
		"enabled": return {"is": not found[0].disabled}
		"disabled": return {"is": found[0].disabled}
		"on": return {"is": found[0].button_pressed}
	return {"is": not found[0].button_pressed}


# Asked right before the input. A node that is not there yet makes nothing true.
func ask_before() -> void:
	if not is_asked:
		return
	var answers := []
	for condition in expected:
		var is_true := false
		if (is_words(condition) or changer_in(condition) == "") and not play.reply.has("error"):
			var checked := truth(condition)
			if checked.get("mutated", false):
				play.reply.error = checked.error
				return
			is_true = checked.get("is", false)
		play.reply.erase("error")
		answers.append(is_true)
	play.reply.before = answers


func expect(condition: String) -> void:
	var changer := "" if is_words(condition) else changer_in(condition)
	if play.reply.has("error"):
		return
	if changer:
		refuse("expect", changer)
		return
	var found := truth(condition)
	if found.has("error"):
		play.reply.error = found.error
	elif not found.is:
		play.reply.error = "`%s` is not true%s" % [condition, now(condition)]


# The values in it, for an error.
func now(condition: String) -> String:
	var said: PackedStringArray = []
	if "$" in condition:
		said.append(play.parts_of(condition))
	for name in names_in(condition):
		said.append("%s is %s" % [name, play.show(kept[name])])
	if play.perf:
		var perf_metrics: Array = play.perf.names_in(condition)
		if perf_metrics:
			said.append_array(play.perf.diagnostic_for(perf_metrics))
	if condition.begins_with("look "):
		var near: PackedStringArray = play.player.names.with_part(play.player.unquoted(condition.trim_prefix("look ").strip_edges()))
		if near:
			return ". The whole text counts, or its beginning with `..` after it, and on the screen are: %s" % ", ".join(near)
	return ". Now: %s" % ", ".join(said) if said else ""


# In a session of `play run` only an input may change the game, or a later check shows the work of something else.
func forbids(verb: String, text: String) -> bool:
	if not is_asked or not (verb in ["keep", "wait"] or (verb == "get" and input_line != 0)):
		return false
	if verb == "wait" and is_words(text):
		return false
	var changer := changer_in(text.substr(text.find("=") + 1) if verb == "keep" else text)
	if play.reply.has("error"):
		return true
	if changer and verb == "get":
		play.reply.error = "`%s` may change the game, and then the next checks would show that and not what the last input did. Call it before the first input" % changer.get_slice(".", 1)
	elif changer:
		refuse(verb, changer)
	return changer != ""


# The command adds how to write it instead.
func refuse(verb: String, changer: String) -> void:
	play.reply.error = "`%s` only looks, and `%s` may change the game" % [verb, changer.get_slice(".", 1)]
	play.reply.refused = changer


# `look "Go"` or `"Buy" enabled`, which is no expression.
func is_words(condition: String) -> bool:
	return condition.begins_with("look ") or named.search(condition) != null


# The first call in an expression that is not known to only read, such as `Player.hurt`, or "". What cannot be told counts as
# one that changes something. If a value in it cannot be read, `play.reply` has the error.
func changer_in(condition: String) -> String:
	var bare := without_strings(condition, false)
	for i in bare.length():
		if bare[i] != "(" or opens_value(bare, i):
			continue
		var ahead := bare.left(i).strip_edges(false, true)
		var found := name_at_end.search(ahead)
		if not found:
			return ".%s" % condition.left(i + 1)
		var name := found.get_string()
		ahead = ahead.left(found.get_start()).strip_edges(false, true)
		if not ahead.ends_with("."):
			var scene: Node = play.current_scene
			if scene and scene.has_method(name):
				if not only_reads(scene, name):
					return "%s.%s" % [scene.get_class(), name]
			elif not name in FUNCTIONS or not opens_value(bare, found.get_start()):
				return "Godot.%s" % name
			continue
		# The calls in what stands before it come first here, so they only read.
		var end := ahead.length() - 1
		var from := receiver_start(bare, end)
		if from < 0:
			return ".%s" % name
		var words := condition.substr(from, end - from).strip_edges()
		var value: Variant = Engine.get_singleton(words) if Engine.has_singleton(words) else play.evaluate(words)
		if play.reply.has("error"):
			return ""
		if value is Object and is_instance_valid(value):
			if not only_reads(value, name):
				return "%s.%s" % [value.get_class(), name]
		elif value is Callable or value is Signal or ((value is Array or value is Dictionary or typeof(value) >= TYPE_PACKED_BYTE_ARRAY) and not name in LIST_READERS):
			return "%s.%s" % [type_string(typeof(value)), name]
	return ""


# Whether a value begins at this place, and does not go on from what stands before it.
func opens_value(bare: String, at: int) -> bool:
	var ahead := bare.left(at).strip_edges(false, true)
	if not ahead or ahead[-1] in OPENS_VALUE:
		return true
	var word := name_at_end.search(ahead)
	return word != null and word.get_string() in OPENING_WORDS and not ahead.left(word.get_start()).strip_edges(false, true).ends_with(".")


# Where the whole value begins whose method is called: `($Shop)`, `$Shop.items[0]`, `kept`, `$Shop.get_child(0)`. `end` is the
# place of the dot. -1 if that is not certain.
func receiver_start(bare: String, end: int) -> int:
	var at := end
	while true:
		at = bare.left(at).strip_edges(false, true).length()
		if at == 0:
			return -1
		var last := bare[at - 1]
		if last in ")]}":
			at = opening(bare, at - 1)
		elif last == "\"" or last == "'":
			at = bare.rfind(last, at - 2)
			if at > 0 and bare[at - 1] in "$^&":
				at -= 1
		else:
			var word := path_at_end.search(bare.left(at))
			if not word:
				word = name_at_end.search(bare.left(at))
			if not word:
				# A number, such as in `1.5.floor()`.
				return -1
			at = word.get_start()
		if at < 0:
			return -1
		if opens_value(bare, at):
			return at
		# It goes on to the left: `a.b`, `f(..)`, `a[..]`.
		var ahead := bare.left(at).strip_edges(false, true)
		if ahead.ends_with("."):
			at = ahead.length() - 1
		elif not bare[at] in "([":
			return -1
	return -1


func opening(bare: String, at: int) -> int:
	var depth := 0
	while at >= 0:
		depth += 1 if bare[at] in ")]}" else -1 if bare[at] in "([{" else 0
		if depth == 0:
			return at
		at -= 1
	return -1


# The same length, with spaces for what stands in quotes. With `keeps_names` the one in `$"The shop"` stays.
func without_strings(text: String, keeps_names := true) -> String:
	var bare := ""
	var quote := ""
	var is_name := false
	var is_escaped := false
	for i in text.length():
		var c := text[i]
		if not quote:
			if c == "\"" or c == "'":
				quote = c
				is_name = keeps_names and i > 0 and text[i - 1] == "$"
			bare += c
		elif c == quote and not is_escaped:
			quote = ""
			bare += c
		else:
			is_escaped = c == "\\" and not is_escaped
			bare += c if is_name else " "
			continue
		is_escaped = false
	return bare


func only_reads(object: Object, name: String) -> bool:
	if "%s.%s" % [object.get_class(), name] in pure:
		return true
	var script: Script = object.get_script()
	if script and script.get_script_method_list().any(func(one): return one.name == name):
		return false
	for one in ClassDB.class_get_method_list(object.get_class()):
		if one.name == name:
			return one.flags & METHOD_FLAG_CONST != 0
	return false


# What is kept?

# `before = $Shop.stock`
func keep(what: String) -> void:
	var name := what.get_slice("=", 0).strip_edges()
	var value := what.substr(what.find("=") + 1).strip_edges()
	if not "=" in what or not name.is_valid_ascii_identifier() or not value or value.begins_with("="):
		play.reply.error = "write it as: keep before = $Player.score"
		return
	var found: Variant = play.evaluate(value)
	if play.reply.has("error"):
		return
	# The game may go on changing its own.
	kept[name] = found.duplicate(true) if found is Array or found is Dictionary else found
	play.reply.text = "%s is %s" % [name, play.show(kept[name])]


func names_in(text: String) -> Array:
	text = without_strings(text)
	return kept.keys().filter(func(name): return RegEx.create_from_string("(?<![\\w.$/\"])%s(?!\\w)" % name).search(text) != null)


# Where does it start?

func has_load_save() -> bool:
	var nodes := play.root.find_children("*", "", true, false).filter(func(node): return node.has_method("_play_load_save"))
	return nodes.size() == 1


func has_save_state() -> bool:
	var nodes := play.root.find_children("*", "", true, false).filter(func(node): return node.has_method("_play_save_state"))
	return nodes.size() == 1


func try_save_state(path: String) -> Dictionary:
	var nodes := play.root.find_children("*", "", true, false).filter(func(node): return node.has_method("_play_save_state"))
	if nodes.size() != 1:
		return {
			"ok": false,
			"available": false,
			"error": "%s in this scene can save state. Mark the method with `/// @save_state`, or call it `_play_save_state` in GDScript and C#" % ("nothing" if not nodes else "%d nodes" % nodes.size()),
		}
	var answer: Variant = await nodes[0]._play_save_state(path)
	await play.frames(1)
	var remark := ""
	var problem := ""
	if answer is PackedStringArray and answer.size() == 2:
		remark = answer[0]
		problem = answer[1]
	elif answer is Dictionary:
		remark = str(answer.get("remark", ""))
		problem = str(answer.get("problem", ""))
	elif answer is String:
		remark = answer
	if problem:
		return {"ok": false, "available": true, "error": "the game cannot save state: %s" % problem}
	return {"ok": true, "available": true, "remark": remark, "path": path}


func save_state_cmd(path: String) -> void:
	var target := path.strip_edges()
	if target.is_empty():
		play.reply.error = "write it as: save-state PATH"
		return
	var res := await try_save_state(target)
	if not res.get("ok", false):
		play.reply.error = str(res.get("error", "cannot save state"))
	else:
		var remark := str(res.get("remark", ""))
		play.reply.value = {"saved": true, "path": target, "scene": play.dvr._current_scene_path(), "frame": play.frame, "remark": remark}
		play.reply.text = "saved state to %s%s" % [target, (", and the game says: %s" % remark if remark else "")]


func load_save(path: String) -> void:
	var nodes := play.root.find_children("*", "", true, false).filter(func(node): return node.has_method("_play_load_save"))
	if nodes.size() != 1:
		play.reply.error = "%s in this scene can load a save. Mark the method with `/// @load_save`, or call it `_play_load_save` in GDScript and C#" % ("nothing" if not nodes else "%d nodes" % nodes.size())
		return
	var answer: Variant = await nodes[0]._play_load_save(path)
	await play.frames(2)
	var remark := ""
	var problem := ""
	if answer is PackedStringArray and answer.size() == 2:
		remark = answer[0]
		problem = answer[1]
	elif answer is Dictionary:
		remark = str(answer.get("remark", ""))
		problem = str(answer.get("problem", ""))
	elif answer is String:
		remark = answer
	if problem:
		play.reply.error = "the game cannot load the save: %s" % problem
	else:
		play.reply.text = "loaded the save%s" % (", and the game says: %s" % remark if remark else "")
