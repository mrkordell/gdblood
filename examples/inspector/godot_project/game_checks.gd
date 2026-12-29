extends Node2D

# The running game: every value the scene has arrived, and Blood code runs.

var _log := ErrorLog.new()
var _passed := 0
var _failures := 0


func _expect(condition: bool, message: String) -> void:
	if condition:
		_passed += 1
	else:
		_failures += 1
		print("GDBLOOD_INSPECTOR_FAIL: ", message)


func _expect_equal(actual: Variant, expected: Variant, message: String) -> void:
	_expect(typeof(actual) == typeof(expected) and actual == expected, "%s: expected %s, got %s" % [message, expected, actual])


func _expect_errors(fragments: Array[String], during: String) -> void:
	var messages := _log.take()
	var matches := messages.size() == fragments.size()
	for i in mini(messages.size(), fragments.size()):
		matches = matches and messages[i].contains(fragments[i])
	_expect(matches, "%s: expected errors %s, got %s" % [during, fragments, messages])


func _ready() -> void:
	OS.add_logger(_log)
	_check_lifecycle()
	_check_exports()
	_check_defaults_and_constants()
	_check_engine_enums()
	_check_objects_in_structs()
	_check_objects_and_statics()
	_check_dynamic_properties()
	_check_scene_fields()
	_expect_errors([], "checks without an error")
	OS.remove_logger(_log)
	print("GDBLOOD_INSPECTOR_GAME_%s: %d checks passed, %d failed" % ["OK" if _failures == 0 else "FAILED", _passed, _failures])
	get_tree().quit(0 if _failures == 0 else 1)


func _check_lifecycle() -> void:
	var ran: PackedStringArray = Engine.get_meta("blood_ran")
	_expect(ran.has("GameTimer._ready Timer") and ran.has("PreviewMarker._ready 9.0"), "both classes run in the game: %s" % [ran])
	_expect_equal($Timer.get_doubled(), 9.0, "a value of the scene")
	_expect_equal($Marker.make_timer(), 3.0, "one class makes an object of the other")


func _check_exports() -> void:
	var hero := $Hero
	_expect_equal(hero.describe(), "very rare hero with Sword and [Sword, nothing] on the way to Waypoint", "the values of the scene")
	_expect_equal(hero.route, [$Waypoint] as Array[Node2D], "a list of nodes")
	_expect_equal(hero.prices, {"rope": 3}, "a dictionary")
	var bag: Array[Item] = hero.bag
	_expect_equal(bag.size(), 2, "a list that GDScript keeps as `Array[Item]`")
	_expect_errors([], "values that fit")

	var bay := DockingBay.new()
	$Marker.add_child(bay)
	bay.index = 7
	bay.path = "left"
	bay.parent = "station"
	_expect_equal([bay.index, bay.path, bay.parent], [7, "left", "station"], "properties named like a getter of the engine's")
	_expect_equal([bay.get_index(), str(bay.get_path()), bay.get_parent()],
			[$Marker.get_child_count() - 1, str($Marker.get_path()) + "/" + bay.name, $Marker], "the engine's own getters")
	_expect(not bay.has_method("set_index"), "a property adds no method")
	bay.free()
	_expect_errors([], "names that the engine has a getter for")

	hero.set("weapon", Resource.new())
	_expect_errors(["expected a Item, got a Resource"], "an object of another class")
	hero.set("bag", [bag[0], Resource.new()])
	_expect_errors(["expected Array[Item], got one with a Resource"], "a list with an object of another class")
	hero.by_name = {"left": bag[0], "right": null}
	hero.set("by_name", {"left": Resource.new()})
	_expect_errors(["expected Dictionary[String, Item], got one with a Resource"], "a dictionary with an object of another class")
	hero.set("by_name", {"left": 5})
	_expect_errors(["expected Dictionary[String, Item], got one with something else in it"], "a dictionary with a number")
	_expect(hero.by_name.size() == 2 and hero.by_name.left == bag[0] and hero.by_name.right == null, "a dictionary of objects: %s" % hero.by_name)
	hero.set("rarity", 3)
	_expect_errors(["expected one of Common, Rare, Very Rare, got 3"], "a number that the enum does not have")
	hero.set("level", 256)
	_expect_errors(["expected an int from 0 to 255, got 256"], "a number that does not fit")
	_expect_equal([hero.weapon.title, hero.bag.size(), hero.rarity, hero.level], ["Sword", 2, 2, 1], "nothing changed")
	hero.goal = null
	_expect_equal(hero.describe(), "very rare hero with Sword and [Sword, nothing] on the way to no goal", "null in an Option")


