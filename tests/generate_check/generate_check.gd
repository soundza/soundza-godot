@tool
extends EditorPlugin
## Test only. tests/run.sh starts a headless editor with this plugin enabled,
## against the mock's "guest" scenario. It turns the Soundza plugin on and,
## through the Sounds tab and the editor's own importers:
## - as a guest: searches for something missing, presses Generate it, makes
##   a sound effect and adds a take with its row's Add button; makes a Stable
##   music loop and puts it on an audio player with Use on;
## - signed in: presses Make variations on a search result, makes them in
##   the same panel's Make with AI and adds the original and its variations
##   as a set (an AudioStreamRandomizer);
## and checks each plays, and that the license file and .soundza.json mark the
## takes as AI-generated. Quits with 0 or 1.
## With SOUNDZA_SCREENSHOT set (and a real display) it saves PNGs of the
## Sounds tab's Make with AI: <name>.png after the sound, <name>-music.png while music
## runs, <name>-variations.png with the variations.

## Its own audio folder, so the import check's files (same project) don't mix in.
const Records := preload("res://addons/soundza/import/records.gd")
const AUDIO := "res://generated_audio"
const SCENE := "res://generate_check_level.tscn"

const Isolation := preload("res://tests/isolation.gd")

var _failed := 0


func _enter_tree() -> void:
	_run.call_deferred()


