@tool
extends RefCounted
## The one accent button in a view: the main button on a sound (Use on, Add,
## Replace on), Make 3 takes, and Update. Filled with the editor's accent
## colour, from the theme, so it follows custom accents and the light theme.
##
##   PrimaryButton.apply(button)           # accent
##   PrimaryButton.apply(button, true)     # accent, no top/bottom padding (the strip)
##   PrimaryButton.clear(button)           # back to the theme's own button
##
## Call it again on NOTIFICATION_THEME_CHANGED: the colours are read once.

const STATES := ["normal", "hover", "pressed", "hover_pressed", "disabled"]
const COLORS := ["font_color", "font_hover_color", "font_pressed_color", "font_hover_pressed_color", "font_focus_color", "font_disabled_color", "icon_normal_color", "icon_hover_color", "icon_pressed_color"]
const META := "soundza_primary"
const Brand := preload("brand.gd")


static func apply(button: Button, tight := false) -> void:
	if not button.is_inside_tree():
		clear(button)
		button.set_meta(META, [])
		return
	var accent := Brand.primary_fill(accent_of(button))
	# Already styled for this accent and padding: nothing to rebuild.
	var done: Variant = button.get_meta(META, [])
	if done is Array and done.size() == 3 and done[0] == accent and done[1] == tight and button.get_theme_stylebox("normal") == done[2]:
		return
	clear(button)
	var text := Color.WHITE if accent.get_luminance() < 0.6 else Color(0.08, 0.08, 0.08)
	var scale := EditorInterface.get_editor_scale() if Engine.is_editor_hint() else 1.0
	var fills := {
		"normal": accent,
		"hover": accent.lightened(0.12),
		"pressed": accent.darkened(0.15),
		"hover_pressed": accent.darkened(0.1),
		"disabled": Color(accent, 0.35),
	}
	for state: String in STATES:
		var base := button.get_theme_stylebox(state)
		var box := StyleBoxFlat.new()
		box.bg_color = fills[state]
		box.set_corner_radius_all(roundi(3 * scale))
		if base != null:
			for side in [SIDE_LEFT, SIDE_TOP, SIDE_RIGHT, SIDE_BOTTOM]:
				box.set_content_margin(side, base.get_content_margin(side))
		if tight:
			box.content_margin_top = 0
			box.content_margin_bottom = 0
		button.add_theme_stylebox_override(state, box)
	for color: String in COLORS:
		button.add_theme_color_override(color, Color(text, 0.6) if color == "font_disabled_color" else text)
	button.set_meta(META, [accent, tight, button.get_theme_stylebox("normal")])


static func clear(button: Button) -> void:
	if not button.has_meta(META):
		return
	button.remove_meta(META)
	for state: String in STATES:
		button.remove_theme_stylebox_override(state)
	for color: String in COLORS:
		button.remove_theme_color_override(color)


static func is_primary(button: Button) -> bool:
	return button.has_meta(META)


static func accent_of(control: Control) -> Color:
	if control.has_theme_color("accent_color", "Editor"):
		return control.get_theme_color("accent_color", "Editor")
	return Color(0.44, 0.73, 0.98)
