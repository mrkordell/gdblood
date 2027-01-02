extends SceneTree
# A project may make every warning an error, and that would count for this script too.
@warning_ignore_start("untyped_declaration", "inferred_declaration", "unsafe_property_access", "unsafe_method_access")
@warning_ignore_start("unsafe_cast", "unsafe_call_argument", "return_value_discarded", "missing_await", "integer_division")
@warning_ignore_start("narrowing_conversion", "unused_parameter", "unused_signal", "unused_variable", "standalone_ternary")
@warning_ignore_start("shadowed_variable", "shadowed_variable_base_class", "shadowed_global_identifier")
@warning_ignore_start("int_as_enum_without_cast", "int_as_enum_without_match", "incompatible_ternary")
@warning_ignore_start("redundant_await", "unused_private_class_variable", "confusable_local_declaration", "confusable_local_usage")
# Runs a game for `gdblood play`: it stands still between commands, and answers on loopback TCP authenticated with a per-session token.

const IDLE_MS := 15 * 60 * 1000
const READ_MS := 5000            # A command is sent in one piece. Whoever sends half of one must not stop the game for good.
const MAX_REQUEST_BYTES := 2 * 1024 * 1024
const MAX_ERRORS := 50
const MAX_SIBLINGS := 12
const MAX_CHILDREN := 200        # Of the node that `tree` was asked for.
const MAX_ITEMS := 1000
const MAX_COMMAND_HISTORY := 256
const INPUT_HISTORY_VERBS := {
	"press": true,
	"click": true,
	"click-world": true,
	"drag": true,
	"drag-world": true,
	"wheel": true,
	"scroll": true,
	"hover": true,
	"hover-world": true,
	"hold": true,
	"release": true,
	"mouse-delta": true,
	"key": true,
	"type": true,
	"action": true,
	"set": true,
	"call": true,
}
const NON_HISTORY_VERBS := {
	"status": true,
	"stop": true,
	"log": true,
	"look": true,
	"tree": true,
	"get": true,
	"state": true,
	"diff": true,
	"trace": true,
	"shot": true,
	"filmstrip": true,
	"diff-shot": true,
	"zoom": true,
	"audit": true,
	"ui-audit": true,
	"scene-audit": true,
	"places": true,
	"say": true,
	"pin": true,
	"pins": true,
	"record": true,
	"record-stop": true,
	"load": true,
	"save-state": true,
	"clocks": true,
	"keep": true,
	"expect": true,
}

signal passed                    # At the start of each frame while a command runs.

var limit: RefCounted
var watch: RefCounted

var server := TCPServer.new()
var peer: StreamPeerTCP          # Who waits for the running command.
var session_token := ""          # Per-session secret token written into the endpoint file.
var frame := 0
var drawn := 0                   # The frame that was drawn last.
var work_us := 0                 # What the last frame took, without the pause that keeps the game slow.
var began_us := 0
var is_busy := true              # A command runs, or the game starts.
var player: RefCounted
var handles: RefCounted
var proofs: RefCounted
var places: RefCounted
var audit: RefCounted
var dvr: RefCounted
var pins: RefCounted
var turn: RefCounted
var perf: RefCounted
var overlays: RefCounted
var reply := {}
var errors: Array[Dictionary] = []
var recent_errors: Array[Dictionary] = []
var prints: PackedStringArray = []
var lock := Mutex.new()
var catcher: Logger
var is_peeking := false          # `play run` reads the variables of scripts, and what their getters say is no fault of the game.
# Lightweight history of succeeded mutating/playback commands, independent of `dvr_ring`
# so F9 pins and `play reload --replay` work even under `--quiet` and `--ui-only`.
var command_history: Array[String] = []
# Pre-last-input snapshots so `play pins --to-test` distinguishes changed (`expect`) from unchanged (`expect still`) fields.
var last_input_ui_before := {}
var last_input_state_before := {}
var renderer_method := ""
var renderer_driver := ""
var renderer_adapter := ""
var requested_renderer := ""
var renderer_strict := false
var renderer_mismatch := false
var allowed_error_substrings: PackedStringArray = PackedStringArray()


static func _load_allowed_error_substrings() -> PackedStringArray:
	var out := PackedStringArray()
	var json_raw := OS.get_environment("GDBLOOD_PLAY_ALLOW_ERRORS_JSON").strip_edges()
	if not json_raw.is_empty():
		var parsed: Variant = JSON.parse_string(json_raw)
		if parsed is Array:
			for item in parsed:
				var s := str(item)
				if not s.strip_edges().is_empty() and not out.has(s):
					out.append(s)
	var env_raw := OS.get_environment("GDBLOOD_PLAY_ALLOW_ERROR")
	if not env_raw.is_empty():
		for line in env_raw.split("\n"):
			for part in line.split(";;"):
				var trimmed := part.strip_edges()
				if not trimmed.is_empty() and not out.has(trimmed):
					out.append(trimmed)
	return out


func _is_harmless_wayland_error(error: Dictionary) -> bool:
	if str(error.get("kind", "")) != "error":
		return false
	if not DisplayServer.get_name().to_lower().contains("wayland"):
		return false
	var msg := str(error.get("message", ""))
	if not msg.contains("Parameter \"ss\" is null"):
		return false
	var fn_name := str(error.get("function", "")).to_lower()
	var file_path := str(error.get("file", "")).to_lower()
	return fn_name.contains("mouse_set_mode") or file_path.contains("wayland") or Input.get_mouse_mode() == Input.MOUSE_MODE_CAPTURED


