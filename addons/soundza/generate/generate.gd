@tool
extends Node
## Generate (G6): sound effects, music and variations made with AI. plugin.gd
## adds one of these after the importer (G3).
##
## - The making itself is Make with AI (dock/make_panel.gd), one component in
##   every panel: the dock and the Sounds tab are the same panel
##   (dock/dock_panel.gd). This node owns the one generator they share, so
##   only one job runs at a time, and hands it to each panel (attach()).
## - Takes show as result rows with the AI badge. Add and Use on are G3's
##   row_actions buttons: the importer downloads a take from its own link
##   instead of looking it up (see generate/takes.gd).
## - Make variations is a row action on sound effects, shown only while the
##   config's `features.vary` is on and the person is signed in. It opens
##   Make with AI's variations form in the panel the row is in (the dock
##   when it isn't in one and the dock is showing), never another panel.
## - A guest over a limit, a full track or variations signed out get the
##   sign-in pop-up (G5); once signed in the same run starts again by itself.
## - Command palette (G4's palette, in the editor only): "Soundza: Generate a
##   sound" and "Soundza: Generate music", while their feature is on. They
##   open Make with AI in the dock when it's showing, else in the Sounds tab.
##
## Hooks used in other parts' files (format C5): main_screen.panel() (G2),
## client.request_json's timeout (G1, POST /music waits up to 55 s) and key
## override (G1, a job is polled with the key it started with), and the
## importer's "generated" sounds (G3).

const Client := preload("../api/client.gd")
const Config := preload("../config.gd")
const Settings := preload("../settings.gd")
const Generator := preload("generator.gd")
const DockPanel := preload("../dock/dock_panel.gd")
const MakePanel := preload("../dock/make_panel.gd")

const ACTION_VARY := "make_variations"
## The one run per panel that waits for sign-in (G5 queues each id once).
const PENDING_ID := "generate:pending"
## The Sounds tab's name in the editor's top bar (plugin.gd _get_plugin_name).
const MAIN_SCREEN := "Sounds"
## Command palette entries: key -> [name, method, feature].
const COMMANDS := {
	"soundza/generate_sound": ["soundza: Generate a sound", "palette_sound", "generate_sound"],
	"soundza/generate_music": ["soundza: Generate music", "palette_music", "generate_music"],
}

var generator: Generator

var _plugin: Node
var _config: Config
var _settings: Settings
var _main_screen: Control
## G5's sign-in (ui/sign_in/sign_in.gd), or null.
var _sign_in: Node
var _commands: Array[String] = []
## Panel key -> the latest run asked for while signing in.
var _pending := {}


func _init(plugin: Node, client: Client, config: Config, settings: Settings, main_screen: Control, sign_in: Node) -> void:
	_plugin = plugin
	_config = config
	_settings = settings
	_main_screen = main_screen
	_sign_in = sign_in
	name = "SoundzaGenerate"
	generator = Generator.new(client)
	add_child(generator)


func _enter_tree() -> void:
	attach(_main_screen.panel())
	_main_screen.row_actions.add(ACTION_VARY, "Make variations", _on_vary, {
		"visible": can_vary,
		"disabled": func(_sound: Dictionary) -> bool: return generator.is_busy(),
		"tooltip": "Make AI takes of this sound, each a little different.",
		"order": 30,
	})
	_config.changed.connect(_refresh)
	_settings.key_changed.connect(_refresh)
	generator.vary_off_changed.connect(_refresh)
	_refresh()


func _exit_tree() -> void:
	generator.cancel()
	if _config.changed.is_connected(_refresh):
		_config.changed.disconnect(_refresh)
	if _settings.key_changed.is_connected(_refresh):
		_settings.key_changed.disconnect(_refresh)
	if is_instance_valid(_main_screen):
		_main_screen.row_actions.remove(ACTION_VARY)
		var make := make_panel(_main_screen.panel())
		if make != null:
			make.set_generator(null)
	var none: Array[String] = []
	_set_commands(none)


## Gives `panel`'s Make with AI the shared generator and the sign-in pop-up.
## dock.gd calls it for the dock's panel.
func attach(panel: DockPanel) -> void:
	var make := make_panel(panel)
	if make == null:
		return
	make.set_generator(generator)
	if not make.needs_sign_in.is_connected(_on_needs_sign_in):
		make.needs_sign_in.connect(_on_needs_sign_in.bind(weakref(panel)))


static func make_panel(panel: Variant) -> MakePanel:
	if panel is DockPanel and is_instance_valid(panel):
		return (panel as DockPanel).make_panel()
	return null


