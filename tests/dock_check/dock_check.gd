@tool
extends EditorPlugin
## Test only. tests/run.sh starts a headless editor with this plugin enabled,
## against the mock's "guest" scenario. It checks the Soundza dock (G10):
## - it's added below the Inspector (an EditorDock that can go anywhere on
##   4.6+, a classic dock on 4.3), and removed with the plugin, twice;
## - its layout follows its width (compact below 400 px, wide above 440 px)
##   and nothing in it needs more than 250 px;
## - searches from it say "from/dock"; previews don't autoplay unless the
##   option is on; one preview plays at a time across the tab and the dock,
##   and leaving the tab stops only the tab's preview;
## - the main button follows the selection: Use on for a player (and it
##   works, undoably), Add to <node> for other nodes, which makes the right
##   player under them in one undo step;
## - the Inspector button and command palette search in the dock while it's
##   visible, in the tab while the tab is the main screen, and in the tab
##   when the dock is off;
## - Show in dock and Open in Sounds tab carry the search over;
## - G10b: Make with AI runs on G6's generator; the tab follows the
##   selection (the scene root or a Music node opens Music); the ⋯ menu's
##   Sounds in this project opens the credits; each view's search comes back
##   from the project's editor metadata;
## - the preview stops when a game run starts.
## Quits with 0 or 1. With SOUNDZA_SCREENSHOT set (and a real display) it
## also saves <name>-dock.png (a node selected), <name>-dock-player.png (a
## player selected) and, when SOUNDZA_SHAPES is set, one per shape and place
## (<name>-column.png, -strip.png, -full.png, -make.png, -update.png).

const SCENE := "res://dock_check_level.tscn"
const Notify := preload("res://addons/soundza/editor/notify.gd")

const Isolation := preload("res://tests/isolation.gd")

var _failed := 0


func _enter_tree() -> void:
	_run.call_deferred()


func _run() -> void:
	if Isolation.refuse("DOCK_CHECK"):
		get_tree().quit(1)
		return
	await _frames(10)
	var settings := EditorInterface.get_editor_settings()
	var scenario := OS.get_environment("SOUNDZA_DOCK_SCENARIO")
	OS.set_environment("SOUNDZA_BASE_URL", "%s/%s/v1" % [OS.get_environment("SOUNDZA_MOCK_URL"), scenario if not scenario.is_empty() else "guest"])
	settings.set_setting("soundza/api_key", "")
	# Earlier checks in the same editor settings turn the dock off: start
	# from the defaults.
	for key in ["soundza/show_dock", "soundza/autoplay_previews", "soundza/preview_volume"]:
		if settings.has_setting(key):
			settings.erase(key)
	# Searches remembered by earlier checks in the same project.
	for key in ["dock_sounds", "dock_music", "tab_search"]:
		settings.set_project_metadata("soundza", key, {})
	settings.set_project_metadata("soundza", "dock_tab", "")

	for round in 2:
		EditorInterface.set_plugin_enabled("soundza", true)
		var screen := await _wait_for_screen()
		var dock := _find("SoundzaDock")
		_check(screen != null and dock != null, "round %d: the Sounds tab and the dock are added" % (round + 1))
		if screen == null or dock == null:
			return _quit()
		await _wait_for_config(screen)
		await _frames(5)
		_check_placement(dock)
		if round == 0:
			await _check_dock(screen, dock)
		EditorInterface.set_plugin_enabled("soundza", false)
		await _frames(5)
		_check(_find("SoundzaDock") == null and _find("SoundzaEditorDock") == null and _find_panel() == null, "round %d: the dock is removed with the plugin" % (round + 1))
	_quit()