func _check_defaults_and_constants() -> void:
	_expect_equal(Hero.MAX_LEVEL, 20, "a constant")
	_expect_equal([Hero.Stance.RESTING, Hero.ON_GUARD], [0, 1], "an enum of the class")
	var hero := $Hero
	_expect_equal(hero.shout("Ho"), "HoHo!", "a call with every default")
	_expect_equal(hero.shout("Ho", 1), "Ho!", "a call with two defaults")
	_expect_equal(hero.shout("Ho", 3, Hero.Stance.RESTING, $Waypoint), "HoHoHo at Waypoint", "a call without defaults")
	_expect_equal(hero.call("shout", "Ho", 1, 0), "Ho", "a call by name")
	_expect_equal(hero.shout.callv(["Ho"]), "HoHo!", "a Callable with every default")
	_expect_errors([], "calls with defaults")
	hero.callv("shout", [])
	_expect_errors(["shout"], "a call without the argument that has no default")
	greeted.connect(hero.remember_shout)
	greeted.emit("Hey")
	_expect_equal(hero.nickname, "HeyHey!", "a signal with fewer arguments than the method")
	_expect_errors([], "a signal and a default")


signal greeted(text: String)


# Godot's own enums, and lists of its flags, are numbers here.
func _check_engine_enums() -> void:
	var hero: Hero = $Hero
	_expect_equal([hero.focus, hero.grows, hero.hotkey], [Control.FOCUS_CLICK, Control.SIZE_SHRINK_END, KEY_F1], "the values of the scene")
	_expect_equal(hero.turn(SIDE_LEFT), SIDE_RIGHT, "an enum as argument and result")
	_expect_equal([hero.focus, hero.grows], [Control.FOCUS_CLICK, Control.SIZE_EXPAND_FILL], "flags with their default")
	hero.turn(SIDE_TOP, 0)
	_expect_equal(hero.grows, 0, "no flags")
	hero.turn(SIDE_TOP, Control.SIZE_FILL | 1024)
	_expect_equal(hero.grows, Control.SIZE_FILL | 1024, "a flag that gdblood does not know")
	_expect_equal(hero.call("turn", 77), 77, "a value that gdblood does not know")
	hero.set("hotkey", 123456)
	_expect_equal(hero.hotkey, 123456, "a value that gdblood does not know in a field")
	var sent := []
	hero.turned.connect(func(side: Side, grows: int) -> void: sent.append([side, grows]))
	hero.turn(SIDE_TOP, Control.SIZE_EXPAND)
	hero.send_turned(SIDE_BOTTOM)
	_expect_equal(sent, [[SIDE_BOTTOM, Control.SIZE_EXPAND]], "a signal with an enum and flags")
	var arguments: Array = hero.get_signal_list().filter(func(s: Dictionary) -> bool: return s.name == "turned")[0].args
	_expect_equal(arguments.map(func(a: Dictionary) -> String: return a["class_name"]), ["Side", "Control.SizeFlags"], "the enums of a signal")
	_expect(arguments[0].usage & PROPERTY_USAGE_CLASS_IS_ENUM and arguments[1].usage & PROPERTY_USAGE_CLASS_IS_BITFIELD, "GDScript knows the enums of a signal")
	hero.set("focus", "all")
	_expect_equal(hero.focus, Control.FOCUS_CLICK, "a text changes nothing")
	_expect_errors([], "Godot's enums")