## Opens Make with AI on the sound form (or music) with `prompt` filled in,
## in the dock when it's showing, else in the Sounds tab.
func open(prompt := "", music := false) -> void:
	var panel := _visible_panel()
	panel.open_make(prompt, MakePanel.LOOP if music else MakePanel.SOUND)


## Whether Make variations shows for `sound`: the feature is on, the person
## is signed in (variations need a key, format C1), and it's a sound effect.
func can_vary(sound: Dictionary) -> bool:
	if not _config.feature("vary") or not _settings.is_signed_in() or (generator != null and generator.vary_off):
		return false
	var generated: Variant = sound.get("generated")
	if generated is Dictionary:
		# A generated sound effect, but not a variation (its set is already showing).
		return generated.get("take_id") is String and generated.get("kind") == "sound"
	return String(sound.get("type", "")) == "sound_effect"


## Command palette "Soundza: Generate a sound".
func palette_sound() -> void:
	open(_visible_panel().search_view().query_text().strip_edges())


## Command palette "Soundza: Generate music".
func palette_music() -> void:
	open(_visible_panel().search_view().query_text().strip_edges(), true)


## The dock's panel while it's on screen, else the Sounds tab's (shown).
func _visible_panel() -> DockPanel:
	var dock := _plugin.get_node_or_null("SoundzaDock") if _plugin != null else null
	var dock_panel: Variant = dock.panel() if dock != null and dock.has_method("panel") else null
	if dock_panel is DockPanel and (dock_panel as DockPanel).is_visible_in_tree():
		return dock_panel
	if Engine.is_editor_hint() and _plugin != null:
		EditorInterface.set_main_screen_editor(MAIN_SCREEN)
	return _main_screen.panel()


## The panel `control` is in, or null.
static func panel_of(control: Node) -> DockPanel:
	var node := control
	while node != null:
		if node is DockPanel:
			return node
		node = node.get_parent()
	return null


func _refresh() -> void:
	var commands: Array[String] = []
	for key: String in COMMANDS:
		if _config.feature(COMMANDS[key][2]):
			commands.append(key)
	_set_commands(commands)
	_main_screen.row_actions.refresh()


## Make variations from a row's ⋯: the variations form opens in that row's
## panel, where the takes will show. Nothing is made until Make is pressed.
func _on_vary(sound: Dictionary, button: Button) -> void:
	var panel := panel_of(button)
	if panel == null:
		panel = _visible_panel()
	panel.open_variations(sound)


## A guest limit, a full track as a guest, or variations signed out: the
## sign-in pop-up, then the latest run asked for, once, after signing in
## (G5's retry_after_sign_in), on the panel's Make with AI. Only one run per
## panel waits: pressing again with a new prompt replaces it.
func _on_needs_sign_in(retry: Callable, what: String, _id: String, message: String, panel_ref: WeakRef) -> void:
	if _sign_in == null or not is_instance_valid(_sign_in):
		return
	# Signed in while the request was out: no pop-up and no run by itself;
	# Make with AI shows the message and the next press uses the key.
	if _sign_in.is_signed_in():
		return
	# A guest_limit already opened the pop-up with its message (the client's
	# guest_limit signal); anything else opens it here.
	if not _sign_in.panel.visible:
		_sign_in.open(message)
	var panel: Variant = panel_ref.get_ref()
	var key := PENDING_ID + ":%d" % (panel.get_instance_id() if panel is Object else 0)
	_pending[key] = retry
	_sign_in.retry_after_sign_in(_run_pending.bind(key, panel_ref), what, key)


func _run_pending(key: String, panel_ref: WeakRef) -> void:
	var retry: Callable = _pending.get(key, Callable())
	_pending.erase(key)
	# A dock made again since (Show Soundza dock off and on) has a new Make
	# with AI: the old one's retry is gone with it.
	var panel: Variant = panel_ref.get_ref()
	if not retry.is_valid() or not is_inside_tree() or not (panel is DockPanel and is_instance_valid(panel)):
		return
	(panel as DockPanel).show_tab(DockPanel.MAKE)
	retry.call()


## Keeps the palette's entries to `keys`: only in the editor (tests pass no plugin).
func _set_commands(keys: Array[String]) -> void:
	if _plugin == null or not Engine.is_editor_hint():
		return
	var palette := EditorInterface.get_command_palette()
	for key in _commands.duplicate():
		if not key in keys:
			palette.remove_command(key)
			_commands.erase(key)
	for key in keys:
		if not key in _commands:
			palette.add_command(COMMANDS[key][0], key, Callable(self, COMMANDS[key][1]))
			_commands.append(key)