func _check_placement(dock: Node) -> void:
	var settings := EditorInterface.get_editor_settings()
	_check(settings.get_setting("soundza/show_dock") == true and settings.get_setting("soundza/autoplay_previews") == false, "Show dock is on and autoplay is off by default")
	var panel: Control = dock.panel()
	_check(panel != null and panel.is_inside_tree() and dock.is_dock_visible(), "the dock is on screen")
	if panel == null:
		return
	if ClassDB.class_exists("EditorDock"):
		var holder := panel.get_parent()
		_check(holder.is_class("EditorDock") and holder.get("default_slot") == 5 and holder.get("available_layouts") == 7 and holder.get("layout_key") == "soundza",
			"Godot %s: an EditorDock below the Inspector (RIGHT_BL) that can go in any layout" % Engine.get_version_info().string)
	else:
		var tabs := panel.get_parent() as TabContainer
		_check(tabs != null and tabs.get_tab_count() == 1, "Godot %s: a classic dock with its own split below the Inspector (%d tabs there)" % [Engine.get_version_info().string, tabs.get_tab_count() if tabs else -1])


func _check_dock(screen: Control, dock: Node) -> void:
	var panel: Control = dock.panel()
	var view: Control = panel.search_view()
	var preview: Node = screen.preview
	var level := await _open_level()
	var jump: Node = level.get_node("JumpSound")
	var hero: Node = level.get_node("Hero")
	EditorInterface.get_selection().clear()

	# The layout follows the width.
	panel._fit_layout(300.0 * EditorInterface.get_editor_scale())
	_check(view.is_compact(), "300 px wide: compact")
	panel._fit_layout(420.0 * EditorInterface.get_editor_scale())
	_check(view.is_compact(), "420 px: still compact (no flicker while a splitter moves)")
	panel._fit_layout(500.0 * EditorInterface.get_editor_scale())
	_check(not view.is_compact(), "500 px: the tab's layout")
	panel._fit_layout(280.0 * EditorInterface.get_editor_scale())
	_check(view.is_compact(), "280 px: compact again")

	# A search from the dock.
	view.search("coin")
	await _wait_for_results(view)
	_check(view.rows().size() > 1, "a search in the dock shows results (%d)" % view.rows().size())
	var from := await _last_from(screen)
	_check(from == "dock", "and says it came from the dock (from/%s)" % from)
	_check(screen.search_view().state == "welcome", "the tab's search is left alone")
	_check(preview.current_id() == "" and not preview.is_fetching(), "nothing plays by itself when results arrive")
	var first: Control = view.rows()[0]
	_check(first.is_selected() and first.primary_button().visible and first.primary_action() == "add" and first.primary_button().text == "Add",
		"the first row is selected and shows Add with nothing selected in the scene (%s)" % first.primary_button().text)
	_check(first.more_button().visible and not view.rows()[1].primary_button().visible and not view.rows()[1].more_button().visible, "only the selected row shows its main button and ⋯")
	await _check_fits(panel, "with results")
	# The four tab names, with the editor's own font: whole in a 250 px dock
	# once Make with AI is shortened (Generate, then AI).
	var tabs: Control = panel._tab_spacer.get_parent()
	var room := 250.0 * EditorInterface.get_editor_scale() - (panel.size.x - tabs.size.x)
	var names := {"sounds": "Sounds", "music": "Music", "ambience": "Ambience", "make": "Make with AI"}
	for shorter: String in ["Generate", "AI"]:
		if panel._tabs_width(names) > room:
			names.make = shorter
	_check(panel._tabs_width(names) <= room, "Sounds · Music · Ambience · %s fit whole in a 250 px dock (%d px of names in %d px)" % [names.make, panel._tabs_width(names), room])

	# Autoplay: off by default, on from the ⋯ menu's option.
	var second: Control = view.rows()[1]
	second.clicked.emit(second)
	await _frames(2)
	_check(second.is_selected() and not first.is_selected(), "clicking a row selects it")
	_check(preview.current_id() == "" and not preview.is_fetching(), "and with autoplay off, doesn't play it")
	EditorInterface.get_editor_settings().set_setting("soundza/autoplay_previews", true)
	await _frames(2)
	first.clicked.emit(first)
	await _frames(2)
	_check(preview.current_id() == first.sound.id, "with Play when selected on, clicking a row plays it")
	EditorInterface.get_editor_settings().set_setting("soundza/autoplay_previews", false)
	await _wait_playing(preview)

	# One preview at a time, across the tab and the dock.
	await screen.search("coin")
	var tab_row: Control = screen.search_view().rows()[1]
	await preview.play(tab_row.sound)
	_check(tab_row.state() == "playing", "a preview plays in the tab")
	await preview.play(first.sound)
	await _frames(1)
	_check(tab_row.state() == "stopped" and first.state() == "playing", "playing one in the dock stops the tab's")

	# A game run stops it.
	var running := [false]
	dock.is_playing_scene = func() -> bool: return running[0]
	dock._check_game_run()
	_check(preview.is_playing(), "the preview plays while no game runs")
	running[0] = true
	dock._check_game_run()
	_check(not preview.is_playing() and first.state() == "stopped", "starting a game run stops it")
	await preview.play(first.sound)
	dock._check_game_run()
	_check(preview.is_playing(), "and previews still play while the game runs")
	running[0] = false
	dock._check_game_run()
	preview.stop()

	# Leaving the Sounds tab stops only a preview the tab started.
	var tab_was_visible: bool = screen.visible
	screen.show()
	await _frames(1)
	first.play_pressed.emit(first.sound)
	await _wait_playing(preview)
	screen.hide()
	await _frames(1)
	_check(preview.is_playing() and first.state() == "playing", "leaving the Sounds tab keeps a preview started in the dock playing")
	screen.show()
	await _frames(1)
	tab_row.play_pressed.emit(tab_row.sound)
	await _wait_playing(preview)
	_check(tab_row.state() == "playing", "a preview started in the tab plays")
	screen.hide()
	await _frames(1)
	_check(not preview.is_playing() and tab_row.state() == "stopped", "and leaving the tab stops it")
	screen.visible = tab_was_visible
	preview.stop()

	# The main button follows the selection.
	_select(jump)
	await _frames(2)
	_check(first.primary_action() == "use_on" and first.primary_button().text == "Use on JumpSound", "an audio player selected: Use on JumpSound (%s)" % first.primary_button().text)
	if not OS.get_environment("SOUNDZA_SCREENSHOT").is_empty():
		await _screenshot(OS.get_environment("SOUNDZA_SCREENSHOT") + "-dock-player.png")
	_select(hero)
	await _frames(2)
	_check(first.primary_action() == "add_to_player" and first.primary_button().text == "Add to Hero", "a Node2D selected: Add to Hero (%s)" % first.primary_button().text)
	var labels: Array = screen.row_actions.for_sound(first.sound).map(func(action: Dictionary) -> String: return action.label)
	_check(labels.has("Add to Hero") and not labels.any(func(label: String) -> bool: return label.begins_with("Use on")), "and the tab offers it too (%s)" % [labels])
	await _check_fits(panel, "with a node selected")
	if not OS.get_environment("SOUNDZA_SCREENSHOT").is_empty():
		await _screenshot(OS.get_environment("SOUNDZA_SCREENSHOT") + "-dock.png")

	await _check_add_to_player(dock, level, first)
	await _check_use_on(screen, jump, first)
	await _check_routing(screen, dock, level)
	await _check_moving_search(screen, dock)


