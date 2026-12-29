extends Control
# What `play_server_test.py` plays with: one of everything that a command may meet.

const FAR := Vector2(5000, 10)

var bought := 0
var presses: Array = []          # [frame, key, ctrl, is_down]
var drawn := 0
var deep := 0
var done: Array = []             # What the nodes of `add_more` were made to do.
var ticks := 0
var is_ticking := false
var many: Array = range(2000)
var gone: Node = Node.new()
var odd := {"place": Vector2(1, 2), "color": Color.RED, "none": null, "nan": NAN, "box": Rect2(1, 2, 3, 4), "bytes": PackedByteArray([1, 2])}
# As with `changed` of a Blood class: what a change shows is up to date at the end of the frame.
var total := 0:
	set(value):
		total = value
		show_total.call_deferred()


func _ready() -> void:
	gone.free()
	$Buy.pressed.connect(buy)
	$Paint.pressed.connect(func(): $Patch.set_deferred("color", Color.BLUE))
	$Leave.pressed.connect(get_tree().quit)
	$Dialog/Ok.pressed.connect(func(): $Dialog.hide())
	$Shown/View/Deep.pressed.connect(func(): deep += 1)
	$Canvas/Apart.pressed.connect(func(): deep += 10)
	$Far.position = FAR
	add_more()
	add_choices()
	add_drawn()
	add_world()
	add_things()
	while true:
		await RenderingServer.frame_post_draw
		drawn += 1


func _process(_delta: float) -> void:
	ticks += 1
	$Ticks.text = str(ticks)
	# Not a multiple of the frames that a press takes, or it could tick only between two of them.
	$Slow.text = str(ticks / 7)


func button(named: String, at: Vector2, parent: Node = self) -> Button:
	var made := Button.new()
	made.name = named
	made.text = named
	made.position = at
	made.size = Vector2(100, 40)
	made.custom_minimum_size = made.size
	made.pressed.connect(func(): done.append(named))
	parent.add_child(made)
	return made


func cover(named: String, area: Rect2, parent: Node = self) -> ColorRect:
	var made := ColorRect.new()
	made.name = named
	made.position = area.position
	made.size = area.size
	parent.add_child(made)
	return made


func add_more() -> void:
	button("Half", Vector2(600, 50))
	cover("HalfLid", Rect2(640, 50, 60, 40))
	button("Other", Vector2(710, 50)).button_mask = MOUSE_BUTTON_MASK_RIGHT
	var gone_button := button("Fading", Vector2(820, 50))
	gone_button.button_down.connect(func(): gone_button.disabled = true)
	button("Down", Vector2(930, 50)).action_mode = BaseButton.ACTION_MODE_BUTTON_PRESS
	var sound := CheckBox.new()
	sound.name = "Sound"
	sound.position = Vector2(1040, 50)
	add_child(sound)
	var level := OptionButton.new()
	level.name = "Level"
	level.position = Vector2(600, 100)
	for text in ["Easy", "Normal", "Hard"]:
		level.add_item(text)
	level.item_selected.connect(func(i): done.append(i))
	add_child(level)
	var scroll := ScrollContainer.new()
	scroll.name = "Scroll"
	scroll.position = Vector2(600, 150)
	scroll.size = Vector2(130, 100)
	add_child(scroll)
	var rows := VBoxContainer.new()
	rows.name = "Rows"
	scroll.add_child(rows)
	for i in 20:
		button("Row %d" % i, Vector2.ZERO, rows)
	var crate := cover("Crate", Rect2(800, 150, 40, 40))
	crate.gui_input.connect(func(event):
		if event is InputEventMouseMotion and event.button_mask & MOUSE_BUTTON_MASK_LEFT:
			crate.position += event.relative)
	var token := cover("Token", Rect2(900, 150, 40, 40))
	token.set_drag_forwarding(func(_at): return "coin", Callable(), Callable())
	var purse := cover("Purse", Rect2(1000, 150, 40, 40))
	purse.set_drag_forwarding(Callable(), func(_at, data): return data == "coin", func(_at, data): done.append(data))
	button("Buried", Vector2(10, 55), $Canvas)
	cover("CanvasLid", Rect2(0, 52, 200, 48), $Canvas)
	var sure := ConfirmationDialog.new()
	sure.name = "Sure"
	sure.confirmed.connect(func(): done.append("sure"))
	add_child(sure)
	button("Ask", Vector2(10, 400)).pressed.connect(sure.popup.bind(Rect2i(700, 400, 200, 100)))
	button("Grow", Vector2(120, 400)).pressed.connect(func():
		for i in 3:
			rows.add_child(Label.new())
		$Locked.disabled = false
		sound.hide())
	button("Again", Vector2(230, 400)).pressed.connect(get_tree().reload_current_scene)
	button("Nothing", Vector2(340, 400))
	button("Don't Save Game", Vector2(450, 400))
	button("Save Game (F5)", Vector2(560, 400)).hide()
	button("Load Game (F9)", Vector2(560, 400)).disabled = true
	button("Quit (Esc)", Vector2(340, 350))
	cover("Screen", Rect2(1000, 300, 100, 100))
	var filled := SubViewport.new()
	filled.name = "Filled"
	filled.size = Vector2i(100, 100)
	filled.render_target_update_mode = SubViewport.UPDATE_WHEN_VISIBLE
	add_child(filled)
	cover("Green", Rect2(0, 0, 100, 100), filled).color = Color.GREEN
	var shown := TextureRect.new()
	shown.name = "ShownTexture"
	shown.position = Vector2(1000, 300)
	shown.texture = filled.get_texture()
	add_child(shown)


