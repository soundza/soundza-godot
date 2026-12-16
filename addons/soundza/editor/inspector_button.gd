@tool
extends EditorInspectorPlugin
## "Find a sound on soundza" in the Inspector, right under every empty
## AudioStream property of a node: an audio player's Stream, and exported
## variables on scripts (`@export var hit_sound: AudioStream`). It hides
## itself once the property has a sound (Use on, a drop, a pick) and comes
## back if it's cleared. Use on then targets that property.
##
## The first button shown in a project has a one-line hint under it, once.

const UseOn := preload("../import/use_on.gd")
const NodeQuery := preload("node_query.gd")

const BUTTON_NAME := "SoundzaFindSound"
const HINT_SECTION := "soundza"
const HINT_KEY := "inspector_hint_seen"
const HINT_TEXT := "Search for a sound to put in this slot."
## How often a button checks whether its property is still empty.
const CHECK_SEC := 0.25

## Called with (node, property name) when a button is pressed.
var _on_pressed: Callable
var _icon: Texture2D


func _init(on_pressed: Callable, icon: Texture2D) -> void:
	_on_pressed = on_pressed
	_icon = icon


func _can_handle(object: Object) -> bool:
	return object is Node


func _parse_property(object: Object, type: Variant.Type, name: String, hint: PropertyHint, hint_string: String, _usage: int, _wide: bool) -> bool:
	if object is Node and UseOn.is_stream_hint(type, hint, hint_string):
		add_custom_control(FindButton.new(object, name, _on_pressed, _icon))
	return false


## The button. Shown only while its property is empty.
class FindButton extends MarginContainer:
	var target: Node
	var property: String
	var button: Button
	var hint: Label

	func _init(node: Node, property_name: String, on_pressed: Callable, icon: Texture2D) -> void:
		target = node
		property = property_name
		name = BUTTON_NAME
		add_theme_constant_override("margin_top", 4)
		add_theme_constant_override("margin_bottom", 4)
		var box := VBoxContainer.new()
		add_child(box)
		button = Button.new()
		button.text = "Find a sound on soundza"
		button.icon = icon
		var query := query_for(node, property_name)
		button.tooltip_text = ("Search soundza for \"%s\"" % query if not query.is_empty() else "Search soundza") + ", then press Use on to fill this slot."
		button.pressed.connect(func() -> void:
			# A button left on screen after the plugin was turned off does nothing.
			if is_instance_valid(target) and on_pressed.is_valid():
				on_pressed.call(target, property))
		box.add_child(button)
		hint = Label.new()
		hint.name = "Hint"
		hint.text = HINT_TEXT
		hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		hint.visible = false
		box.add_child(hint)
		var timer := Timer.new()
		timer.wait_time = CHECK_SEC
		timer.autostart = true
		timer.timeout.connect(_update)
		add_child(timer)
		_update()

	func _ready() -> void:
		_update()
		# The hint, once per project, under the first button that shows.
		if visible and not hint_seen():
			hint.visible = true
			_mark_hint_seen()
		var font_color := get_theme_color("font_color", "Label")
		hint.add_theme_color_override("font_color", Color(font_color, 0.6))
		_move_under_property.call_deferred()

	## The Inspector puts a plugin's control above its property; this moves
	## it under, so the slot it fills comes first. Left where it is if the
	## property's editor isn't the next one.
	func _move_under_property() -> void:
		var parent := get_parent()
		if parent == null or is_queued_for_deletion():
			return
		for i in range(get_index() + 1, mini(get_index() + 3, parent.get_child_count())):
			var sibling := parent.get_child(i)
			if sibling is EditorProperty and (sibling as EditorProperty).get_edited_property() == StringName(property):
				parent.move_child(self, i)
				return

	## The property editor this button sits under, or null (for the tests).
	func property_editor() -> EditorProperty:
		var parent := get_parent()
		if parent == null or get_index() == 0:
			return null
		var before := parent.get_child(get_index() - 1)
		return before as EditorProperty if before is EditorProperty else null

	func _update() -> void:
		visible = is_instance_valid(target) and target.get(property) == null

	## The search a button runs: from the node's name for a player's stream
	## ("JumpSound" -> "jump"), from the property's name otherwise ("hit_sound"
	## -> "hit"), falling back to the node's name.
	static func query_for(node: Node, property: String) -> String:
		var parent := node.get_parent()
		var from_node := NodeQuery.for_node(String(node.name), String(parent.name) if parent != null else "")
		if property == "stream" and UseOn.is_player(node):
			return from_node
		var from_property := NodeQuery.from_name(property)
		return from_property if not from_property.is_empty() else from_node

	## Whether the first-time hint was shown in this project.
	static func hint_seen() -> bool:
		if not Engine.is_editor_hint():
			return true
		return bool(EditorInterface.get_editor_settings().get_project_metadata(HINT_SECTION, HINT_KEY, false))

	static func _mark_hint_seen() -> void:
		if Engine.is_editor_hint():
			EditorInterface.get_editor_settings().set_project_metadata(HINT_SECTION, HINT_KEY, true)