func _check_add_to_player(dock: Node, level: Node, row: Control) -> void:
	var hero: Node = level.get_node("Hero")
	var importer: Node = _find("SoundzaImporter")
	var title := String(row.sound.title)
	var name := title.replace(" ", "") + "Sound"
	# Through the dock's main button, as a person would.
	_select(hero)
	await _frames(2)
	row.primary_button().pressed.emit()
	await _frames(1)
	_check(row.primary_button().text.begins_with("Adding…") and row.primary_button().disabled, "while it works, the button says Adding…")
	await importer.finished
	await _frames(2)
	var player: Node = hero.get_node_or_null(name)
	_check(player != null and player.get_class() == "AudioStreamPlayer2D", "Add to Hero puts an AudioStreamPlayer2D named %s under the Node2D (%s)" % [name, player.get_class() if player else "none"])
	_check(player != null and player.stream != null and player.owner == level, "with the sound on it, saved with the scene")
	_check(row.primary_button().text == "Add to Hero" and not row.primary_button().disabled, "and the button is ready again")
	_check(EditorInterface.get_selection().get_selected_nodes() == [hero], "the selection stays on Hero")

	var undo_redo := get_undo_redo()
	var history: UndoRedo = undo_redo.get_history_undo_redo(undo_redo.get_object_history_id(hero))
	_check(history.get_current_action_name() == "soundza: add %s to Hero" % title, "one undo step, named like the toast (%s)" % history.get_current_action_name())
	if Notify.toasts_available():
		_check(Notify.last.get("kind") == "toast" and Notify.last.get("message") == "Added %s to Hero" % title, "a toast says so (%s)" % [Notify.last])
	# The new player has a sound: selecting it pins that sound, and Use on
	# reads "Already on" for this one.
	_select(player)
	await _frames(2)
	var pinned: String = dock.panel().pinned_text()
	_check(pinned == "On %s: %s" % [player.name, title], "selecting the player pins what it has now (%s)" % pinned)
	_check(row.primary_button().text == "✓ On %s" % player.name and row.primary_button().disabled, "and Use on says it's already there (%s)" % row.primary_button().text)
	_select(hero)
	await _frames(2)
	_check(dock.panel().pinned_text() == "", "a node that isn't a player pins nothing")
	history.undo()
	_check(hero.get_node_or_null(name) == null, "undo takes the player out")
	history.redo()
	_check(hero.get_node_or_null(name) != null, "redo puts it back")

	var again: Dictionary = await dock.add_to_player(row.sound, hero)
	_check(again.ok and again.player.name == name + "2", "adding it again makes %s2 (%s)" % [name, again.player.name if again.ok else again.error])
	for case: Array in [["Body", "AudioStreamPlayer3D"], ["Hud", "AudioStreamPlayer"], ["Hero/Weapon", "AudioStreamPlayer"]]:
		var parent: Node = level.get_node(case[0])
		var result: Dictionary = await dock.add_to_player(row.sound, parent)
		var made: String = result.player.get_class() if result.ok else result.error
		_check(made == case[1], "under %s (%s): %s (%s)" % [case[0], parent.get_class(), case[1], made])


