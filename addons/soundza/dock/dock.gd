@tool
extends Node
## The Soundza side dock (plan §5 G10, docs/godot-plugin-ux.md).
##
## - The dock (dock_panel.gd) holds a second search view next to the scene.
##   By default it gets its own split below the Inspector
##   (DOCK_SLOT_RIGHT_BL), so the Inspector stays in view and you can see Use
##   on work. On Godot 4.6+ it's an EditorDock that can be moved to the side,
##   the bottom panel or a floating window, and Godot remembers where; on 4.3
##   to 4.5 it's a classic dock.
## - It shares the tab's preview player and row_actions, so only one sound
##   plays at a time and the same buttons show in both.
## - "Add to <node>" (row action "add_to_player"): with a node selected that
##   isn't an audio player, puts a new player under it with the sound on it,
##   in one undo step (add_to_player.gd). It shows in the tab too.
## - Editor Settings: soundza/show_dock (on by default) adds or removes the
##   dock; soundza/autoplay_previews (off by default) plays a row when you
##   click it in the dock.
## - The Sounds tab is the same panel (ui/main_screen.gd panel()), wired
##   here the same way: ⋯ (credits, account, sign out, update), the update
##   line, "On JumpSound now", example searches, autoplay and volume.
## - Open in Sounds tab (the dock's ⋯) and Show in dock (the tab's ⋯) move
##   the current search between the two.
## - The preview stops when a game run starts, so it doesn't play over the
##   game. Previews still work while the game runs.
## - While the dock is visible, the Inspector button and the command palette
##   search there instead of switching to the tab (editor/editor_hooks.gd
##   `dock`).
## - G10b: Sounds · Music · Ambience · Make with AI tabs, three shapes from
##   the panel's size, the ⋯ menu, the update or notice line (dock_panel.gd),
##   and Make with AI in the dock on G6's generator (make_panel.gd). The tab
##   follows the selection: the scene root, or a node named for music, opens
##   Music; a node named for ambience (Ambience, Wind, Bg) opens Ambience. Each view's search, filters, scroll and selected row are
##   kept in the project's editor metadata, so they come back after a
##   restart. The preview volume (soundza/preview_volume) is in the ⋯ menu.
##
## Hooks used in other PRs' files (C5): main_screen.row_actions,
## main_screen.preview, main_screen.panel() (G2), importer.import_sound() (G3), editor_hooks.dock (G4, added here),
## generate.generator (G6), credits.open() (G7), update_ui.result_shown (G8,
## added in G10b), sign_in.sign_out() and retry_after_sign_in() (G5).

const Config := preload("../config.gd")
const Client := preload("../api/client.gd")
const Settings := preload("../settings.gd")
const SignIn := preload("../ui/sign_in/sign_in.gd")
const UseOn := preload("../import/use_on.gd")
const DockPanel := preload("dock_panel.gd")
const AddToPlayer := preload("add_to_player.gd")
const NodeQuery := preload("../editor/node_query.gd")
const Notify := preload("../editor/notify.gd")
const AccountBar := preload("../ui/sign_in/account_bar.gd")
const Records := preload("../import/records.gd")
## How many nodes of the open scene to look at for example searches.
const EXAMPLE_NODE_LIMIT := 400