func _run() -> void:
	if Isolation.refuse("GENERATE_CHECK"):
		get_tree().quit(1)
		return
	# The license file and .soundza.json go in AUDIO here, not the project root.
	Records.home_override = AUDIO
	await _frames(10)
	var settings := EditorInterface.get_editor_settings()
	OS.set_environment("SOUNDZA_BASE_URL", "%s/guest/v1" % OS.get_environment("SOUNDZA_MOCK_URL"))
	settings.set_setting("soundza/api_key", "")
	ProjectSettings.set_setting("soundza/audio_folder", AUDIO + "/")
	EditorInterface.set_plugin_enabled("soundza", true)
	var screen := await _wait_for_screen()
	var tree_root := EditorInterface.get_base_control().get_tree().root
	var generate: Node = tree_root.find_child("SoundzaGenerate", true, false)
	var importer: Node = tree_root.find_child("SoundzaImporter", true, false)
	_check(screen != null and generate != null and importer != null, "the Sounds tab, Generate and the importer are added")
	if screen == null or generate == null or importer == null:
		return _quit()
	await _wait_for_config(screen)
	# G4's command palette: Generate a sound and Generate music.
	_check(generate._commands == ["soundza/generate_sound", "soundza/generate_music"], "the command palette has Generate a sound and Generate music (%s)" % [generate._commands])
	var panel: Control = screen.panel()
	var make: Control = panel.make_panel()
	var dock: Node = tree_root.find_child("SoundzaDock", true, false)
	var dock_panel: Control = dock.panel() if dock != null else null
	EditorInterface.set_main_screen_editor("2D")
	await get_tree().process_frame
	generate.palette_music()
	await get_tree().process_frame
	var opened: Control = dock_panel if dock_panel != null and dock_panel.is_visible_in_tree() else panel
	_check(opened.current_tab() == "make" and opened.make_panel().kind == "loop", "Generate music opens Make with AI on a loop, in the dock when it shows, else the Sounds tab")
	EditorInterface.set_main_screen_editor("Sounds")
	await _frames(2)
	panel.show_tab("sounds")
	var shot := OS.get_environment("SOUNDZA_SCREENSHOT")
	var player := await _open_level()
	EditorInterface.set_main_screen_editor("Sounds")
	await _frames(2)

	# A guest: nothing found, Generate it, in the Sounds tab's own Make with AI.
	await screen.search("retro laser zap")
	var view: Control = screen.search_view()
	_check(view.state == "results" or view.state == "empty", "searched")
	await screen.search("nothing")
	_check(view.generate_button().visible, "no results shows Generate it")
	view.generate_button().pressed.emit()
	_check(panel.current_tab() == "make" and make.is_visible_in_tree(), "Generate it opens Make with AI in the tab")
	make.set_kind("sound")
	make._prompt.text = "retro laser zap"
	make.make_button().pressed.emit()
	await _until(func() -> bool: return make.state != "working", 20_000)
	var rows: Array = make.rows()
	_check(make.state == "done" and rows.size() == 3 and rows[0].badge_text() == "AI", "three takes, each with the AI badge (%s)" % make.error_text())
	if rows.is_empty():
		return _quit()
	if not shot.is_empty():
		await _screenshot(shot)
	var add: Button = rows[0].find_child("Action_add", true, false)
	_check(add != null and add.text == "Add", "a take has Add, like a search result")
	if add == null:
		return _quit()
	add.pressed.emit()
	var added: Dictionary = await importer.finished
	_check(added.ok and added.file == AUDIO + "/sfx/retro_laser_zap_1.wav", "Add saves the take into sfx/ (%s %s)" % [added.get("file"), added.get("error")])
	await _check_plays(added.file, "the take")

	# Music: a Stable loop, then Use on.
	make.set_kind("loop")
	make.open("calm piano for a menu")
	make.make_button().pressed.emit()
	await _frames(5)
	_check(make.status_text().begins_with("Making your loop"), "a loop shows a progress line (%s)" % make.status_text())
	if not shot.is_empty():
		await _screenshot(shot.get_basename() + "-music.png")
	await _until(func() -> bool: return make.state != "working", 20_000)
	rows = make.rows()
	_check(make.state == "done" and rows.size() == 1, "one loop comes back")
	if rows.is_empty():
		return _quit()
	var used: Dictionary = await importer.use_on(rows[0].sound, player)
	_check(used.ok and used.file == AUDIO + "/music/calm_piano_for_a_menu.ogg", "Use on imports the loop as OGG into music/ (%s %s)" % [used.get("file"), used.get("error")])
	var ogg := player.stream as AudioStreamOggVorbis
	_check(ogg != null and ogg.loop and ogg.resource_path == used.file, "and puts it on the player, looping")
	await _check_plays(used.file, "the loop")

	# Signed in: Make variations on a search result, right there, then the set.
	settings.set_setting("soundza/api_key", "sk_test")
	EditorInterface.get_selection().clear()
	await _frames(2)
	panel.show_tab("sounds")
	await screen.search("coin")
	var coins: Control = _row(screen, "Coins Pickup")
	var vary: Button = coins.find_child("Action_make_variations", true, false) if coins != null else null
	# The full shape shows one main button; Make variations is in ⋯.
	_check(vary != null and vary.text == "Make variations" and coins.primary_action() != "make_variations", "signed in, a sound effect has Make variations, in ⋯ (%s %s %s)" % [vary.text if vary else "none", coins.primary_action() if coins else "", screen.panel().shape()])
	if vary == null:
		return _quit()
	vary.pressed.emit()
	await _frames(2)
	_check(panel.current_tab() == "make" and make.kind == "vary" and make.state == "idle", "it opens Make with AI on variations in the same panel, waiting for Make (%s %s %s)" % [panel.current_tab(), make.kind, make.state])
	make.vary_make_button().pressed.emit()
	await _until(func() -> bool: return make.state != "working", 20_000)
	var set_button: Button = make.set_button()
	_check(make.rows().size() == 6 and set_button != null and set_button.text == "Add set (7 takes)", "six variations and the set's Add set (%s %s)" % [make.error_text(), set_button.text if set_button else "none"])
	if not shot.is_empty():
		await _screenshot(shot.get_basename() + "-variations.png")
	if set_button == null:
		return _quit()
	set_button.pressed.emit()
	var set_result: Dictionary = await importer.finished
	await _frames(1)
	_check(set_result.ok and set_result.file == AUDIO + "/sfx/coins_pickup.tres" and set_result.takes.size() == 7, "the set saves the original and six takes, and a .tres (%s)" % set_result.get("error"))
	var randomizer := load(set_result.file) as AudioStreamRandomizer if set_result.ok else null
	_check(randomizer != null and randomizer.streams_count == 7, "an AudioStreamRandomizer over the seven")
	await _frames(2)
	_check(set_button.text == "Added", "the set's button says it's added (%s)" % set_button.text)
	if set_result.ok:
		await _check_plays(set_result.file, "the set")

	_check_records()
	var last := await _mock_last(screen)
	var headers: Dictionary = last.get("take_headers", {})
	_check(not headers.is_empty() and not headers.has("authorization") and not headers.has("x-soundza-client"), "take links got none of our headers (C4)")
	_quit()


