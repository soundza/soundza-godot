@tool
extends Node
## Ways into Soundza from the rest of the editor:
## - the Inspector button on any empty AudioStream property: a player's
##   Stream, or an exported `hit_sound` on a script (inspector_button.gd);
## - command palette entries;
## - FileSystem right-click items on audio files (file_menu.gd, Godot 4.4+);
## - right-click in code on a word like `jump_sound` or `$JumpSound`: "Find a
##   sound for "jump"" (script_menu.gd, Godot 4.4+);
## - right-click on an AudioStream property in the Inspector: "Find a sound
##   on Soundza" (property_menu.gd, Godot 4.7+).
## Right-click slots are checked at runtime, so 4.3 loads without them.
##
## Each searches in the nearest view (_view()). A search for a node's
## property also selects that node and tells the importer to target that
## property (importer.set_property_target()), so Use on puts the sound
## right there. Each search says where it started (Client client_header():
## "from/inspector", "from/palette", "from/filesystem", "from/script",
## "from/property"), so Inspector searches can be counted against all plugin
## searches.
##
## The first time the plugin is turned on in a project, it says so once: a
## toast on 4.4+, a line in the dock on 4.3 (_welcome()).
##
## Hooks used in other files: main_screen.search(text, source) and
## main_screen.focus_search(), search_view.show_line() (through notify.gd).
##
## No drag and drop from results: Godot asks for the drag data when the drag
## starts, before a sound could be downloaded, and its drop targets only take
## files already imported. Use on covers the same need.

const Settings := preload("../settings.gd")
const UseOn := preload("../import/use_on.gd")
const Paths := preload("../import/paths.gd")
const Records := preload("../import/records.gd")
const NodeQuery := preload("node_query.gd")
const InspectorButton := preload("inspector_button.gd")
const FileMenu := preload("file_menu.gd")
const ScriptMenu := preload("script_menu.gd")
const PropertyMenu := preload("property_menu.gd")
const Notify := preload("notify.gd")
const Links := preload("../links.gd")

## Leading words in code names that say what's done with a sound.
const CODE_VERBS := ["play", "stop", "get", "set", "load", "start", "trigger", "on"]
const META_SECTION := "soundza"
const WELCOMED := "welcomed"
## The line in the dock, and the toast,
## which shows in a corner where "here" would point at nothing.
const WELCOME_TEXT := "soundza is ready. Search sounds here, or open the Sounds tab."
const WELCOME_TOAST := "soundza is ready. Search sounds in the dock, or open the Sounds tab."

## The Sounds tab's name in the editor's top bar (plugin.gd _get_plugin_name).
const MAIN_SCREEN := "Sounds"
const AUDIO_EXTENSIONS := ["wav", "ogg", "mp3"]
## Command palette entries: key -> [name, method].
const COMMANDS := {
	"soundza/find_a_sound": ["soundza: Find a sound", "find_a_sound"],
	"soundza/find_a_sound_for_selected_node": ["soundza: Find a sound for this node", "find_for_selection"],
}

var _plugin: EditorPlugin
var _settings: Settings
## The Sounds tab (ui/main_screen.gd): search(), focus_search().
var _main_screen: Control
var _inspector: EditorInspectorPlugin
var _file_menu: Object
var _script_menu: Object
var _property_menu: Object
var _commands: Array[String] = []
## The dock (dock/dock.gd sets it while the dock exists). The one decision:
## searches go to the Sounds tab while it's the current main screen, else to
## the dock while it's on screen (so the scene stays in view), else to the
## tab. See _view().
var dock: Control


func _init(plugin: EditorPlugin, settings: Settings, main_screen: Control) -> void:
	_plugin = plugin
	_settings = settings
	_main_screen = main_screen
	name = "SoundzaEditorHooks"


