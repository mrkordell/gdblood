extends RefCounted
# Lets few frames pass in a second, as a game that nobody looks at runs beside other people's work. Godot's own limit
# does not count with --fixed-fps, which gives all frames the same length and otherwise runs as fast as it can.

var next_us := 0
var length_us := 1000000 / maxi(int(OS.get_environment("GDBLOOD_MAX_FPS")), 1)


# Call it once in each frame.
func wait() -> void:
	var now := Time.get_ticks_usec()
	if now < next_us:
		OS.delay_usec(next_us - now)
	# A frame that came late, or after a pause, does not let the ones after it hurry.
	next_us = maxi(next_us, now) + length_us
