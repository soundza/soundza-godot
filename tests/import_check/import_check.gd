@tool
extends EditorPlugin
## Test only. tests/run.sh starts a headless editor with this plugin enabled,
## against the mock's "guest" scenario. It turns the Soundza plugin on and
## imports, through the editor's own file system and importers:
## - a one-shot, from its row's Add button;
## - a looping music track (OGG) and an ambience bed with a loop window (WAV);
## - a variation set, as an AudioStreamRandomizer (signed in);
## - a sound with Use on, then undoes and redoes it;
## and checks each plays, the license file and .soundza.json, and that an
## open script editor tab shows the new .soundza.json. Then the UX follow-ups
## (docs/godot-plugin-ux.md): the audio folder, Replace on, Use on
## several nodes, undo names, toasts (4.4+) or a line (4.3) with Undo, no
## FileSystem jump, and one scan per batch. Quits with 0 or 1.
## With SOUNDZA_SCREENSHOT set (and a real display) it also saves a PNG of the
## Sounds tab with the import buttons.

const AUDIO := "res://audio"
## Where .soundza.json and the license file live, whatever the audio folder.
const HOME := "res://"
const Notify := preload("res://addons/soundza/editor/notify.gd")
const AudioFolder := preload("res://addons/soundza/import/audio_folder.gd")
const SCENE := "res://import_check_level.tscn"
const OTHER_SCENE := "res://import_check_other.tscn"

const Isolation := preload("res://tests/isolation.gd")

var _failed := 0


func _enter_tree() -> void:
	_run.call_deferred()