func _enter_tree() -> void:
	_inspector = InspectorButton.new(func(node: Node, property: String) -> void: find_for_property(node, property, "inspector"), _plugin._get_plugin_icon())
	_plugin.add_inspector_plugin(_inspector)

	var palette := EditorInterface.get_command_palette()
	for key: String in COMMANDS:
		palette.add_command(COMMANDS[key][0], key, Callable(self, COMMANDS[key][1]))
		_commands.append(key)

	# Godot 4.4+ only; on 4.3 the right-click items aren't there.
	_file_menu = FileMenu.create(describe_files, find_similar, _open_link, _plugin._get_plugin_icon())
	if _file_menu != null:
		_plugin.call("add_context_menu_plugin", FileMenu.slot(), _file_menu)
	# Godot 4.4+: in the script editor's code.
	_script_menu = ScriptMenu.create(describe_code_word, find_for_word, _plugin._get_plugin_icon())
	if _script_menu != null:
		_plugin.call("add_context_menu_plugin", ScriptMenu.slot(), _script_menu)
	# Godot 4.7+: on an Inspector property.
	_property_menu = PropertyMenu.create(describe_property, func(item: Dictionary) -> void: find_for_property(item.node, item.property, "property"), _plugin._get_plugin_icon())
	if _property_menu != null:
		_plugin.call("add_context_menu_plugin", PropertyMenu.slot(), _property_menu)
	_welcome.call_deferred()


func _exit_tree() -> void:
	if _inspector != null:
		_plugin.remove_inspector_plugin(_inspector)
		_inspector = null
	var palette := EditorInterface.get_command_palette()
	for key in _commands:
		palette.remove_command(key)
	_commands.clear()
	for menu: Object in [_file_menu, _script_menu, _property_menu]:
		if menu != null:
			_plugin.call("remove_context_menu_plugin", menu)
	_file_menu = null
	_script_menu = null
	_property_menu = null


## Whether the right-click items were added (for the tests).
func file_menu_added() -> bool:
	return _file_menu != null


func script_menu_added() -> bool:
	return _script_menu != null


func property_menu_added() -> bool:
	return _property_menu != null


# --- entry points ------------------------------------------------------------

## Command palette "Find a sound": the dock or the Sounds tab (_view()), with the cursor in the
## search field.
func find_a_sound() -> void:
	var view := _view()
	if view == _main_screen:
		open_tab()
	view.focus_search()


## Command palette "Find a sound for this node": as the Inspector
## button for a selected audio player. Any other one node searches for its
## name; with no single node selected, it's "Find a sound".
func find_for_selection() -> void:
	var nodes := EditorInterface.get_selection().get_selected_nodes()
	if nodes.size() != 1:
		find_a_sound()
		return
	await find_for_node(nodes[0], "palette")


## The Inspector button (and the palette's selected-node entry): selects
## `node` (so Use on targets it), opens the Sounds tab and searches for a
## guess from its name. `source`: see search().
func find_for_node(node: Node, source := "inspector") -> void:
	if not is_instance_valid(node):
		return
	if UseOn.is_player(node) and _in_edited_scene(node):
		var selection := EditorInterface.get_selection()
		var selected := selection.get_selected_nodes()
		if selected.size() != 1 or selected[0] != node:
			selection.clear()
			selection.add_node(node)
	var parent := node.get_parent()
	var query := NodeQuery.for_node(String(node.name), String(parent.name) if parent != null else "")
	if query.is_empty():
		find_a_sound()
		return
	await search(query, source)


## The Inspector button and the property right-click: selects `node`, has
## Use on target `property` on it (the importer), and searches for a guess
## from the property's name ("hit_sound" -> "hit"), or the node's for a
## player's stream.
func find_for_property(node: Node, property: String, source := "inspector") -> void:
	if not is_instance_valid(node):
		return
	if _in_edited_scene(node):
		var selection := EditorInterface.get_selection()
		var selected := selection.get_selected_nodes()
		if selected.size() != 1 or selected[0] != node:
			selection.clear()
			selection.add_node(node)
		var importer := _plugin.get_node_or_null("SoundzaImporter")
		if importer != null and importer.has_method("set_property_target"):
			importer.set_property_target(node, property)
	var query := InspectorButton.FindButton.query_for(node, property)
	if query.is_empty():
		find_a_sound()
		return
	await search(query, source)