func add_choices() -> void:
	var tabs := TabContainer.new()
	tabs.name = "Tabs"
	tabs.position = Vector2(300, 480)
	tabs.size = Vector2(200, 100)
	add_child(tabs)
	for text in ["Weapons", "Armour"]:
		var page := Control.new()
		page.name = text
		tabs.add_child(page)
	var list := ItemList.new()
	list.name = "Items"
	list.position = Vector2(550, 480)
	list.size = Vector2(150, 90)
	for i in 30:
		list.add_item("Item %d" % i)
	list.item_selected.connect(func(i): done.append(i))
	add_child(list)
	var group := ButtonGroup.new()
	for i in 2:
		var choice := button(["Left hand", "Right hand"][i], Vector2(720 + 110 * i, 520))
		choice.toggle_mode = true
		choice.button_group = group
		choice.button_pressed = i == 0
	button("Pause", Vector2(960, 520)).pressed.connect(func(): halt(not get_tree().paused))
	$Pause.process_mode = Node.PROCESS_MODE_ALWAYS
	var slot := cover("Slot", Rect2(1080, 520, 40, 40))
	slot.gui_input.connect(func(event):
		if event is InputEventMouseButton:
			slot.queue_free())


# What says nothing by itself, and has no name of its own either, as in a game that draws its tools.
func add_drawn() -> void:
	var tools := HBoxContainer.new()
	tools.position = Vector2(10, 590)
	add_child(tools)
	for text in ["Lemons", "Undo   Ctrl+Z", "Turn right", "Twice", "Twice"]:
		var tool := Button.new()
		tool.custom_minimum_size = Vector2(60, 40)
		if text.begins_with("Undo"):
			tool.tooltip_text = text
		else:
			tool.accessibility_name = text
		tool.pressed.connect(func(): done.append(text))
		tools.add_child(tool)
	var card := Button.new()
	card.custom_minimum_size = Vector2(100, 40)
	card.pressed.connect(func(): done.append("card"))
	tools.add_child(card)
	for text in ["Lamp", "40 watts"]:
		var line := Label.new()
		line.text = text
		card.add_child(line)
	var strip := Control.new()
	strip.accessibility_name = "The day: morning, noon"
	strip.position = Vector2(500, 590)
	strip.size = Vector2(100, 40)
	strip.gui_input.connect(func(event):
		if event is InputEventMouseButton and event.pressed:
			done.append(event.as_text()))
	add_child(strip)
	for i in 3:
		var pill := cover("", Rect2(500 + 40 * i, 545, 30, 30))
		pill.accessibility_name = ["Lane right", "Lane", "Lane"][i]
		pill.gui_input.connect(func(event):
			if event is InputEventMouseButton and event.pressed:
				done.append("lane"))
	var roof := cover("", Rect2(500, 450, 20, 20))
	roof.accessibility_name = "Roof"
	roof.gui_input.connect(func(_event): pass)
	cover("Tarp", Rect2(500, 450, 20, 20))
	var price := Label.new()
	price.text = "Cost: 1,000"
	price.position = Vector2(740, 590)
	add_child(price)
	# Hidden, so neither may keep a place or a `right` from being what it is.
	button("300,300", Vector2(860, 590)).hide()
	button("Pad right", Vector2(860, 590)).hide()
	button("Open", Vector2(860, 590)).hide()
	button("OPEN", Vector2(860, 590))
	var shaky := cover("Shaky", Rect2(165, 5, 30, 30), $Canvas)
	shaky.gui_input.connect(func(event):
		if event is InputEventMouseMotion and event.button_mask:
			$Canvas.queue_free())
	var pad := cover("Pad", Rect2(620, 590, 100, 40))
	pad.gui_input.connect(func(event):
		if event is InputEventMouseMotion and event.button_mask:
			done.append([event.button_mask, event.shift_pressed, Input.is_key_pressed(KEY_SHIFT)]))