func _run() -> void:
	if Isolation.refuse("IMPORT_CHECK"):
		get_tree().quit(1)
		return
	await _frames(10)
	var settings := EditorInterface.get_editor_settings()
	OS.set_environment("SOUNDZA_BASE_URL", "%s/guest/v1" % OS.get_environment("SOUNDZA_MOCK_URL"))
	settings.set_setting("soundza/api_key", "")
	EditorInterface.set_plugin_enabled("soundza", true)
	var screen := await _wait_for_screen()
	_check(screen != null, "the Sounds tab is added")
	var importer: Node = EditorInterface.get_base_control().get_tree().root.find_child("SoundzaImporter", true, false)
	_check(importer != null, "the importer is added")
	if screen == null or importer == null:
		return _quit()
	await _wait_for_config(screen)
	var player := await _open_level()

	# A one-shot, from its row's Add button. The first import in the project
	# says where files go.
	_check(not FileAccess.file_exists(HOME + ".soundza.json"), "the project has no imports yet")
	await screen.search("coin")
	var row: Control = _row(screen, "Coins Pickup")
	var add: Button = row.find_child("Action_add", true, false) if row != null else null
	_check(add != null and add.text == "Add", "a result row has Add")
	if add == null:
		return _quit()
	add.pressed.emit()
	await _frames(2)
	_check(add.text.begins_with("Adding…") and add.disabled, "while it works, the button says Adding… and can't be pressed again")
	var one_shot: Dictionary = await importer.finished
	await _frames(1)
	_check(one_shot.ok and one_shot.file == AUDIO + "/sfx/coins_pickup.wav", "Add downloads a one-shot into sfx/ (%s %s)" % [one_shot.file, one_shot.error])
	_check(is_instance_valid(add) and add.text == "Added" and not add.disabled, "the button says it's added")
	await _frames(2)
	_check(String(Notify.last.get("message")) == "Added Coins Pickup to your project · Saved in res://audio/ · Change it in Project Settings › Soundza",
		"the first import says where files go, once (%s)" % Notify.last.get("message"))
	await _check_plays(one_shot.file, "the one-shot")

	# Open .soundza.json in the script editor, as someone checking it would.
	EditorInterface.edit_resource(load(HOME + ".soundza.json"))
	await _frames(5)
	_check(_open_tab_text().contains("coins_pickup.wav"), ".soundza.json is open in the script editor")
	# File times are in whole seconds: let the next write land in a later one.
	await get_tree().create_timer(1.2).timeout

	var music: Dictionary = await importer.import_sound(_row(screen, "Boss Battle 5 V1").sound if _row(screen, "Boss Battle 5 V1") else {})
	_check(music.ok and music.file == AUDIO + "/music/boss_battle_5_v1.ogg", "a music loop comes in as OGG under music/ (%s)" % music.file)
	var ogg := load(music.file) as AudioStreamOggVorbis
	_check(ogg != null and ogg.loop, "and is imported looping")
	await _check_plays(music.file, "the music loop")
	_check(_open_tab_text().contains("boss_battle_5_v1.ogg"), "the open .soundza.json tab shows the new entry (not a stale copy)")

	var bed: Dictionary = await importer.import_sound(_row(screen, "Forest Birdsong Ambience").sound if _row(screen, "Forest Birdsong Ambience") else {})
	var wav := load(bed.file) as AudioStreamWAV if bed.ok else null
	_check(bed.ok and bed.file == AUDIO + "/ambience/forest_birdsong_ambience.wav", "an ambience bed with a loop window comes in as WAV under ambience/")
	_check(wav != null and wav.loop_mode == AudioStreamWAV.LOOP_FORWARD and wav.loop_begin == 5513 and wav.loop_end == 38588,
		"looping forward between its loop points (%s)" % [str([wav.loop_mode, wav.loop_begin, wav.loop_end]) if wav else "not loaded"])
	await _check_plays(bed.file, "the ambience bed")

	# Signed in: variations, and Use on.
	settings.set_setting("soundza/api_key", "sk_test")
	EditorInterface.get_selection().clear()
	EditorInterface.get_selection().add_node(player)
	await _frames(2)
	await screen.search("coin")
	var coins: Dictionary = _row(screen, "Coins Pickup").sound
	var labels: Array = screen.row_actions.for_sound(coins).map(func(action: Dictionary) -> String: return action.label)
	# G6 adds Make variations after them while features.vary is on.
	_check(labels == ["Added", "Add set (4 takes)", "Use set on JumpSound", "Use just this one on JumpSound", "Make variations"], "signed in with a player selected: Add (still Added from before), Add set, Use set on <node>, then the single sound (%s)" % [labels])
	var coins_row: Control = _row(screen, "Coins Pickup")
	if coins_row != null:
		_check(coins_row.primary_action() == "use_set_on", "the set is the row's main action when the sound has takes (%s)" % coins_row.primary_action())
	if not OS.get_environment("SOUNDZA_SCREENSHOT").is_empty():
		await _screenshot(OS.get_environment("SOUNDZA_SCREENSHOT"))

	var scans: int = importer.scans_started
	var set_result: Dictionary = await importer.import_set(coins)
	_check(set_result.ok and set_result.file == AUDIO + "/sfx/coins_pickup.tres" and set_result.takes.size() == 4, "a set downloads 4 takes and saves a .tres (%s)" % set_result.error)
	_check(importer.scans_started - scans == 1, "its 4 takes are imported with one filesystem scan (%d)" % (importer.scans_started - scans))
	var randomizer := load(set_result.file) as AudioStreamRandomizer if set_result.ok else null
	_check(randomizer != null and randomizer.streams_count == 4 and randomizer.get_stream(3) != null
		and randomizer.get_stream(3).resource_path == AUDIO + "/sfx/coins_pickup_04.wav", "an AudioStreamRandomizer over the 4 takes")
	_check(randomizer != null and randomizer.playback_mode == AudioStreamRandomizer.PLAYBACK_RANDOM_NO_REPEATS
		and is_equal_approx(randomizer.random_pitch, 1.05) and is_equal_approx(randomizer.random_volume_offset_db, 1.0), "with the kit settings: no repeats, 1.05 pitch, ±1 dB")
	await _check_plays(set_result.file, "the set")
	var set_again: Dictionary = await importer.import_set(coins)
	_check(set_again.ok and set_again.get("reused", false) and set_again.file == set_result.file and set_again.takes == set_result.takes, "adding the set again reuses it (%s)" % set_again.file)
	var set_on: Dictionary = await importer.use_set_on_targets(coins, [{"node": player, "property": "stream"}])
	_check(set_on.ok and player.stream is AudioStreamRandomizer and player.stream.resource_path == set_result.file, "Use set on puts the set's randomizer on the player (%s)" % set_on.error)
	await _frames(1)
	_check(importer._is_set_on(coins) and String(screen.row_actions.for_sound(coins).filter(func(a: Dictionary) -> bool: return a.id == "use_set_on")[0].label) == "✓ Set on JumpSound", "and the row says the set is on it")
	var set_history: UndoRedo = get_undo_redo().get_history_undo_redo(get_undo_redo().get_object_history_id(player))
	set_history.undo()
	_check(player.stream == null, "one Ctrl+Z takes the set off again")

	AudioServer.add_bus()
	AudioServer.set_bus_name(AudioServer.bus_count - 1, "UI")
	var bright: Dictionary = _row(screen, "Bright Coin Pickup").sound
	var used: Dictionary = await importer.use_on(bright, player)
	_check(used.ok and player.stream != null and player.stream.resource_path == AUDIO + "/ui/bright_coin_pickup.wav", "Use on imports a UI sound into ui/ and sets the stream (%s)" % used.error)
	_check(player.volume_db == -8.0 and player.bus == "UI", "and volume_db from mix.gain_db, and the UI bus since it exists (%s, %s)" % [player.volume_db, player.bus])
	var undo_redo := get_undo_redo()
	var history: UndoRedo = undo_redo.get_history_undo_redo(undo_redo.get_object_history_id(player))
	history.undo()
	_check(player.stream == null and player.volume_db == 0.0 and player.bus == "Master", "one Ctrl+Z puts all three back")
	history.redo()
	_check(player.stream != null and player.volume_db == -8.0 and player.bus == "UI", "and redo sets them again")
	await _check_plays(player.stream.resource_path, "the sound on the player")
	var used_again: Dictionary = await importer.use_on(bright, player)
	_check(used_again.ok and used_again.get("reused", false) and player.stream.resource_path == AUDIO + "/ui/bright_coin_pickup.wav",
		"Use on a sound already in the project reuses its file (%s)" % used_again.file)

	# Add again on a sound already in the project: no new copy, and the row
	# says so. The FileSystem dock doesn't move: the toast offers that.
	var coins_add: Button = _row(screen, "Coins Pickup").find_child("Action_add", true, false) if _row(screen, "Coins Pickup") != null else null
	EditorInterface.get_file_system_dock().navigate_to_path("res://tests/fixtures/loop.ogg")
	await _frames(2)
	var paths_before := EditorInterface.get_selected_paths()
	if coins_add != null:
		coins_add.pressed.emit()
		var add_again: Dictionary = await importer.finished
		await _frames(2)
		_check(add_again.get("reused", false) and coins_add.text == "Already in your project", "Add on a sound already added says \"Already in your project\" (%s)" % coins_add.text)
		_check(EditorInterface.get_selected_paths() == paths_before, "and doesn't select the file in the FileSystem dock (%s)" % [EditorInterface.get_selected_paths()])
		_check_notice("Coins Pickup is already in your project", ["Show in FileSystem"])
	else:
		_check(false, "the Coins Pickup row is still there")

	_check_records()
	var last := await _mock_last(screen)
	var headers: Dictionary = last.get("storage_headers", {})
	_check(not headers.is_empty() and not headers.has("authorization") and not headers.has("x-soundza-client"), "the signed storage links got none of our headers (C4)")
	await _check_use_on_rows(screen, importer, player)
	_check_folder_answers()
	_quit()


