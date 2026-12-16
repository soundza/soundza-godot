@tool
extends Control
## A thin progress line under the row that's playing: the editor's accent on
## a muted track, moving with the preview. Clicking or dragging on it seeks
## there, so the end of a long loop (and its join) is a click away. Hidden
## when the sound isn't playing, and when the preview can't seek.

const Preview := preload("../preview.gd")

## The sound this line follows (a result's id, or the pinned sound's).
var sound_id := ""

var _preview: Preview
var _scale := 1.0


func _init(preview: Preview, id: String) -> void:
	name = "Progress"
	_preview = preview
	sound_id = id
	if Engine.is_editor_hint():
		_scale = EditorInterface.get_editor_scale()
	# Taller than the line it draws, so it's easy to hit.
	custom_minimum_size.y = 8.0 * _scale
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	mouse_filter = Control.MOUSE_FILTER_STOP
	mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	tooltip_text = "Click to jump there"
	visible = false
	set_process(false)


## Shows the line while its sound plays and can seek; call when the preview's
## state changes.
func sync() -> void:
	var on := is_shown()
	visible = on
	set_process(on)
	if on:
		queue_redraw()


func is_shown() -> bool:
	return is_instance_valid(_preview) and not sound_id.is_empty() and _preview.current_id() == sound_id \
		and _preview.state_of(sound_id) == "playing" and _preview.can_seek()


## How far through the sound playback is, 0 to 1.
func fraction() -> float:
	if not is_instance_valid(_preview) or _preview.length() <= 0.0:
		return 0.0
	return clampf(_preview.position() / _preview.length(), 0.0, 1.0)


## Seeks to `at` (0 to 1) of the way through.
func seek_to(at: float) -> void:
	if is_shown():
		_preview.seek(clampf(at, 0.0, 1.0) * _preview.length())
		queue_redraw()


func _process(_delta: float) -> void:
	if not is_shown():
		sync()
		return
	queue_redraw()


func _gui_input(event: InputEvent) -> void:
	var press: bool = event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed
	var drag: bool = event is InputEventMouseMotion and (event.button_mask & MOUSE_BUTTON_MASK_LEFT) != 0
	if (press or drag) and size.x > 0.0:
		seek_to(event.position.x / size.x)
		accept_event()


func _draw() -> void:
	var thickness := maxf(2.0, roundf(2.0 * _scale))
	var y := size.y - thickness - roundf(1.0 * _scale)
	var font := get_theme_color("font_color", "Label")
	draw_rect(Rect2(0.0, y, size.x, thickness), Color(font, 0.15))
	var accent := get_theme_color("accent_color", "Editor") if has_theme_color("accent_color", "Editor") else Color(0.44, 0.62, 0.95)
	draw_rect(Rect2(0.0, y, size.x * fraction(), thickness), accent)