# A world in which a node draws elsewhere than it lies, as when a game builds all its parts around 0,0,0.
func add_world() -> void:
	var camera := Camera3D.new()
	camera.position = Vector3(0, 0, 10)
	add_child(camera)
	camera.make_current()
	for part in [["Shed", Vector3(5, 2, 0)], ["Rock", Vector3(-3, 2, 0)], ["Beyond", Vector3(90, 0, 0)]]:
		var holder := Node3D.new()
		holder.name = part[0]
		add_child(holder)
		var drawn_part := MeshInstance3D.new()
		drawn_part.mesh = BoxMesh.new()
		drawn_part.position = part[1]
		holder.add_child(drawn_part)
	var body := StaticBody3D.new()
	body.name = "Body"
	body.position = Vector3(-3, 2, 0)
	$Rock.add_child(body)
	var shape := CollisionShape3D.new()
	shape.shape = BoxShape3D.new()
	body.add_child(shape)
	var maker := button("Build", Vector2(995, 590))
	maker.tooltip_text = "Puts six stones there"
	maker.pressed.connect(func():
		for i in 6:
			var holder := Node3D.new()
			$Shed.add_child(holder)
			holder.add_child(Node3D.new())
			$Rock.add_child(MeshInstance3D.new())
		$Rock/Body.hide()
		$Beyond.hide()
		done.append("build")
		is_ticking = false
		$Sign.text = "6 stones")
	var sign_text := Label.new()
	sign_text.name = "Sign"
	sign_text.position = Vector2(740, 620)
	add_child(sign_text)
	var drawer := PanelContainer.new()
	drawer.name = "Drawer"
	drawer.position = Vector2(950, 590)
	var inside := Label.new()
	inside.text = "Spoons"
	drawer.add_child(inside)
	drawer.hide()
	add_child(drawer)


# Tiles that only a rule knows, and a strip whose two halves have a name each.
func add_things() -> void:
	var tiles := GDScript.new()
	tiles.source_code = """extends Node3D
var asked := 0
var tells := false
var is_lazy := false
var busy_until := 0
var waiting: InputEvent = null
func _play_pointed(from: Vector3, along: Vector3) -> Dictionary:
	asked += 1
	var at := (from - along * (from.z / along.z)).floor()
	if at.x < -6 or at.x > -4 or at.y < 3 or at.y > 4:
		return {}
	return {"text": "tile %d,%d" % [at.x, at.y], "kind": "tile", "key": "%d,%d" % [at.x, at.y], "does": "takes the tile" if at.x < -4 else ""}
func _process(_delta: float) -> void:
	if waiting and Time.get_ticks_usec() >= busy_until:
		var event := waiting
		waiting = null
		_unhandled_input(event)
func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion and tells and is_lazy:
		if Time.get_ticks_usec() < busy_until:
			waiting = event
			return
		OS.delay_usec(6000)
		busy_until = Time.get_ticks_usec() + 18000
	if event is InputEventMouseMotion and tells:
		var here := get_viewport().get_camera_3d()
		var name: String = _play_pointed(here.project_ray_origin(event.position), here.project_ray_normal(event.position)).get("text", "")
		get_parent().get_node("Sign").text = "Free: " + name if name else "Point at a tile"
	if event is InputEventMouseButton and event.pressed:
		var camera := get_viewport().get_camera_3d()
		get_parent().done.append(_play_pointed(camera.project_ray_origin(event.position), camera.project_ray_normal(event.position)).get("text", ""))
"""
	tiles.reload()
	var ground := Node3D.new()
	ground.name = "Ground"
	ground.set_script(tiles)
	add_child(ground)
	var halves := GDScript.new()
	halves.source_code = """extends Control
func _play_pointed(at: Vector2) -> Dictionary:
	return {"text": "Morning" if at.x < 60 else "Evening", "kind": "time"}
func _play_places() -> Array:
	return [{"text": "Morning", "kind": "time", "at": Vector2(30, 10)}, {"text": "Evening", "kind": "time", "at": Vector2(90, 10)}, {"text": "Night", "kind": "time", "at": Vector2(90, 10), "first": "press Later"}]
func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed:
		get_parent().done.append(_play_pointed(event.position).text)
"""
	halves.reload()
	add_crates()
	var day := Control.new()
	day.name = "Day"
	day.position = Vector2(240, 110)
	day.size = Vector2(120, 20)
	day.set_script(halves)
	add_child(day)


