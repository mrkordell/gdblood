class_name ErrorLog
extends Logger

# Collects the errors and warnings, so that a check can expect each of them.

var _lock := Mutex.new()
var _messages: PackedStringArray = []


func _log_error(_function: String, _file: String, _line: int, code: String, rationale: String,
		_editor_notify: bool, _error_type: int, _backtraces: Array[ScriptBacktrace]) -> void:
	_lock.lock()
	_messages.append(rationale if rationale else code)
	_lock.unlock()


func take() -> PackedStringArray:
	_lock.lock()
	var taken := _messages
	_messages = []
	_lock.unlock()
	return taken