const SHOW_DOCK := "soundza/show_dock"
const AUTOPLAY := "soundza/autoplay_previews"
const PREVIEW_VOLUME := "soundza/preview_volume"
## EditorSettings project metadata: section, and a key per view.
const STATE_SECTION := "soundza"
const STATE_KEYS := {"sounds": "dock_sounds", "music": "dock_music", "ambience": "dock_ambience", "tab": "tab_search", "tab_music": "tab_music", "tab_ambience": "tab_ambience", "dock_tab": "dock_tab"}
## Words in a node's name that send the dock to Music or Ambience
## (tab_for_node()): on any node, and more on an audio player only.
const MUSIC_NODE_WORDS := ["music", "soundtrack"]
const AMBIENCE_NODE_WORDS := ["ambience", "ambient"]
const MUSIC_PLAYER_WORDS := ["bgm", "song", "theme"]
const AMBIENCE_PLAYER_WORDS := ["amb", "atmosphere", "atmos", "wind", "rain", "bg", "background"]
const ACTION_ADD_TO_PLAYER := "add_to_player"
## The Sounds tab's name in the editor's top bar (plugin.gd _get_plugin_name).
const MAIN_SCREEN := "Sounds"
## Where Godot 4.6+ keeps the dock's place between restarts.
const LAYOUT_KEY := "soundza"
## EditorDock values, numbers so this file also loads on 4.3.
const DOCK_SLOT_RIGHT_BL := 5
const DOCK_LAYOUT_ALL := 7
## How often to check whether a game run started (there's no signal for it).
const RUN_CHECK_SEC := 0.5

## Whether a game is running. A Callable so the tests can stand in for it.
var is_playing_scene := func() -> bool: return EditorInterface.is_playing_scene()

var _plugin: EditorPlugin
var _config: Config
var _client: Client
var _settings: Settings
## The Sounds tab (ui/main_screen.gd).
var _main_screen: Control
var _sign_in: SignIn
var _panel: DockPanel
## The EditorDock around the panel on 4.6+, else null.
var _editor_dock: Control
## Sound ids being added to a node right now.
var _busy := {}
## The node Add to was last shown for.
var _shown_target: Node
var _was_playing := false
var _run_timer: Timer
## Whether the last tab switch came from the selection (so it may switch back).
var _tab_from_selection := false
## A tab switch made by _follow_selection, not by the person.
var _following := false


func _init(plugin: EditorPlugin, config: Config, client: Client, settings: Settings, main_screen: Control, sign_in: SignIn = null) -> void:
	_plugin = plugin
	_config = config
	_client = client
	_settings = settings
	_main_screen = main_screen
	_sign_in = sign_in
	name = "SoundzaDock"


func _enter_tree() -> void:
	var editor_settings := EditorInterface.get_editor_settings()
	for key: String in [SHOW_DOCK, AUTOPLAY]:
		var default := key == SHOW_DOCK
		if not editor_settings.has_setting(key):
			editor_settings.set_setting(key, default)
		editor_settings.set_initial_value(key, default, false)
		editor_settings.add_property_info({"name": key, "type": TYPE_BOOL})
	if not editor_settings.has_setting(PREVIEW_VOLUME):
		editor_settings.set_setting(PREVIEW_VOLUME, 1.0)
	editor_settings.set_initial_value(PREVIEW_VOLUME, 1.0, false)
	editor_settings.add_property_info({"name": PREVIEW_VOLUME, "type": TYPE_FLOAT, "hint": PROPERTY_HINT_RANGE, "hint_string": "0,1,0.05"})

	_main_screen.row_actions.add(ACTION_ADD_TO_PLAYER, _add_to_label, _on_add_to_player, {
		"visible": func(_sound: Dictionary) -> bool: return AddToPlayer.target() != null,
		"disabled": func(sound: Dictionary) -> bool: return _busy.has(String(sound.get("id", ""))),
		"tooltip": "Add a new audio player under the selected node, with this sound on it.",
		"order": 22,
	})
	EditorInterface.get_selection().selection_changed.connect(_on_selection_changed)
	_plugin.scene_changed.connect(_on_scene_changed)

	var tab_panel: DockPanel = _main_screen.panel()
	_wire(tab_panel)
	tab_panel.show_in_dock_requested.connect(show_in_dock)

	editor_settings.settings_changed.connect(_sync_dock)
	if _sign_in != null:
		_sign_in.signed_in.connect(_on_signed_in)
	# Use on, Ctrl+Z or a drop changes what's on the selected player. Undo and
	# redo emit version_changed on 4.3, not history_changed.
	_plugin.get_undo_redo().history_changed.connect(_update_pinned)
	_plugin.get_undo_redo().version_changed.connect(_update_pinned)

	_run_timer = Timer.new()
	_run_timer.wait_time = RUN_CHECK_SEC
	_run_timer.timeout.connect(_check_game_run)
	add_child(_run_timer)
	_run_timer.start()

	_sync_dock()
	_remember(tab_panel.search_view(), "tab")
	_remember(tab_panel.music_view(), "tab_music")
	_remember(tab_panel.ambience_view(), "tab_ambience")
	_restore_view(tab_panel.search_view(), "tab")
	_restore_view(tab_panel.music_view(), "tab_music")
	_restore_view(tab_panel.ambience_view(), "tab_ambience")
	_update_pinned()
	_update_examples()


