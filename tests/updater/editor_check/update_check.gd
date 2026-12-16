@tool
extends EditorPlugin
## Test only. tests/updater/check.sh starts a headless editor with this plugin
## enabled, in a throwaway copy of the project. It updates the real Soundza
## plugin from 1.0.0 to 1.0.1 (the mock's release.zip: this folder's
## addons/soundza/ with the version bumped and one script changed), the way
## an Update button does (through the soundza_updater group), then checks the plugin came back on as 1.0.1 and
## suggests a restart. Quits with 0 or 1.

const Isolation := preload("res://tests/isolation.gd")

var _failed := 0


func _enter_tree() -> void:
	_run.call_deferred()


func _run() -> void:
	if Isolation.refuse("UPDATE_CHECK"):
		get_tree().quit(1)
		return
	await _frames(10)
	var mock := OS.get_environment("SOUNDZA_MOCK_URL")
	OS.set_environment("SOUNDZA_BASE_URL", mock + "/newer/v1")

	EditorInterface.set_plugin_enabled("soundza", true)
	var updater := await _wait_for_updater(null)
	_check(updater != null, "the updater is registered")
	if updater == null:
		return _finish()

	_check(updater.is_in_group(&"soundza_updater"), "the updater is in the soundza_updater group")
	var tree := EditorInterface.get_base_control().get_tree()
	_check(tree.get_first_node_in_group(&"soundza_updater") == updater, "the group finds it")

	await _wait_for_config(updater)
	tree.call_group(&"soundza_updater", &"start_update")
	_check(updater.dialog_text().begins_with("Update the soundza plugin from 1.0.0 to 1.1.0?"), "start_update asks first: %s" % updater.dialog_text().replace("\n", " "))
	_check(updater.dialog_text().contains("Faster search."), "and shows the notes")
	await _screenshot(updater._dialog, "update-confirm.png")
	updater._dialog.hide()

	var manifest: Dictionary = await _get_json(mock + "/current/v1/updates/manifest.json")
	var update := {
		"version": manifest.version,
		"url": mock.replace("127.0.0.1", "localhost") + "/current/v1/updates/release.zip",
		"sha256": manifest.sha256.release,
	}
	print("update check: installing 1.0.1")
	var result = await updater.update_to(update)
	_check(result.ok, "the update installs (%s %s)" % [result.error_code, result.message])
	_check(result.scripts_changed, "it reports changed scripts")

	var reloaded := await _wait_for_updater(updater)
	_check(reloaded != null, "the plugin was turned off and on again")
	_check(EditorInterface.is_plugin_enabled("soundza"), "the plugin is enabled")
	var cfg := ConfigFile.new()
	cfg.load("res://addons/soundza/plugin.cfg")
	_check(cfg.get_value("plugin", "version") == "1.0.1", "plugin.cfg on disk is 1.0.1")
	_check(FileAccess.get_file_as_string("res://addons/soundza/updater/updater.gd").ends_with("# 1.0.1\n"), "the changed script is on disk")
	_check(not DirAccess.dir_exists_absolute("res://.godot/soundza_update"), "the temp folder is gone")
	if reloaded != null:
		await _frames(5)
		_check(reloaded._installed == "1.0.1", "the plugin that came back on is 1.0.1")
		var text: String = reloaded.dialog_text()
		# Said once: on the Soundza dock's line when the dock is on screen,
		# else in the updater's dialog.
		var dock: Node = reloaded.get_parent().get_node_or_null("SoundzaDock")
		var panel: Node = dock.panel() if dock != null else null
		if panel != null and panel.is_visible_in_tree():
			var names: Array = panel.line_buttons().map(func(button: Button) -> String: return button.text)
			_check(text.is_empty() and panel.line_kind() == "updated" and panel.line_text().contains("1.0.1") and "Restart now" in names, "the dock's line says so and offers Restart now, with no dialog too: %s %s (dialog: %s)" % [panel.line_text(), names, text])
			await get_tree().create_timer(reloaded.TAKE_SECONDS + 0.5).timeout
			_check(reloaded.dialog_text().is_empty() and panel.line_kind() == "updated", "a moment later, with the line still on screen, still no dialog")
		else:
			_check(text.contains("now version 1.0.1") and text.contains("Restart"), "it says so and suggests a restart: %s" % text)
		_check(not FileAccess.file_exists("res://.godot/soundza_updated.json"), "the saved result is read once")
		await _screenshot(reloaded._dialog, "update-done.png")

	EditorInterface.set_plugin_enabled("soundza", false)
	await _frames(5)
	_check(EditorInterface.get_base_control().get_tree().root.find_child("SoundzaUpdater", true, false) == null, "disabling removes the updater")
	_finish()


func _finish() -> void:
	print("UPDATE_CHECK %s" % ("OK" if _failed == 0 else "FAILED"))
	get_tree().quit(0 if _failed == 0 else 1)


## The registered updater, once it isn't `previous`.
func _wait_for_updater(previous: Node) -> Node:
	for i in 300:
		var found := EditorInterface.get_base_control().get_tree().root.find_child("SoundzaUpdater", true, false)
		if found != null and found != previous and is_instance_valid(found) and not found.is_queued_for_deletion():
			return found
		await _frames(1)
	return null


func _wait_for_config(updater: Node) -> void:
	var deadline := Time.get_ticks_msec() + 10_000
	while Time.get_ticks_msec() < deadline and updater._config.source == "none":
		await _frames(1)


func _get_json(url: String) -> Variant:
	var http := HTTPRequest.new()
	add_child(http)
	http.request(url)
	var result: Array = await http.request_completed
	http.queue_free()
	return JSON.parse_string(result[3].get_string_from_utf8())


## With SOUNDZA_SCREENSHOT_DIR set (and a real display), saves the dialog there.
func _screenshot(window: Window, file: String) -> void:
	var dir := OS.get_environment("SOUNDZA_SCREENSHOT_DIR")
	if dir.is_empty() or DisplayServer.get_name() == "headless":
		return
	await _frames(20)
	var image := window.get_texture().get_image()
	print("update check: screenshot %s (%s)" % [file, error_string(image.save_png(dir.path_join(file)))])


func _frames(count: int) -> void:
	for i in count:
		await get_tree().process_frame


func _check(ok: bool, what: String) -> void:
	print("  %s  %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		_failed += 1
