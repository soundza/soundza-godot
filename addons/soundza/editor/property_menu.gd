@tool
extends RefCounted
## Right-click on an Inspector property (Godot 4.7+): "Find a sound on
## Soundza" on any AudioStream property of a node, empty or not. Use on then
## targets that property. Compiled from SOURCE only once the slot exists
## (see file_menu.gd).

const FileMenu := preload("file_menu.gd")
const SLOT := "CONTEXT_SLOT_INSPECTOR_PROPERTY"

## `paths` is [the edited object's instance id, the property's path]: what
## the older _popup_menu gets, and what FileMenu.build() makes from the newer
## _get_menu_options' data (object, property_name).
const SOURCE := """@tool
extends EditorContextMenuPlugin

var _describe: Callable
var _find: Callable
var _icon: Texture2D


func _init(describe: Callable, find: Callable, icon: Texture2D) -> void:
	_describe = describe
	_find = find
	_icon = icon


func _items(paths: PackedStringArray) -> void:
	var item: Dictionary = _describe.call(paths)
	if item.is_empty():
		return
	add_context_menu_item("Find a sound on soundza", func(_property: Variant) -> void: _find.call(item), _icon)
"""


static func available() -> bool:
	return FileMenu.has_slot(SLOT)


static func slot() -> int:
	return ClassDB.class_get_integer_constant("EditorContextMenuPlugin", SLOT)


## A new menu plugin, or null before Godot 4.7.
## - describe: Callable(paths: PackedStringArray) -> {"node", "property"}
##   for an AudioStream property of a node, else {};
## - find: Callable(item: Dictionary).
static func create(describe: Callable, find: Callable, icon: Texture2D) -> Object:
	return FileMenu.build(SOURCE, SLOT, [describe, find, icon],
		"PackedStringArray([str((data.get(&\"object\") as Object).get_instance_id()), String(data.get(&\"property_name\", \"\"))]) if data.get(&\"object\") is Object else PackedStringArray()")