func _exit_tree() -> void:
	var editor_settings := EditorInterface.get_editor_settings()
	if editor_settings.settings_changed.is_connected(_sync_dock):
		editor_settings.settings_changed.disconnect(_sync_dock)
	var selection := EditorInterface.get_selection()
	if selection.selection_changed.is_connected(_on_selection_changed):
		selection.selection_changed.disconnect(_on_selection_changed)
	if is_instance_valid(_plugin) and _plugin.scene_changed.is_connected(_on_scene_changed):
		_plugin.scene_changed.disconnect(_on_scene_changed)
	if is_instance_valid(_sign_in) and _sign_in.signed_in.is_connected(_on_signed_in):
		_sign_in.signed_in.disconnect(_on_signed_in)
	if is_instance_valid(_plugin):
		var undo_redo := _plugin.get_undo_redo()
		if undo_redo.history_changed.is_connected(_update_pinned):
			undo_redo.history_changed.disconnect(_update_pinned)
		if undo_redo.version_changed.is_connected(_update_pinned):
			undo_redo.version_changed.disconnect(_update_pinned)
	_remove_dock()
	if is_instance_valid(_main_screen):
		_main_screen.row_actions.remove(ACTION_ADD_TO_PLAYER)
		var tab_panel: DockPanel = _main_screen.panel()
		if tab_panel.show_in_dock_requested.is_connected(show_in_dock):
			tab_panel.show_in_dock_requested.disconnect(show_in_dock)


# --- example searches from the open scene --------------------------------------

func _on_scene_changed(_root: Node) -> void:
	_update_examples()


## The welcome state's example searches, from the open scene's node names
## (G4's guesses: "JumpSound" -> "jump"), then the fixed ones.
func _update_examples() -> void:
	var examples := scene_examples(EditorInterface.get_edited_scene_root())
	for each: DockPanel in _panels():
		each.search_view().set_examples(examples)


## Up to three searches guessed from `root`'s nodes: audio players first
## (they're what needs a sound), then other nodes with a name of their own
## (not a class name like CollisionShape2D, not a place like Level1).
static func scene_examples(root: Node) -> Array[String]:
	var out: Array[String] = []
	if root == null:
		return out
	var players: Array[Node] = []
	var others: Array[Node] = []
	var queue: Array[Node] = [root]
	var seen := 0
	while not queue.is_empty() and seen < EXAMPLE_NODE_LIMIT:
		var node: Node = queue.pop_front()
		seen += 1
		if node is AudioStreamPlayer or node is AudioStreamPlayer2D or node is AudioStreamPlayer3D:
			players.append(node)
		elif node != root:
			others.append(node)
		queue.append_array(node.get_children())
	for node: Node in players + others:
		var own_name := String(node.name)
		var is_player := node in players
		if not is_player and (ClassDB.class_exists(own_name) or ClassDB.class_exists(own_name.rstrip("0123456789"))):
			continue
		var parent_name := String(node.get_parent().name) if node.get_parent() != null and node != root else ""
		var guess := NodeQuery.for_node(own_name, parent_name) if is_player else NodeQuery.from_name(own_name)
		if guess.is_empty() or guess in NodeQuery.PLACES or guess in out:
			continue
		out.append(guess)
		if out.size() >= 3:
			break
	return out


