@tool
extends RefCounted
## The FileSystem dock's right-click items, on one audio file:
## - "Find similar on soundza": searches for the sound's title when it came
##   from Soundza, else for the words in the file name.
## - "Open on soundza.com": the sound's page, for a file Soundza added.
##
## EditorContextMenuPlugin is Godot 4.4+, and Godot 4.3 reports a parse error
## for any .gd file in the project that extends it, even one never loaded.
## So the plugin's script is compiled here from SOURCE, only once
## available() says the class exists.

const SOURCE := """@tool
extends EditorContextMenuPlugin

var _describe: Callable
var _find_similar: Callable
var _open_page: Callable
var _icon: Texture2D


func _init(describe: Callable, find_similar: Callable, open_page: Callable, icon: Texture2D) -> void:
	_describe = describe
	_find_similar = find_similar
	_open_page = open_page
	_icon = icon


func _items(paths: PackedStringArray) -> void:
	var item: Dictionary = _describe.call(paths)
	if item.is_empty():
		return
	add_context_menu_item("Find similar on soundza", func(_selected: Variant) -> void: _find_similar.call(item.query), _icon)
	if not String(item.url).is_empty():
		add_context_menu_item("Open on soundza.com", func(_selected: Variant) -> void: _open_page.call(item.url), _icon)
"""


static func available() -> bool:
	return ClassDB.class_exists("EditorContextMenuPlugin")


## EditorContextMenuPlugin.CONTEXT_SLOT_FILESYSTEM, for add_context_menu_plugin().
static func slot() -> int:
	return ClassDB.class_get_integer_constant("EditorContextMenuPlugin", "CONTEXT_SLOT_FILESYSTEM")


## Whether this editor has the right-click slot `constant_name` (the script
## editor's is 4.4+, the Inspector property's 4.7+).
static func has_slot(constant_name: String) -> bool:
	return available() and ClassDB.class_has_integer_constant("EditorContextMenuPlugin", constant_name)


## Whether this editor calls _get_menu_options(data), the newer hook. Godot
## then still calls the deprecated _popup_menu(paths) too, unless it was
## built without deprecated APIs, so a plugin overrides only one of them:
## two would add every item twice.
static func has_menu_options() -> bool:
	if not available():
		return false
	for method: Dictionary in ClassDB.class_get_method_list("EditorContextMenuPlugin", true):
		if method.name == "_get_menu_options":
			return true
	return false


## Compiles `source` (a script extending EditorContextMenuPlugin, with its
## items added in `func _items(paths: PackedStringArray)`) and makes one with
## `args`, or null when the slot `constant_name` isn't there. Shared with
## script_menu.gd and property_menu.gd.
## `paths_from_data` is a GDScript expression turning the newer hook's `data`
## into the same `paths` the older one gets.
static func build(source: String, constant_name: String, args: Array, paths_from_data := "PackedStringArray()") -> Object:
	if not has_slot(constant_name):
		return null
	if has_menu_options():
		source += "\n\nfunc _get_menu_options(data) -> void:\n\t_items(%s)\n" % paths_from_data
	else:
		source += "\n\nfunc _popup_menu(paths: PackedStringArray) -> void:\n\t_items(paths)\n"
	var script := GDScript.new()
	script.source_code = source
	if script.reload() != OK:
		return null
	return script.callv("new", args)


## A new menu plugin, or null before Godot 4.4.
## - describe: Callable(paths: PackedStringArray) -> {"query", "url"}, or {}
##   when the selection isn't one audio file;
## - find_similar: Callable(query: String);
## - open_page: Callable(url: String);
## - icon: the plugin's icon, as the other right-click items have.
static func create(describe: Callable, find_similar: Callable, open_page: Callable, icon: Texture2D = null) -> Object:
	return build(SOURCE, "CONTEXT_SLOT_FILESYSTEM", [describe, find_similar, open_page, icon],
		"PackedStringArray(data.get(&\"selected_files\", PackedStringArray()))")
