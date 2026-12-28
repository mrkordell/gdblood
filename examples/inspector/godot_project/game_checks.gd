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
	_check_objects_in_structs()
	_check_objects_and_statics()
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
	_expect_equal(hero.get_route(), [$Waypoint] as Array[Node2D], "a list of nodes")
	_expect_equal(hero.get_prices(), {"rope": 3}, "a dictionary")
	var bag: Array[Item] = hero.get_bag()
	_expect_equal(bag.size(), 2, "a list that GDScript keeps as `Array[Item]`")
	_expect_errors([], "values that fit")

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