func _allowed_error_tag(error: Dictionary) -> String:
	var kind := str(error.get("kind", "error"))
	if kind == "warning" or kind == "note":
		return ""
	if _is_harmless_wayland_error(error):
		return "allowed on Wayland"
	var msg := str(error.get("message", ""))
	for sub in allowed_error_substrings:
		if not sub.is_empty() and msg.contains(sub):
			return "allowed"
	return ""


func keep_message(message: String) -> void:
	lock.lock()
	prints.append(message.strip_edges(false, true))
	lock.unlock()


func keep_error(error: Dictionary) -> void:
	if is_peeking and OS.get_thread_caller_id() == OS.get_main_thread_id():
		return
	var allow_tag := _allowed_error_tag(error)
	if not allow_tag.is_empty():
		error = error.duplicate()
		error.kind = "note"
		var msg := str(error.get("message", "")).strip_edges()
		if not msg.ends_with("(%s)" % allow_tag):
			error.message = "%s (%s)" % [msg, allow_tag]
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
	var is_recent := false
	for old in recent_errors:
		if old.message == error.message and old.file == error.file and old.line == error.line and old.blood == error.blood and old.scripts == error.scripts:
			old.count += 1
			old.frame = frame
			is_recent = true
			break
	if not is_recent:
		var copy: Dictionary = error.duplicate()
		copy.count = 1
		copy.frame = frame
		if recent_errors.size() >= MAX_ERRORS:
			recent_errors.pop_front()
		recent_errors.append(copy)
	lock.unlock()
	if turn:
		turn.record_error(error)


func _initialize() -> void:
	allowed_error_substrings = _load_allowed_error_substrings()
	limit = load(get_script().resource_path.get_base_dir().path_join("frame_limit.gd")).new()
	catcher = load(get_script().resource_path.get_base_dir().path_join("error_catcher.gd")).new()
	catcher.on_error = keep_error
	catcher.on_message = keep_message
	OS.add_logger(catcher)
	watch = load(get_script().resource_path.get_base_dir().path_join("hang_watch.gd")).new()
	watch.start()
	handles = load(get_script().resource_path.get_base_dir().path_join("play_handles.gd")).new()
	handles.play = self
	player = load(get_script().resource_path.get_base_dir().path_join("play_input.gd")).new()
	player.play = self
	player.changes = load(get_script().resource_path.get_base_dir().path_join("play_changes.gd")).new()
	player.changes.play = self
	player.names = load(get_script().resource_path.get_base_dir().path_join("play_names.gd")).new()
	player.things = load(get_script().resource_path.get_base_dir().path_join("play_things.gd")).new()
	player.names.play = self
	proofs = load(get_script().resource_path.get_base_dir().path_join("play_proofs.gd")).new()
	proofs.play = self
	player.things.play = self
	places = load(get_script().resource_path.get_base_dir().path_join("play_places.gd")).new()
	places.play = self
	audit = load(get_script().resource_path.get_base_dir().path_join("play_audit.gd")).new()
	audit.play = self
	dvr = load(get_script().resource_path.get_base_dir().path_join("play_dvr.gd")).new()
	dvr.play = self
	pins = load(get_script().resource_path.get_base_dir().path_join("play_pins.gd")).new()
	pins.play = self
	root.window_input.connect(pins.on_window_input)
	turn = load(get_script().resource_path.get_base_dir().path_join("play_turn.gd")).new()
	turn.play = self
	perf = load(get_script().resource_path.get_base_dir().path_join("play_perf.gd")).new()
	perf.play = self
	overlays = load(get_script().resource_path.get_base_dir().path_join("play_overlays.gd")).new()
	overlays.play = self
	# A dialog in a window of its own would be in no picture, and out of reach.
	root.gui_embed_subwindows = true
	seed(int(OS.get_environment("GDBLOOD_PLAY_SEED")))
	var scene := OS.get_environment("GDBLOOD_PLAY_SCENE")
	if not scene:
		scene = str(ProjectSettings.get_setting("application/run/main_scene", ""))
	# `check` names scenes from the workspace's folder: `godot/main.tscn`.
	var folder := ProjectSettings.globalize_path("res://").trim_suffix("/").get_file() + "/"
	if scene.begins_with(folder) and not ResourceLoader.exists(scene):
		scene = scene.trim_prefix(folder)
	if not scene:
		push_error("this project has no main scene, so name one: play start --scene res://some.tscn")
	elif change_scene_to_file(scene) != OK:
		push_error("cannot open %s" % scene)
	var path := OS.get_environment("GDBLOOD_PLAY_SOCKET")
	session_token = OS.get_environment("GDBLOOD_PLAY_TOKEN")
	if session_token.is_empty():
		session_token = Crypto.new().generate_random_bytes(16).hex_encode()
	if session_token.is_empty():
		printerr("gdblood play: cannot generate session token")
		quit(3)
		return
	# Listen on loopback TCP (ephemeral port), then atomically publish the endpoint + token under `path`.
	if server.listen(0, "127.0.0.1") != OK:
		printerr("gdblood play: cannot listen on 127.0.0.1")
		quit(3)
		return
	var endpoint_file := FileAccess.open(path + ".new", FileAccess.WRITE)
	if endpoint_file == null:
		printerr("gdblood play: cannot write ", path)
		quit(3)
		return
	endpoint_file.store_string(JSON.stringify({"host": "127.0.0.1", "port": server.get_local_port(), "token": session_token}) + "\n")
	endpoint_file.close()
	if DirAccess.rename_absolute(path + ".new", path) != OK:
		printerr("gdblood play: cannot publish ", path)
		quit(3)
		return
	if DisplayServer.get_name() == "headless":
		# A window that is not there has 64 x 64 pixels, and no button would be inside.
		var size := OS.get_environment("GDBLOOD_PLAY_SIZE").split("x")
		root.content_scale_size = Vector2i(int(size[0]), int(size[1]))
		root.content_scale_mode = Window.CONTENT_SCALE_MODE_CANVAS_ITEMS
		root.content_scale_aspect = Window.CONTENT_SCALE_ASPECT_IGNORE
		renderer_method = "dummy"
		renderer_driver = "dummy"
		renderer_adapter = ""
		requested_renderer = OS.get_environment("GDBLOOD_PLAY_REQUESTED_RENDERER").strip_edges()
		if requested_renderer.is_empty():
			requested_renderer = "dummy"
		renderer_strict = false
		renderer_mismatch = false
	else:
		renderer_method = str(RenderingServer.get_current_rendering_method())
		renderer_driver = str(RenderingServer.get_current_rendering_driver_name())
		renderer_adapter = str(RenderingServer.get_video_adapter_name())
		requested_renderer = OS.get_environment("GDBLOOD_PLAY_REQUESTED_RENDERER").strip_edges()
		if requested_renderer.is_empty():
			requested_renderer = renderer_method
		renderer_strict = OS.get_environment("GDBLOOD_PLAY_RENDERER_STRICT").strip_edges() == "1"
		renderer_mismatch = (not requested_renderer.is_empty()) and (renderer_method != requested_renderer)
	# The scene exists after one frame, and its containers are laid out after two.
	await frames(2)
	if OS.get_environment("GDBLOOD_PLAY_QUIET") != "1" and OS.get_environment("GDBLOOD_PLAY_UI_ONLY") != "1":
		dvr.init_baseline()
	if perf:
		perf.ready = true
	is_busy = false


