extends SceneTree
# Runs a game for `gdblood play`: it stands still between commands, and answers on a socket only this user can open.

const IDLE_MS := 15 * 60 * 1000
const READ_MS := 5000            # A command is sent in one piece. Whoever sends half of one must not stop the game for good.
const MAX_ERRORS := 50
const MAX_SIBLINGS := 12
const MAX_ITEMS := 1000

var limit: RefCounted
var watch: RefCounted

var server := UDSServer.new()
var peer: StreamPeerUDS          # Who waits for the running command.
var frame := 0
var drawn := 0                   # The frame that was drawn last.
var left := 0                    # Frames until the running command is done.
var timeline: Array = []         # [frames from now, InputEvent]
var condition := ""
var reply := {}
var errors: Array[Dictionary] = []
var prints: PackedStringArray = []
var lock := Mutex.new()
var catcher: Logger


func keep_message(message: String) -> void:
	lock.lock()
	prints.append(message.strip_edges(false, true))
	lock.unlock()


func keep_error(error: Dictionary) -> void:
	lock.lock()
	var is_known := false
	for old in errors:
		if old.message == error.message and old.file == error.file and old.line == error.line and old.blood == error.blood and old.scripts == error.scripts:
			old.count += 1
			is_known = true
			break
	if not is_known and errors.size() < MAX_ERRORS:
		error.count = 1
		error.frame = frame
		errors.append(error)
	lock.unlock()


func _initialize() -> void:
	limit = load(get_script().resource_path.get_base_dir().path_join("frame_limit.gd")).new()
	catcher = load(get_script().resource_path.get_base_dir().path_join("error_catcher.gd")).new()
	catcher.on_error = keep_error
	catcher.on_message = keep_message
	OS.add_logger(catcher)
	watch = load(get_script().resource_path.get_base_dir().path_join("hang_watch.gd")).new()
	watch.start()
	seed(int(OS.get_environment("GDBLOOD_PLAY_SEED")))
	var scene := OS.get_environment("GDBLOOD_PLAY_SCENE")
	if not scene:
		scene = str(ProjectSettings.get_setting("application/run/main_scene", ""))
	if not scene:
		push_error("this project has no main scene, so name one: play start --scene res://some.tscn")
	elif change_scene_to_file(scene) != OK:
		push_error("cannot open %s" % scene)
	var path := OS.get_environment("GDBLOOD_PLAY_SOCKET")
	if server.listen(path) != OK:
		printerr("gdblood play: cannot listen on ", path)
		quit(3)
	if DisplayServer.get_name() == "headless":
		# A window that is not there has 64 x 64 pixels, and no button would be inside.
		var size := OS.get_environment("GDBLOOD_PLAY_SIZE").split("x")
		root.content_scale_size = Vector2i(int(size[0]), int(size[1]))
		root.content_scale_mode = Window.CONTENT_SCALE_MODE_CANVAS_ITEMS
		root.content_scale_aspect = Window.CONTENT_SCALE_ASPECT_IGNORE
	left = 2                     # The scene exists after one frame, and its containers are laid out after two.


func _process(_delta: float) -> bool:
	watch.beat += 1
	# This comes before everything else in a frame, so what the last frame put off until its end is done by now.
	if RenderingServer.frame_pre_draw.get_connections() or RenderingServer.frame_post_draw.get_connections():
		draw()
	if left > 0:
		if condition:
			var found: Variant = evaluate(condition)
			if reply.has("error") or found:
				reply.frames = reply.asked - left + 1
				left = 0
		left = maxi(left - 1, 0)
	if left == 0:
		if condition:
			if not reply.has("error") and not reply.has("frames"):
				reply.error = "after %d frames `%s` is still not true. Now: %s" % [reply.asked, condition, parts_of(condition)]
			condition = ""
		answer()
		if not serve():
			return true
	limit.wait()
	send_due_input()
	frame += 1
	return false


func _finalize() -> void:
	if peer:
		reply.ended = true
		answer()
	server.stop()
	DirAccess.remove_absolute(OS.get_environment("GDBLOOD_PLAY_SOCKET"))
	OS.remove_logger(catcher)
	watch.stop()


func answer() -> void:
	if not peer:
		return
	lock.lock()
	reply.errors = errors
	reply.printed = prints
	errors = []
	prints = []
	lock.unlock()
	reply.frame = frame
	reply.erase("asked")
	peer.put_data((JSON.stringify(reply) + "\n").to_utf8_buffer())
	peer.disconnect_from_host()
	peer = null
	reply = {}


