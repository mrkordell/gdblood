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
	_expect_errors([], "checks without an error")
	OS.remove_logger(_log)
	print("GDBLOOD_INSPECTOR_GAME_%s: %d checks passed, %d failed" % ["OK" if _failures == 0 else "FAILED", _passed, _failures])
	get_tree().quit(0 if _failures == 0 else 1)


func _check_lifecycle() -> void:
	var ran: PackedStringArray = Engine.get_meta("blood_ran")
	_expect(ran.has("GameTimer._ready Timer") and ran.has("PreviewMarker._ready 9.0"), "both classes run in the game: %s" % [ran])
	_expect_equal($Timer.get_doubled(), 9.0, "a value of the scene")
	_expect_equal($Marker.make_timer(), 3.0, "one class makes an object of the other")
