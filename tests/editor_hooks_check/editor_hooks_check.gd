@tool
extends EditorPlugin
## Test only. tests/run.sh starts a headless editor with this plugin enabled,
## against the mock's "guest" scenario. It turns the Soundza plugin on and
## checks the editor hooks (G4):
## - the searches guessed from node and file names;
## - the Inspector button: shown on an empty audio player only, searches for
##   the node's name, selects the node for Use on, and hides once the player
##   has a stream;
## - the command palette entries;
## - the FileSystem right-click items on 4.4+, and none on 4.3;
## - the UX follow-ups (docs/godot-plugin-ux.md): the Inspector button on an
##   exported AudioStream variable, with Use on targeting it; its one-time
##   hint; the script editor's right-click on words like jump_sound (4.4+);
##   the Inspector property right-click (4.7+); the first-run toast (4.4+)
##   or line (4.3), once;
## - everything is removed when the plugin is turned off.
## Quits with 0 or 1. With SOUNDZA_SCREENSHOT set (and a real display) it also
## saves <name>-inspector.png and <name>-tab.png.

const NodeQuery := preload("res://addons/soundza/editor/node_query.gd")
const Notify := preload("res://addons/soundza/editor/notify.gd")
const ENEMY_SCRIPT := "res://editor_hooks_enemy.gd"

const SCENE := "res://editor_hooks_level.tscn"
const Records := preload("res://addons/soundza/import/records.gd")
const AUDIO := "res://audio"

const Isolation := preload("res://tests/isolation.gd")

var _failed := 0


func _enter_tree() -> void:
	_run.call_deferred()