# Takes commands until one lets the game go on. False ends the game.
func serve() -> bool:
	var since := Time.get_ticks_msec()
	watch.is_resting = true
	while Time.get_ticks_msec() - since < IDLE_MS:
		if not server.is_connection_available():
			OS.delay_msec(50)    # Most of the time nobody asks, and then the game should cost nothing.
			continue
		peer = server.take_connection()
		var text := PackedByteArray()
		var until := Time.get_ticks_msec() + READ_MS
		while peer.get_status() == StreamPeerSocket.STATUS_CONNECTED and (text.is_empty() or text[-1] != 10) and Time.get_ticks_msec() < until:
			peer.poll()
			if peer.get_available_bytes() > 0:
				text.append_array(peer.get_data(peer.get_available_bytes())[1])
			else:
				OS.delay_msec(5)
		var ask: Variant = JSON.parse_string(text.get_string_from_utf8())
		reply = {}
		if ask is Dictionary and ask.get("words") is Array and ask.words:
			watch.beat += 1
			watch.is_resting = false
			run(ask)
		else:
			reply.error = "this is no command: %s" % JSON.stringify(text.get_string_from_utf8().left(200))
		if reply.get("stops", false):
			answer()
			return false
		if left > 0:
			return true
		answer()
		watch.is_resting = true
		since = Time.get_ticks_msec()
	return false


func run(ask: Dictionary) -> void:
	var words: PackedStringArray = ask.words
	var rest := " ".join(words.slice(1))
	var frames := int(ask.get("frames", 0))
	match words[0]:
		"status":
			pass
		"stop":
			reply.stops = true
		"step":
			left = maxi(int(rest) if rest else 1, 1)
		"wait":
			if evaluate(rest):
				reply.frames = 0
			elif not reply.has("error"):
				condition = rest
				left = frames if frames else 600
				reply.asked = left
		"tree":
			var top := find(rest) if rest else root
			if top:
				var lines: PackedStringArray = []
				write_tree(top, 0, frames if frames else 8, lines)
				reply.text = "\n".join(lines)
				reply.value = tree_value(top, frames if frames else 8)
		"get":
			if rest.begins_with("$") or rest.contains("("):
				look_at(rest)
			elif rest.trim_prefix(".").contains(".") and not rest.contains(".."):
				# No name of a node has a dot, so this is `Player.score` without its `$`.
				look_at("$" + rest)
			else:
				var node := find(rest)
				if node:
					reply.text = describe(node)
					reply.value = node_value(node)
		"set":
			assign(rest)
		"press":
			press(rest)
		"click":
			var at := words[1].split(",")
			if at.size() != 2:
				reply.error = "write the place as x,y: click 320,200"
			else:
				click(Vector2(float(at[0]), float(at[1])))
		"action":
			act(words[1] if words.size() > 1 else "", frames if frames else 2)
		"key":
			key(rest, frames if frames else 2)
		"type":
			for letter in rest:
				var event := InputEventKey.new()
				event.unicode = letter.unicode_at(0)
				event.pressed = true
				timeline.append([timeline.size(), event])
			left = timeline.size() + 1
		"shot":
			shoot(words[1] if words.size() > 1 else "")
		_:
			reply.error = "there is no command `%s`" % words[0]


# Input. It arrives as from a real device, at the start of a frame. Places are the game's own, as `tree` shows them; a
# window may be larger or smaller than that.

func send_due_input() -> void:
	for item in timeline.duplicate():
		if item[0] <= 0:
			Input.parse_input_event(item[1])
			timeline.erase(item)
		item[0] -= 1
	Input.flush_buffered_events()


func mouse_button(at: Vector2, is_down: bool, is_in_root := true) -> InputEventMouseButton:
	var event := InputEventMouseButton.new()
	if is_in_root:
		at = root.get_final_transform() * at
	event.position = at
	event.global_position = at
	event.button_index = MOUSE_BUTTON_LEFT
	event.button_mask = MOUSE_BUTTON_MASK_LEFT if is_down else 0
	event.pressed = is_down
	return event


func point_at(at: Vector2) -> void:
	var event := InputEventMouseMotion.new()
	at = root.get_final_transform() * at
	event.position = at
	event.global_position = at
	Input.parse_input_event(event)
	Input.flush_buffered_events()