# --- the dock ----------------------------------------------------------------

## The dock's panel, or null while soundza/show_dock is off.
func panel() -> DockPanel:
	return _panel if is_instance_valid(_panel) else null


## The dock's panel (while it's on) and the Sounds tab's.
func _panels() -> Array[DockPanel]:
	var out: Array[DockPanel] = []
	if panel() != null:
		out.append(_panel)
	if is_instance_valid(_main_screen) and _main_screen.has_method("panel"):
		out.append(_main_screen.panel())
	return out


## Whether the dock is on screen (not hidden behind another tab, closed or
## turned off).
func is_dock_visible() -> bool:
	return panel() != null and _panel.is_visible_in_tree()


## The tab's ⋯ "Show in dock": turns the dock on if it's off, brings it to
## the front, and carries the tab's search over (Sounds, Music or Ambience;
## Make with AI just switches).
func show_in_dock() -> void:
	if panel() == null:
		EditorInterface.get_editor_settings().set_setting(SHOW_DOCK, true)
		_sync_dock()
	if panel() == null:
		return
	_reveal()
	await _carry(_main_screen.panel(), _panel)


## The dock's "Open in Sounds tab": switches to the tab with the dock's search
## (Sounds, Music or Ambience; Make with AI just switches).
func open_in_tab() -> void:
	EditorInterface.set_main_screen_editor(MAIN_SCREEN)
	if panel() != null:
		await _carry(_panel, _main_screen.panel())


## Shows `from`'s tab in `to`, with its search and filters.
static func _carry(from: DockPanel, to: DockPanel) -> void:
	var tab := from.current_tab()
	to.show_tab(tab)
	if from.view_for(tab) != null:
		await _copy_search(from.view_for(tab), to.view_for(tab))


func _sync_dock() -> void:
	var editor_settings := EditorInterface.get_editor_settings()
	var wanted := bool(editor_settings.get_setting(SHOW_DOCK)) if editor_settings.has_setting(SHOW_DOCK) else true
	if wanted and panel() == null:
		_add_dock()
	elif not wanted and panel() != null:
		_remove_dock()
	for each: DockPanel in _panels():
		each.autoplay = bool(editor_settings.get_setting(AUTOPLAY)) if editor_settings.has_setting(AUTOPLAY) else false
		each.preview_volume = clampf(float(editor_settings.get_setting(PREVIEW_VOLUME)), 0.0, 1.0) if editor_settings.has_setting(PREVIEW_VOLUME) else 1.0
		if _settings != null and _settings.is_signed_in():
			for view: Control in each.views():
				view.clear_guest_state()
	_apply_volume()


func _add_dock() -> void:
	_panel = DockPanel.new(_config, _client, _main_screen.preview, _main_screen.row_actions, _settings)
	_panel.open_in_tab_requested.connect(open_in_tab)
	_panel.sign_in_requested.connect(_on_sign_in_requested)
	_wire(_panel)
	if _panel.updater != null and _panel.updater.has_signal("result_shown"):
		_panel.updater.result_shown.connect(_panel.show_updated)
		var last: Variant = _panel.updater.get("last_result")
		if last is Dictionary and not last.is_empty():
			_panel.show_updated(String(last.get("version", "")), bool(last.get("scripts_changed", false)))
	var icon: Texture2D = _plugin._get_plugin_icon()
	if ClassDB.class_exists("EditorDock") and _plugin.has_method("add_dock"):
		# Godot 4.6+: the old add_control_to_dock() would only allow the side
		# and floating layouts, so the dock couldn't go in the bottom panel.
		_editor_dock = ClassDB.instantiate("EditorDock")
		_editor_dock.name = "SoundzaEditorDock"
		_editor_dock.set("title", "soundza")
		_editor_dock.set("layout_key", LAYOUT_KEY)
		_editor_dock.set("default_slot", DOCK_SLOT_RIGHT_BL)
		_editor_dock.set("available_layouts", DOCK_LAYOUT_ALL)
		_editor_dock.set("dock_icon", icon)
		_editor_dock.add_child(_panel)
		_plugin.call("add_dock", _editor_dock)
	else:
		_plugin.add_control_to_dock(EditorPlugin.DOCK_SLOT_RIGHT_BL, _panel)
		_plugin.set_dock_tab_icon(_panel, icon)
	_add_footer()
	_update_pinned()
	_hooks_dock(_panel)
	_update_examples()
	_restore_views()