# Lets the game go on. The caller is at the start of a frame again after it.
func frames(count: int) -> void:
	for _i in count:
		await passed


func _process(_delta: float) -> bool:
	watch.beat += 1
	work_us = Time.get_ticks_usec() - began_us if began_us > 0 else 0
	if began_us > 0 and perf:
		perf.record_frame(frame, work_us)
	# This comes before everything else in a frame, so what the last frame put off until its end is done by now.
	if RenderingServer.frame_pre_draw.get_connections() or RenderingServer.frame_post_draw.get_connections():
		draw()
	if is_busy:
		passed.emit()
		if is_busy and not passed.get_connections():
			reply.error = "`play` itself has a mistake, and gave up on this command. `gdblood play log` has the error"
			player.release_all()
			is_busy = false
	if not is_busy:
		answer()
		if not serve():
			return true
	limit.wait()
	frame += 1
	began_us = Time.get_ticks_usec()
	return false


func _finalize() -> void:
	if pins != null and root != null and is_instance_valid(root) and root.window_input.is_connected(pins.on_window_input):
		root.window_input.disconnect(pins.on_window_input)
	if pins != null:
		pins._clear_pin_ui()
	if overlays != null:
		overlays.cleanup()
	if dvr != null:
		dvr._clear_overlay()
	if peer:
		reply.ended = true
		answer()
	server.stop()
	var socket := OS.get_environment("GDBLOOD_PLAY_SOCKET")
	if socket.is_absolute_path() and socket.get_file() == "play":
		DirAccess.remove_absolute(socket)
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
	var data := (JSON.stringify(reply) + "\n").to_utf8_buffer()
	var sent := 0
	var write_until := Time.get_ticks_msec() + READ_MS
	while sent < data.size() and Time.get_ticks_msec() < write_until:
		peer.poll()
		if peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
			break
		var chunk_end := mini(sent + 65536, data.size())
		var res := peer.put_partial_data(data.slice(sent, chunk_end))
		if res[0] != OK:
			break
		if res[1] > 0:
			sent += res[1]
		else:
			OS.delay_msec(5)
	peer.poll()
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
		peer.set_no_delay(true)
		peer.poll()
		var text := PackedByteArray()
		var too_large := false
		var until := Time.get_ticks_msec() + READ_MS
		while peer.get_status() == StreamPeerTCP.STATUS_CONNECTED and text.find(10) < 0 and Time.get_ticks_msec() < until:
			var avail := peer.get_available_bytes()
			if avail > 0:
				if text.size() + avail > MAX_REQUEST_BYTES:
					too_large = true
					break
				var got := peer.get_data(avail)
				if got[0] != OK:
					break
				text.append_array(got[1])
			else:
				OS.delay_msec(5)
			peer.poll()
		reply = {}
		if too_large:
			reply.error = "request exceeds maximum size"
		else:
			var nl := text.find(10)
			var line_bytes := text.slice(0, nl) if nl >= 0 else text
			var ask: Variant = JSON.parse_string(line_bytes.get_string_from_utf8())
			if ask is Dictionary and ask.get("words") is Array and ask.words:
				if session_token.is_empty() or str(ask.get("token", "")) != session_token:
					reply.error = "unauthorized play command"
				else:
					watch.beat += 1
					watch.is_resting = false
					start_command(ask)
			else:
				reply.error = "this is no command: %s" % JSON.stringify(line_bytes.get_string_from_utf8().left(200))
		if reply.get("stops", false):
			answer()
			return false
		if is_busy:
			return true
		answer()
		watch.is_resting = true
		since = Time.get_ticks_msec()
	return false


func start_command(ask: Dictionary) -> void:
	is_busy = true
	var dvr_before := frame
	if perf:
		perf.begin_command(" ".join(ask.words))
	proofs.begin(ask)
	_capture_before_input(ask)
	turn.begin_turn(ask)
	await run(ask)
	_record_command_history(ask)
	if perf:
		perf.end_command(frame)
	turn.end_turn(ask)
	dvr.after_command(ask, dvr_before)
	proofs.tell()
	player.release_all()
	# Also after a command that failed: a button that goes up may build something, and only a player decides that.
	if player.kept:
		reply.held = player.held_line()
	is_busy = false


