@tool
extends Node
## The editor side of updating: asks before installing, runs updater.gd, then
## turns the plugin off and on.
##
## Entry point for any Update button (it doesn't reach into other files' UI):
##     get_tree().call_group(&"soundza_updater", &"start_update")
## When get_tree().get_first_node_in_group(&"soundza_updater") is null (no
## updater registered), fall back to opening the download page.
##
## Turning the plugin off frees this node, so the result can't be shown from
## here. It's written to a small file instead, and the plugin that comes back
## on reads it and says what happened, suggesting a restart when scripts
## changed (the editor keeps the old ones loaded until then).

## The plugin came back on after an update (the dock shows "Updated to …").
signal result_shown(version: String, scripts_changed: bool)

const Updater := preload("updater.gd")
const Config := preload("../config.gd")
const Links := preload("../links.gd")

const PLUGIN_NAME := "soundza"
## The only folder the updater replaces.
const ADDON_DIR := "res://addons/soundza"
## The group this node is in, so callers find it without a path or a preload.
const GROUP := &"soundza_updater"
const RESULT_PATH := "res://.godot/soundza_updated.json"

enum Step { NONE, CONFIRM, WORKING, FAILED, DONE }

var updater: Updater
## {"version", "scripts_changed"} once an update has finished, else {}.
var last_result := {}
## Seconds the dock's line must stay on screen before the dialog is skipped.
const TAKE_SECONDS := 2.0

## A result_shown listener showing the result where the person can see it
## (the dock's line, with its own Restart now) calls take_result(). The
## dialog then stays shut, unless that line isn't on screen TAKE_SECONDS
## later (the dock hidden or behind another tab): then the line is dropped
## and the dialog shows instead. Never both.
var _taken_by: Object

var _config: Config
var _installed: String
var _plugin_dir: String
var _dialog: ConfirmationDialog
var _step := Step.NONE
var _pending := {}
var _offer_restart := false
var _download_button: Button


## Registered from plugin.gd with one line, after the client, config and
## Sounds tab exist.
func _init(plugin: EditorPlugin) -> void:
	name = "SoundzaUpdater"
	add_to_group(GROUP)
	_config = plugin.config
	_installed = plugin._plugin_version()
	_plugin_dir = plugin.get_script().resource_path.get_base_dir()
	updater = Updater.new(plugin.client, _installed)


func _ready() -> void:
	_dialog = ConfirmationDialog.new()
	_dialog.title = "Update soundza"
	_dialog.dialog_autowrap = true
	_dialog.min_size = Vector2i(420, 0)
	_dialog.confirmed.connect(_on_confirmed)
	# Shown only after a failure (update_to()).
	_download_button = _dialog.add_button("Open download page", false, "download_page")
	_download_button.visible = false
	_dialog.custom_action.connect(func(action: StringName) -> void:
		if action == &"download_page":
			Links.open(_config.download_page()))
	EditorInterface.get_base_control().add_child(_dialog)
	_show_last_result.call_deferred()


func _exit_tree() -> void:
	if is_instance_valid(_dialog):
		_dialog.queue_free()


## Asks, then installs the update the config offers. The entry point for
## Update buttons: call it through the group (see the top of this file).
func start_update() -> void:
	if updater.busy:
		return
	_pending = _config.update_info()
	var version := Config.str_or_empty(_pending.get("version"))
	var text := "Update the soundza plugin from %s to %s?" % [_installed, version]
	var notes := Config.str_or_empty(_pending.get("notes")).strip_edges()
	if not notes.is_empty():
		text += "\n\n" + notes
	_show(Step.CONFIRM, text, "Update", true)


## Installs `update` without asking, then turns the plugin off and on.
## Returns the result when the install failed; on success the plugin is
## already reloading.
func update_to(update: Dictionary) -> Updater.Result:
	_show(Step.WORKING, "Downloading soundza %s…" % Config.str_or_empty(update.get("version")), "Update", false)
	_dialog.get_ok_button().disabled = true
	var result: Updater.Result
	if _plugin_dir != ADDON_DIR:
		# Installed under another folder name: updating would add a second copy.
		result = Updater._fail("wrong_folder", "This plugin is installed in %s, and the updater only replaces %s." % [_plugin_dir, ADDON_DIR])
	else:
		result = await updater.install(update)
	if not is_inside_tree() or not is_instance_valid(_dialog):
		# The plugin was turned off during the download.
		return result
	if not result.ok:
		_dialog.get_ok_button().disabled = false
		_show(Step.FAILED, "%s\n\nYou can also download it by hand from the download page." % result.message, "Close", false)
		return result
	_dialog.hide()
	_save_result(result)
	reload_plugin()
	return result


## Rescans the project and turns the plugin off and on, after this call
## returns (turning it off frees this node).
static func reload_plugin() -> void:
	EditorInterface.get_resource_filesystem().scan()
	var toggle := Callable(EditorInterface, "set_plugin_enabled")
	toggle.call_deferred(PLUGIN_NAME, false)
	toggle.call_deferred(PLUGIN_NAME, true)


func dialog_text() -> String:
	return _dialog.dialog_text if is_instance_valid(_dialog) and _dialog.visible else ""


func _on_confirmed() -> void:
	if _step == Step.CONFIRM:
		update_to(_pending)
	elif _step == Step.DONE and _offer_restart:
		EditorInterface.restart_editor(true)


func _show(step: Step, text: String, ok_text: String, cancel: bool) -> void:
	_step = step
	_dialog.dialog_text = text
	_dialog.ok_button_text = ok_text
	_dialog.cancel_button_text = "Cancel"
	_dialog.get_cancel_button().visible = cancel
	if _download_button != null:
		_download_button.visible = step == Step.FAILED
	if not _dialog.visible:
		_dialog.reset_size()
		_dialog.popup_centered()


func _save_result(result: Updater.Result) -> void:
	var file := FileAccess.open(RESULT_PATH, FileAccess.WRITE)
	if file != null:
		file.store_string(JSON.stringify({"version": result.version, "scripts_changed": result.scripts_changed}))


## The dock's line is showing the result (see _taken_by).
func take_result(by: Object) -> void:
	_taken_by = by


## After an update, the plugin that came back on says so.
func _show_last_result() -> void:
	if not FileAccess.file_exists(RESULT_PATH):
		return
	var saved: Variant = JSON.parse_string(FileAccess.get_file_as_string(RESULT_PATH))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(RESULT_PATH))
	if not (saved is Dictionary) or saved.get("version") != _installed:
		return
	last_result = {"version": _installed, "scripts_changed": saved.get("scripts_changed") == true}
	_taken_by = null
	result_shown.emit(_installed, saved.get("scripts_changed") == true)
	if _taken_by != null:
		await get_tree().create_timer(TAKE_SECONDS).timeout
		if not is_inside_tree():
			return
		var taker := _taken_by
		_taken_by = null
		if is_instance_valid(taker) and taker.call("updated_line_seen"):
			return
		if is_instance_valid(taker):
			taker.call("drop_updated_line")
	if saved.get("scripts_changed") == true:
		_offer_restart = true
		_show(Step.DONE, "The soundza plugin is now version %s. Restart the editor to finish the update, because the editor still has part of the old version loaded." % _installed, "Restart now", true)
		_dialog.get_cancel_button().text = "Later"
	else:
		_show(Step.DONE, "The soundza plugin is now version %s." % _installed, "OK", false)