# So many boxes with names in the 3D world, one behind the other, or none.
func put_boxes(count: int) -> void:
	if has_node("Boxes"):
		$Boxes.free()
	var boxes := Node3D.new()
	boxes.name = "Boxes"
	add_child(boxes)
	var camera := get_viewport().get_camera_3d()
	for i in count:
		var box := MeshInstance3D.new()
		box.name = "Box%d" % i
		box.mesh = BoxMesh.new()
		boxes.add_child(box)
		box.global_position = camera.global_position - camera.global_basis.z * (20 + i * 0.01) + camera.global_basis.x * (i % 7 - 3)


# Things of one name without a key, in a layer of its own that lies elsewhere. One of them flees from the mouse.
func add_crates() -> void:
	var rule := GDScript.new()
	rule.source_code = """extends Node2D
var crates := {}
var moves := 0
var flees := false
var is_slow := false
func _play_pointed(at: Vector2) -> Dictionary:
	if is_slow:
		OS.delay_usec(2000)
	for box in crates:
		if box.has_point(at):
			return {"text": crates[box], "kind": "crate"}
	return {}
func _input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		moves += 1
		if flees:
			crates.clear()
	elif event is InputEventMouseButton and event.pressed and crates:
		get_parent().get_parent().done.append(_play_pointed(make_input_local(event).position).get("text", ""))
"""
	rule.reload()
	var layer := CanvasLayer.new()
	layer.name = "Yard"
	layer.offset = Vector2(200, 0)
	add_child(layer)
	var crates := Node2D.new()
	crates.name = "Crates"
	crates.set_script(rule)
	layer.add_child(crates)


# As most games have one over their world.
func cover_all() -> void:
	var column := VBoxContainer.new()
	column.name = "Column"
	column.size = size
	add_child(column)


func put_crates(flees: bool, is_slow := false) -> void:
	$Yard/Crates.crates = {Rect2(200, 560, 40, 40): 'the "old"  crate', Rect2(300, 560, 40, 40): "barrel", Rect2(400, 560, 40, 40): "barrel"}
	$Yard/Crates.flees = flees
	$Yard/Crates.is_slow = is_slow


# A clock that says the time by itself, and something else when it is pressed.
func start_clock() -> void:
	is_ticking = true
	while is_ticking:
		$Sign.text = "%d min to go" % ticks
		await get_tree().process_frame


func halt(is_halted: bool) -> void:
	get_tree().paused = is_halted


func _unhandled_key_input(event: InputEvent) -> void:
	$Key.text = event.as_text_keycode()
	presses.append([Engine.get_process_frames(), event.as_text_keycode(), event.ctrl_pressed, event.pressed])


func buy(count := 1) -> int:
	bought += count
	total = bought
	return bought


func show_total() -> void:
	$Total.text = str(total)


func pixel(path: String, x: int, y: int) -> String:
	return Image.load_from_file(path).get_pixel(x, y).to_html(false)


func complain(times: int) -> void:
	for i in times:
		push_error("too much")
	push_warning("nearly")
	print("one\ntwo")


func big_text() -> Array:
	return range(900).map(func(i): return str(i).repeat(1000))


func stop_answering() -> void:
	OS.crash("as a test")


func say(text: String) -> void:
	$Sign.text = text