func _record_command_history(ask: Dictionary) -> void:
	if reply.has("error") or reply.get("stops", false):
		return
	var words: PackedStringArray = ask.get("words", PackedStringArray())
	if words.is_empty():
		return
	var verb := words[0]
	if NON_HISTORY_VERBS.has(verb):
		return
	var cmd_text := " ".join(words)
	var frames_opt := int(ask.get("frames", 0))
	if frames_opt > 0:
		cmd_text += " --frames %d" % frames_opt
	command_history.append(cmd_text)
	if command_history.size() > MAX_COMMAND_HISTORY:
		command_history.pop_front()


func _capture_before_input(ask: Dictionary) -> void:
	var words: PackedStringArray = ask.get("words", PackedStringArray())
	if words.is_empty():
		return
	if not INPUT_HISTORY_VERBS.has(words[0]):
		return
	if bool(ask.get("quiet", false)) or OS.get_environment("GDBLOOD_PLAY_QUIET") == "1":
		last_input_ui_before = {}
		last_input_state_before = {}
		return
	var ui_snap := {}
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		if node.name == "_GdBloodPlayOverlay":
			continue
		if node is CanvasItem or node is Node3D:
			var key := short_path(node)
			if not ui_snap.has(key):
				ui_snap[key] = {
					"text": player.names.words(node) if player != null and player.names != null else "",
					"visible": node.is_visible_in_tree(),
				}
		var children := node.get_children()
		for i in range(children.size() - 1, -1, -1):
			stack.append(children[i])
	last_input_ui_before = ui_snap
	var is_ui_only := bool(ask.get("ui_only", false)) or OS.get_environment("GDBLOOD_PLAY_UI_ONLY") == "1"
	if not is_ui_only and dvr != null:
		last_input_state_before = dvr.capture_compact_snapshot(25000).get("nodes", {})
	else:
		last_input_state_before = {}


func run(ask: Dictionary) -> void:
	var words: PackedStringArray = ask.words
	var rest := " ".join(words.slice(1))
	var count := int(ask.get("frames", 0))
	player.changes.command = " ".join(words)
	if proofs.forbids(words[0], rest):
		return
	if player.kept and player.is_taken(words[0], rest):
		return
	match words[0]:
		"status":
			reply.build = Engine.get_meta("gdblood_build", "")
			reply.scene = dvr._current_scene_path()
			reply.has_save_state = proofs.has_save_state()
			reply.has_load_save = proofs.has_load_save()
			reply.commands = command_history.duplicate()
			attach_renderer_info(reply)
			if renderer_strict and renderer_mismatch:
				reply.error_kind = "renderer_mismatch"
				reply.error = "requested --renderer %s, but Godot started with %s (driver: %s)" % [requested_renderer, renderer_method, renderer_driver]
		"stop":
			reply.stops = true
			reply.text = player.let_go(player.kept.keys())
			if perf:
				reply.perf = perf.summary()
		"step", "frames":
			if rest and (not rest.is_valid_int() or int(rest) < 1):
				reply.error = "`%s` takes a number of frames, and `%s` is none" % [words[0], rest]
				return
			if perf:
				perf.begin_step()
			await player.changes.pass_time(int(rest) if rest else 1)
		"keep":
			proofs.keep(rest)
		"expect":
			proofs.expect(rest)
		"clocks":
			await proofs.find_clocks()
		"load":
			await proofs.load_save(rest)
			attach_renderer_info(reply)
			if renderer_strict and renderer_mismatch and not reply.has("error"):
				reply.error_kind = "renderer_mismatch"
				reply.error = "requested --renderer %s, but Godot started with %s (driver: %s)" % [requested_renderer, renderer_method, renderer_driver]
		"save-state":
			await proofs.save_state_cmd(rest)
		"wait":
			if perf:
				perf.begin_step()
			await wait_for(rest, count if count else 600)
		"tree":
			var opts := _parse_inspect_options(rest, "tree")
			if opts.has("error"):
				reply.error = str(opts["error"])
				return
			var target: String = opts["target"]
			var interactive_only: bool = opts["interactive"]
			var filter_text: String = opts["filter"]
			var max_depth: int = opts["max_depth"]
			var deepest := max_depth if max_depth >= 0 else (count if count else 8)
			var top := find(target) if target else root
			if top:
				var lines: PackedStringArray = []
				if interactive_only or not filter_text.is_empty():
					var keep := _collect_tree_matches(top, 0, deepest, interactive_only, filter_text.to_lower())
					write_filtered_tree(top, 0, deepest, lines, keep, interactive_only)
					reply.text = "\n".join(lines)
					reply.value = filtered_tree_value(top, deepest, keep)
				else:
					write_tree(top, 0, deepest, lines)
					reply.text = "\n".join(lines)
					reply.value = tree_value(top, deepest)
		"get":
			if rest.contains("$") or rest.contains("(") or rest[0] in "[{":
				await look_at(rest)
			elif rest.trim_prefix(".").contains(".") and not rest.contains(".."):
				# No name of a node has a dot, so this is `Player.score` without its `$`.
				await look_at("$" + rest)
			else:
				var node := find(rest)
				if node:
					reply.text = describe(node)
					reply.value = node_value(node)
		"set":
			proofs.ask_before()
			proofs.note("it was set")
			await assign(rest)
		"call":
			await invoke_call(rest)
		"press":
			await player.press(rest, count)
		"hover":
			await player.hover(rest, count)
		"hover-world":
			await player.hover_world(rest, count)
		"look":
			var opts := _parse_inspect_options(rest, "look")
			if opts.has("error"):
				reply.error = str(opts["error"])
				return
			var target: String = opts["target"]
			var interactive_only: bool = opts["interactive"]
			var filter_text: String = opts["filter"]
			var max_depth: int = opts["max_depth"]
			var has_flags := interactive_only or not filter_text.is_empty() or max_depth >= 0
			var of_kind: PackedStringArray = player.things.lines(target) if target and not has_flags else PackedStringArray()
			var part := find(target) if target and not of_kind else null
			if part or not target or of_kind:
				var lines: PackedStringArray = of_kind if of_kind else player.names.on_screen(part, interactive_only, filter_text, max_depth)
				reply.text = "\n".join(lines)
				reply.value = Array(lines)
				if not of_kind:
					reply.handles = player.names.handles_on_screen(part, interactive_only, filter_text, max_depth)
		"places":
			await places.tell(rest)
		"click":
			await player.click(rest, count)
		"click-world":
			await player.click_world(rest, count)
		"camera":
			await player.camera(rest)
		"camera2d":
			await player.camera2d(rest)
		"overlay":
			await overlays.cmd_overlay(rest)
		"hold":
			await player.hold(rest)
		"release":
			await player.release(rest)
		"mouse-delta":
			await player.mouse_delta(rest)
		"drag":
			await player.drag(rest, count)
		"drag-world":
			await player.drag_world(rest, count)
		"wheel", "scroll":
			await player.wheel(rest)
		"action":
			await player.act(rest, count if count else 2)
		"key":
			await player.key(rest, count if count else 2)
		"type":
			await player.type(rest)
		"shot":
			shoot(words[1] if words.size() > 1 else "")
		"audit":
			audit.audit(rest)
		"ui-audit":
			audit.ui_audit(rest)
		"scene-audit":
			audit.scene_audit(rest)
		"filmstrip":
			await audit.filmstrip(ask)
		"diff-shot":
			audit.diff_shot(ask)
		"zoom":
			audit.zoom(ask)
		"state":
			dvr.cmd_state(rest)
		"diff":
			dvr.cmd_diff(rest)
		"record":
			dvr.cmd_record(rest)
		"record-stop":
			dvr.cmd_record_stop()
		"say":
			dvr.cmd_say(rest)
		"trace":
			dvr.cmd_trace(rest)
		"pin":
			await pins.cmd_pin(rest)
		"pins":
			pins.cmd_pins(rest)
		_:
			reply.error = "there is no command `%s`" % words[0]


