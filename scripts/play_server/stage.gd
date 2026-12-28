extends Control
# What `play_server_test.py` plays with: one of everything that a command may meet.

const FAR := Vector2(5000, 10)

var bought := 0
var presses: Array = []          # [frame, key, ctrl, is_down]
var drawn := 0
var deep := 0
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
	while true:
		await RenderingServer.frame_post_draw
		drawn += 1


func _unhandled_key_input(event: InputEvent) -> void:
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