func _run() -> void:
	if Isolation.refuse("EDITOR_HOOKS_CHECK"):
		get_tree().quit(1)
		return
	# The license file and .soundza.json go in AUDIO here, not the project root.
	Records.home_override = AUDIO
	await _frames(10)
	_check_queries()

	var settings := EditorInterface.get_editor_settings()
	OS.set_environment("SOUNDZA_BASE_URL", "%s/guest/v1" % OS.get_environment("SOUNDZA_MOCK_URL"))
	settings.set_setting("soundza/api_key", "")
	# With the dock (G10) on screen, these search there instead of the tab;
	# tests/dock_check covers that.
	settings.set_setting("soundza/show_dock", false)
	# As in a project where the plugin was never on.
	for key: String in ["welcomed", "inspector_hint_seen"]:
		settings.set_project_metadata("soundza", key, false)
	Notify.last = {}
	EditorInterface.set_plugin_enabled("soundza", true)
	var screen := await _wait_for_screen()
	var hooks: Node = EditorInterface.get_base_control().get_tree().root.find_child("SoundzaEditorHooks", true, false)
	_check(screen != null and hooks != null, "the Sounds tab and the editor hooks are added")
	if screen == null or hooks == null:
		return _quit()
	await _wait_for_config(screen)
	await _frames(2)
	_check_welcome(screen)
	var level := await _open_level()
	var jump: Node = level.get_node("JumpSound")
	_check_instanced(hooks, level)

	# The Inspector button.
	await _inspect(level.get_node("Music"))
	_check(_find_button() == null or not _find_button().is_visible_in_tree(), "no button on a player that already has a stream")
	await _inspect(level)
	_check(_find_button() == null, "no button on a node that isn't an audio player")
	await _inspect(jump)
	var button := _find_button()
	_check(button != null and button.is_visible_in_tree() and button.text == "Find a sound on soundza", "an empty player shows Find a sound on soundza")
	_check(button != null and button.tooltip_text.contains("\"jump\""), "its tooltip names the search (%s)" % (button.tooltip_text if button else ""))
	var holder := EditorInterface.get_inspector().find_child("SoundzaFindSound", true, false)
	var above: EditorProperty = holder.property_editor() if holder != null else null
	_check(above != null and above.get_edited_property() == &"stream", "it sits under the Stream property (%s)" % (above.get_edited_property() if above != null else "nothing above it"))
	var hint: Label = _find_hint()
	_check(hint != null and hint.visible and hint.text == "Search for a sound to put in this slot.", "the first button shown has a one-line hint under it")
	if not OS.get_environment("SOUNDZA_SCREENSHOT").is_empty():
		await _screenshot(OS.get_environment("SOUNDZA_SCREENSHOT") + "-inspector.png")
	if button == null:
		return _quit()

	# Something else selected first: the button selects its own node.
	EditorInterface.get_selection().clear()
	button.pressed.emit()
	await _wait_for_results(screen)
	_check(screen.is_visible_in_tree(), "the button opens the Sounds tab")
	var sent := await _last_q(screen)
	_check(screen.search_view().query_text() == "jump" and sent == "jump", "and searches for \"jump\" (%s)" % screen.search_view().query_text())
	var from := await _last_from(screen)
	_check(from == "inspector", "and says it came from the Inspector (from/%s)" % from)
	var selected := EditorInterface.get_selection().get_selected_nodes()
	_check(selected.size() == 1 and selected[0] == jump, "with JumpSound the one selected node")
	var first: Dictionary = screen.search_view().rows()[0].sound if not screen.search_view().rows().is_empty() else {}
	var labels: Array = screen.row_actions.for_sound(first).map(func(action: Dictionary) -> String: return action.label)
	_check(labels.has("Use on JumpSound"), "so every result offers Use on JumpSound (%s)" % [labels])
	if not OS.get_environment("SOUNDZA_SCREENSHOT").is_empty():
		await _screenshot(OS.get_environment("SOUNDZA_SCREENSHOT") + "-tab.png")

	# Once the player has a stream, the button goes; cleared, it comes back.
	jump.stream = AudioStreamWAV.new()
	await get_tree().create_timer(0.4).timeout
	# The Inspector may rebuild on the change, making a new button.
	_check(_find_button() == null or not _find_button().is_visible_in_tree(), "the button hides once the player has a stream")
	jump.stream = null
	await get_tree().create_timer(0.4).timeout
	_check(_find_button() != null and _find_button().is_visible_in_tree(), "and comes back when the stream is cleared")
	await _inspect(level)
	await _inspect(jump)
	_check(_find_hint() != null and not _find_hint().visible, "the hint shows once: not on the next button")

	await _check_exported(screen, level)

	# The command palette entries.
	EditorInterface.set_main_screen_editor("2D")
	await _frames(2)
	hooks.find_a_sound()
	await _frames(3)
	var query := screen.search_view().find_child("Query", true, false) as LineEdit
	_check(screen.is_visible_in_tree() and query != null and query.has_focus(), "Find a sound opens the tab with the cursor in the search field")
	var door: Node = level.get_node("Door/AudioStreamPlayer2D")
	EditorInterface.get_selection().clear()
	EditorInterface.get_selection().add_node(door)
	await hooks.find_for_selection()
	await _wait_for_results(screen)
	_check(screen.search_view().query_text() == "door", "Find a sound for the selected node: a player named AudioStreamPlayer2D under Door searches \"door\" (%s)" % screen.search_view().query_text())
	from = await _last_from(screen)
	_check(from == "palette", "and says it came from the command palette (from/%s)" % from)
	_check(screen.row_actions.for_sound(screen.search_view().rows()[0].sound).any(func(action: Dictionary) -> bool: return action.label == "Use on AudioStreamPlayer2D"), "and offers Use on for it")
	EditorInterface.get_selection().clear()
	EditorInterface.get_selection().add_node(level.get_node("Door"))
	await hooks.find_for_selection()
	# Searches resume inside the HTTP signal: leave it before turning the plugin off.
	await _frames(1)
	_check(screen.search_view().query_text() == "door", "a node that isn't a player searches its name")

	# The right-click items.
	var has_menu := ClassDB.class_exists("EditorContextMenuPlugin")
	_check(hooks.file_menu_added() == has_menu, "right-click items %s on Godot %s" % ["added" if has_menu else "left out", Engine.get_version_info().string])
	_write_record()
	var coin: Dictionary = hooks.describe_files(PackedStringArray([AUDIO + "/sfx/coins_pickup.wav"]))
	_check(coin == {"query": "Coins Pickup", "url": "https://soundza.com/sound/coins-pickup"}, "a file Soundza added: find similar by its title, and its page (%s)" % [coin])
	var take: Dictionary = hooks.describe_files(PackedStringArray([AUDIO + "/sfx/bell_02.wav"]))
	_check(take.get("query") == "Bell Ring", "a take from a set finds the set's title")
	var own: Dictionary = hooks.describe_files(PackedStringArray(["res://sfx/player_jump_01.ogg"]))
	_check(own == {"query": "jump", "url": ""}, "another audio file: words from its name, no page (%s)" % [own])
	_check(hooks.describe_files(PackedStringArray(["res://icon.svg"])).is_empty(), "nothing for a file that isn't audio")
	_check(not hooks._is_soundza_page("https://example.com/sound/x") and not hooks._is_soundza_page("https://soundza.com.example.com/") and hooks._is_soundza_page("https://soundza.com/sound/x"), "Open on soundza.com only opens soundza.com pages")
	_check(hooks.describe_files(PackedStringArray(["res://a.wav", "res://b.wav"])).is_empty(), "nothing for several files")
	if has_menu:
		await hooks.find_similar("Coins Pickup")
		await _frames(1)
		_check(screen.is_visible_in_tree() and screen.search_view().query_text() == "Coins Pickup", "Find similar searches in the Sounds tab")
		await _check_right_click(screen)

	await _check_script_menu(screen, hooks, level)
	await _check_property_menu(screen, hooks, level)

	# Off: everything goes.
	EditorInterface.set_plugin_enabled("soundza", false)
	await _frames(5)
	_check(EditorInterface.get_base_control().get_tree().root.find_child("SoundzaEditorHooks", true, false) == null, "the hooks are removed with the plugin")
	await _inspect(level)
	await _inspect(jump)
	_check(_find_button() == null, "and the Inspector button with them")
	# On again: no second welcome.
	Notify.last = {}
	EditorInterface.set_plugin_enabled("soundza", true)
	await _wait_for_screen()
	await _frames(5)
	_check(Notify.last.is_empty(), "turned on again, the welcome doesn't come back (%s)" % [Notify.last.get("message")])
	EditorInterface.set_plugin_enabled("soundza", false)
	await _frames(5)
	_quit()