func wait_for(condition: String, most: int) -> void:
	var began := frame
	var is_over := func() -> bool:
		var found: Dictionary = proofs.truth(condition, (frame - began) % 10 == 0 or frame - began >= most)
		if found.has("error"):
			reply.error = found.error
		elif found.is:
			reply.frames = frame - began
		return reply.has("frames") or reply.has("error")
	if is_over.call():
		return
	await player.changes.pass_time(most, is_over)
	if reply.has("frames") or reply.has("error"):
		return
	reply.error = "after %d frames `%s` is still not true%s" % [most, condition, proofs.now(condition)]


# Nothing is drawn unless somebody looks, or the game waits for it. The time since the last picture is for what moves
# while it is drawn, such as `TIME` in a shader.
func draw() -> void:
	if overlays != null:
		overlays.refresh_if_active()
	var t0 := Time.get_ticks_usec()
	RenderingServer.force_draw(false, float(frame - drawn) / Engine.physics_ticks_per_second)
	if perf:
		perf.record_draw(Time.get_ticks_usec() - t0)
	drawn = frame


func attach_renderer_info(target: Dictionary) -> void:
	target.renderer = renderer_method
	target.driver = renderer_driver
	target.adapter = renderer_adapter
	target.requested_renderer = requested_renderer
	target.renderer_mismatch = renderer_mismatch


func renderer_suffix() -> String:
	if renderer_mismatch and not requested_renderer.is_empty():
		return " [%s != project %s!]" % [renderer_method, requested_renderer]
	if not renderer_method.is_empty() and not renderer_driver.is_empty():
		return " [%s / %s]" % [renderer_method, renderer_driver]
	if not renderer_method.is_empty():
		return " [%s]" % renderer_method
	return ""


func shoot(path: String) -> void:
	if DisplayServer.get_name() == "headless":
		reply.error = "a game started with --headless draws nothing. Start it without that for pictures"
		return
	draw()
	# What a SubViewport shows is only drawn if the picture before had it, and there may be one inside another.
	if root.find_children("*", "SubViewport", true, false):
		draw()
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
		reply.text += renderer_suffix()
		reply.value = {
			"path": path,
			"width": image.get_width(),
			"height": image.get_height(),
			"renderer": renderer_method,
			"driver": renderer_driver,
			"adapter": renderer_adapter,
			"requested_renderer": requested_renderer,
			"renderer_mismatch": renderer_mismatch,
		}
		attach_renderer_info(reply)


# Looking

func handle_of(node: Object) -> String:
	return handles.handle_of(node) if handles else ""


func node_for(token: String) -> Node:
	return handles.node_for(token) if handles else null


func short_path(node: Node) -> String:
	if current_scene and node == current_scene:
		return str(node.name)
	var path := str(current_scene.get_path_to(node) if current_scene and current_scene.is_ancestor_of(node) else node.get_path())
	# No two nodes get the same made-up name, `@Button@111`, so what lies above the last one in a path says nothing more.
	return path.substr(path.rfind("/@") + 1) if path.contains("/@") else path


