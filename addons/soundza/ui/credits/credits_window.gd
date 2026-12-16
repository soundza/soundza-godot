@tool
extends Node
## Credits and removals (G7): the "In project" window (it was "Credits"
## until docs/godot-plugin-ux.md renamed it: it lists what's in the project),
## its ways in, and the daily removals check.
##
## - "Sounds in this project" in the ⋯ of the dock and the Sounds tab
##   (menu_label(), through dock.gd), Project › Tools › Soundza sounds in
##   this project…, and the command palette. All open the window.
## - On editor start, removals.gd asks the API which of the project's sounds
##   were removed (at most once a day). A removed sound is flagged in ⋯'s
##   item, in the window, and once in the Output panel, with "Find a
##   replacement", which searches the Sounds tab.

const Client := preload("../../api/client.gd")
const Settings := preload("../../settings.gd")
const Removals := preload("../../removals.gd")
const Credits := preload("credits.gd")
const CreditsView := preload("credits_view.gd")
const Records := preload("../../import/records.gd")

const MENU_ITEM := "soundza sounds in this project…"
## Command palette entry, next to G4's "Soundza: Find a sound".
const COMMAND_KEY := "soundza/credits"
const COMMAND_NAME := "soundza: Sounds in this project"
const STATE_FILE := "soundza_removals.json"
const MENU_TEXT := "Sounds in this project"

var removals: Removals

var _plugin: EditorPlugin
var _settings: Settings
## The Sounds tab (ui/main_screen.gd).
var _main_screen: Control
var _dialog: AcceptDialog
var _view: CreditsView


func _init(plugin: EditorPlugin, client: Client, settings: Settings, main_screen: Control) -> void:
	_plugin = plugin
	_settings = settings
	_main_screen = main_screen
	name = "SoundzaCredits"
	var state_dir := "user://"
	if Engine.is_editor_hint():
		state_dir = EditorInterface.get_editor_paths().get_project_settings_dir()
	removals = Removals.new(client, state_dir.path_join(STATE_FILE), settings.base_url, audio_root)


func _enter_tree() -> void:
	_view = CreditsView.new()
	_view.replacement_requested.connect(_find_replacement)
	_dialog = AcceptDialog.new()
	_dialog.name = "SoundzaCreditsDialog"
	_dialog.title = "Sounds in this project"
	_dialog.ok_button_text = "Close"
	_dialog.wrap_controls = false
	_dialog.add_child(_view)
	_view.minimum_size_changed.connect(func() -> void: _fit_view.call_deferred())
	_dialog.size_changed.connect(func() -> void: _fit_view.call_deferred())
	add_child(_dialog)

	if Engine.is_editor_hint():
		_plugin.add_tool_menu_item(MENU_ITEM, open)
		EditorInterface.get_command_palette().add_command(COMMAND_NAME, COMMAND_KEY, open)
	removals.changed.connect(_on_removals_changed)
	_check.call_deferred()


func _exit_tree() -> void:
	if Engine.is_editor_hint():
		_plugin.remove_tool_menu_item(MENU_ITEM)
		EditorInterface.get_command_palette().remove_command(COMMAND_KEY)


func open() -> void:
	_view.refresh(audio_root(), removals.removed())
	var scale := EditorInterface.get_editor_scale() if Engine.is_editor_hint() else 1.0
	# A fixed size, clamped to the editor window. The list scrolls inside it;
	# letting the dialog grow to its contents made it taller than the editor
	# at 200% scale, with Copy off-screen.
	_dialog.popup_centered_clamped(Vector2i(Vector2(720, 520) * scale), 0.9)
	_fit_view.call_deferred()


## Sizes the view to the room above the dialog's Close row; its list takes
## up whatever height is left and scrolls. The dialog sizes its child from
## the first, too tall, height of the wrapping labels and doesn't shrink it
## again, which put the Copy row under Close or below the dialog.
func _fit_view() -> void:
	if not _dialog.visible:
		return
	var buttons := _dialog.get_ok_button().get_parent() as Control
	var gap := 8.0 * (EditorInterface.get_editor_scale() if Engine.is_editor_hint() else 1.0)
	var height := maxf(buttons.position.y - _view.position.y - gap, _view.get_combined_minimum_size().y)
	if not is_equal_approx(_view.size.y, height):
		_view.size = Vector2(_view.size.x, height)


func is_open() -> bool:
	return _dialog.visible


func view() -> CreditsView:
	return _view


## ⋯'s item: "Sounds in this project", or "… (1 removed)" while a sound in
## the project has been removed from soundza.
func menu_label() -> String:
	var count := _removed_in_project()
	return MENU_TEXT if count == 0 else "%s (%d removed)" % [MENU_TEXT, count]


func audio_root() -> String:
	# Records live in one fixed place, whatever the audio folder (records.gd).
	return Records.home().trim_suffix("/") if Records.home() != "res://" else "res://"


func _check() -> void:
	await removals.check()


func _on_removals_changed() -> void:
	if _dialog.visible:
		_view.refresh(audio_root(), removals.removed())
	var count := _removed_in_project()
	if count > 0:
		print_rich("[color=yellow]soundza: %s in this project %s removed. Open ⋯ › Sounds in this project in the soundza panel to find a replacement.[/color]" % [
			"1 sound" if count == 1 else "%d sounds" % count, "was" if count == 1 else "were",
		])


## Removed sounds that are still in the project.
func _removed_in_project() -> int:
	var removed := removals.removed()
	if removed.is_empty():
		return 0
	var count := 0
	for entry: Dictionary in Credits.read(audio_root(), removed).entries:
		if not String(entry.removed_at).is_empty():
			count += 1
	return count


func _find_replacement(query: String) -> void:
	_dialog.hide()
	if Engine.is_editor_hint():
		EditorInterface.set_main_screen_editor(_plugin._get_plugin_name())
	await _main_screen.search(query, "credits")