func _check_use_on(screen: Control, jump: Node, row: Control) -> void:
	var importer: Node = _find("SoundzaImporter")
	_select(jump)
	await _frames(2)
	row.primary_button().pressed.emit()
	await importer.finished
	await _frames(2)
	_check(jump.stream != null, "Use on from the dock puts the sound on JumpSound")
	_check(row.primary_button().text == "✓ On JumpSound" and row.primary_button().disabled, "the row then says ✓ On JumpSound (%s)" % row.primary_button().text)
	# Through Edit › Undo, as Ctrl+Z does: the editor's undo emits
	# version_changed, not history_changed, and the row and the pinned line
	# must still follow it.
	_editor_menu("Undo")
	await _frames(2)
	_check(jump.stream == null, "and undo takes it off")
	_check(row.primary_button().text == "Use on JumpSound" and not row.primary_button().disabled, "after undo the row is enabled again (%s)" % row.primary_button().text)
	_check(_find("SoundzaDock").panel().pinned_text() == "", "and nothing is pinned (%s)" % _find("SoundzaDock").panel().pinned_text())
	_editor_menu("Redo")
	await _frames(2)
	_check(row.primary_button().text == "✓ On JumpSound" and row.primary_button().disabled, "redo greys it out again (%s)" % row.primary_button().text)
	_editor_menu("Undo")
	await _frames(2)