# A path from the scene, a full path, a `@N` session handle, or just a name that only one node has.
func find(path: String) -> Node:
	if handles and handles.is_handle(path):
		var resolved: Node = handles.node_for(path)
		if resolved:
			return resolved
		reply.error = handles.why_missing(path)
		return null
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
	# The `@` of a made-up name is easily left out.
	if path.contains("@") and not path.begins_with("@") and not path.contains("/"):
		return find("@" + path)
	var close: Array[String] = []
	for node in root.find_children("*", "", true, false):
		if str(node.name).similarity(path.get_file()) >= 0.5 and close.size() < 5:
			close.append(short_path(node))
	var said: Array[Node] = player.names.called(path, root.find_children("*", "Control", true, false).filter(player.names.is_shown))
	if said.size() == 1:
		close = [short_path(said[0])]
	var near: PackedStringArray = PackedStringArray() if close else player.names.with_part(player.unquoted(path))
	reply.error = "there is no node %s%s" % [path, ". Did you mean %s?" % ", ".join(close) if close else ". On the screen, this has it as a part: %s" % ", ".join(near) if near else ". `tree` lists them"]
	return null


func kind_of(node: Object) -> String:
	var script: Script = node.get_script()
	if script:
		return "%s, %s" % [node.get_class(), script.resource_path.get_file()]
	return node.get_class()


# Every field of a Blood object, exported or not. Null for anything else.
func fields_of(object: Object) -> Variant:
	var fields: Variant = object.get("gdblood_fields")
	return shown_fields(object, fields) if fields is Dictionary else null


# One field of a Blood object, without serializing the rest. `{name: value}` if the struct has that field,
# `{}` if it is a Blood object without that field, or null for anything else.
func field_of(object: Object, name: String) -> Variant:
	if ClassDB.class_get_api_type(object.get_class()) != ClassDB.API_EXTENSION:
		return null
	var found: Variant = object.get("gdblood_field:" + name)
	if found is Dictionary:
		return {name: shown_fields(object, found[name])} if found.has(name) else {}
	return null


# The names of a Blood object's fields, without serializing any of their values. Null for anything else.
func field_names_of(object: Object) -> Variant:
	if ClassDB.class_get_api_type(object.get_class()) != ClassDB.API_EXTENSION:
		return null
	var found: Variant = object.get("gdblood_field_names")
	return found.keys() if found is Dictionary else null


# A job is only a number in there, and what gdblood cannot save has only a mark.
func shown_fields(object: Object, value: Variant) -> Variant:
	if value is Dictionary:
		if value.size() == 1 and value.has("gdblood.Run"):
			var progress: Variant = object.get("gdblood_run_%d" % value["gdblood.Run"])
			if value["gdblood.Run"] == 0:
				return {"is_running": false, "progress": 0.0}
			return {"is_running": progress != null, "progress": progress if progress != null else 1.0}
		var fields := {}
		for key in value:
			fields[key] = shown_fields(object, value[key])
		return fields
	if value is Array and value.size() <= MAX_ITEMS:
		return value.map(func(item): return shown_fields(object, item))
	if value is StringName and value == &"not kept":
		return "<not kept: unsaved type (run gdblood upgrade to add gdblood_state dep, or avoid priv/linear fields)>"
	return value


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
		return "[%s%s]" % [", ".join(items), more_than(20, value.size())]
	if value is Dictionary:
		var items := PackedStringArray()
		for k in value.keys().slice(0, 20):
			items.append("%s: %s" % [k, show(value[k], depth + 1)])
		return "{%s%s}" % [", ".join(items), more_than(20, value.size())]
	if value is String or value is StringName:
		return JSON.stringify(value if depth == 0 or value.length() <= 200 else value.left(200) + "..")
	if value is float:
		return str(snappedf(value, 0.0001))
	var text := str(value)
	return text if text.length() <= 300 else text.left(300) + ".."


func more_than(shown: int, count: int) -> String:
	return ", .. %d in all, for --json" % count if count > shown else ""


func look_at(expression: String) -> void:
	var may_mutate := calls_game(expression)
	var found: Variant = evaluate(expression)
	reply.text = show(found)
	if not reply.has("error"):
		reply.value = plain(found)
		if may_mutate:
			await frames(1)


# Explicit action verb `call $Node.method(args...)`: requires an actual method/function call with `(...)`.
func invoke_call(expression: String) -> void:
	var expr := expression.strip_edges()
	if expr.is_empty():
		reply.error = "write it as: call $Node.method(args...)"
		return
	var bare: String = proofs.without_strings(expr, false)
	var has_call := false
	for i in bare.length():
		if bare[i] == "(" and not proofs.opens_value(bare, i):
			has_call = true
			break
	if not has_call:
		reply.error = "`call` requires a method call with `(...)`, e.g. `call $Node.method()`. Use `get` to read a property"
		return
	proofs.ask_before()
	if reply.has("error"):
		return
	var found: Variant = evaluate(expr)
	if reply.has("error"):
		return
	proofs.note("called `%s`" % expr)
	reply.text = show(found)
	reply.value = plain(found)
	await frames(1)


# Whether the expression calls a method of an object that is not known to only read.
# Pure `only_reads` / `/// @query` calls skip the unnecessary extra `await frames(1)` on `get`.
func calls_game(expression: String) -> bool:
	var bare: String = proofs.without_strings(expression, false)
	if not bare.contains("("):
		return false
	var changer: String = proofs.changer_in(expression)
	if reply.has("error"):
		reply.erase("error")
		return true
	return not changer.is_empty()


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


func _shown_node_text(node: Node) -> String:
	if node is LineEdit and node.secret:
		return handles.text_of(node) if handles else "*".repeat(node.text.length())
	return str(node.text)