func click(at: Vector2) -> void:
	point_at(at)
	var hit := root.gui_get_hovered_control()
	reply.text = "clicked %s, on %s" % [at, short_path(hit) + " (%s)" % kind_of(hit) if hit else "no Control"]
	timeline = [[0, mouse_button(at, true)], [1, mouse_button(at, false)]]
	left = 3


func press(wanted: String) -> void:
	var found: Array[Node] = []
	var others: PackedStringArray = []
	for node in root.find_children("*", "BaseButton", true, false):
		var text := str(node.get("text")) if "text" in node else ""
		if text == wanted or node.name == wanted or short_path(node) == wanted or str(node.get_path()) == wanted:
			found.append(node)
		if node.is_visible_in_tree() and others.size() < 20:
			others.append("%s \"%s\"" % [short_path(node), text])
	if found.size() > 1:
		var visible := found.filter(func(n): return n.is_visible_in_tree())
		if visible.size() > 0:
			found.assign(visible)
	if found.is_empty():
		reply.error = "no button is called or says \"%s\". Visible buttons: %s" % [wanted, ", ".join(others) if others else "none"]
		return
	if found.size() > 1:
		reply.error = "%d buttons match \"%s\". Use a path: %s" % [found.size(), wanted, ", ".join(found.map(short_path))]
		return
	var button: BaseButton = found[0]
	if not button.is_visible_in_tree():
		reply.error = "the button %s is hidden" % short_path(button)
		return
	if button.disabled:
		reply.error = "the button %s is disabled" % short_path(button)
		return
	var at := button.get_global_transform_with_canvas() * (button.size / 2)
	var viewport := button.get_viewport()
	# A dialog or a SubViewportContainer is a part of the game's window, and gets the mouse from there.
	var outside := viewport
	while outside != root:
		var holder := outside.get_parent()
		if outside is Window and (outside as Window).is_embedded():
			at = outside.get_final_transform() * at + Vector2((outside as Window).position)
		elif holder is SubViewportContainer:
			at = holder.get_global_transform_with_canvas() * (at * (holder.stretch_shrink if holder.stretch else 1))
		else:
			break
		outside = holder.get_viewport()
	if outside != root:
		# A button only takes a click after the mouse has come to it.
		viewport.notification(Node.NOTIFICATION_VP_MOUSE_ENTER)
		var motion := InputEventMouseMotion.new()
		motion.position = at
		motion.global_position = at
		viewport.push_input(motion, true)
		for down in [true, false]:
			viewport.push_input(mouse_button(at, down, false), true)
		reply.text = "pressed %s, in a viewport of its own" % short_path(button)
		left = 2
		return
	point_at(at)
	var hit := viewport.gui_get_hovered_control()
	if hit != button and not (hit and button.is_ancestor_of(hit)):
		reply.error = "a player cannot click %s: at its middle %s is %s" % [short_path(button), at,
			"%s (%s), which takes the mouse" % [short_path(hit), kind_of(hit)] if hit else "nothing. It is outside the window, below another one, or its mouse_filter ignores the mouse"]
		return
	timeline = [[0, mouse_button(at, true)], [1, mouse_button(at, false)]]
	reply.text = "pressed %s" % short_path(button)
	left = 3


func act(action: String, frames: int) -> void:
	if not InputMap.has_action(action):
		var own := InputMap.get_actions().filter(func(a): return not str(a).begins_with("ui_"))
		reply.error = "the project has no action \"%s\". It has %s, and Godot's ui_accept, ui_left, .." % [action, ", ".join(own) if own else "none of its own"]
		return
	for down in [true, false]:
		var event := InputEventAction.new()
		event.action = action
		event.pressed = down
		event.strength = 1.0 if down else 0.0
		timeline.append([0 if down else frames, event])
	left = frames + 1


func key(wanted: String, frames: int) -> void:
	var code := OS.find_keycode_from_string(wanted)
	if code == KEY_NONE:
		reply.error = "Godot has no key \"%s\". Names are like Space, Left, Escape, A, Ctrl+S" % wanted
		return
	for down in [true, false]:
		var event := InputEventKey.new()
		event.keycode = code & KEY_CODE_MASK
		event.physical_keycode = event.keycode
		event.ctrl_pressed = code & KEY_MASK_CTRL
		event.shift_pressed = code & KEY_MASK_SHIFT
		event.alt_pressed = code & KEY_MASK_ALT
		event.unicode = event.keycode if event.keycode >= 32 and event.keycode < 127 and down else 0
		event.pressed = down
		timeline.append([0 if down else frames, event])
	left = frames + 1