## A player inside an instanced scene is only a target while that instance
## has Editable Children on, since a change otherwise isn't saved.
func _check_instanced(hooks: Node, level: Node) -> void:
	var crate := Node2D.new()
	crate.name = "Crate"
	var thud := AudioStreamPlayer.new()
	thud.name = "Thud"
	crate.add_child(thud)
	thud.owner = crate
	var packed := PackedScene.new()
	packed.pack(crate)
	crate.free()
	var instance := packed.instantiate(PackedScene.GEN_EDIT_STATE_INSTANCE)
	level.add_child(instance)
	instance.owner = level
	var inner: Node = instance.get_node("Thud")
	_check(hooks._in_edited_scene(instance), "an instanced scene's root is a target")
	_check(not hooks._in_edited_scene(inner), "a player inside it isn't, without Editable Children")
	level.set_editable_instance(instance, true)
	_check(hooks._in_edited_scene(inner), "and is once Editable Children is on")
	level.set_editable_instance(instance, false)
	level.remove_child(instance)
	instance.free()


## The first run: one toast on 4.4+, one line on 4.3 (in the Sounds tab's
## view here, as the dock is off). Never switches screens.
func _check_welcome(screen: Control) -> void:
	var want := "toast" if Notify.toasts_available() else "line"
	var text := "soundza is ready. Search sounds in the dock, or open the Sounds tab." if want == "toast" else "soundza is ready. Search sounds here, or open the Sounds tab."
	_check(Notify.last.get("kind") == want and Notify.last.get("message") == text, "turning the plugin on says so once, in a %s (%s: %s)" % [want, Notify.last.get("kind"), Notify.last.get("message")])
	if want == "line":
		var line: Node = screen.search_view().get_node_or_null(Notify.LINE_NAME)
		_check(line != null and line.get_node("Message").text == text, "the line is in the view")
	_check(not screen.is_visible_in_tree(), "and doesn't open the Sounds tab")