## "Open on soundza.com" in the FileSystem menu: the link from .soundza.json.
func _open_link(url: String) -> void:
	Links.open(url)


## Right-click "Find similar on Soundza".
func find_similar(query: String) -> void:
	await search(query, "filesystem")


## The script editor's right-click: the word under the caret, when it names
## a sound. {"word", "query", "label"}, or {}.
func describe_code_word() -> Dictionary:
	var editor := EditorInterface.get_script_editor().get_current_editor()
	if editor == null:
		return {}
	var code := editor.get_base_editor() as TextEdit
	if code == null:
		return {}
	var word := code.get_word_under_caret(0)
	if word.is_empty():
		word = code.get_word_at_pos(code.get_local_mouse_pos())
	return describe_word(word)


## {"word", "query", "label": 'Find a sound for "jump"'} for a word in code
## that names a sound (NodeQuery.names_a_sound), else {}.
static func describe_word(word: String) -> Dictionary:
	word = word.strip_edges().trim_prefix("$").trim_prefix("%")
	if word.is_empty() or not NodeQuery.names_a_sound(word):
		return {}
	var words := NodeQuery.from_name(word).split(" ", false)
	# What the code does with the sound isn't what it sounds like:
	# play_jump_sfx -> "jump", get_hit_sound -> "hit".
	while words.size() > 1 and words[0] in CODE_VERBS:
		words.remove_at(0)
	var query := " ".join(words)
	if query.is_empty():
		return {}
	return {"word": word, "query": query, "label": "Find a sound for \"%s\"" % query}


## "Find a sound for …" from code. The word can name a property
## (`@export var jump_sound: AudioStream` on the selected node, or on a node
## in the scene running this script) or a player (`$JumpSound`); then Use on
## targets it. Otherwise it just searches.
func find_for_word(item: Dictionary) -> void:
	var word := String(item.get("word", ""))
	var target := _node_with_property(word)
	if target != null:
		await find_for_property(target, word, "script")
		return
	var root := EditorInterface.get_edited_scene_root()
	var named := root.find_child(word, true, false) if root != null else null
	if named == null and root != null and String(root.name) == word:
		named = root
	if named != null and UseOn.is_player(named):
		await find_for_property(named, "stream", "script")
		return
	await search(String(item.get("query", "")), "script")


## The Inspector property right-click: {"node", "property"} for an
## AudioStream property of a node in the edited scene, else {}. `paths` is
## [instance id, property path].
func describe_property(paths: PackedStringArray) -> Dictionary:
	if paths.size() < 2 or not paths[0].is_valid_int():
		return {}
	var object := instance_from_id(int(paths[0]))
	if not object is Node or not _in_edited_scene(object):
		return {}
	var property := paths[1]
	if not UseOn.is_stream_property(object, property):
		return {}
	return {"node": object, "property": property}


## Searches for `query` in the dock or the Sounds tab (_view()). `source` is where in the
## editor the search started, sent in X-Soundza-Client as " from/<source>".
func search(query: String, source := "") -> void:
	var view := _view()
	if view == _main_screen:
		open_tab()
	await view.search(query, source)


## The first time the plugin runs in a project: one toast on 4.4+, else one
## line in the dock (or the Sounds tab's view when the dock is off). Never
## opens the tab or switches screens. Remembered in the project metadata.
func _welcome() -> void:
	if not Engine.is_editor_hint() or not is_inside_tree():
		return
	var editor_settings := EditorInterface.get_editor_settings()
	if bool(editor_settings.get_project_metadata(META_SECTION, WELCOMED, false)):
		return
	editor_settings.set_project_metadata(META_SECTION, WELCOMED, true)
	if Notify.toasts_available():
		Notify.confirm(WELCOME_TOAST, [], null)
		return
	# 4.3: a line in the dock, else in the Sounds tab's view, where it stays
	# until ✕ so it's seen the next time the tab opens.
	var view: Control = dock.search_view() if is_instance_valid(dock) and dock.has_method("search_view") else _main_screen.search_view()
	Notify.line_in(view, WELCOME_TEXT, [])