func _check_routing(screen: Control, dock: Node, level: Node) -> void:
	var hooks: Node = _find("SoundzaEditorHooks")
	var view: Control = dock.panel().search_view()
	EditorInterface.set_main_screen_editor("2D")
	await _frames(2)
	await hooks.find_for_node(level.get_node("Door/AudioStreamPlayer2D"), "inspector")
	await _wait_for_results(view)
	_check(view.query_text() == "door" and not screen.is_visible_in_tree(), "with the dock visible, the Inspector button searches there and the scene stays in view")
	var from := await _last_from(screen)
	_check(from == "inspector", "still saying it came from the Inspector (from/%s)" % from)
	hooks.find_a_sound()
	await _frames(3)
	var query := view.find_child("Query", true, false) as LineEdit
	_check(query.has_focus() and not screen.is_visible_in_tree(), "the palette's Find a sound puts the cursor in the dock's search")

	# On the Sounds tab, searches stay there even with the dock visible.
	EditorInterface.set_main_screen_editor("Sounds")
	await _frames(2)
	await hooks.find_for_node(level.get_node("Door/AudioStreamPlayer2D"), "inspector")
	await _frames(1)
	_check(screen.is_visible_in_tree() and screen.search_view().query_text() == "door" and dock.is_dock_visible(), "on the Sounds tab, the Inspector button searches in the tab, not the dock")
	view.search("chime")
	await _wait_for_results(view)
	await hooks.search("laser", "palette")
	await _frames(1)
	_check(screen.search_view().query_text() == "laser" and view.query_text() == "chime", "and so does the palette (the dock's search is left alone)")
	EditorInterface.set_main_screen_editor("2D")
	await _frames(2)

	EditorInterface.get_editor_settings().set_setting("soundza/show_dock", false)
	await _frames(3)
	_check(dock.panel() == null and _find_panel() == null, "turning Show dock off removes the dock")
	await hooks.search("laser", "palette")
	await _frames(1)
	_check(screen.is_visible_in_tree() and screen.search_view().query_text() == "laser", "and searches go to the tab again")
	EditorInterface.get_editor_settings().set_setting("soundza/show_dock", true)
	await _frames(3)
	_check(dock.panel() != null and dock.is_dock_visible(), "turning it on adds it back")


func _check_moving_search(screen: Control, dock: Node) -> void:
	EditorInterface.set_main_screen_editor("Sounds")
	screen.search_view().filter_bar().set_block_signals(true)
	screen.search_view().filter_bar().set_value("type", "sound_effect")
	screen.search_view().filter_bar().set_block_signals(false)
	await screen.search("laser")
	_check("Show in dock" in screen.panel().menu_labels() and not "Open in Sounds tab" in screen.panel().menu_labels(), "the tab's ⋯ has Show in dock (%s)" % [screen.panel().menu_labels()])
	_check("Open in Sounds tab" in dock.panel().menu_labels(), "and the dock's has Open in Sounds tab")
	screen.panel().show_in_dock_requested.emit()
	await _frames(3)
	await dock.show_in_dock()
	var view: Control = dock.panel().search_view()
	_check(view.query_text() == "laser" and view.filter_bar().values() == {"type": "sound_effect"}, "Show in dock carries the search and filters over (%s %s)" % [view.query_text(), view.filter_bar().values()])
	EditorInterface.set_main_screen_editor("2D")
	await view.search("chime")
	await dock.open_in_tab()
	_check(screen.is_visible_in_tree() and screen.search_view().query_text() == "chime", "Open in Sounds tab switches to the tab with the dock's search")
	await _frames(1)
	await _check_g10b(screen, dock)