## Use on from a row: Replace on a player with a sound, Use on 3 nodes (one
## import, one undo step), the undo name, and the toast or line with Undo.
func _check_use_on_rows(screen: Control, importer: Node, jump: Node) -> void:
	var root := EditorInterface.get_edited_scene_root()
	var hit_a := AudioStreamPlayer2D.new()
	hit_a.name = "HitA"
	var hit_b := AudioStreamPlayer3D.new()
	hit_b.name = "HitB"
	for node: Node in [hit_a, hit_b]:
		root.add_child(node)
		node.owner = root
	var selection := EditorInterface.get_selection()
	selection.clear()
	selection.add_node(jump)
	await _frames(2)
	await screen.search("coin")
	var row := _row(screen, "Coins Pickup")
	var use: Button = row.find_child("Action_use_on", true, false) if row != null else null
	_check(use != null and use.text == "Replace with just this one" and use.tooltip_text == "Replace the sound on JumpSound", "beside the set, a player that already has a sound offers Replace with just this one, the node in its tooltip (%s)" % (use.text if use else "no button"))
	for node: Node in [hit_a, hit_b]:
		selection.add_node(node)
	await _frames(2)
	_check(use != null and use.text == "Use just this one on 3 nodes", "three players selected: Use just this one on 3 nodes (%s)" % (use.text if use else ""))
	if use == null:
		return
	var old_stream: AudioStream = jump.stream
	var downloads_before: int = (await _mock_last(screen)).get("file_queries", []).size()
	var paths_before := EditorInterface.get_selected_paths()
	use.pressed.emit()
	await importer.finished
	await _frames(3)
	var file := AUDIO + "/sfx/coins_pickup.wav"
	_check([jump, hit_a, hit_b].all(func(node: Node) -> bool: return node.stream != null and node.stream.resource_path == file), "all three get the sound")
	_check((await _mock_last(screen)).get("file_queries", []).size() == downloads_before, "from one copy, with no new download")
	var undo_redo := get_undo_redo()
	var history: UndoRedo = undo_redo.get_history_undo_redo(undo_redo.get_object_history_id(jump))
	_check(history.get_current_action_name() == "soundza: use Coins Pickup on 3 nodes", "the undo history says what happened (%s)" % history.get_current_action_name())
	_check(EditorInterface.get_selected_paths() == paths_before, "the FileSystem dock didn't move")
	_check_notice("Added Coins Pickup to 3 nodes", ["Undo", "Show in FileSystem"])
	if not OS.get_environment("SOUNDZA_SCREENSHOT").is_empty():
		await _screenshot(OS.get_environment("SOUNDZA_SCREENSHOT") + "-toast.png")
	var undo := Notify.button_in(Notify.last.get("actions"), "Undo")
	if undo != null:
		undo.pressed.emit()
		await _frames(2)
	_check(jump.stream == old_stream and hit_a.stream == null and hit_b.stream == null, "its Undo puts all three back in one step")
	_check(history.get_current_action_name() == "soundza: undo use Coins Pickup on 3 nodes", "as its own step in the editor's history, so Ctrl+Z stays in step (%s)" % history.get_current_action_name())
	# A second press (the toast's button stays; a 4.3 line closes) changes
	# nothing, and says why.
	if is_instance_valid(undo):
		undo.pressed.emit()
		await _frames(2)
		_check(Notify.last.get("message") == "Already undone", "a second press says it's already undone (%s)" % Notify.last.get("message"))
	_check(history.get_current_action_name() == "soundza: undo use Coins Pickup on 3 nodes", "and changes nothing")
	history.undo()
	_check([jump, hit_a, hit_b].all(func(node: Node) -> bool: return node.stream != null and node.stream.resource_path == file), "undoing that brings the sound back on all three")
	history.undo()
	_check(jump.stream == old_stream and hit_a.stream == null and hit_b.stream == null, "and undoing again takes it off: the history is in step")

	# One player, from the row: the undo name names it.
	selection.clear()
	selection.add_node(hit_a)
	await _frames(2)
	_check(use.text == "Use just this one on HitA", "one empty player: Use just this one on HitA (%s)" % use.text)
	use.pressed.emit()
	await importer.finished
	await _frames(3)
	_check(history.get_current_action_name() == "soundza: use Coins Pickup on HitA", "undo name: soundza: use Coins Pickup on HitA (%s)" % history.get_current_action_name())
	_check_notice("Added Coins Pickup to HitA", ["Undo", "Show in FileSystem"])

	# Its volume changed since: Undo still takes the sound off, and leaves
	# the new volume.
	var hit_undo := Notify.button_in(Notify.last.get("actions"), "Undo")
	var set_volume: float = hit_a.volume_db
	hit_a.volume_db = set_volume + 3.0
	if hit_undo != null:
		hit_undo.pressed.emit()
		await _frames(2)
	_check(hit_a.stream == null and is_equal_approx(hit_a.volume_db, set_volume + 3.0), "Undo after a volume change takes the sound off and keeps the new volume")
	_check(Notify.last.get("message") == "Undone (kept your volume and bus changes)", "and says so (%s)" % Notify.last.get("message"))

	# Its scene is open in another tab: Undo says to switch back.
	use.pressed.emit()
	await importer.finished
	await _frames(3)
	var away_undo := Notify.button_in(Notify.last.get("actions"), "Undo")
	var other_scene := Node2D.new()
	other_scene.name = "Other"
	var other_packed := PackedScene.new()
	other_packed.pack(other_scene)
	other_scene.free()
	ResourceSaver.save(other_packed, OTHER_SCENE)
	EditorInterface.open_scene_from_path(OTHER_SCENE)
	await _frames(5)
	if away_undo != null:
		away_undo.pressed.emit()
		await _frames(2)
	_check(Notify.last.get("message") == "Switch to %s to undo" % SCENE.get_file(), "with its scene in another tab, Undo says to switch (%s)" % Notify.last.get("message"))
	EditorInterface.open_scene_from_path(SCENE)
	await _frames(5)
	_check(hit_a.stream != null, "and changes nothing")
	selection.clear()
	selection.add_node(hit_a)
	await _frames(2)

	# Its sound changed since: Undo does nothing and says so.
	use.pressed.emit()
	await importer.finished
	await _frames(3)
	var stale_undo := Notify.button_in(Notify.last.get("actions"), "Undo")
	var other := AudioStreamWAV.new()
	hit_a.stream = other
	var name_before := history.get_current_action_name()
	if stale_undo != null:
		stale_undo.pressed.emit()
		await _frames(2)
	_check(hit_a.stream == other and history.get_current_action_name() == name_before, "Undo after the sound was changed does nothing")
	_check(Notify.last.get("message") == "Couldn't undo: HitA has changed since", "and says so (%s)" % Notify.last.get("message"))


