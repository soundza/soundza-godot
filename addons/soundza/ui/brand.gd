@tool
extends RefCounted
## The soundza mark (public/logo-icon.svg: five rounded bars, short, middle,
## tall, middle, short) drawn as a 16 px editor icon: one colour, bars 2 px
## wide with 1 px between, on whole pixels so it stays sharp.
##
## It's the plugin's icon (plugin.gd _get_plugin_icon): the Sounds button in
## the top bar, the dock's tab, the Inspector button and the right-click
## items. The Sounds tab's header shows it next to "soundza".

## #e0e0e0, the editor's own icon colour on a dark theme.
const MARK_SVG := """<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 16 16">
<g fill="#e0e0e0">
<rect x="1" y="6" width="2" height="4" rx="1"/>
<rect x="4" y="4" width="2" height="8" rx="1"/>
<rect x="7" y="1" width="2" height="14" rx="1"/>
<rect x="10" y="4" width="2" height="8" rx="1"/>
<rect x="13" y="6" width="2" height="4" rx="1"/>
</g>
</svg>"""
## What Godot turns #e0e0e0 into on a light editor theme.
const LIGHT_THEME_COLOR := "#414042"
## soundza purple, and a lighter tint of it that reads on a dark editor.
const PURPLE := "#4F3AF0"
const PURPLE_ON_DARK := "#8C7DFF"

## Brand colour on (an option Sean is choosing between): the header mark in
## purple, and the one primary button per row or state filled purple
## instead of the editor's accent. Never backgrounds, borders, tabs or text.
## Off: the mark in the editor's icon colour, buttons in its accent.
static var purple := false


## The mark in `color` (an SVG colour), `scale` times 16 px.
static func mark(color := "#e0e0e0", scale := 1.0) -> Texture2D:
	var image := Image.new()
	image.load_svg_from_string(MARK_SVG.replace("#e0e0e0", color), scale)
	return ImageTexture.create_from_image(image)


## Whether the editor theme is light.
static func light_theme() -> bool:
	if not Engine.is_editor_hint():
		return false
	var base: Variant = EditorInterface.get_editor_settings().get_setting("interface/theme/base_color")
	return base is Color and base.get_luminance() > 0.5


## The mark for the Sounds tab's header: purple when `purple` is on (the
## lighter tint on a dark theme), else as the editor's icons are drawn.
static func header_mark() -> Texture2D:
	if not purple:
		return editor_mark()
	var scale := EditorInterface.get_editor_scale() if Engine.is_editor_hint() else 1.0
	return mark(PURPLE if light_theme() else PURPLE_ON_DARK, scale)


## The fill for the one primary button: purple when `purple` is on.
static func primary_fill(accent: Color) -> Color:
	return Color(PURPLE) if purple else accent


## The mark as the editor's own icons are drawn: light on a dark theme, dark
## on a light one (Godot redraws its icons the same way).
static func editor_mark() -> Texture2D:
	var scale := EditorInterface.get_editor_scale() if Engine.is_editor_hint() else 1.0
	return mark(LIGHT_THEME_COLOR if light_theme() else "#e0e0e0", scale)