## G10b in the editor: Make with AI on G6's generator, the tab following the
## selection, the ⋯ menu's credits, remembered state and the preview volume.
func _check_g10b(screen: Control, dock: Node) -> void:
	var panel: Control = dock.panel()
	var generate: Node = _find("SoundzaGenerate")
	var make: Control = panel.make_panel()
	_check(make != null and make._generator == generate.generator, "Make with AI shares the tab's generator (one job at a time)")
	EditorInterface.set_main_screen_editor("2D")
	panel._fit_layout(280.0 * EditorInterface.get_editor_scale())
	panel.show_tab("sounds")
	var view: Control = panel.search_view()
	await view.submit("nothing")
	await _frames(3)
	_check(panel.current_tab() == "make" and make.prompt_text() == "nothing", "a dock search that finds nothing opens Make with AI with the words")
	make.open("rusty gate", "sound")
	await make.run()
	var deadline := Time.get_ticks_msec() + 15_000
	while make.state == "working" and Time.get_ticks_msec() < deadline:
		await _frames(1)
	_check(make.state == "done" and make.rows().size() > 0, "and makes takes there, without leaving the scene (%s %s)" % [make.state, make.error_text()])
	_check(not screen.is_visible_in_tree(), "the scene stays in view")
	await _check_fits(panel, "on Make with AI")
	if _shots():
		await _screenshot(OS.get_environment("SOUNDZA_SCREENSHOT") + "-make.png")

	# The tab follows the selection, from a tab on its welcome state only.
	panel.show_tab("sounds")
	var level := EditorInterface.get_edited_scene_root()
	panel.search_view().search("level music")
	_select(level)
	await _frames(2)
	_check(panel.current_tab() == "sounds" and panel.search_view().query_text() == "level music", "a search the person made stays: selecting the scene root doesn't leave it")
	_select(level.get_node("Hero"))
	panel.search_view().filter_bar().clear()
	await panel.search_view().search("")
	await _frames(2)
	_check(panel.search_view().state == "welcome", "an empty search is the welcome state (%s)" % panel.search_view().state)
	_select(level)
	await _frames(2)
	_check(panel.current_tab() == "music", "selecting the scene root opens Music")
	_select(level.get_node("Hero"))
	await _frames(2)
	_check(panel.current_tab() == "sounds", "selecting another node goes back to Sounds")
	var music := Node.new()
	music.name = "Music"
	level.add_child(music)
	music.owner = level
	_select(music)
	await _frames(2)
	_check(panel.current_tab() == "music", "a node named Music opens Music")
	var wind := AudioStreamPlayer.new()
	wind.name = "Wind"
	level.add_child(wind)
	wind.owner = level
	_select(wind)
	await _frames(2)
	_check(panel.current_tab() == "ambience", "a player named Wind opens Ambience (%s)" % panel.current_tab())
	_select(level.get_node("Hero"))
	await _frames(2)
	_check(panel.current_tab() == "sounds", "and another node goes back to Sounds")
	wind.free()
	panel.show_tab("make")
	_select(level)
	await _frames(2)
	_check(panel.current_tab() == "make", "Make with AI is never left by itself")
	panel.show_tab("sounds")
	music.free()
	EditorInterface.get_selection().clear()

	# The ⋯ menu.
	panel.menu_action.emit("credits")
	await _frames(2)
	var credits: Node = _find("SoundzaCredits")
	var window: Window = credits.get("_dialog") if credits != null else null
	_check(credits != null and (window == null or window.visible), "Sounds in this project opens the credits")
	if window != null:
		window.hide()
	panel._on_menu(panel.MENU_VOLUME + 1)
	await _frames(1)
	_check(is_equal_approx(screen.preview.player().volume_db, linear_to_db(0.75)), "the preview volume applies to the preview player (%.1f dB)" % screen.preview.player().volume_db)
	panel._on_menu(panel.MENU_VOLUME)

	# Remembered state, in the project's editor metadata.
	await view.search("door")
	await _wait_for_results(view)
	var until := Time.get_ticks_msec() + 1500
	while Time.get_ticks_msec() < until:
		await _frames(1)
	var saved: Variant = EditorInterface.get_editor_settings().get_project_metadata("soundza", "dock_sounds", {})
	_check(saved is Dictionary and saved.get("q") == "door", "the dock's search is saved for next time (%s)" % [saved])

	if _shots() and not OS.get_environment("SOUNDZA_SHAPES").is_empty():
		await _shape_shots(panel)