## Notify's last confirmation: a toast on 4.4+ (with our buttons in it), a
## line in the view on 4.3.
func _check_notice(message: String, buttons: Array) -> void:
	var want := "toast" if Notify.toasts_available() else "line"
	var last: Dictionary = Notify.last
	_check(last.get("kind") == want and last.get("message") == message, "a %s: \"%s\" (%s: \"%s\")" % [want, message, last.get("kind"), last.get("message")])
	var missing := buttons.filter(func(text: String) -> bool: return Notify.button_in(last.get("actions"), text) == null)
	_check(missing.is_empty(), "with %s (missing %s)" % [buttons, missing])


## The audio folder, chosen from the project alone (no question).
func _check_folder_answers() -> void:
	# .gdignore: Godot never imports the stand-in audio files below.
	var probe := "res://tests/folder_probe"
	DirAccess.make_dir_recursive_absolute(probe)
	FileAccess.open(probe + "/.gdignore", FileAccess.WRITE).close()
	for dir: String in [probe + "/plain/Assets/Sounds/ui", probe + "/own/sfx", probe + "/ours/audio", probe + "/ours/sounds", probe + "/two/sounds", probe + "/two/assets/audio", probe + "/none/art", probe + "/vfx/sfx", probe + "/vfx/sounds"]:
		DirAccess.make_dir_recursive_absolute(dir)
	for file: String in [probe + "/plain/Assets/Sounds/ui/click.ogg", probe + "/own/sfx/hit.wav", probe + "/ours/sounds/a.mp3", probe + "/two/sounds/a.wav", probe + "/two/assets/audio/b.ogg", probe + "/vfx/sfx/spark.png", probe + "/vfx/sounds/step.wav"]:
		FileAccess.open(file, FileAccess.WRITE).close()
	_check(AudioFolder.folder("", probe + "/plain") == probe + "/plain/Assets/Sounds/", "one audio folder of its own: that one, keeping its case")
	_check(AudioFolder.folder("", probe + "/own") == probe + "/own/sfx/", "a top-level sfx/ with sounds in it counts")
	_check(AudioFolder.folder("", probe + "/vfx") == probe + "/vfx/sounds/", "an sfx/ of visual effects (no audio files) doesn't")
	_check(AudioFolder.folder("", probe + "/ours") == probe + "/ours/audio/", "audio/ exists: audio/, whatever else is there")
	_check(AudioFolder.folder("", probe + "/two") == probe + "/two/audio/", "two of its own: audio/, so teammates never get different answers")
	_check(AudioFolder.folder("", probe + "/none") == probe + "/none/audio/", "none: audio/")
	_check(AudioFolder.folder("res://team/sfx", probe + "/plain") == "res://team/sfx/", "a folder set in Project Settings wins")
	_check(AudioFolder.folder("res://audio/", probe + "/plain") == "res://audio/", "even res://audio/, set on purpose")
	_check(ProjectSettings.get_setting("soundza/audio_folder") == "", "and nothing changes Project Settings")