## An `@export var hit_sound: AudioStream` on a script: the button, its search,
## and Use on putting the sound right there.
func _check_exported(screen: Control, level: Node) -> void:
	var enemy: Node = level.get_node("Enemy")
	await _inspect(enemy)
	var button := _find_button()
	_check(button != null and button.is_visible_in_tree(), "an empty exported AudioStream variable gets the button too")
	_check(button != null and button.tooltip_text.contains("\"hit\""), "searching for its name, hit_sound -> \"hit\" (%s)" % (button.tooltip_text if button else ""))
	if button == null:
		return
	EditorInterface.get_selection().clear()
	button.pressed.emit()
	await _wait_for_results(screen)
	var selected := EditorInterface.get_selection().get_selected_nodes()
	_check(screen.search_view().query_text() == "hit" and selected.size() == 1 and selected[0] == enemy, "pressing it selects Enemy and searches \"hit\"")
	var row: Control = screen.search_view().rows()[0] if not screen.search_view().rows().is_empty() else null
	var use: Button = row.find_child("Action_use_on", true, false) if row != null else null
	_check(use != null and use.text == "Use on hit_sound", "Use on targets that property (%s)" % (use.text if use else "no button"))
	if use == null:
		return
	var importer: Node = EditorInterface.get_base_control().get_tree().root.find_child("SoundzaImporter", true, false)
	use.pressed.emit()
	var result: Dictionary = await importer.finished
	await _frames(3)
	var stream: Variant = enemy.get("hit_sound")
	_check(result.ok and stream is AudioStream and (stream as AudioStream).resource_path == result.file, "Use on sets hit_sound (%s)" % result.get("error", ""))
	var undo_redo := get_undo_redo()
	var history: UndoRedo = undo_redo.get_history_undo_redo(undo_redo.get_object_history_id(enemy))
	var title := String(row.sound.get("title", ""))
	_check(history.get_current_action_name() == "soundza: use %s on hit_sound" % title, "the undo history names it (%s)" % history.get_current_action_name())
	var want := "toast" if Notify.toasts_available() else "line"
	_check(Notify.last.get("kind") == want and String(Notify.last.get("message")).begins_with("Added %s to hit_sound" % title), "and a %s says so (%s)" % [want, Notify.last.get("message")])
	history.undo()
	_check(enemy.get("hit_sound") == null, "one Ctrl+Z empties it again")
	EditorInterface.get_selection().clear()
	EditorInterface.get_selection().add_node(level.get_node("JumpSound"))
	await _frames(2)
	_check(use.text == "Use on JumpSound", "selecting another node drops the property target (%s)" % use.text)


## The script editor's right-click (4.4+): words that name a sound.
func _check_script_menu(screen: Control, hooks: Node, level: Node) -> void:
	for case: Array in [["jump_sound", "jump"], ["$JumpSound", "jump"], ["%HitSfx", "hit"], ["bgm_player", "music"], ["velocity", ""], ["$Player", ""], ["AudioStreamPlayer2D", ""], ["play_jump_sfx", "jump"], ["get_hit_sound", "hit"]]:
		var item: Dictionary = hooks.describe_word(case[0])
		var got := String(item.get("query", ""))
		_check(got == case[1] and (got.is_empty() or item.label == "Find a sound for \"%s\"" % got), "in code, %s -> %s" % [case[0], "\"Find a sound for \"%s\"\"" % got if not got.is_empty() else "no item"])
	var has_slot := ClassDB.class_exists("EditorContextMenuPlugin") and ClassDB.class_has_integer_constant("EditorContextMenuPlugin", "CONTEXT_SLOT_SCRIPT_EDITOR_CODE")
	_check(hooks.script_menu_added() == has_slot, "the script editor item %s on Godot %s" % ["added" if has_slot else "left out", Engine.get_version_info().string])
	if not has_slot:
		return
	EditorInterface.get_selection().clear()
	EditorInterface.edit_script(load(ENEMY_SCRIPT))
	EditorInterface.set_main_screen_editor("Script")
	await _frames(10)
	var code := EditorInterface.get_script_editor().get_current_editor().get_base_editor() as CodeEdit
	var line := -1
	for i in code.get_line_count():
		if code.get_line(i).contains("var hit_sound"):
			line = i
	var column := code.get_line(line).find("hit_sound") + 3
	code.set_caret_line(line)
	code.set_caret_column(column)
	await _frames(2)
	# Right-click on the word, as a person would.
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_RIGHT
	click.pressed = true
	click.position = code.get_caret_draw_pos()
	click.global_position = code.get_global_position() + click.position
	code.gui_input.emit(click)
	await _frames(2)
	var menu: PopupMenu = null
	var index := -1
	var found := 0
	for popup: PopupMenu in EditorInterface.get_script_editor().find_children("*", "PopupMenu", true, false):
		if not popup.visible:
			continue
		for i in popup.item_count:
			if popup.get_item_text(i) == "Find a sound for \"hit\"":
				menu = popup
				index = i
				found += 1
	_check(menu != null, "right-clicking hit_sound in the script editor offers Find a sound for \"hit\"")
	_check(found == 1, "exactly once (%d)" % found)
	if not OS.get_environment("SOUNDZA_SCREENSHOT").is_empty():
		await _screenshot(OS.get_environment("SOUNDZA_SCREENSHOT") + "-script.png")
	if menu == null:
		return
	menu.id_pressed.emit(menu.get_item_id(index))
	menu.hide()
	await _wait_for_results(screen)
	await _frames(1)
	var selected := EditorInterface.get_selection().get_selected_nodes()
	_check(screen.search_view().query_text() == "hit" and selected.size() == 1 and selected[0] == level.get_node("Enemy"), "and picks the node running that script, searching \"hit\"")
	var from := await _last_from(screen)
	_check(from == "script", "and says it came from the script editor (from/%s)" % from)
	var labels: Array = screen.row_actions.for_sound(screen.search_view().rows()[0].sound).map(func(action: Dictionary) -> String: return action.label)
	_check(labels.has("Use on hit_sound"), "so Use on targets hit_sound (%s)" % [labels])
	# $JumpSound names a player in the scene: that one is picked.
	await hooks.find_for_word(hooks.describe_word("$JumpSound"))
	await _frames(1)
	selected = EditorInterface.get_selection().get_selected_nodes()
	_check(selected.size() == 1 and selected[0] == level.get_node("JumpSound") and screen.search_view().query_text() == "jump", "$JumpSound picks the JumpSound player and searches \"jump\"")