func tree_value(node: Node, deepest: int) -> Dictionary:
	var entry := {"name": str(node.name), "class": node.get_class()}
	if "text" in node and str(node.text):
		entry.text = _shown_node_text(node)
	elif node is Control and player.names.words(node):
		entry.called = player.names.words(node)
	if node is CanvasItem or node is Node3D:
		entry.visible = node.is_visible_in_tree()
	if node is BaseButton:
		entry.disabled = node.disabled
	if node is Control:
		entry.handle = handle_of(node)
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
			var value: Variant = _shown_node_text(node) if (property.name == "text" and node is LineEdit and node.secret) else node.get(property.name)
			if is_own or value != ClassDB.class_get_property_default_value(node.get_class(), property.name):
				entry.properties[property.name] = plain(value)
	return entry


func write_tree(node: Node, depth: int, deepest: int, lines: PackedStringArray) -> void:
	var line := "  ".repeat(depth) + "%s (%s)" % [node.name, kind_of(node)]
	if "text" in node and str(node.text):
		line += " " + player.names.readable(_shown_node_text(node), "get " + short_path(node))
	elif node is Control and player.names.words(node):
		line += " called " + player.names.quoted(player.names.words(node))
	if (node is CanvasItem or node is Node3D) and not node.visible:
		line += " HIDDEN"
	if node is BaseButton and node.disabled:
		line += " DISABLED"
	if node.has_method("get_item_text") and "item_count" in node and node.item_count > 0:
		var items: PackedStringArray = []
		for i in mini(node.item_count, MAX_SIBLINGS):
			items.append(show(node.get_item_text(i)))
		line += " items %s%s" % [", ".join(items), ", .. %d in all, for `look %s`" % [node.item_count, short_path(node)] if node.item_count > MAX_SIBLINGS else ""]
	if node is Node2D or node is Node3D:
		line += " at %s" % node.position
	elif node is Control:
		line += " at %s size %s" % [node.global_position, node.size]
		if node.is_visible_in_tree():
			line += " [%s]" % handle_of(node)
	if node.is_queued_for_deletion():
		line += " FREED THIS FRAME"
	lines.append(line)
	# Nobody sees what is in there, and it may be most of the game's screens.
	if depth > 0 and line.contains(" HIDDEN") and node.get_child_count() > 0 and not node.visible:
		lines[-1] += " .. with %d inside: `tree %s`" % [node.find_children("*", "", true, false).size(), short_path(node)]
		return
	if depth >= deepest and node.get_child_count() > 0:
		lines.append("  ".repeat(depth + 1) + ".. %d children: `tree %s`" % [node.get_child_count(), short_path(node)])
		return
	var most := MAX_CHILDREN if depth == 0 else MAX_SIBLINGS
	for i in mini(node.get_child_count(), most):
		write_tree(node.get_child(i), depth + 1, deepest, lines)
	if node.get_child_count() > most:
		lines.append("  ".repeat(depth + 1) + ".. %d more. %s" % [node.get_child_count() - most,
			"One of them: `get $%s.get_child(%d)`" % [short_path(node), most] if depth == 0 else "All of them: `tree %s`" % short_path(node)])


func _parse_inspect_options(rest: String, cmd_name: String) -> Dictionary:
	var tokens: Array[String] = audit._split_audit_tokens(rest)
	var interactive := false
	var filter_text := ""
	var max_depth := -1
	var positional: PackedStringArray = []
	var i := 0
	while i < tokens.size():
		var tok := tokens[i]
		if tok == "--interactive":
			interactive = true
			i += 1
		elif tok == "--filter":
			if i + 1 >= tokens.size():
				return {"error": "`%s --filter` needs text" % cmd_name}
			filter_text = tokens[i + 1]
			i += 2
		elif tok == "--max-depth":
			if i + 1 >= tokens.size() or not tokens[i + 1].is_valid_int() or int(tokens[i + 1]) < 0:
				return {"error": "`%s --max-depth` needs a non-negative integer" % cmd_name}
			max_depth = int(tokens[i + 1])
			i += 2
		elif tok.begins_with("--"):
			return {"error": "`%s` has no option `%s`" % [cmd_name, tok]}
		else:
			positional.append(tok)
			i += 1
	return {
		"interactive": interactive,
		"filter": filter_text,
		"max_depth": max_depth,
		"target": " ".join(positional),
	}


func _is_interactive_node(node: Node) -> bool:
	if not (node is Control):
		return false
	if not node.is_visible_in_tree() or node is ScrollBar:
		return false
	if handles and handles.is_active(node):
		return true
	if node is BaseButton or node is Range or node is LineEdit or node is TextEdit or node is ItemList or node is TabBar or node is Tree:
		return true
	return not player.names.text_of(node) and player.listens(node) and player.names.words(node) != ""


func _collect_tree_matches(node: Node, depth: int, deepest: int, interactive_only: bool, filter_low: String) -> Dictionary:
	var keep := {}
	_mark_tree_matches(node, depth, deepest, interactive_only, filter_low, keep)
	return keep


func _mark_tree_matches(node: Node, depth: int, deepest: int, interactive_only: bool, filter_low: String, keep: Dictionary) -> bool:
	if node.name == "_GdBloodPlayOverlay":
		return false
	if interactive_only and (node is CanvasItem or node is Node3D) and not node.visible:
		return false
	var self_ok: bool = (not interactive_only or _is_interactive_node(node)) and (filter_low.is_empty() or bool(player.names.matches_filter(node, filter_low)))
	var child_ok := false
	if depth < deepest:
		for child in node.get_children():
			if _mark_tree_matches(child, depth + 1, deepest, interactive_only, filter_low, keep):
				child_ok = true
	if self_ok or child_ok:
		keep[node.get_instance_id()] = true
		return true
	return false