func _check_records() -> void:
	var license := FileAccess.get_file_as_string(HOME + "SOUNDZA_LICENSE.txt")
	_check(license.begins_with("Sounds from Soundza — https://soundza.com\n") and license.count("Sounds from Soundza") == 1, "the license file starts with the header, once")
	var lines := Array(license.split("\n")).filter(func(line: String) -> bool: return line.begins_with("- "))
	var files: Array = lines.map(func(line: String) -> String: return line.get_slice(" — ", 0).trim_prefix("- "))
	_check(files == ["audio/sfx/coins_pickup.wav", "audio/music/boss_battle_5_v1.ogg", "audio/ambience/forest_birdsong_ambience.wav",
		"audio/sfx/coins_pickup_01.wav", "audio/sfx/coins_pickup_02.wav", "audio/sfx/coins_pickup_03.wav", "audio/sfx/coins_pickup_04.wav", "audio/ui/bright_coin_pickup.wav"],
		"one line per imported file (%s)" % [files])
	_check(lines[6].ends_with("[AI-generated]") and not lines[5].contains("AI"), "the AI take is labelled")
	_check(license.contains("ambience/forest_birdsong_ambience.wav — \"Forest Birdsong Ambience\" — https://soundza.com/sound/forest-birdsong-ambience"), "lines carry the title and page")

	var json := JSON.new()
	json.parse(FileAccess.get_file_as_string(HOME + ".soundza.json"))
	var sounds: Array = json.data.sounds if json.data is Dictionary else []
	var record_files: Array = sounds.map(func(entry: Dictionary) -> String: return entry.file)
	_check(record_files == [AUDIO + "/sfx/coins_pickup.wav", AUDIO + "/music/boss_battle_5_v1.ogg", AUDIO + "/ambience/forest_birdsong_ambience.wav",
		AUDIO + "/sfx/coins_pickup.tres", AUDIO + "/ui/bright_coin_pickup.wav"], ".soundza.json has one entry per import (%s)" % [record_files])
	var set_entry: Dictionary = sounds[3] if sounds.size() > 3 else {}
	_check(set_entry.get("takes", []).size() == 4 and set_entry.takes[3].ai == true and set_entry.takes[3].id == "var-coins-3", "the set's entry lists its takes")
	_check(sounds.size() > 2 and sounds[2].creator == "Field Notes" and sounds[2].id.begins_with("cmw7s360ii4nd3k00icvkfc8y"), "entries carry the id and creator")