# Whatever is in a value, an object of another class never reaches the author's code.
func _check_objects_in_structs() -> void:
	var hero := $Hero
	var icon := GradientTexture1D.new()
	icon.width = 7
	var item := Item.new()
	item.title = "Rope"
	_expect_equal(hero.take_loot([icon, icon, [icon, icon], [item], [item]]), "7 spare 7 7 7 Rope pouch Rope", "objects in a struct")
	_expect_equal(hero.take_loot([icon, null, [], [], null]), "7", "nothing in a struct")
	_expect_errors([], "structs that fit")
	var wrong := Gradient.new()
	for loot: Array in [[wrong, null, [], [], null], [icon, wrong, [], [], null], [icon, null, [icon, wrong], [], null]]:
		_expect(hero.callv("take_loot", [loot]) == null, "a Gradient was taken for a Texture2D")
		_expect_errors(["expected a Texture2D in the Array, got a Gradient", "take_loot"], "a Gradient in a struct")
	for loot: Array in [[icon, null, [], [wrong], null], [icon, null, [], [], [wrong]]]:
		_expect(hero.callv("take_loot", [loot]) == null, "a Gradient was taken for an Item")
		_expect_errors(["expected a Item in the Array, got a Gradient", "take_loot"], "a Gradient for a Blood object")


func _check_objects_and_statics() -> void:
	var hero: Hero = $Hero
	var sword := Item.new()
	var shield := Item.new()
	var sent := []
	hero.packed.connect(func(first: Item, items: Array[Item]) -> void: sent.append([first, items]))
	var items: Array[Item] = [sword]
	var returned: Hero = hero.take_all(items, shield)
	_expect_equal(returned, hero, "a method that returns a Blood object")
	_expect_equal(sent, [[sword, [sword, shield]]], "a signal with Blood objects")
	hero.take_all([] as Array[Item], null)
	_expect(sent[1][0] == null and sent[1][1].is_empty(), "a signal without an object: %s" % [sent[1]])
	_expect_errors([], "calls with Blood objects")
	hero.callv("take_all", [[Resource.new()], null])
	_expect_errors(["expected Array[Item], got one with a Resource", "take_all"], "a list with an object of another class")
	_expect_equal(hero.count_nodes([hero, self]), 2, "a list of nodes")
	var ada: Hero = Hero.named("Ada")
	_expect_equal(ada.name, &"Ada", "a static function")
	var twice: Hero = Hero.named("Bo", 2)
	_expect_equal(twice.name, &"BoBo", "a static function with its argument")
	var cy: Hero = ClassDB.class_call_static("Hero", "named", "Cy")
	_expect_equal(cy.name, &"Cy", "a static function by name")
	cy.free()
	_expect_errors([], "static functions")
	_expect_equal(Hero.fail_without_object(), 0, "a static function that stops")
	_expect_errors(["Hero.fail_without_object"], "a static function that stops")
	_expect_equal(hero.sum(1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1), 115, "fifteen arguments and a default")
	_expect_equal(hero.sum(1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 2), 17, "sixteen arguments")
	ada.free()
	twice.free()


func _listed(object: Object, property: String) -> Dictionary:
	for p in object.get_property_list():
		if p.name == property:
			return p
	return {}


