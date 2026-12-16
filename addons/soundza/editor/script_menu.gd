@tool
extends RefCounted
## Right-click in the script editor's code (Godot 4.4+): on a word that names
## a sound (`jump_sound`, `$JumpSound`, `hit_sfx`), "Find a sound for "jump"".
## Compiled from SOURCE only once the slot exists (see file_menu.gd: 4.3
## can't even parse a file extending EditorContextMenuPlugin).

const FileMenu := preload("file_menu.gd")
const SLOT := "CONTEXT_SLOT_SCRIPT_EDITOR_CODE"

const SOURCE := """@tool
extends EditorContextMenuPlugin

var _describe: Callable
var _find: Callable
var _icon: Texture2D


func _init(describe: Callable, find: Callable, icon: Texture2D) -> void:
	_describe = describe
	_find = find
	_icon = icon


func _items(_paths: PackedStringArray) -> void:
	var item: Dictionary = _describe.call()
	if item.is_empty():
		return
	add_context_menu_item(item.label, func(_code: Variant) -> void: _find.call(item), _icon)
"""


static func available() -> bool:
	return FileMenu.has_slot(SLOT)


static func slot() -> int:
	return ClassDB.class_get_integer_constant("EditorContextMenuPlugin", SLOT)


## A new menu plugin, or null before Godot 4.4.
## - describe: Callable() -> {"word", "query", "label"} for the word under
##   the caret, or {} when it doesn't name a sound;
## - find: Callable(item: Dictionary).
static func create(describe: Callable, find: Callable, icon: Texture2D) -> Object:
	return FileMenu.build(SOURCE, SLOT, [describe, find, icon])
