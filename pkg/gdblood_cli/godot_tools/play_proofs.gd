extends RefCounted
# A project may make every warning an error, and that would count for this script too.
@warning_ignore_start("untyped_declaration", "inferred_declaration", "unsafe_property_access", "unsafe_method_access")
@warning_ignore_start("unsafe_cast", "unsafe_call_argument", "return_value_discarded", "missing_await", "integer_division")
@warning_ignore_start("narrowing_conversion", "unused_parameter", "unused_signal", "unused_variable", "standalone_ternary")
@warning_ignore_start("shadowed_variable", "shadowed_variable_base_class", "shadowed_global_identifier")
@warning_ignore_start("int_as_enum_without_cast", "int_as_enum_without_match", "incompatible_ternary")
# What a session in a file proves: values that are kept, whether an input did anything, and what was true before it.

var play: SceneTree
# Longer than a second, so that a clock with seconds moves in it.
const IDLE_FRAMES := 90

var kept := {}
var input_line := 0              # Of the last input in the file.
var proven := {}                 # Lines of inputs that surely did something.
var late := {}                   # For other lines, what changed after the input.
var is_asked := false            # Only `play run` asks what an input did. It costs a look at every Blood object.
var did: PackedStringArray = []
var has_no_mouse := false         # The last input was one of the keyboard.
var expected: Array = []         # What the lines after this input expect.
var pure: Array = []             # `Main.total` for each function in Blood that can only read.
var named := RegEx.create_from_string("^(\"[^\"]+\"|'[^']+')\\s+(enabled|disabled|on|off|gone)$")


func begin(ask: Dictionary) -> void:
	is_asked = ask.get("proves", false)
	if ask.words[0] in ["key", "type", "action", "press", "click", "drag", "wheel", "hover", "hold", "release"]:
		has_no_mouse = ask.words[0] in ["key", "type", "action"]
	expected = ask.get("expects", [])
	pure = ask.get("pure", pure)
	input_line = int(ask.get("line", 0))
	did = []


# Did it do anything?

# The state of every Blood object in the tree, as one number each.
func states() -> Dictionary:
	var found := {}
	for node in play.root.find_children("*", "", true, false):
		if ClassDB.class_get_api_type(node.get_class()) == ClassDB.API_EXTENSION:
			var fields: Variant = node.get("gdblood_fields")
			if fields is Dictionary:
				found[node.get_instance_id()] = hash(fields)
	return found


# Gives the game an event, which handles it before this returns. So only what the event itself did is seen, and no clock.
func around(give: Callable, viewport: Viewport, hit: Control) -> void:
	if not is_asked:
		give.call()
		return
	var before := states()
	var field := play.root.gui_get_focus_owner()
	var ear: Node = null
	if is_instance_valid(viewport) and not is_instance_valid(hit):
		ear = Ear.new()
		ear.process_mode = Node.PROCESS_MODE_ALWAYS
		# First in the tree is asked last. The game does not find it among the children.
		viewport.add_child(ear, false, Node.INTERNAL_MODE_FRONT)
	give.call()
	var after := states()
	for id in after:
		if before.has(id) and before[id] != after[id] and is_instance_id_valid(id):
			note("the state of %s changed" % play.player.name_of(instance_from_id(id)))
	var now := play.root.gui_get_focus_owner()
	if now != field and (now is LineEdit or now is TextEdit):
		note("%s takes what is typed" % play.player.name_of(now))
	if ear:
		if not ear.has_heard and is_instance_valid(viewport) and viewport.is_input_handled():
			note("the game took the input")
		ear.free()
	elif is_instance_valid(viewport) and viewport.is_input_handled() and is_instance_valid(hit) and takes(hit):
		note("%s took the input" % play.player.name_of(hit))


# Hears what nobody has taken. Godot marks a click on empty ground as handled, because it looks for bodies there.
class Ear extends Node:
	var has_heard := false

	func _unhandled_input(_event: InputEvent) -> void:
		has_heard = true