## The Inspector property right-click (4.7+).
func _check_property_menu(screen: Control, hooks: Node, level: Node) -> void:
	var has_slot := ClassDB.class_exists("EditorContextMenuPlugin") and ClassDB.class_has_integer_constant("EditorContextMenuPlugin", "CONTEXT_SLOT_INSPECTOR_PROPERTY")
	_check(hooks.property_menu_added() == has_slot, "the Inspector property item %s on Godot %s" % ["added" if has_slot else "left out", Engine.get_version_info().string])
	var enemy: Node = level.get_node("Enemy")
	var item: Dictionary = hooks.describe_property(PackedStringArray([str(enemy.get_instance_id()), "hit_sound"]))
	_check(item.get("node") == enemy and item.get("property") == "hit_sound", "it's offered on an AudioStream property")
	_check(hooks.describe_property(PackedStringArray([str(enemy.get_instance_id()), "speed"])).is_empty(), "and not on others")
	if not has_slot:
		return
	await _inspect(enemy)
	var property: Control = null
	for editor: Node in EditorInterface.get_inspector().find_children("*", "EditorProperty", true, false):
		if (editor as EditorProperty).get_edited_property() == &"hit_sound":
			property = editor
	_check(property != null, "the Inspector shows hit_sound")
	if property == null:
		return
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_RIGHT
	click.pressed = true
	# On its name: the right side is the resource picker, with its own menu.
	click.position = property.get_global_position() + Vector2(8, property.size.y / 2)
	click.global_position = click.position
	property.get_viewport().push_input(click)
	var release := click.duplicate()
	release.pressed = false
	property.get_viewport().push_input(release)
	await _frames(2)
	var menu: PopupMenu = null
	var index := -1
	var found := 0
	for popup: PopupMenu in property.find_children("*", "PopupMenu", true, false):
		for i in popup.item_count:
			if popup.get_item_text(i) == "Find a sound on soundza":
				menu = popup
				index = i
				found += 1
	_check(menu != null and menu.visible, "right-clicking hit_sound in the Inspector offers Find a sound on soundza")
	_check(found == 1, "exactly once (%d)" % found)
	if not OS.get_environment("SOUNDZA_SCREENSHOT").is_empty():
		await _screenshot(OS.get_environment("SOUNDZA_SCREENSHOT") + "-property.png")
	if menu == null:
		return
	EditorInterface.get_selection().clear()
	menu.id_pressed.emit(menu.get_item_id(index))
	menu.hide()
	await _wait_for_results(screen)
	await _frames(1)
	var selected := EditorInterface.get_selection().get_selected_nodes()
	_check(screen.search_view().query_text() == "hit" and selected.size() == 1 and selected[0] == enemy, "picking it selects Enemy and searches \"hit\"")
	var from := await _last_from(screen)
	_check(from == "property", "and says it came from the property menu (from/%s)" % from)


