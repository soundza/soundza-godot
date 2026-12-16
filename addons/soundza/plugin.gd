@tool
extends EditorPlugin
## Adds the Sounds tab next to 2D / 3D / Script / AssetLib.

const Settings := preload("settings.gd")
const Client := preload("api/client.gd")
const Config := preload("config.gd")
const MainScreen := preload("ui/main_screen.gd")
const SignIn := preload("ui/sign_in/sign_in.gd")
const AccountBar := preload("ui/sign_in/account_bar.gd")

const Brand := preload("ui/brand.gd")

var settings: Settings
var client: Client
var config: Config
var sign_in: SignIn
var _main_screen: MainScreen
var _account_bar: AccountBar
var _icon: Texture2D


func _enter_tree() -> void:
	settings = Settings.new(EditorInterface.get_editor_settings())
	Settings.register_project_settings()

	client = Client.new(settings, _plugin_version())
	add_child(client)

	var state_path := EditorInterface.get_editor_paths().get_config_dir().path_join("soundza_state.json")
	config = Config.new(client, settings, state_path, _plugin_version())

	_main_screen = MainScreen.new(config, client, settings)
	EditorInterface.get_editor_main_screen().add_child(_main_screen)
	_make_visible(false)
	_add_sign_in()
	add_child(preload("updater/update_ui.gd").new(self))

	config.refresh()
	# Again every hour the editor stays open, so a feature switched on or off
	# on the server (generation, a notice) arrives without a restart.
	var refresher := Timer.new()
	refresher.name = "ConfigRefresh"
	refresher.wait_time = Config.CACHE_TTL_SEC
	refresher.timeout.connect(func() -> void:
		if config != null:
			config.refresh())
	add_child(refresher)
	refresher.start()

	add_child(preload("runtime/audio_buses.gd").new(self))  # G9: Project › Tools › Add soundza audio buses
	add_child(preload("import/importer.gd").new(self, client, settings, _main_screen, sign_in))  # G3: Add, Add as a set, Use on
	add_child(preload("generate/generate.gd").new(self, client, config, settings, _main_screen, sign_in))  # G6: the generator, Make variations
	add_child(preload("editor/editor_hooks.gd").new(self, settings, _main_screen))  # G4: Inspector button, command palette, right-click
	add_child(preload("ui/credits/credits_window.gd").new(self, client, settings, _main_screen))  # G7: Credits and removals
	add_child(preload("dock/dock.gd").new(self, config, client, settings, _main_screen, sign_in))  # G10: side dock, Add to <node>


func _exit_tree() -> void:
	var editor_settings := EditorInterface.get_editor_settings()
	if editor_settings.settings_changed.is_connected(_on_editor_settings_changed):
		editor_settings.settings_changed.disconnect(_on_editor_settings_changed)
	if is_instance_valid(sign_in):
		sign_in.cancel()
		sign_in.queue_free()
	sign_in = null
	_account_bar = null
	if is_instance_valid(_main_screen):
		_main_screen.queue_free()
	if is_instance_valid(client):
		# Its own _exit_tree has cancelled what was in flight. Taken out so it
		# isn't freed with the plugin: a response being delivered right now
		# (whose handler turned the plugin off) must finish first.
		remove_child(client)
		client.queue_free()
	_main_screen = null
	client = null
	config = null
	settings = null


## Sign-in (G5): the pop-up, opened by any guest_limit and by the Sounds
## tab's Sign in buttons, and the account line at the foot of the tab.
func _add_sign_in() -> void:
	sign_in = SignIn.new(client, settings)
	EditorInterface.get_base_control().add_child(sign_in)
	_main_screen.sign_in_requested.connect(func() -> void: sign_in.open())
	sign_in.signed_in.connect(_on_signed_in)
	_account_bar = AccountBar.new(settings, sign_in, client)
	# As in the dock: signed in, Account and Sign out are in ⋯, so the line
	# only shows a guest's offer or a near-limit count.
	_account_bar.hide_when_signed_in = true
	_account_bar.refresh()
	_account_bar.context_provider = _main_screen.context
	var margin := MarginContainer.new()
	margin.name = "AccountMargin"
	for side in ["left", "right", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, _px(6))
	margin.add_child(_account_bar)
	margin.visible = _account_bar.visible
	_account_bar.visibility_changed.connect(func() -> void: margin.visible = _account_bar.visible)
	_main_screen.set_footer(margin)
	# A key typed into or cleared from Editor Settings counts too.
	EditorInterface.get_editor_settings().settings_changed.connect(_on_editor_settings_changed)


## Search again, so a guest's results become the signed-in ones.
func _on_signed_in() -> void:
	_main_screen.clear_guest_state()
	for view: Control in _main_screen.panel().views():
		if view.state != "welcome":
			view.search()


func _on_editor_settings_changed() -> void:
	if is_instance_valid(_account_bar):
		_account_bar.refresh()
	# Any key, however it was set, ends what a guest saw.
	if settings != null and settings.is_signed_in() and is_instance_valid(_main_screen):
		_main_screen.clear_guest_state()
	if is_instance_valid(sign_in):
		sign_in.run_waiting_if_signed_in()


func _has_main_screen() -> bool:
	return true


func _make_visible(visible: bool) -> void:
	if is_instance_valid(_main_screen):
		_main_screen.visible = visible


func _get_plugin_name() -> String:
	return "Sounds"


func _get_plugin_icon() -> Texture2D:
	# The soundza mark, drawn dark on a light editor theme like Godot's own
	# icons (ui/brand.gd).
	if _icon == null:
		_icon = Brand.editor_mark()
	return _icon


func _plugin_version() -> String:
	var cfg := ConfigFile.new()
	cfg.load(get_script().resource_path.get_base_dir().path_join("plugin.cfg"))
	return String(cfg.get_value("plugin", "version", "0.0.0"))


## A size in pixels at 100% editor scale, scaled to the editor's scale.
static func _px(value: float) -> int:
	return roundi(value * (EditorInterface.get_editor_scale() if Engine.is_editor_hint() else 1.0))
