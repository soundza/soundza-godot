@tool
extends EditorPlugin
## Test only. tests/run.sh starts a headless editor with this plugin enabled,
## against the mock's "guest" scenario. It writes a project with five Soundza
## sounds (one of them removed in the mock), turns the Soundza plugin on, and
## checks:
## - the removals check runs on start and flags the Credits button;
## - the Credits window lists the sounds and flags the removed one;
## - Find a replacement closes the window and searches the Sounds tab;
## - a second start within the day doesn't ask the API again.
## Quits with 0 or 1. With SOUNDZA_SCREENSHOT set (and a real display) it also
## saves PNGs of the Sounds tab and the Credits window: <path> and
## <path minus .png>-window.png.

const Records := preload("res://addons/soundza/import/records.gd")
const AUDIO := "res://audio"
const FOREST := "cmw7s360ii4nd3k00icvkfc8y"

const Isolation := preload("res://tests/isolation.gd")

var _failed := 0


func _enter_tree() -> void:
	_run.call_deferred()


func _run() -> void:
	if Isolation.refuse("CREDITS_CHECK"):
		get_tree().quit(1)
		return
	# The license file and .soundza.json go in AUDIO here, not the project root.
	Records.home_override = AUDIO
	await _frames(10)
	_write_project()
	var settings := EditorInterface.get_editor_settings()
	OS.set_environment("SOUNDZA_BASE_URL", "%s/guest/v1" % OS.get_environment("SOUNDZA_MOCK_URL"))
	settings.set_setting("soundza/api_key", "")
	# Start from no removals state: an earlier editor check in the same copy
	# (the editor hooks') ran the daily check already.
	var state := EditorInterface.get_editor_paths().get_project_settings_dir().path_join("soundza_removals.json")
	if FileAccess.file_exists(state):
		DirAccess.remove_absolute(state)
	var asked_before := (await _removals_asked()).size()
	EditorInterface.set_plugin_enabled("soundza", true)
	var screen := await _wait_for_screen()
	var credits: Node = EditorInterface.get_base_control().get_tree().root.find_child("SoundzaCredits", true, false)
	_check(screen != null and credits != null, "the Sounds tab and Credits are added")
	if screen == null or credits == null:
		return _quit()

	var panel: Control = screen.panel()
	var deadline := Time.get_ticks_msec() + 10_000
	while credits.menu_label() == "Sounds in this project" and Time.get_ticks_msec() < deadline:
		await _frames(1)
	_check(credits.menu_label() == "Sounds in this project (1 removed)", "on start, the removals check flags ⋯'s item (%s)" % credits.menu_label())
	_check("Sounds in this project (1 removed)" in panel.menu_labels(), "in the Sounds tab's ⋯ (%s)" % [panel.menu_labels()])
	_check((await _removals_asked()).size() == asked_before + 1, "after one request")
	_check(FileAccess.file_exists(EditorInterface.get_editor_paths().get_project_settings_dir().path_join("soundza_removals.json")),
		"its state is kept in the project's .godot folder")

	panel._on_menu(panel.MENU_CREDITS)
	await _frames(5)
	var view: Control = credits.view()
	_check(credits.is_open(), "⋯ › Sounds in this project opens the window")
	_check(credits._dialog.title == "Sounds in this project" and credits.COMMAND_NAME == "soundza: Sounds in this project" and credits.MENU_ITEM == "soundza sounds in this project…",
		"named alike: the window, the palette entry and the Tools item")
	_check(view.entries().size() == 5, "listing the project's 5 sounds (%d)" % view.entries().size())
	_check(view.removed_text().begins_with("1 sound was removed from soundza."), "with the removed one flagged")
	_check(view.credits_text().contains("Laser Zap (made with AI)") and view.credits_text().contains("Forest Birdsong Ambience by Field Notes"),
		"and the credits text names creators and AI")

	if not OS.get_environment("SOUNDZA_SCREENSHOT").is_empty():
		await _screenshot(OS.get_environment("SOUNDZA_SCREENSHOT"), credits)

	var forest: Node = null
	for row: Node in view.rows():
		if row.get_meta("entry").id == FOREST:
			forest = row
	var find: Button = forest.find_child("FindReplacement", true, false) if forest != null else null
	_check(find != null, "the removed sound has Find a replacement")
	if find != null:
		find.pressed.emit()
		await _frames(5)
		_check(not credits.is_open(), "which closes the window")
		_check(screen.search_view().query_text() == "Forest Birdsong Ambience", "and searches the Sounds tab for it (%s)" % screen.search_view().query_text())

	# Off and on again: a new start within the day doesn't ask again.
	var asked := (await _removals_asked()).size()
	EditorInterface.set_plugin_enabled("soundza", false)
	await _frames(5)
	EditorInterface.set_plugin_enabled("soundza", true)
	screen = await _wait_for_screen()
	await _frames(30)
	credits = EditorInterface.get_base_control().get_tree().root.find_child("SoundzaCredits", true, false)
	_check((await _removals_asked()).size() == asked, "a second start the same day doesn't ask again")
	_check(credits != null and credits.menu_label() == "Sounds in this project (1 removed)", "and still flags ⋯'s item")
	EditorInterface.set_plugin_enabled("soundza", false)
	await _frames(5)
	_quit()