## Saves a level with an empty AudioStreamPlayer and opens it.
func _open_level() -> AudioStreamPlayer:
	var level := Node2D.new()
	level.name = "Level"
	var jump := AudioStreamPlayer.new()
	jump.name = "JumpSound"
	level.add_child(jump)
	jump.owner = level
	var packed := PackedScene.new()
	packed.pack(level)
	ResourceSaver.save(packed, SCENE)
	level.free()
	EditorInterface.open_scene_from_path(SCENE)
	await _frames(5)
	return EditorInterface.get_edited_scene_root().get_node("JumpSound")


func _check_plays(path: String, what: String) -> void:
	var stream := load(path) as AudioStream
	var player := AudioStreamPlayer.new()
	EditorInterface.get_base_control().add_child(player)
	player.stream = stream
	player.play()
	await _frames(2)
	_check(stream != null and stream.get_length() >= 0.0 and player.playing, "%s plays" % what)
	player.queue_free()


## The text of the open script editor tab showing .soundza.json.
func _open_tab_text() -> String:
	for editor: ScriptEditorBase in EditorInterface.get_script_editor().get_open_script_editors():
		var text: String = editor.get_base_editor().text
		if text.contains("\"sounds\""):
			return text
	return ""


func _row(screen: Control, title: String) -> Control:
	for row: Control in screen.search_view().rows():
		if row.sound.get("title") == title:
			return row
	return null


func _mock_last(screen: Control) -> Dictionary:
	var client: Node = screen._config._client
	var url := "%s/_mock/last" % OS.get_environment("SOUNDZA_MOCK_URL")
	var http := HTTPRequest.new()
	client.add_child(http)
	http.request(url)
	var result: Array = await http.request_completed
	http.queue_free()
	var json := JSON.new()
	return json.data if json.parse(result[3].get_string_from_utf8()) == OK else {}


func _screenshot(path: String) -> void:
	EditorInterface.set_main_screen_editor("Sounds")
	await _frames(30)
	var image := EditorInterface.get_base_control().get_viewport().get_texture().get_image()
	print("import check: screenshot %s (%s)" % [path, error_string(image.save_png(path))])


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
	print("IMPORT_CHECK %s" % ("OK" if _failed == 0 else "FAILED"))
	get_tree().quit(0 if _failed == 0 else 1)