func write_filtered_tree(node: Node, depth: int, deepest: int, lines: PackedStringArray, keep: Dictionary, interactive_only: bool) -> void:
	if not keep.has(node.get_instance_id()):
		return
	var line := "  ".repeat(depth) + "%s (%s)" % [node.name, kind_of(node)]
	if "text" in node and str(node.text):
		line += " " + player.names.readable(_shown_node_text(node), "get " + short_path(node))
	elif node is Control and player.names.words(node):
		line += " called " + player.names.quoted(player.names.words(node))
	if (node is CanvasItem or node is Node3D) and not node.visible:
		line += " HIDDEN"
	if node is BaseButton and node.disabled:
		line += " DISABLED"
	if node is Node2D or node is Node3D:
		line += " at %s" % node.position
	elif node is Control:
		line += " at %s size %s" % [node.global_position, node.size]
		if node.is_visible_in_tree():
			line += " [%s]" % handle_of(node)
	lines.append(line)
	if depth >= deepest:
		return
	for child in node.get_children():
		if keep.has(child.get_instance_id()):
			write_filtered_tree(child, depth + 1, deepest, lines, keep, interactive_only)


func filtered_tree_value(node: Node, deepest: int, keep: Dictionary) -> Dictionary:
	if not keep.has(node.get_instance_id()):
		return {}
	var entry := tree_value(node, 0)
	if deepest > 0 and node.get_child_count() > 0:
		var kept_children: Array = []
		for child in node.get_children():
			if keep.has(child.get_instance_id()):
				kept_children.append(filtered_tree_value(child, deepest - 1, keep))
		if not kept_children.is_empty():
			entry.children = kept_children
	return entry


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
		var value: Variant = _shown_node_text(node) if (property.name == "text" and node is LineEdit and node.secret) else node.get(property.name)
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
	var node_path := target.left(dot)
	if node_path.is_empty() and not current_scene:
		reply.error = "there is no current scene for `$.`"
		return
	var node := find("." if node_path.is_empty() else node_path)
	if not node:
		return
	var name := target.substr(dot + 1)
	if not name in node:
		var names: Variant = field_names_of(node)
		reply.error = "%s has no property `%s` that can be set%s" % [short_path(node), name,
			". It is a field of the Blood struct; only exported ones can be set from outside" if names is Array and name in names else ""]
		return
	var value: Variant = evaluate(parts[1].strip_edges())
	if reply.has("error"):
		return
	node.set(name, value)
	var shown_target := ("$" + target) if node_path.is_empty() else target
	reply.text = "%s = %s" % [shown_target, show(node.get(name))]
	await frames(1)


# Expressions: GDScript's operators and functions, and `$Player.health`, which also reads fields of Blood objects.

var part := RegEx.create_from_string("\\$(?:\"([^\"]+)\"|([A-Za-z0-9_%@/]+)|(?=\\.[A-Za-z_]|$))((?:\\.[A-Za-z_]\\w*(?!\\w*\\())*)")


var method := RegEx.create_from_string("\\s*\\.\\s*\\w+\\s*\\(")
var function := RegEx.create_from_string("(?<![.\\w])([A-Za-z_]\\w*)\\s*\\(")


# Those of a text, without what only stands in quotes: `$Price.text == "$5"`.
func parts_in(text: String) -> Array[RegExMatch]:
	return part.search_all(proofs.without_strings(text))


func _unwrap_unit_enums(value: Variant, depth := 0) -> Variant:
	if depth > 16:
		return value
	if value is Dictionary:
		if value.size() == 1 and value.has(null) and value[null] is String:
			return value[null]
		if value.size() > MAX_ITEMS:
			return value
		var out := {}
		for k in value:
			out[k] = _unwrap_unit_enums(value[k], depth + 1)
		return out
	if value is Array and value.size() <= MAX_ITEMS:
		var items := []
		items.resize(value.size())
		for i in value.size():
			items[i] = _unwrap_unit_enums(value[i], depth + 1)
		return items
	return value


func read_part(found: RegExMatch) -> Variant:
	var target := found.get_string(1) + found.get_string(2)
	if target.is_empty():
		if not current_scene:
			reply.error = "there is no current scene for `$.`"
			return null
		target = "."
	var node := find(target)
	if not node:
		return null
	var value: Variant = node
	var where := short_path(node)
	for name in found.get_string(3).split(".", false):
		if value is Object:
			var field: Variant = field_of(value, name)
			if field is Dictionary and field.has(name):
				value = field[name]
			elif name in value:
				value = value.get(name)
			else:
				var names: Variant = field_names_of(value) if field is Dictionary else null
				reply.error = "%s has no `%s`%s" % [where, name, ". Its fields: %s" % ", ".join(names) if names is Array else ""]
				return null
		elif value is Dictionary:
			if name == "_variant" and value.has(null) and value[null] is String:
				value = value[null]
			else:
				value = value.get(name)
		else:
			value = value[name] if value != null else null
		where += "." + name
	return _unwrap_unit_enums(value)


func evaluate(text: String) -> Variant:
	var names := PackedStringArray()
	var values := []
	var code := ""
	var from := 0
	for found in parts_in(text):
		code += text.substr(from, found.get_start() - from) + "v%d" % names.size()
		from = found.get_end()
		names.append("v%d" % names.size())
		values.append(read_part(found))
		if reply.has("error"):
			return null
	code += text.substr(from)
	for name in proofs.names_in(code):
		names.append(name)
		values.append(proofs.kept[name])
	if perf:
		for name in perf.names_in(code):
			if name in names:
				continue
			var guard_err: String = perf.guard_error(name)
			if not guard_err.is_empty():
				reply.error = guard_err
				return null
			names.append(name)
			values.append(perf.metric_value(name))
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
	for found in parts_in(text):
		said.append("%s is %s" % [found.get_string(), show(read_part(found))])
	return ", ".join(said) if said else "nothing with a $ in it"