# Nothing is drawn unless somebody looks, or the game waits for it. The time since the last picture is for what moves
# while it is drawn, such as `TIME` in a shader.
func draw() -> void:
	RenderingServer.force_draw(false, float(frame - drawn) / Engine.physics_ticks_per_second)
	drawn = frame


func shoot(path: String) -> void:
	if DisplayServer.get_name() == "headless":
		reply.error = "a game started with --headless draws nothing. Start it without that for pictures"
		return
	draw()
	var image := root.get_texture().get_image()
	var failed := image.save_png(path)
	if failed:
		reply.error = "cannot write %s: %s" % [path, error_string(failed)]
	else:
		reply.text = "%s, %dx%d" % [path, image.get_width(), image.get_height()]
		var own := root.get_visible_rect().size
		if Vector2i(own) != image.get_size():
			reply.text += ". `click` and `tree` count in the game's own %dx%d" % [own.x, own.y]


# Looking

func short_path(node: Node) -> String:
	if current_scene and (node == current_scene or current_scene.is_ancestor_of(node)):
		return str(current_scene.get_path_to(node)) if node != current_scene else str(node.name)
	return str(node.get_path())


# A path from the scene, a full path, or just a name that only one node has.
func find(path: String) -> Node:
	if current_scene:
		if path == str(current_scene.name) or path == ".":
			return current_scene
		var there := current_scene.get_node_or_null(path)
		if there:
			return there
	if path.begins_with("/root") and root.has_node(path):
		return root.get_node(path)
	var same := root.find_children(path.get_file(), "", true, false).filter(func(n): return ("/" + str(n.get_path())).ends_with("/" + path))
	if same.size() == 1:
		return same[0]
	if same.size() > 1:
		reply.error = "%d nodes are called %s: %s" % [same.size(), path, ", ".join(same.slice(0, 8).map(short_path))]
		return null
	var close: Array[String] = []
	for node in root.find_children("*", "", true, false):
		if str(node.name).similarity(path.get_file()) >= 0.5 and close.size() < 5:
			close.append(short_path(node))
	reply.error = "there is no node %s%s" % [path, ". Did you mean %s?" % ", ".join(close) if close else ". `tree` lists them"]
	return null


func kind_of(node: Object) -> String:
	var script: Script = node.get_script()
	if script:
		return "%s, %s" % [node.get_class(), script.resource_path.get_file()]
	return node.get_class()


# Every field of a Blood object, exported or not. Null for anything else.
func fields_of(object: Object) -> Variant:
	var fields: Variant = object.get("gdblood_fields")
	return fields if fields is Dictionary else null


# `is Object` says no to one that was freed, and `== null` says yes.
func is_freed(value: Variant) -> bool:
	return typeof(value) == TYPE_OBJECT and not is_instance_valid(value) and str(value) == "<Freed Object>"


func show(value: Variant, depth := 0) -> String:
	if is_freed(value):
		return "<freed object>"
	if value is Object:
		if value is Node:
			return "<%s %s>" % [value.get_class(), short_path(value) if value.is_inside_tree() else "outside the tree"]
		return "<%s%s>" % [value.get_class(), " " + value.resource_path if value is Resource and value.resource_path else ""]
	if value is Array:
		var items := PackedStringArray()
		for item in value.slice(0, 20):
			items.append(show(item, depth + 1))
		return "[%s%s]" % [", ".join(items), ", .. %d in all" % value.size() if value.size() > 20 else ""]
	if value is Dictionary:
		var items := PackedStringArray()
		for k in value.keys().slice(0, 20):
			items.append("%s: %s" % [k, show(value[k], depth + 1)])
		return "{%s%s}" % [", ".join(items), ", .. %d in all" % value.size() if value.size() > 20 else ""]
	if value is String or value is StringName:
		return JSON.stringify(value.left(200))
	if value is float:
		return str(snappedf(value, 0.0001))
	return str(value).left(300)


func look_at(expression: String) -> void:
	var found: Variant = evaluate(expression)
	reply.text = show(found)
	if not reply.has("error"):
		reply.value = plain(found)
		if calls_game(expression):
			left = 1


# Whether the expression calls a method of an object, which may change the game. Then a frame has to pass, as after
# `set`: a game shows much of what changed only at the end of a frame.
func calls_game(expression: String) -> bool:
	for found in part.search_all(expression):
		var called := method.search(expression, found.get_end())
		if called and called.get_start() == found.get_end() and read_part(found) is Object:
			return true
	for found in function.search_all(expression):
		if current_scene and current_scene.has_method(found.get_string(1)):
			return true
	return false