# Properties that the class only names while it runs.
func _check_dynamic_properties() -> void:
	var pack := Backpack.new()
	pack.name = "Pack"
	pack.take_asked()
	pack.set("slot_1", 4)
	_expect_equal([pack.get("slot_0"), pack.get("slot_1")], [0, 4], "properties by name")
	pack["slot_0"] = 7
	_expect_equal(pack["slot_0"], 7, "a property with brackets")
	_expect_equal([pack.slots, pack.get("secret"), pack.name], [2, "gold", &"Pack"], "declared properties")
	var asked: PackedStringArray = pack.take_asked()
	_expect(not asked.has("slots") and not asked.has("secret") and asked.has("slot_1"), "`_get` is asked for: %s" % [asked])
	_expect_equal(pack.get("empty"), null, "a property that is null")
	_expect_equal(pack.get("missing"), null, "a property that nobody has")
	pack.set("missing", 1)
	pack.set("slot_0", "many")
	_expect_equal(pack.get("slot_0"), 7, "a value that `_set` refused")
	_expect_errors([], "properties by name")

	var slot := _listed(pack, "slot_1")
	_expect_equal([slot.type, slot.hint, slot.usage], [TYPE_INT, PROPERTY_HINT_NONE, PROPERTY_USAGE_DEFAULT], "a listed number")
	var held := _listed(pack, "held")
	_expect_equal([held.type, held["class_name"], held.hint, held.hint_string],
			[TYPE_OBJECT, &"Texture2D", PROPERTY_HINT_RESOURCE_TYPE, "Texture2D"], "a listed resource")
	_expect_equal(_listed(pack, "note").hint, PROPERTY_HINT_MULTILINE_TEXT, "a listed text")
	_expect(_listed(pack, "slot_2").is_empty(), "there are two slots")
	pack.slots = 3
	_expect(not _listed(pack, "slot_2").is_empty(), "there are three slots")

	_expect(_listed(pack, "secret").usage & PROPERTY_USAGE_EDITOR != 0, "the secret is shown")
	pack.is_locked = true
	_expect(_listed(pack, "secret").usage & PROPERTY_USAGE_EDITOR == 0, "the secret is hidden")
	_expect_equal(_listed(pack, "slots").type, TYPE_INT, "the rest is as it was")

	_expect(pack.property_can_revert("slot_1") and not pack.property_can_revert("held"), "what can be set back")
	_expect_equal(pack.property_get_revert("slot_1"), 1, "the value it is set back to")
	_expect_equal([str(pack), "%s" % pack], ["Backpack with 3 slots", "Backpack with 3 slots"], "the object as a text")
	_expect_errors([], "dynamic properties")
	_expect_equal(pack.get("broken"), null, "a `_get` that stops")
	_expect_errors(["Backpack._get"], "a `_get` that stops")
	pack.set("endless", 1)
	_expect_errors(["Stack overflow"], "a `_set` that sets its own property")
	pack.get("endless")
	_expect_errors(["Stack overflow"], "a `_get` that gets its own property")
	pack.set("slot_0", 7)
	_expect_equal(pack.get("slot_0"), 7, "the object after that")
	_expect_errors([], "the object after that")

	# A scene saves what `_get_property_list` lists.
	var icon := GradientTexture1D.new()
	pack.set("held", icon)
	var scene := PackedScene.new()
	scene.pack(pack)
	pack.free()
	var copy: Backpack = scene.instantiate()
	_expect_equal([copy.get("slot_0"), copy.get("slot_1"), copy.get("held")], [7, 4, icon], "values from a scene")
	copy.free()
	_expect_errors([], "a scene with dynamic properties")