## Right-clicks an audio file in the FileSystem dock, as a person would, and
## picks Find similar on soundza from the menu.
func _check_right_click(screen: Control) -> void:
	EditorInterface.set_main_screen_editor("2D")
	var dock := EditorInterface.get_file_system_dock()
	dock.navigate_to_path("res://tests/fixtures/loop.ogg")
	await _frames(3)
	var tree := dock.find_children("*", "Tree", true, false)[0] as Tree
	tree.item_mouse_selected.emit(Vector2(4, 4), MOUSE_BUTTON_RIGHT)
	await _frames(2)
	var menu: PopupMenu = null
	for popup: PopupMenu in dock.find_children("*", "PopupMenu", true, false):
		if popup.visible:
			menu = popup
	var labels := []
	if menu != null:
		for i in menu.item_count:
			labels.append(menu.get_item_text(i))
	var index := labels.find("Find similar on soundza")
	_check(index != -1 and not labels.has("Open on soundza.com"), "right-clicking an audio file in the FileSystem dock offers Find similar on soundza (%d items)" % labels.size())
	_check(labels.count("Find similar on soundza") == 1, "exactly once (%d)" % labels.count("Find similar on soundza"))
	if not OS.get_environment("SOUNDZA_SCREENSHOT").is_empty():
		await _screenshot(OS.get_environment("SOUNDZA_SCREENSHOT") + "-filesystem.png")
	if index == -1:
		return
	menu.id_pressed.emit(menu.get_item_id(index))
	menu.hide()
	await _wait_for_results(screen)
	await _frames(1)
	_check(screen.is_visible_in_tree() and screen.search_view().query_text() == "loop", "and picking it searches for the file's name (%s)" % screen.search_view().query_text())
	var from := await _last_from(screen)
	_check(from == "filesystem", "and says it came from the FileSystem dock (from/%s)" % from)


func _check_queries() -> void:
	for case: Array in [
		["JumpSound", "", "jump"], ["CoinPickup", "", "coin pickup"], ["sfx_hit_02", "", "hit"],
		["UIClick", "", "ui click"], ["ExplosionSFX", "", "explosion"], ["Footsteps3D", "", "footsteps"],
		["AudioStreamPlayer2D", "Door", "door"], ["AudioStreamPlayer", "Node2D", ""], ["BGM", "", "music"],
		["door-open", "", "door open"], ["Laser2Down", "", "laser down"], ["HTTPRequest", "", "http request"],
		["AudioStreamPlayer", "PlayerSounds", ""], ["Footstep", "", "footstep"], ["Music", "", "music"],
		["Sfx_Explosion_Big", "", "explosion big"], ["Jump", "Player", "jump"], ["Jump2", "", "jump"],
		["Stream", "", "stream"], ["WaterStream", "", "water stream"],
		["AudioStreamPlayer", "Main", ""], ["AudioStreamPlayer2D", "Level1", ""],
	]:
		var got := NodeQuery.for_node(case[0], case[1])
		_check(got == case[2], "%s (under %s) -> \"%s\" (got \"%s\")" % [case[0], case[1], case[2], got])
	_check(NodeQuery.for_file("res://sfx/coin_pickup_02.wav") == "coin pickup", "coin_pickup_02.wav -> \"coin pickup\"")


## Saves a level with an empty player, one with a stream, and an unnamed 2D
## player under Door, and opens it.
func _open_level() -> Node:
	var level := Node2D.new()
	level.name = "Level"
	var jump := AudioStreamPlayer.new()
	jump.name = "JumpSound"
	var music := AudioStreamPlayer.new()
	music.name = "Music"
	music.stream = AudioStreamWAV.new()
	var door := Node2D.new()
	door.name = "Door"
	var door_player := AudioStreamPlayer2D.new()
	door_player.name = "AudioStreamPlayer2D"
	var file := FileAccess.open(ENEMY_SCRIPT, FileAccess.WRITE)
	file.store_string("extends Node2D\n\n@export var speed := 1.0\n@export var hit_sound: AudioStream\n\n\nfunc hit() -> void:\n\tprint(hit_sound)\n")
	file.close()
	EditorInterface.get_resource_filesystem().update_file(ENEMY_SCRIPT)
	var enemy := Node2D.new()
	enemy.name = "Enemy"
	enemy.set_script(load(ENEMY_SCRIPT))
	for node: Node in [jump, music, door, enemy]:
		level.add_child(node)
		node.owner = level
	door.add_child(door_player)
	door_player.owner = level
	var packed := PackedScene.new()
	packed.pack(level)
	ResourceSaver.save(packed, SCENE)
	level.free()
	EditorInterface.open_scene_from_path(SCENE)
	await _frames(5)
	return EditorInterface.get_edited_scene_root()