# The value as JSON can hold it: a vector is {"x": 1, "y": 2}, a node {"node": "Shop/Buy", "class": "Button"}.
func plain(value: Variant) -> Variant:
	if is_freed(value):
		return {"freed": true}
	if value is Object:
		if value is Node:
			return {"node": short_path(value) if value.is_inside_tree() else "", "class": value.get_class()}
		return {"class": value.get_class(), "resource": value.resource_path if value is Resource else ""}
	if value is Dictionary:
		var entries := {}
		for key in value.keys().slice(0, MAX_ITEMS):
			entries[str(key)] = plain(value[key])
		return entries
	if value is Array or typeof(value) >= TYPE_PACKED_BYTE_ARRAY:
		var items := []
		for item in value.slice(0, MAX_ITEMS):
			items.append(plain(item))
		return items
	if value is Vector2 or value is Vector2i:
		return {"x": value.x, "y": value.y}
	if value is Vector3 or value is Vector3i:
		return {"x": value.x, "y": value.y, "z": value.z}
	if value is Rect2 or value is Rect2i:
		return {"position": plain(value.position), "size": plain(value.size)}
	if value is Color:
		return {"r": value.r, "g": value.g, "b": value.b, "a": value.a}
	if value == null or value is bool or value is int or value is String or (value is float and is_finite(value)):
		return value
	return str(value)


func tree_value(node: Node, deepest: int) -> Dictionary:
	var entry := {"name": str(node.name), "class": node.get_class()}
	if "text" in node and str(node.text):
		entry.text = str(node.text)
	if node is CanvasItem or node is Node3D:
		entry.visible = node.is_visible_in_tree()
	if node is BaseButton:
		entry.disabled = node.disabled
	if node is Control:
		entry.position = plain(node.global_position)
		entry.size = plain(node.size)
	elif node is Node2D or node is Node3D:
		entry.position = plain(node.position)
	var fields: Variant = fields_of(node)
	if fields is Dictionary:
		entry.fields = plain(fields)
	if deepest > 0 and node.get_child_count() > 0:
		entry.children = node.get_children().slice(0, MAX_ITEMS).map(tree_value.bind(deepest - 1))
	return entry


func node_value(node: Node) -> Dictionary:
	var entry := tree_value(node, 0)
	entry.path = short_path(node)
	entry.properties = {}
	for property in node.get_property_list():
		var is_own: bool = property.usage & PROPERTY_USAGE_SCRIPT_VARIABLE
		if property.name != "script" and (is_own or property.usage & PROPERTY_USAGE_STORAGE):
			var value: Variant = node.get(property.name)
			if is_own or value != ClassDB.class_get_property_default_value(node.get_class(), property.name):
				entry.properties[property.name] = plain(value)
	return entry


func write_tree(node: Node, depth: int, deepest: int, lines: PackedStringArray) -> void:
	var line := "  ".repeat(depth) + "%s (%s)" % [node.name, kind_of(node)]
	if "text" in node and str(node.text):
		line += " " + show(node.text)
	if (node is CanvasItem or node is Node3D) and not node.visible:
		line += " HIDDEN"
	if node is BaseButton and node.disabled:
		line += " DISABLED"
	if node is Node2D or node is Node3D:
		line += " at %s" % node.position
	elif node is Control:
		line += " at %s size %s" % [node.global_position, node.size]
	if node.is_queued_for_deletion():
		line += " FREED THIS FRAME"
	lines.append(line)
	if depth >= deepest and node.get_child_count() > 0:
		lines.append("  ".repeat(depth + 1) + ".. %d children" % node.get_child_count())
		return
	for i in mini(node.get_child_count(), MAX_SIBLINGS):
		write_tree(node.get_child(i), depth + 1, deepest, lines)
	if node.get_child_count() > MAX_SIBLINGS:
		lines.append("  ".repeat(depth + 1) + ".. %d more" % (node.get_child_count() - MAX_SIBLINGS))