## What both panels (the dock's and the Sounds tab's) get alike: ⋯'s
## credits, sign out and update, who's signed in, the shared generator.
func _wire(each: DockPanel) -> void:
	each.menu_action.connect(_on_menu_action)
	each.signed_in = func() -> bool: return _settings != null and _settings.is_signed_in()
	each.updater = _plugin.get_node_or_null("SoundzaUpdater")
	var credits := _plugin.get_node_or_null("SoundzaCredits")
	if credits != null and credits.has_method("menu_label"):
		each.credits_label = credits.menu_label
	var generate := _plugin.get_node_or_null("SoundzaGenerate")
	if generate != null and generate.has_method("attach"):
		generate.attach(each)


## The account line at the foot of the dock (S3b), the same one as the tab's:
## as a guest, what a free account gets (the config's numbers, no countdown),
## following the dock's tab. Signed in it hides (Account and Sign out are in
## ⋯) unless there's a near-limit count to show.
func _add_footer() -> void:
	if _settings == null or _sign_in == null:
		return
	var bar := AccountBar.new(_settings, _sign_in, _client)
	bar.hide_when_signed_in = true
	bar.refresh()
	bar.context_provider = _panel.context
	var margin := MarginContainer.new()
	margin.name = "AccountMargin"
	var px := roundi(6 * EditorInterface.get_editor_scale())
	for side in ["left", "right", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, px)
	margin.add_child(bar)
	# No empty band when the line hides (signed in, nothing to say).
	margin.visible = bar.visible
	bar.visibility_changed.connect(func() -> void: margin.visible = bar.visible)
	_panel.set_footer(margin)


func _remove_dock() -> void:
	_hooks_dock(null)
	if is_instance_valid(_editor_dock):
		_plugin.call("remove_dock", _editor_dock)
		_editor_dock.queue_free()
	elif is_instance_valid(_panel):
		_plugin.remove_control_from_docks(_panel)
		_panel.queue_free()
	_editor_dock = null
	_panel = null


## Brings the dock to the front of its slot.
func _reveal() -> void:
	if is_instance_valid(_editor_dock):
		_editor_dock.call("make_visible")
		return
	var tabs := _panel.get_parent() as TabContainer
	if tabs != null:
		tabs.current_tab = _panel.get_index()


## Tells the editor hooks (G4) where the dock is, or that it's gone.
func _hooks_dock(dock: Control) -> void:
	var hooks := _plugin.get_node_or_null("SoundzaEditorHooks")
	if hooks != null and "dock" in hooks:
		hooks.dock = dock


## Puts `from`'s search and filters in `to` and runs it there.
static func _copy_search(from: Control, to: Control) -> void:
	var filters: Dictionary = from.filter_bar().values()
	filters.merge(from.fixed_filters, true)
	var bar: Control = to.filter_bar()
	# One search at the end, not one per filter.
	bar.set_block_signals(true)
	for key: String in bar.keys():
		bar.set_value(key, String(filters.get(key, "")))
	bar.set_block_signals(false)
	to.set_mode(from.mode(), false)
	await to.submit(from.query_text())


func _on_sign_in_requested(fallback_url: String) -> void:
	if is_instance_valid(_sign_in):
		_sign_in.open()
	else:
		OS.shell_open(fallback_url if not fallback_url.is_empty() else SignIn.KEYS_PAGE)