func _write_record() -> void:
	DirAccess.make_dir_recursive_absolute(AUDIO)
	var record := {"version": 1, "sounds": [
		{"id": "a", "file": AUDIO + "/sfx/coins_pickup.wav", "title": "Coins Pickup", "url": "https://soundza.com/sound/coins-pickup"},
		{"id": "b", "file": AUDIO + "/sfx/bell.tres", "title": "Bell Ring", "url": "https://soundza.com/sound/bell-ring",
			"takes": [{"id": "b", "file": AUDIO + "/sfx/bell_01.wav"}, {"id": "c", "file": AUDIO + "/sfx/bell_02.wav"}]},
	]}
	var file := FileAccess.open(AUDIO + "/.soundza.json", FileAccess.WRITE)
	file.store_string(JSON.stringify(record))
	file.close()


func _inspect(node: Node) -> void:
	EditorInterface.get_selection().clear()
	EditorInterface.get_selection().add_node(node)
	EditorInterface.edit_node(node)
	await _frames(3)


func _find_button() -> Button:
	var holder := EditorInterface.get_inspector().find_child("SoundzaFindSound", true, false)
	return holder.button as Button if holder != null and not holder.is_queued_for_deletion() else null


func _find_hint() -> Label:
	var holder := EditorInterface.get_inspector().find_child("SoundzaFindSound", true, false)
	return holder.hint as Label if holder != null and not holder.is_queued_for_deletion() else null


func _wait_for_results(screen: Control) -> void:
	var deadline := Time.get_ticks_msec() + 10_000
	await _frames(1)
	while screen.search_view().state != "results" and Time.get_ticks_msec() < deadline:
		await _frames(1)


func _last_q(screen: Control) -> String:
	return String((await _last_search(screen)).get("q", ""))


## Where the mock's last search said it came from: the end of X-Soundza-Client.
func _last_from(screen: Control) -> String:
	var client := String((await _last_search(screen)).get("client", ""))
	var at := client.find(" from/")
	return client.substr(at + 6) if at != -1 else ""


## The mock's last search: its query params, and "client" (X-Soundza-Client).
func _last_search(screen: Control) -> Dictionary:
	var client: Node = screen._config._client
	var http := HTTPRequest.new()
	client.add_child(http)
	http.request("%s/_mock/last" % OS.get_environment("SOUNDZA_MOCK_URL"))
	var result: Array = await http.request_completed
	http.queue_free()
	var json := JSON.new()
	if json.parse(result[3].get_string_from_utf8()) != OK or not json.data is Dictionary:
		return {}
	var search: Dictionary = json.data.get("search", {})
	search["client"] = json.data.get("search_client", "")
	return search


func _screenshot(path: String) -> void:
	await _frames(30)
	var image := EditorInterface.get_base_control().get_viewport().get_texture().get_image()
	print("editor hooks check: screenshot %s (%s)" % [path, error_string(image.save_png(path))])


func _wait_for_screen() -> Control:
	for i in 60:
		var screen := EditorInterface.get_editor_main_screen().find_child("SoundzaMainScreen", false, false) as Control
		if screen != null:
			return screen
		await _frames(1)
	return null


func _wait_for_config(screen: Control) -> void:
	var deadline := Time.get_ticks_msec() + 10_000
	while screen._config.source == "none" and Time.get_ticks_msec() < deadline:
		await _frames(1)


func _frames(count: int) -> void:
	for i in count:
		await get_tree().process_frame


func _check(ok: bool, what: String) -> void:
	print("  %s  %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		_failed += 1


func _quit() -> void:
	print("EDITOR_HOOKS_CHECK %s" % ("OK" if _failed == 0 else "FAILED"))
	get_tree().quit(0 if _failed == 0 else 1)
