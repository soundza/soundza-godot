@tool
extends VBoxContainer
## The Sounds tab: the soundza panel (dock/dock_panel.gd), the same one the
## dock shows, with more room and the soundza mark in its header. Its tabs,
## ⋯, update line, blocked state, search, Music and Make with AI are the
## dock's; dock.gd wires both panels the same way.
##
## What other parts of the plugin use, from plugin.gd:
## - `row_actions`: add buttons to every result row (see
##   ui/results/row_actions.gd), in this tab and in the dock. Import,
##   Generate and the dock register here.
## - `preview`: the one preview player every panel shares.
## - `panel()`: the tab's panel.
## - `sign_in_requested`: the person pressed a Sign in button. Until something
##   connects to it, the button opens the sound's page or the sign-in page in
##   the browser instead.
## - `search(text)`: search from elsewhere (the Inspector button).
## - `set_footer(control)`: put a control at the foot of the tab (the
##   account line).
## - `context()`: where the person is, for the footer: "sounds", "make" or
##   "music".
## - `clear_guest_state()`: hide what a guest saw (after sign-in).

signal sign_in_requested

const Config := preload("../config.gd")
const Client := preload("../api/client.gd")
const Settings := preload("../settings.gd")
const Preview := preload("preview.gd")
const RowActions := preload("results/row_actions.gd")
const SearchView := preload("results/search_view.gd")
const DockPanel := preload("../dock/dock_panel.gd")
const Links := preload("../links.gd")

## Where a Sign in button goes until the sign-in panel handles it.
const KEYS_PAGE := "https://soundza.com/developers/keys"

var row_actions := RowActions.new()
var preview: Preview

var _config: Config
var _panel: DockPanel


func _init(config: Config, client: Client, settings: Settings = null) -> void:
	_config = config
	name = "SoundzaMainScreen"
	size_flags_vertical = Control.SIZE_EXPAND_FILL

	preview = Preview.new(client)
	add_child(preview)
	_panel = DockPanel.new(config, client, preview, row_actions, settings)
	_panel.name = "Panel"
	_panel.in_tab = true
	_panel.set_show_brand(true)
	_panel.search_view().default_source = ""
	_panel.music_view().default_source = ""
	_panel.ambience_view().default_source = ""
	_panel.sign_in_requested.connect(_on_sign_in_requested)
	var margin := MarginContainer.new()
	margin.name = "PanelMargin"
	margin.size_flags_vertical = Control.SIZE_EXPAND_FILL
	for side in ["left", "right", "top"]:
		margin.add_theme_constant_override("margin_" + side, _px(4))
	margin.add_child(_panel)
	add_child(margin)
	visibility_changed.connect(func() -> void:
		# Only a preview started here (or by nothing in particular): one
		# started in the side dock keeps playing when the tab is left.
		if is_visible_in_tree():
			return
		var origin: Object = preview.started_by()
		if origin == null or (origin is Node and is_ancestor_of(origin)):
			preview.stop())


## The tab's panel: the same kind as the dock's.
func panel() -> DockPanel:
	return _panel


## `source`: where in the editor the search started, or "".
func search(text: String, source := "") -> void:
	await _panel.search(text, source)


## For the command palette: the cursor in the search field.
func focus_search() -> void:
	_panel.focus_search()


func footer() -> Control:
	return _panel.footer()


func set_footer(control: Control) -> void:
	_panel.set_footer(control)


## "sounds", "make" (Make with AI) or "music".
func context() -> String:
	return _panel.context()


func clear_guest_state() -> void:
	for view: SearchView in _panel.views():
		view.clear_guest_state()


## The Sounds view's search (the editor hooks search here).
func search_view() -> SearchView:
	return _panel.search_view()


func is_banner_visible() -> bool:
	return _panel.line_kind() == "update"


func is_blocked() -> bool:
	return _panel.is_blocked()


func is_notice_visible() -> bool:
	return _panel.line_kind() == "notice"


func _on_sign_in_requested(fallback_url: String) -> void:
	if not get_signal_connection_list("sign_in_requested").is_empty():
		sign_in_requested.emit()
	else:
		Links.open(fallback_url if not fallback_url.is_empty() else KEYS_PAGE)


## A size in pixels at 100% editor scale, scaled to the editor's scale.
static func _px(value: float) -> int:
	return roundi(value * (EditorInterface.get_editor_scale() if Engine.is_editor_hint() else 1.0))
