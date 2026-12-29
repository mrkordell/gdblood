class_name ErrorLog
extends Logger

# Collects the errors and warnings, so that a check can expect each of them.

var _lock := Mutex.new()
var _messages: PackedStringArray = []
# `file:line` of every error so far.
var places: PackedStringArray = []


func _log_error(_function: String, file: String, line: int, code: String, rationale: String,
		_editor_notify: bool, _error_type: int, _backtraces: Array[ScriptBacktrace]) -> void:
	_lock.lock()
	places.append("%s:%d" % [file, line])
	_messages.append(rationale if rationale else code)
	_lock.unlock()


func take() -> PackedStringArray:
	_lock.lock()
	var taken := _messages
	_messages = []
	_lock.unlock()
	return taken