## Search again, so a guest's results become the signed-in ones.
func _on_signed_in() -> void:
	if panel() == null:
		return
	for view: Control in _panel.views():
		view.clear_guest_state()
		if view.state != "welcome":
			view.search()


## Stops the preview when a game run starts.
func _check_game_run() -> void:
	var playing := bool(is_playing_scene.call())
	if playing and not _was_playing and is_instance_valid(_main_screen):
		_main_screen.preview.stop()
	_was_playing = playing


# --- G10b: the ⋯ menu, remembered state, the selection ---------------------------

func _on_menu_action(action: String) -> void:
	match action:
		"credits":
			var credits := _plugin.get_node_or_null("SoundzaCredits")
			if credits != null and credits.has_method("open"):
				credits.open()
		"sign_out":
			if is_instance_valid(_sign_in):
				_sign_in.sign_out()


## The preview volume, separate from the game's buses.
func _apply_volume() -> void:
	var editor_settings := EditorInterface.get_editor_settings()
	var volume := clampf(float(editor_settings.get_setting(PREVIEW_VOLUME)), 0.0, 1.0) if editor_settings.has_setting(PREVIEW_VOLUME) else 1.0
	if is_instance_valid(_main_screen) and _main_screen.preview != null:
		_main_screen.preview.player().volume_db = linear_to_db(maxf(volume, 0.0001))


## Saves `view`'s state under its key whenever it changes.
func _remember(view: Control, key: String) -> void:
	if view == null or not view.has_signal("state_saved"):
		return
	var meta_key: String = STATE_KEYS[key]
	if not view.state_saved.is_connected(_save_state):
		view.state_saved.connect(_save_state.bind(meta_key))


func _save_state(saved: Dictionary, meta_key: String) -> void:
	EditorInterface.get_editor_settings().set_project_metadata(STATE_SECTION, meta_key, saved)


func _load_state(key: String) -> Variant:
	# A null default counts as none, and a missing key is then an error.
	return EditorInterface.get_editor_settings().get_project_metadata(STATE_SECTION, STATE_KEYS[key], "" if key == "dock_tab" else {})


## The dock's views (and the tab's search) as they were last time.
func _restore_views() -> void:
	_remember(_panel.search_view(), "sounds")
	_remember(_panel.music_view(), "music")
	_remember(_panel.ambience_view(), "ambience")
	_panel.tab_changed.connect(func(tab: String) -> void:
		# Only the person's own choice is remembered, and it ends the
		# selection's hold on the tab.
		if _following:
			return
		_tab_from_selection = false
		EditorInterface.get_editor_settings().set_project_metadata(STATE_SECTION, STATE_KEYS.dock_tab, tab))
	var tab: Variant = _load_state("dock_tab")
	if tab is String and tab in [DockPanel.SOUNDS, DockPanel.MUSIC, DockPanel.AMBIENCE, DockPanel.MAKE]:
		_panel.show_tab(tab)
	_panel.search_view().restore_state(_load_state("sounds"))
	_panel.music_view().restore_state(_load_state("music"))
	_panel.ambience_view().restore_state(_load_state("ambience"))


## `view` as it was last time, unless it's showing a search already.
func _restore_view(view: Control, key: String) -> void:
	if view.state == "welcome":
		view.restore_state(_load_state(key))


## The tab follows the selection, but only from a tab on its welcome state:
## the scene root, or a node named for music, opens Music; a node named for
## ambience opens Ambience; anything else goes back to Sounds if the
## selection had moved it. A tab showing a
## search the person made (results, no results, an error) is never left this
## way, and nor is Make with AI.
func _follow_selection() -> void:
	if panel() == null or _panel.current_tab() == DockPanel.MAKE:
		return
	var view := _panel.current_view()
	if view == null or view.state != "welcome":
		_tab_from_selection = false
		return
	var nodes := EditorInterface.get_selection().get_selected_nodes()
	if nodes.size() != 1:
		return
	var wanted := tab_for_node(nodes[0], EditorInterface.get_edited_scene_root())
	if not wanted.is_empty():
		if _panel.current_tab() != wanted:
			_following = true
			_panel.show_tab(wanted)
			_following = false
			_tab_from_selection = true
	elif _tab_from_selection and _panel.current_tab() in [DockPanel.MUSIC, DockPanel.AMBIENCE]:
		_tab_from_selection = false
		_following = true
		_panel.show_tab(DockPanel.SOUNDS)
		_following = false