# Fields that hold a node of the scene, in a scene that is there twice.
func _check_scene_fields() -> void:
	var scene: PackedScene = load("res://cockpit.tscn")
	var first: Cockpit = scene.instantiate()
	var second: Cockpit = scene.instantiate()
	add_child(first)
	add_child(second)
	_expect_errors([], "nodes that are there")
	for cockpit: Cockpit in [first, second]:
		_expect_equal(cockpit.describe(), "40.0 40.0 Main true true", "the nodes in `_ready`")
		_expect_equal(cockpit.get_needles(), [cockpit.get_node(^"Left/Needle"), cockpit.get_node(^"Left/Needle"),
				cockpit.get_node(^"Right/Needle")], "each scene has its own nodes")
	first.get_node(^"Right").turn(45.0)
	_expect_equal([first.get_node(^"Left/Needle").rotation_degrees, first.get_node(^"Right/Needle").rotation_degrees,
			second.get_node(^"Right/Needle").rotation_degrees].map(roundi), [30, 45, 0], "a class without `_ready`")

	_expect_equal(first.look_around(), "40.0 Needle Cockpit", "nodes that no field keeps")
	first.look_for_label("Panel/Fual")
	first.look_for_label("Panel")
	_expect_errors([
		"`get_node_as` needs a Label at `Panel/Fual` of %s, but `Panel` has no `Fual`, only `Fuel`" % first.get_path(),
		"`get_node_as` needs a Label at `Panel` of %s, but there is a Panel" % first.get_path(),
	], "nodes to look for that are not there")

	# As with `@onready`, a node that leaves the tree and comes back keeps its fields.
	var fuel: ProgressBar = first.get_node(^"Panel/Fuel")
	remove_child(first)
	fuel.name = "Other"
	add_child(first)
	_expect_equal(first.read_fuel(), 40.0, "a node that has another name now")
	_expect_errors([], "a node that comes back")
	fuel.free()
	_expect_equal(first.read_fuel(), 0.0, "a node that was freed")
	_expect_errors(["freed"], "a node that was freed")
	first.free()
	second.free()

	var wreck := Wreck.new()
	wreck.name = "Wreck"
	var panel := Panel.new()
	panel.name = "Panel"
	wreck.add_child(panel)
	var bar := ProgressBar.new()
	bar.name = "Fuel"
	panel.add_child(bar)
	# A second one of that name, in another place. Nodes from a scene have an owner.
	var other := ProgressBar.new()
	other.name = "Fuel"
	bar.add_child(other)
	for node: Node in [panel, bar, other]:
		node.owner = wreck
	add_child(wreck)
	_expect_errors([
		"`typo` needs a ProgressBar at `Panel/Fual` of /root/Main/Wreck, but `Panel` has no `Fual`, only `Fuel`",
		"`other_class` needs a Label at `Panel` of /root/Main/Wreck, but there is a Panel",
		"`other_optional` needs a Gauge at `Panel` of /root/Main/Wreck, but there is a Panel",
		"`unique` needs a Label at `%Radio` of /root/Main/Wreck, but no node has the unique name `%Radio` there",
		"`lamp` needs a Label of that name below /root/Main/Wreck, and there is none, only `Panel`, `Fuel`",
		"`panel` needs a Label, but there is a Panel of that name below /root/Main/Wreck",
		"`fuel` needs one ProgressBar below /root/Main/Wreck, and 2 nodes have that name: `Panel/Fuel`, `Panel/Fuel/Fuel`. Say which: `@gdblood.Class(node: \"Panel/Fuel\")`",
	], "nodes that are not there")
	_expect(Array(_log.places).any(func(place: String) -> bool: return place.ends_with("scene_parts.blood:%d" % _line_of("Panel/Fual"))),
			"the error names the line of the field: %s" % [_log.places])
	_expect(wreck.goes_on(), "`_ready` runs in spite of the errors")
	wreck.free()

	# Below the copy of a part of a scene no node has an owner. What is inside an instance does not count there either.
	var whole := Node2D.new()
	var shelf := Shelf.new()
	whole.add_child(shelf)
	var lamp := Label.new()
	lamp.name = "Lamp"
	lamp.text = "on"
	shelf.add_child(lamp)
	var gauge: Node = load("res://gauge.tscn").instantiate()
	shelf.add_child(gauge)
	for node: Node in [shelf, lamp, gauge]:
		node.owner = whole
	var row: Shelf = shelf.duplicate()
	_expect(row.get_node(^"Lamp").owner == null, "a copy without owners")
	row.get_node(^"Lamp").text = "copied"
	add_child(whole)
	add_child(row)
	_expect_errors([], "the copy of a part of a scene")
	_expect_equal([shelf.describe(), row.describe()], ["on true", "copied true"], "the nodes of a part and of its copy")
	whole.free()
	row.free()


# The line in the source that has `text`.
func _line_of(text: String) -> int:
	var lines := FileAccess.get_file_as_string(ProjectSettings.globalize_path("res://").path_join("../scene_parts.blood")).split("\n")
	for i in lines.size():
		if lines[i].contains(text):
			return i + 1
	return 0