## The node `property` (an AudioStream property) is on: the selected node,
## else a node in the edited scene whose script is the one open in the
## script editor. Null when none has it.
func _node_with_property(property: String) -> Node:
	var candidates: Array = EditorInterface.get_selection().get_selected_nodes()
	var script := EditorInterface.get_script_editor().get_current_script()
	var root := EditorInterface.get_edited_scene_root()
	if root != null and script != null:
		candidates.append(root)
		candidates.append_array(root.find_children("*", "", true, false).filter(func(node: Node) -> bool: return node.get_script() == script))
	for node: Variant in candidates:
		if node is Node and _in_edited_scene(node) and UseOn.is_stream_property(node, property):
			return node
	return null


## Where a search goes: the Sounds tab while you're looking at it, else the
## dock while it's visible, else the tab.
func _view() -> Control:
	if _main_screen.is_visible_in_tree():
		return _main_screen
	return dock if is_instance_valid(dock) and dock.is_visible_in_tree() else _main_screen


func open_tab() -> void:
	EditorInterface.set_main_screen_editor(MAIN_SCREEN)


## What the right-click menu offers for `paths`: {"query", "url"} for one
## audio file (url only when Soundza added it), else {}.
func describe_files(paths: PackedStringArray) -> Dictionary:
	if paths.size() != 1:
		return {}
	var path := paths[0]
	var entry := _record_for(path)
	if entry.is_empty() and not path.get_extension().to_lower() in AUDIO_EXTENSIONS:
		return {}
	var title := String(entry.get("title", "")) if entry.get("title") is String else ""
	var query := title.strip_edges() if not title.strip_edges().is_empty() else NodeQuery.for_file(path)
	if query.is_empty():
		return {}
	var url: Variant = entry.get("url")
	return {"query": query, "url": url if _is_soundza_page(url) else ""}


# --- helpers -----------------------------------------------------------------

## The `.soundza.json` entry for `path` (a file Soundza added, or one take of
## a set), or {}. Reads the file without changing it.
func _record_for(path: String) -> Dictionary:
	var file := Records.home().path_join(Records.RECORD_FILE)
	if not FileAccess.file_exists(file):
		return {}
	var json := JSON.new()
	if json.parse(FileAccess.get_file_as_string(file)) != OK or not json.data is Dictionary:
		return {}
	var sounds: Variant = json.data.get("sounds")
	if not sounds is Array:
		return {}
	for entry: Variant in sounds:
		if not entry is Dictionary:
			continue
		if entry.get("file") == path:
			return entry
		var takes: Variant = entry.get("takes")
		if takes is Array:
			for take: Variant in takes:
				if take is Dictionary and take.get("file") == path:
					return entry
	return {}


## Whether `url` is a soundza.com page. `.soundza.json` is a project file
## (it can come with a cloned repo), so "Open on soundza.com" opens nothing else.
static func _is_soundza_page(url: Variant) -> bool:
	if not url is String:
		return false
	for host in ["https://soundza.com/", "https://www.soundza.com/"]:
		if String(url).begins_with(host):
			return true
	return false


static func _in_edited_scene(node: Node) -> bool:
	var root := EditorInterface.get_edited_scene_root()
	if root == null or not (node == root or root.is_ancestor_of(node)):
		return false
	# Inside an instanced scene, a change is saved only if every instance
	# between the node and the scene root has Editable Children on. Each
	# owner is checked to be under the root first, so is_editable_instance()
	# never logs an error.
	var owner := node.owner if node != root else root
	while owner != root:
		if owner == null or not root.is_ancestor_of(owner) or not root.is_editable_instance(owner):
			return false
		owner = owner.owner
	return true