## The tab a selected node asks for: MUSIC for the scene root or a name with
## a music word (BgMusic; on an audio player also LevelTheme), AMBIENCE for
## an ambience word (Ambience; on an audio player also Wind, Bg), else "".
## Whole words of the name only, so "Ambush" stays on Sounds; music wins
## when both are there.
static func tab_for_node(node: Node, root: Node) -> String:
	if node == null:
		return ""
	if node == root:
		return DockPanel.MUSIC
	var words: Array[String] = []
	for word in NodeQuery.split_words(String(node.name)):
		words.append(word.to_lower())
	var player := node is AudioStreamPlayer or node is AudioStreamPlayer2D or node is AudioStreamPlayer3D
	for word in MUSIC_NODE_WORDS + (MUSIC_PLAYER_WORDS if player else []):
		if word in words:
			return DockPanel.MUSIC
	for word in AMBIENCE_NODE_WORDS + (AMBIENCE_PLAYER_WORDS if player else []):
		if word in words:
			return DockPanel.AMBIENCE
	return ""


## The scene root, or a node whose name says music (kept for G10's callers).
static func wants_music(node: Node, root: Node) -> bool:
	return tab_for_node(node, root) == DockPanel.MUSIC


# --- Add to <node> -------------------------------------------------------------

## Imports `sound` (G3's importer) and puts it on a new player under
## `parent`. Returns the importer's result, with "player" the new node.
func add_to_player(sound: Dictionary, parent: Node, retried := false) -> Dictionary:
	var id := String(sound.get("id", ""))
	var title := String(sound.get("title", ""))
	var importer := _plugin.get_node_or_null("SoundzaImporter")
	if importer == null or _busy.has(id):
		return {"ok": false, "error_code": "busy", "error": "Already adding \"%s\"." % title}
	_busy[id] = true
	_refresh()
	var ref := weakref(parent)
	var parent_name := String(parent.name)
	var parent_id := parent.get_instance_id()
	var result: Dictionary = await importer.import_sound(sound)
	_busy.erase(id)
	_refresh()
	if not result.ok:
		importer.report_failure(result, _retry_add.bind(sound, ref), ["%s goes on %s" % [title, parent_name], "%s is on %s." % [title, parent_name]],
			"import:add_to_player:%s:%d" % [id, parent_id], panel().search_view() if panel() != null else null, retried)
		return result
	var node: Variant = ref.get_ref()
	if not node is Node or not (node as Node).is_inside_tree():
		result.ok = false
		result.error_code = "node_gone"
		result.error = "The node was removed before the sound was ready. The file is at %s." % result.file
		push_warning("soundza couldn't add \"%s\". %s" % [title, result.error])
		return result
	var stream := load(result.file) as AudioStream
	if stream == null:
		result.ok = false
		result.error_code = "import_failed"
		result.error = "Godot couldn't load %s." % result.file
		push_warning("soundza couldn't add \"%s\". %s" % [title, result.error])
		return result
	var props := UseOn.properties(result.sound, stream, bool(_settings.project_setting("soundza/set_volume_from_mix")), bool(_settings.project_setting("soundza/use_buses")))
	var full_title := String(result.sound.get("title", title))
	var player := AddToPlayer.make_player(node, full_title, props)
	# Named like the toast ("Added Jump Soft to Player"), so Edit › Undo reads the same.
	var action := "soundza: add %s to %s" % [full_title, (node as Node).name]
	AddToPlayer.add(_plugin.get_undo_redo(), node, player, action)
	result["player"] = player
	# Like Use on: a toast (4.4+) or a line in the dock (4.3), with Undo.
	var show := func() -> void: importer.show_in_filesystem(String(result.file))
	Notify.confirm("Added %s to %s" % [full_title, (node as Node).name], [["Undo", _undo_add.bind(weakref(player), action), "Undone"], ["Show in FileSystem", show]], _panel.current_view() if panel() != null else null)
	return result