func _check_records() -> void:
	var license := FileAccess.get_file_as_string(AUDIO + "/SOUNDZA_LICENSE.txt")
	var lines := Array(license.split("\n")).filter(func(line: String) -> bool: return line.begins_with("- "))
	var files: Array = lines.map(func(line: String) -> String: return line.get_slice(" — ", 0).trim_prefix("- "))
	_check(files == ["sfx/retro_laser_zap_1.wav", "music/calm_piano_for_a_menu.ogg", "sfx/coins_pickup_01.wav",
		"sfx/coins_pickup_02.wav", "sfx/coins_pickup_03.wav", "sfx/coins_pickup_04.wav", "sfx/coins_pickup_05.wav", "sfx/coins_pickup_06.wav", "sfx/coins_pickup_07.wav"],
		"one license line per file (%s)" % [files])
	var ai: Array = lines.map(func(line: String) -> bool: return line.ends_with("[AI-generated]"))
	_check(ai == [true, true, false, true, true, true, true, true, true], "every generated file is marked AI-generated, the original isn't (%s)" % [ai])

	var json := JSON.new()
	json.parse(FileAccess.get_file_as_string(AUDIO + "/.soundza.json"))
	var sounds: Array = json.data.sounds if json.data is Dictionary else []
	_check(sounds.size() == 3 and sounds[0].ai == true and sounds[1].ai == true, ".soundza.json says ai: true for the take and the loop")
	var takes: Array = sounds[2].get("takes", []) if sounds.size() > 2 else []
	_check(takes.map(func(take: Dictionary) -> bool: return take.ai) == [false, true, true, true, true, true, true], "and lists the set's takes, the variations as AI")


## Saves a level with an empty AudioStreamPlayer and opens it.
func _open_level() -> AudioStreamPlayer:
	var level := Node2D.new()
	level.name = "Level"
	var music := AudioStreamPlayer.new()
	music.name = "MenuMusic"
	level.add_child(music)
	music.owner = level
	var packed := PackedScene.new()
	packed.pack(level)
	ResourceSaver.save(packed, SCENE)
	level.free()
	EditorInterface.open_scene_from_path(SCENE)
	await _frames(5)
	return EditorInterface.get_edited_scene_root().get_node("MenuMusic")


func _check_plays(path: String, what: String) -> void:
	var stream := load(path) as AudioStream
	var player := AudioStreamPlayer.new()
	EditorInterface.get_base_control().add_child(player)
	player.stream = stream
	player.play()
	await _frames(2)
	_check(stream != null and player.playing, "%s plays" % what)
	player.queue_free()


func _row(screen: Control, title: String) -> Control:
	for row: Control in screen.search_view().rows():
		if row.sound.get("title") == title:
			return row
	return null


func _mock_last(screen: Control) -> Dictionary:
	var client: Node = screen._config._client
	var http := HTTPRequest.new()
	client.add_child(http)
	http.request("%s/_mock/last" % OS.get_environment("SOUNDZA_MOCK_URL"))
	var result: Array = await http.request_completed
	http.queue_free()
	var json := JSON.new()
	return json.data if json.parse(result[3].get_string_from_utf8()) == OK else {}


func _screenshot(path: String) -> void:
	EditorInterface.set_main_screen_editor("Sounds")
	await _frames(30)
	var image := EditorInterface.get_base_control().get_viewport().get_texture().get_image()
	print("generate check: screenshot %s (%s)" % [path, error_string(image.save_png(path))])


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


func _until(condition: Callable, timeout_ms: int) -> void:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while not condition.call() and Time.get_ticks_msec() < deadline:
		await _frames(1)


func _frames(count: int) -> void:
	for i in count:
		await get_tree().process_frame


func _check(ok: bool, what: String) -> void:
	print("  %s  %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		_failed += 1


func _quit() -> void:
	print("GENERATE_CHECK %s" % ("OK" if _failed == 0 else "FAILED"))
	get_tree().quit(0 if _failed == 0 else 1)