# A body of the world that is told of clicks. Godot does that only in the next frame of its physics.
func note_body(at: Vector2) -> void:
	if not is_asked:
		return
	var body: Object = play.player.body_at(at)
	if not body:
		var world: World2D = play.root.find_world_2d()
		var point := PhysicsPointQueryParameters2D.new()
		point.position = play.root.get_canvas_transform().affine_inverse() * at
		point.collide_with_areas = true
		for found in world.direct_space_state.intersect_point(point):
			if found.collider.input_pickable:
				body = found.collider
				break
	if body is CollisionObject2D or body is CollisionObject3D:
		if body.get_signal_connection_list("input_event") or (body.get_script() and body.has_method("_input_event")):
			note("%s was told of the click" % play.player.name_of(body))


# Godot marks a click on any panel as handled. An object in Blood shows by its state whether it did something with it.
func takes(hit: Control) -> bool:
	if ClassDB.class_get_api_type(hit.get_class()) == ClassDB.API_EXTENSION and not hit.get_script():
		return not hit.get_signal_connection_list("gui_input").is_empty()
	return play.player.listens(hit)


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
		await play.player.changes.pass_time(IDLE_FRAMES)
	play.reply.clocks = []
	for line in unsure:
		if late[line].keys().all(func(key): return play.player.changes.times_alone(key) > 0):
			play.reply.clocks.append({"line": line, "text": late[line].values()[0]})


func tell() -> void:
	if is_asked:
		play.reply.did = did


# What is true?

# {"is"} or {"error"}. `look "Build it"`, `"Undo" enabled`, or an expression. Never moves the mouse. The names that the game
# itself gives take many questions, which `wait` does not ask in each frame.
func truth(condition: String, asks_game := true) -> Dictionary:
	var words: String = condition.trim_prefix("look ").strip_edges()
	if condition.begins_with("look ") and words != "":
		words = play.player.unquoted(words)
		return {"is": play.player.is_called(words) or (asks_game and play.player.things.is_there(words))}
	var said := named.search(condition)
	if said:
		return truth_of(play.player.unquoted(said.get_string(1)), said.get_string(2))
	var found: Variant = play.evaluate(condition)
	if play.reply.has("error"):
		var error: String = play.reply.error
		play.reply.erase("error")
		return {"error": error + (". This is GDScript: `.size()`" if ".len()" in condition else "")}
	if not found is bool:
		return {"error": "`%s` is %s, and has to be true or false" % [condition, play.show(found)]}
	return {"is": found}


func truth_of(words: String, how: String) -> Dictionary:
	var found: Array[Node] = play.player.shown_called(words)
	if how == "gone":
		return {"is": found.is_empty()}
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
		answers.append(changer_in(condition) == "" and truth(condition).get("is", false))
	play.reply.before = answers


func expect(condition: String) -> void:
	var changer := changer_in(condition)
	if changer:
		play.reply.error = "`expect` only looks, and `%s` may change the game" % changer.get_slice(".", 1)
		play.reply.refused = changer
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
	if condition.begins_with("look "):
		var near: PackedStringArray = play.player.names.with_part(play.player.unquoted(condition.trim_prefix("look ").strip_edges()))
		if near:
			return ". The whole text counts, or its beginning with `..` after it, and on the screen are: %s" % ", ".join(near)
	return ". Now: %s" % ", ".join(said) if said else ""


# The first call in it that might change something, such as `Player.hurt`, or "".
func changer_in(condition: String) -> String:
	for found in play.part.search_all(condition):
		var called: RegExMatch = play.method.search(condition, found.get_end())
		if called and called.get_start() == found.get_end():
			var object: Variant = play.read_part(found)
			play.reply.erase("error")
			var name := called.get_string().trim_prefix(".").get_slice("(", 0).strip_edges()
			if object is Object and not only_reads(object, name):
				return "%s.%s" % [object.get_class(), name]
	for found in play.function.search_all(condition):
		var name: String = found.get_string(1)
		if play.current_scene and play.current_scene.has_method(name) and not only_reads(play.current_scene, name):
			return "%s.%s" % [play.current_scene.get_class(), name]
	return ""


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
	return kept.keys().filter(func(name): return RegEx.create_from_string("(?<![\\w.$/\"])%s(?!\\w)" % name).search(text) != null)


# Where does it start?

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