func _shots() -> bool:
	return not OS.get_environment("SOUNDZA_SCREENSHOT").is_empty()


## One screenshot per shape: the dock where it is (column, below the
## Inspector); on 4.6+ moved to the bottom panel (strip); then in a big
## window of its own, the size of a floating dock (full).
func _shape_shots(panel: Control) -> void:
	var prefix := OS.get_environment("SOUNDZA_SCREENSHOT")
	var view: Control = panel.search_view()
	# A player that already has a sound: Replace on, and "On … now" pinned.
	for node: Node in EditorInterface.get_edited_scene_root().find_children("*", "AudioStreamPlayer2D", true, false):
		if node.get("stream") != null:
			_select(node)
			break
	panel.show_tab("sounds")
	await view.search("jump")
	await _wait_for_results(view)
	await _screenshot(prefix + "-column.png")
	var holder := panel.get_parent()
	if holder.is_class("EditorDock") and has_method("add_dock"):
		# Docks can't be moved by script: take it out and put it back with
		# the bottom panel as its slot, as dragging it there would.
		call("remove_dock", holder)
		holder.set("default_slot", 8)
		call("add_dock", holder)
		holder.call("make_visible")
		await _frames(15)
		print("dock check: in the bottom panel, %s, shape %s" % [panel.size, panel.shape()])
		await _screenshot(prefix + "-strip.png")
		call("remove_dock", holder)
		holder.set("default_slot", 5)
		call("add_dock", holder)
		await _frames(5)
	# The strip at 220 px tall (on 4.3 to 4.5, which have no bottom-panel
	# dock, this is the only strip).
	await _window_shot(panel, Vector2(1200, 220), prefix + "-strip-220.png")
	await _window_shot(panel, Vector2(1100, 760), prefix + "-full.png")


## Puts the panel in a window of `size` (times the editor scale) for a
## screenshot, then back where it was.
func _window_shot(panel: Control, size: Vector2, path: String) -> void:
	var window := Window.new()
	window.title = "soundza"
	window.size = Vector2i(size * EditorInterface.get_editor_scale())
	var background := Panel.new()
	background.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	window.add_child(background)
	EditorInterface.get_base_control().add_child(window)
	var parent := panel.get_parent()
	var index := panel.get_index()
	parent.remove_child(panel)
	window.add_child(panel)
	panel.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	window.popup_centered()
	await _frames(10)
	var results: Control = panel.search_view().find_child("Results", true, false)
	var shown := 0
	for row: Control in panel.search_view().rows():
		if results.get_global_rect().grow(0.5).encloses(row.get_global_rect()):
			shown += 1
	print("dock check: in a window, %s, shape %s, %d rows in full" % [panel.size, panel.shape(), shown])
	await _screenshot(path, window)
	window.remove_child(panel)
	parent.add_child(panel)
	parent.move_child(panel, index)
	window.queue_free()


## Nothing in the dock needs more than 250 px, so nothing is clipped there.
func _check_fits(panel: Control, when: String) -> void:
	await _frames(2)
	var limit := 250.0 * EditorInterface.get_editor_scale()
	var widest := panel.get_combined_minimum_size().x
	var view: Control = panel.search_view()
	for row: Control in view.rows():
		widest = maxf(widest, row.get_combined_minimum_size().x)
	_check(widest <= limit, "the dock fits in 250 px %s (needs %d px)" % [when, widest])
	if widest > limit:
		_dump(panel, 0)


func _dump(node: Node, depth: int) -> void:
	if node is Control and node.visible:
		var w: float = node.get_combined_minimum_size().x
		if w > 200:
			print("%s%s %s %d" % ["  ".repeat(depth), node.name, node.get_class(), w])
		for child in node.get_children():
			_dump(child, depth + 1)


func _select(node: Node) -> void:
	EditorInterface.get_selection().clear()
	EditorInterface.get_selection().add_node(node)