func describe(node: Node) -> String:
	var lines := PackedStringArray(["%s (%s)" % [node.get_path(), kind_of(node)]])
	var fields: Variant = fields_of(node)
	if fields is Dictionary:
		for name in fields:
			lines.append("  .%s = %s" % [name, show(fields[name])])
	for property in node.get_property_list():
		if property.name in ["script", "name", "owner"] or (fields is Dictionary and fields.has(property.name)):
			continue
		var is_own: bool = property.usage & PROPERTY_USAGE_SCRIPT_VARIABLE
		if not is_own and not (property.usage & PROPERTY_USAGE_STORAGE):
			continue
		var value: Variant = node.get(property.name)
		if is_own or value != ClassDB.class_get_property_default_value(node.get_class(), property.name):
			lines.append("  %s = %s" % [property.name, show(value)])
	var groups := node.get_groups().filter(func(g): return not str(g).begins_with("_"))
	if groups:
		lines.append("  groups: %s" % ", ".join(groups))
	for described in node.get_signal_list():
		for link in node.get_signal_connection_list(described.name):
			var to: Object = link.callable.get_object()
			if to is Node and to.is_inside_tree() and not str(link.callable.get_method()).contains("::"):
				lines.append("  signal %s -> %s.%s" % [described.name, short_path(to), link.callable.get_method()])
	return "\n".join(lines)


func assign(rest: String) -> void:
	var parts := rest.split("=", true, 1)
	var target := parts[0].strip_edges().trim_prefix("$")
	var dot := target.rfind(".")
	if parts.size() < 2 or dot < 0:
		reply.error = "write it as: set Player.position = Vector2(10, 20)"
		return
	var node := find(target.left(dot))
	if not node:
		return
	var name := target.substr(dot + 1)
	if not name in node:
		reply.error = "%s has no property `%s` that can be set%s" % [short_path(node), name,
			". It is a field of the Blood struct; only exported ones can be set from outside" if fields_of(node) is Dictionary and fields_of(node).has(name) else ""]
		return
	var value: Variant = evaluate(parts[1].strip_edges())
	if reply.has("error"):
		return
	node.set(name, value)
	reply.text = "%s = %s" % [target, show(node.get(name))]
	left = 1


# Expressions: GDScript's operators and functions, and `$Player.health`, which also reads fields of Blood objects.

var part := RegEx.create_from_string("\\$(?:\"([^\"]+)\"|([A-Za-z0-9_%@/]+))((?:\\.[A-Za-z_]\\w*(?!\\w*\\())*)")


var method := RegEx.create_from_string("\\s*\\.\\s*\\w+\\s*\\(")
var function := RegEx.create_from_string("(?<![.\\w])([A-Za-z_]\\w*)\\s*\\(")


func read_part(found: RegExMatch) -> Variant:
	var node := find(found.get_string(1) + found.get_string(2))
	if not node:
		return null
	var value: Variant = node
	var where := short_path(node)
	for name in found.get_string(3).split(".", false):
		if value is Object:
			var fields: Variant = fields_of(value)
			if fields is Dictionary and fields.has(name):
				value = fields[name]
			elif name in value:
				value = value.get(name)
			else:
				reply.error = "%s has no `%s`%s" % [where, name, ". Its fields: %s" % ", ".join(fields.keys()) if fields is Dictionary else ""]
				return null
		elif value is Dictionary:
			value = value.get(name)
		else:
			value = value[name] if value != null else null
		where += "." + name
	return value


func evaluate(text: String) -> Variant:
	var names := PackedStringArray()
	var values := []
	var code := ""
	var from := 0
	for found in part.search_all(text):
		code += text.substr(from, found.get_start() - from) + "v%d" % names.size()
		from = found.get_end()
		names.append("v%d" % names.size())
		values.append(read_part(found))
		if reply.has("error"):
			return null
	code += text.substr(from)
	# `Expression` knows Godot's functions, and none of its singletons.
	for name in Engine.get_singleton_list():
		if code.contains(name + "."):
			names.append(name)
			values.append(Engine.get_singleton(name))
	var expression := Expression.new()
	if expression.parse(code, names) != OK:
		reply.error = "cannot read `%s`: %s" % [text, expression.get_error_text().strip_edges()]
		return null
	var result: Variant = expression.execute(values, current_scene, false)
	if expression.has_execute_failed():
		reply.error = "`%s` failed: %s" % [text, expression.get_error_text().strip_edges()]
		if from == 0:
			reply.error += ". A node needs a $ before its name: $Player.score"
		return null
	return result


func parts_of(text: String) -> String:
	var said := PackedStringArray()
	for found in part.search_all(text):
		said.append("%s is %s" % [found.get_string(), show(read_part(found))])
	return ", ".join(said) if said else "nothing with a $ in it"