## The toast's Undo for Add to: takes the new player out again, as its own
## step in the editor's history. Nothing when it's already gone.
func _undo_add(ref: WeakRef, action: String) -> void:
	var player: Variant = ref.get_ref()
	if not player is Node or not (player as Node).is_inside_tree() or (player as Node).get_parent() == null:
		Notify.confirm("Already undone", [], _panel.current_view() if panel() != null else null)
		return
	var node: Node = player
	var parent := node.get_parent()
	var undo_redo := _plugin.get_undo_redo()
	undo_redo.create_action("soundza: undo " + action.trim_prefix("soundza: "), UndoRedo.MERGE_DISABLE, parent)
	undo_redo.add_do_method(parent, "remove_child", node)
	undo_redo.add_undo_method(parent, "add_child", node, true)
	undo_redo.add_undo_method(node, "set_owner", node.owner)
	undo_redo.add_undo_reference(node)
	undo_redo.commit_action()


## The one run after sign-in, for a node that may be gone by then. Returns
## whether it worked, so sign-in confirms only a real add.
func _retry_add(sound: Dictionary, ref: WeakRef) -> bool:
	var node: Variant = ref.get_ref()
	if not node is Node or not (node as Node).is_inside_tree():
		return false
	var result: Dictionary = await add_to_player(sound, node, true)
	return bool(result.ok)


func _add_to_label(sound: Dictionary) -> String:
	if _busy.has(String(sound.get("id", ""))):
		var importer := _plugin.get_node_or_null("SoundzaImporter") if is_instance_valid(_plugin) else null
		return importer.busy_label(String(sound.get("id", ""))) if importer != null else "Adding…"
	var target := AddToPlayer.target()
	return "Add to %s" % target.name if target != null else "Add to node"


func _on_add_to_player(sound: Dictionary, _button: Button) -> void:
	var target := AddToPlayer.target()
	if target != null:
		await add_to_player(sound, target)


func _on_selection_changed() -> void:
	_follow_selection()
	_update_pinned()
	var target := AddToPlayer.target()
	if target == _shown_target:
		return
	_shown_target = target
	_refresh()


func _refresh() -> void:
	if is_instance_valid(_main_screen):
		_main_screen.row_actions.refresh()


## "On JumpSound now": one audio player selected that has a sound. Its title
## comes from `.soundza.json` when soundza added it, else the file's name.
func _update_pinned() -> void:
	var nodes := EditorInterface.get_selection().get_selected_nodes() if Engine.is_editor_hint() else []
	var stream: AudioStream = null
	var node_name := ""
	if nodes.size() == 1 and UseOn.is_player(nodes[0]):
		stream = nodes[0].get("stream") as AudioStream
		node_name = String(nodes[0].name)
	var title := pinned_title(stream)
	for each: DockPanel in _panels():
		each.set_pinned(node_name, title, stream)


## A stream's name for the pinned line: its title in `.soundza.json`, else
## its file's name ("jump_soft.wav"), else "a sound".
static func pinned_title(stream: AudioStream) -> String:
	if stream == null:
		return ""
	var path := stream.resource_path
	var title := String(Records.entry_for_file(Records.home(), path).get("title", "")) if not path.is_empty() else ""
	if not title.strip_edges().is_empty():
		return title
	return path.get_file() if not path.is_empty() and not path.contains("::") else "a sound"