## Saves a level with an empty player, a Node2D (with a Control under it),
## a Node3D, a Control, and an unnamed 2D player under Door, and opens it.
func _open_level() -> Node:
	var level := Node2D.new()
	level.name = "Level"
	var jump := AudioStreamPlayer.new()
	jump.name = "JumpSound"
	var hero := Node2D.new()
	hero.name = "Hero"
	var body := Node3D.new()
	body.name = "Body"
	var hud := Control.new()
	hud.name = "Hud"
	var door := Node2D.new()
	door.name = "Door"
	for node: Node in [jump, hero, body, hud, door]:
		level.add_child(node)
		node.owner = level
	var weapon := Node.new()
	weapon.name = "Weapon"
	hero.add_child(weapon)
	weapon.owner = level
	var door_player := AudioStreamPlayer2D.new()
	door_player.name = "AudioStreamPlayer2D"
	door.add_child(door_player)
	door_player.owner = level
	var packed := PackedScene.new()
	packed.pack(level)
	ResourceSaver.save(packed, SCENE)
	level.free()
	EditorInterface.open_scene_from_path(SCENE)
	await _frames(5)
	return EditorInterface.get_edited_scene_root()


func _wait_for_results(view: Control) -> void:
	var deadline := Time.get_ticks_msec() + 10_000
	await _frames(1)
	while view.state != "results" and Time.get_ticks_msec() < deadline:
		await _frames(1)


func _wait_playing(preview: Node) -> void:
	var deadline := Time.get_ticks_msec() + 10_000
	while preview.is_fetching() and Time.get_ticks_msec() < deadline:
		await _frames(1)


## Where the mock's last search said it came from: the end of X-Soundza-Client.
func _last_from(screen: Control) -> String:
	var client: Node = screen._config._client
	var http := HTTPRequest.new()
	client.add_child(http)
	http.request("%s/_mock/last" % OS.get_environment("SOUNDZA_MOCK_URL"))
	var result: Array = await http.request_completed
	http.queue_free()
	var json := JSON.new()
	if json.parse(result[3].get_string_from_utf8()) != OK or not json.data is Dictionary:
		return ""
	var header := String(json.data.get("search_client", ""))
	var at := header.find(" from/")
	return header.substr(at + 6) if at != -1 else ""


func _screenshot(path: String, window: Window = null) -> void:
	await _frames(30)
	var viewport: Viewport = window if window != null else EditorInterface.get_base_control().get_viewport()
	var image := viewport.get_texture().get_image()
	print("dock check: screenshot %s (%s)" % [path, error_string(image.save_png(path))])


func _find(node_name: String) -> Node:
	return EditorInterface.get_base_control().get_tree().root.find_child(node_name, true, false)


## The dock's panel, wherever it is in the editor.
func _find_panel() -> Node:
	for node: Node in EditorInterface.get_base_control().find_children("soundza", "VBoxContainer", true, false):
		if node.has_method("search_view"):
			return node
	return null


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


## Presses the editor's own Edit › Undo or Redo (the menu Ctrl+Z runs).
func _editor_menu(text: String) -> void:
	var found := _menu_item(EditorInterface.get_base_control(), text)
	_check(not found.is_empty(), "found Edit › %s" % text)
	if not found.is_empty():
		found[0].id_pressed.emit(found[0].get_item_id(found[1]))


## The first [PopupMenu, index] with `text`, depth first: the editor's own
## Edit menu comes before the script editor's.
func _menu_item(node: Node, text: String) -> Array:
	if node is PopupMenu:
		for i in node.item_count:
			if node.get_item_text(i) == text:
				return [node, i]
	for child in node.get_children(true):
		var found := _menu_item(child, text)
		if not found.is_empty():
			return found
	return []


func _frames(count: int) -> void:
	for i in count:
		await get_tree().process_frame


func _check(ok: bool, what: String) -> void:
	print("  %s  %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		_failed += 1


func _quit() -> void:
	print("DOCK_CHECK %s" % ("OK" if _failed == 0 else "FAILED"))
	get_tree().quit(0 if _failed == 0 else 1)