## Five sounds, as import records them, with real WAVs so the editor
## imports them cleanly.
func _write_project() -> void:
	var sounds := []
	for item: Array in [
		["cmwx9eplk00em08jpj1lh18wc", "Coins Pickup", "sfx/coins_pickup.wav", null, false],
		[FOREST, "Forest Birdsong Ambience", "ambience/forest_birdsong_ambience.wav", "Field Notes", false],
		["cmai0gen00000000000000001", "Laser Zap", "sfx/laser_zap.wav", null, true],
		["cmai0gen00000000000000002", "Magic Chime", "sfx/magic_chime.wav", "Pixel Choir", true],
		["cmukc8kdxfng4cdvohnilvz9l", "Bright Coin Pickup", "ui/bright_coin_pickup.wav", null, false],
	]:
		var file: String = AUDIO + "/" + item[2]
		DirAccess.make_dir_recursive_absolute(file.get_base_dir())
		var wav := AudioStreamWAV.new()
		wav.format = AudioStreamWAV.FORMAT_16_BITS
		wav.mix_rate = 22050
		var data := PackedByteArray()
		data.resize(4410)
		wav.data = data
		wav.save_to_wav(ProjectSettings.globalize_path(file))
		sounds.append({
			"id": item[0], "file": file, "title": item[1], "url": "https://soundza.com/sound/" + String(item[1]).to_lower().replace(" ", "-"),
			"creator": item[3], "ai": item[4], "license": "https://soundza.com/license", "imported": "2026-12-01T12:00:00",
		})
	var out := FileAccess.open(AUDIO + "/.soundza.json", FileAccess.WRITE)
	out.store_string(JSON.stringify({"version": 1, "sounds": sounds}, "\t") + "\n")
	out.close()
	EditorInterface.get_resource_filesystem().scan()


## The `since` of every removals request the mock has had.
func _removals_asked() -> Array:
	var http := HTTPRequest.new()
	add_child(http)
	http.request(OS.get_environment("SOUNDZA_MOCK_URL") + "/_mock/last")
	var result: Array = await http.request_completed
	http.queue_free()
	var json := JSON.new()
	if json.parse(result[3].get_string_from_utf8()) != OK or not (json.data is Dictionary):
		return []
	return json.data.get("removals_since", [])


func _screenshot(path: String, credits: Node) -> void:
	EditorInterface.set_main_screen_editor("Sounds")
	await _frames(30)
	var image := EditorInterface.get_base_control().get_viewport().get_texture().get_image()
	print("credits check: screenshot %s (%s)" % [path, error_string(image.save_png(path))])
	# The window is its own OS window unless the editor embeds subwindows.
	var window: Window = credits.find_child("SoundzaCreditsDialog", true, false)
	var shot := window.get_texture().get_image() if window != null and window.get_texture() != null else null
	var window_path := path.trim_suffix(".png") + "-window.png"
	if shot != null:
		print("credits check: screenshot %s (%s)" % [window_path, error_string(shot.save_png(window_path))])


func _wait_for_screen() -> Control:
	for i in 60:
		var screen := EditorInterface.get_editor_main_screen().find_child("SoundzaMainScreen", false, false) as Control
		if screen != null:
			return screen
		await _frames(1)
	return null


func _frames(count: int) -> void:
	for i in count:
		await get_tree().process_frame


func _check(ok: bool, what: String) -> void:
	print("  %s  %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		_failed += 1


func _quit() -> void:
	print("CREDITS_CHECK %s" % ("OK" if _failed == 0 else "FAILED"))
	get_tree().quit(0 if _failed == 0 else 1)
