@tool
extends VBoxContainer
## The soundza panel (G10, G10b; docs/godot-plugin-ux.md "Where Soundza
## lives", "One panel, three shapes", "What goes where"). The same panel is
## the dock and the Sounds tab (ui/main_screen.gd): the tab is this panel
## with more room, plus the soundza mark in its header (`show_brand`).
##
##   [ the update or notice line, only when there is one          ]
##   [ (mark soundza) Sounds · Music · Ambience · Make with AI    ⋯ ]
##   [ ▶ On JumpSound now: Coin Pickup (a player with a sound)     ]
##   [ the tab's body: a search view, or the Make with AI form      ]
##   [ the footer slot (set_footer)                                 ]
##
## Sounds, Music and Ambience are their own copies of the Sounds tab's
## search view (ui/results/search_view.gd). Music searches finished music
## (full mixes: tracks, excerpts and loops, with an All · Loops · Tracks
## switch); one-shots and single-part loops are in Sounds under Type. Ambience
## searches ambience. Too narrow for every tab name, "Make with AI" reads
## "Generate". Every panel
## shares one preview player (one sound plays at a time) and one row_actions
## (the same buttons). Make with AI is dock/make_panel.gd, variations too.
##
## The shape follows the panel's real size, not the slot it's in, with some
## slack so it doesn't flicker while a splitter moves:
##   column  narrower than about 420 px (a side dock, a narrow window)
##   strip   wider than about 700 px and shorter than about 320 px (the
##           bottom panel): search on the left, one-line results on the right
##   full    anything bigger (a big floating window): the tab's layout

signal open_in_tab_requested
## The Sounds tab's ⋯ "Show in dock" (`in_tab`).
signal show_in_dock_requested
signal sign_in_requested(fallback_url: String)
## The shape changed (COLUMN, STRIP or FULL).
signal shape_changed(shape: String)
## Compact (the column shape) or not changed. Kept for G10's callers.
signal layout_changed(compact: bool)
## A ⋯ item that the dock (dock.gd) carries out: "credits", "sign_out".
signal menu_action(action: String)
## The tab showing changed (SOUNDS, MUSIC, AMBIENCE or MAKE).
signal tab_changed(tab: String)
## Where the person is, for the footer: "sounds", "make" or "music".
signal context_changed(context: String)

const Config := preload("../config.gd")
const Words := preload("../ui/words.gd")
const PrimaryButton := preload("../ui/primary_button.gd")
const Client := preload("../api/client.gd")
const Settings := preload("../settings.gd")
const Preview := preload("../ui/preview.gd")
const RowActions := preload("../ui/results/row_actions.gd")
const SearchView := preload("../ui/results/search_view.gd")
const ResultRow := preload("../ui/results/result_row.gd")
const MakePanel := preload("make_panel.gd")
const Brand := preload("../ui/brand.gd")
const ProgressLine := preload("../ui/results/progress_line.gd")

const COLUMN := ResultRow.COLUMN
const STRIP := ResultRow.STRIP
const FULL := ResultRow.FULL
const SOUNDS := "sounds"
const MUSIC := "music"
const AMBIENCE := "ambience"
const MAKE := "make"
## Music is finished music: full mixes only, game jobs ranked a little
## higher (good_for only ranks, so untagged jazz and ambient beds still show).
const MUSIC_FILTERS := {"type": "music", "parts": "full_mix", "good_for": "menu,background_bed,title_or_logo,intro"}
## Music's switch: [label, the search parameters it adds].
const MUSIC_MODES := [["All", {"form": "track,excerpt,loop"}], ["Loops", {"form": "loop"}], ["Tracks", {"form": "track,excerpt"}]]
const AMBIENCE_FILTERS := {"type": "ambience"}
## The Make with AI tab's name when every tab's whole name doesn't fit...
const MAKE_SHORT := "Generate"
## ...and when even that doesn't (a 250 px dock at 100% scale needs this).
const MAKE_SHORTEST := "AI"
## Pixels between tabs, times the editor scale.
const TAB_GAP := 1.0

## Narrower than this (times the editor scale) goes to the column shape...
const COMPACT_BELOW := 400.0
## ...and it leaves the column shape only once wider than this.
const WIDE_ABOVE := 440.0
## The strip: wider than this and shorter than STRIP_BELOW...
const STRIP_WIDER := 700.0
const STRIP_BELOW := 320.0
## ...and it stays a strip until narrower or taller than these.
const STRIP_KEEP_WIDER := 680.0
const STRIP_KEEP_BELOW := 340.0
## Action ids, in order, for a row's main button.
const PRIMARY_ACTIONS := ["use_set_on", "use_on", "add_to_player", "add_set", "add"]
## Preview volumes in the ⋯ menu's Settings.
const VOLUMES := [1.0, 0.75, 0.5, 0.25]

const ACCOUNT_PAGE := "https://soundza.com/developers/keys"

const MENU_OPEN_IN_TAB := 0
const MENU_AUTOPLAY := 1
const MENU_CREDITS := 2
const MENU_ACCOUNT := 3
const MENU_MISSING := 4
const MENU_SIGN_OUT := 5
const MENU_UPDATE := 6
const MENU_SHOW_IN_DOCK := 7
## Preview volume items are this plus their index in VOLUMES.
const MENU_VOLUME := 20

## Whether selecting a row plays it (EditorSettings soundza/autoplay_previews).
var autoplay := false
## The preview volume, 0 to 1 (EditorSettings soundza/preview_volume).
var preview_volume := 1.0
## Whether someone is signed in (dock.gd sets it from settings): Sign out.
var signed_in := func() -> bool: return false
## The editor's updater (updater/update_ui.gd) or null; dock.gd sets it.
var updater: Node
## The update version whose line was closed with ✕ (the ⋯ dot stays).
var dismissed_update := ""
## The panel in the Sounds tab: ⋯ has "Show in dock" instead of "Open in
## Sounds tab", and the rows' main buttons share one width. Set before it's
## shown.
var in_tab := false:
	set(value):
		in_tab = value
		for each: Variant in [_search, _music, _ambience, _make]:
			if each != null:
				each.even_buttons = value
## ⋯'s "Sounds in this project" item, with how many were removed when any
## (credits_window.gd sets it through dock.gd).
var credits_label := func() -> String: return "Sounds in this project"

var _config: Config
var _preview: Preview
var _search: SearchView
var _music: SearchView
var _ambience: SearchView
var _make: MakePanel
var _menu: MenuButton
var _menu_dot: Panel
var _settings_menu: PopupMenu
var _volume_menu: PopupMenu
var _tab_buttons := {}
var _tab_spacer: Control
var _tab := SOUNDS
var _footer: VBoxContainer
## "On JumpSound now": the selected player's current sound, pinned above the
## results so you can compare (set_pinned()).
var _pinned: HBoxContainer
var _pinned_play: Button
var _pinned_label: Label
var _pinned_sound := {}
## Under the pinned line while its sound plays: click to jump.
var _pinned_progress: ProgressLine
var _blocked: VBoxContainer
var _blocked_label: Label
var _blocked_button: Button
var _brand: HBoxContainer
var _scale := 1.0
var _shape := FULL

# The update or notice line.
var _line: PanelContainer
var _line_dot: Panel
var _line_text: Label
var _line_buttons: HBoxContainer
var _line_progress: ProgressBar
var _line_timer: Timer
## "", "update", "notice", "updating" or "updated".
var _line_kind := ""
## {"version", "scripts_changed"} once the updater has finished, or {}.
var _updated := {}
## The person closed the "Updated" line (Later or ✕).
var _updated_dismissed := false


func _init(config: Config, client: Client, preview: Preview, row_actions: RowActions, settings: Settings = null) -> void:
	_config = config
	_preview = preview
	# The classic dock (Godot 4.3 to 4.5) shows the node's name on its tab.
	name = "soundza"
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	custom_minimum_size = Vector2(200, 160)
	add_theme_constant_override("separation", 0)
	if Engine.is_editor_hint():
		_scale = EditorInterface.get_editor_scale()

	_build_line()
	_build_tabs()

	var margin := MarginContainer.new()
	margin.name = "Margin"
	margin.size_flags_vertical = Control.SIZE_EXPAND_FILL
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, roundi(4 * _scale))
	add_child(margin)
	var body := VBoxContainer.new()
	body.name = "Body"
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	margin.add_child(body)

	if settings != null:
		_make = MakePanel.new(config, settings, preview, row_actions)
		_make.primary_ids = PRIMARY_ACTIONS
		_make.row_selected.connect(_on_row_selected)
		_make.kind_changed.connect(func(_kind: String) -> void:
			# With only variations on, the tab is there only while they're open.
			_render()
			context_changed.emit(context()))
	_search = _new_view(config, client, preview, row_actions, "Sounds")
	body.add_child(_search)
	_music = _new_view(config, client, preview, row_actions, "Music")
	_music.fixed_filters = MUSIC_FILTERS.duplicate()
	_music.use_music_words()
	_music.set_modes(MUSIC_MODES)
	_music._on_config_changed()
	body.add_child(_music)
	_ambience = _new_view(config, client, preview, row_actions, "Ambience")
	_ambience.fixed_filters = AMBIENCE_FILTERS.duplicate()
	_ambience.use_words("Find ambience for your game.", SearchView.AMBIENCE_PLACEHOLDER, SearchView.AMBIENCE_EXAMPLE_SEARCHES)
	_ambience._on_config_changed()
	body.add_child(_ambience)
	if _make != null:
		body.add_child(_make)
	# Under the results, above the footer: appearing never moves the search
	# box or the rows under the pointer.
	_build_pinned()
	body.add_child(_pinned)
	_pinned_progress = ProgressLine.new(preview, "")
	_pinned_progress.name = "PinnedProgress"
	body.add_child(_pinned_progress)

	_blocked = VBoxContainer.new()
	_blocked.name = "Blocked"
	_blocked.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_blocked.alignment = BoxContainer.ALIGNMENT_CENTER
	_blocked.add_theme_constant_override("separation", roundi(10 * _scale))
	var heading := Label.new()
	heading.name = "Heading"
	heading.text = "Update the soundza plugin"
	heading.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	heading.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_blocked.add_child(heading)
	_blocked_label = Label.new()
	_blocked_label.name = "Text"
	_blocked_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_blocked_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_blocked.add_child(_blocked_label)
	_blocked_button = Button.new()
	_blocked_button.name = "Update"
	_blocked_button.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_blocked_button.pressed.connect(start_update)
	_blocked.add_child(_blocked_button)
	var check := Button.new()
	check.name = "CheckAgain"
	check.text = "Check again"
	check.flat = true
	check.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	check.tooltip_text = "Ask soundza again whether this version still works."
	check.pressed.connect(func() -> void: _config.refresh(true))
	_blocked.add_child(check)
	var kept := Label.new()
	kept.name = "Kept"
	kept.text = "Sounds already in your project keep working."
	kept.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	kept.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	kept.set_meta("secondary", true)
	_blocked.add_child(kept)
	body.add_child(_blocked)

	_footer = VBoxContainer.new()
	_footer.name = "Footer"
	add_child(_footer)

	resized.connect(_fit_layout)
	_config.changed.connect(_render)
	# Start in the narrowest shape, so the first minimum size is small and the
	# dock's container can give it any width; the first resize picks the shape.
	_set_shape(COLUMN)
	_show_tab(SOUNDS)
	_render()


func _new_view(config: Config, client: Client, preview: Preview, row_actions: RowActions, view_name: String) -> SearchView:
	var view := SearchView.new(config, client, preview, row_actions)
	view.name = view_name
	view.default_source = "dock"
	view.show_make_row = _make != null
	view.make_available = func() -> bool: return _make != null and not _make.available_kinds().is_empty()
	view.sign_in_requested.connect(func(url: String) -> void: sign_in_requested.emit(url))
	view.row_selected.connect(_on_row_selected)
	view.results_changed.connect(_update_counts)
	var music := view_name == "Music"
	view.make_requested.connect(func(query: String) -> void: open_make(query, MakePanel.LOOP if music else MakePanel.SOUND))
	view.generate_requested.connect(func(query: String) -> void: open_make(query, MakePanel.LOOP if music else MakePanel.SOUND))
	view.no_results.connect(func(query: String) -> void:
		if view.is_visible_in_tree() and _make != null and not _make.available_kinds().is_empty():
			open_make(query, MakePanel.LOOP if music else MakePanel.SOUND, true))
	return view


## Searches the Sounds tab. `source`: where in the editor it started ("dock" when "").
func search(text: String, source := "") -> void:
	_show_tab(SOUNDS)
	await _search.submit(text, source)


func focus_search() -> void:
	var view := current_view()
	if view != null:
		view.focus_search()
	elif _make != null and _tab == MAKE:
		_make.focus_prompt()


## The Sounds tab's search view (where the editor's hooks search).
func search_view() -> SearchView:
	return _search


func music_view() -> SearchView:
	return _music


func ambience_view() -> SearchView:
	return _ambience


## Sounds, Music and Ambience's search views.
func views() -> Array[SearchView]:
	return [_search, _music, _ambience]


## The search view for SOUNDS, MUSIC or AMBIENCE, or null.
func view_for(tab: String) -> SearchView:
	match tab:
		SOUNDS:
			return _search
		MUSIC:
			return _music
		AMBIENCE:
			return _ambience
	return null


func make_panel() -> MakePanel:
	return _make


## Make variations of `sound` here: Make with AI on its variations form.
func open_variations(sound: Dictionary) -> void:
	if _make == null:
		return
	# The form first: with only variations on, it's what makes the tab show.
	_make.open_variations(sound)
	_show_tab(MAKE)


## The soundza mark and name at the start of the tab row (the Sounds tab).
func set_show_brand(on: bool) -> void:
	_brand.visible = on
	_fit_tabs.call_deferred()


func is_brand_visible() -> bool:
	return _brand.visible


func blocked_check_again_button() -> Button:
	return _blocked.get_node("CheckAgain")


func is_blocked() -> bool:
	return _blocked.visible


## The search view showing, or null on Make with AI.
func current_view() -> SearchView:
	return view_for(_tab)


func current_tab() -> String:
	return _tab


func shape() -> String:
	return _shape


func menu() -> MenuButton:
	return _menu


func tab_button(tab: String) -> Button:
	return _tab_buttons.get(tab)


## Where the person is, for the footer (S3b): "sounds", "make" (a sound
## effect on Make with AI) or "music" (a loop or full track).
func context() -> String:
	if _tab == MAKE and _make != null:
		return "make" if _make.kind in [MakePanel.SOUND, MakePanel.VARY] else "music"
	return "sounds"


## Puts a control at the foot of the dock, under every tab (S3b's account
## line). One at a time: a new one replaces the old.
func set_footer(control: Control) -> void:
	for child in _footer.get_children():
		_footer.remove_child(child)
		child.queue_free()
	if control != null:
		_footer.add_child(control)


func footer() -> Control:
	return _footer.get_child(0) if _footer.get_child_count() > 0 else null


## Shows SOUNDS, MUSIC, AMBIENCE or MAKE.
func show_tab(tab: String) -> void:
	_show_tab(tab)


## Whether Make with AI is a tab: sound or music generation is on (the
## config's features; off with no config), or variations are open.
func make_tab_available() -> bool:
	return _make != null and (not _make.available_kinds().is_empty() or _make.kind == MakePanel.VARY)


## Opens Make with AI with `prompt` filled in. `kind`: MakePanel.SOUND, LOOP
## or TRACK ("" keeps the last). `from_no_results`: a search found nothing.
func open_make(prompt := "", kind := "", from_no_results := false) -> void:
	if _make == null or _make.available_kinds().is_empty():
		return
	_show_tab(MAKE)
	_make.open(prompt, kind, from_no_results)
	# Asked for (the Make row, Generate): the prompt gets focus. A search that
	# found nothing never takes focus.
	if not from_no_results:
		_make.focus_prompt()


# --- shapes --------------------------------------------------------------------

## Picks the shape for `width` x `height` (the panel's own size by default).
func _fit_layout(width := -1.0, height := -1.0) -> void:
	if width < 0.0:
		width = size.x
	if height < 0.0:
		height = size.y if size.y > 0.0 else 600.0 * _scale
	if width <= 0.0:
		return
	var next := shape_for(width, height, _shape, _scale)
	if next != _shape:
		_set_shape(next)


## The shape for a panel of `width` x `height`, coming from `current` (so a
## splitter being dragged near a threshold doesn't flip it back and forth).
static func shape_for(width: float, height: float, current: String, scale := 1.0) -> String:
	if width < (WIDE_ABOVE if current == COLUMN else COMPACT_BELOW) * scale:
		return COLUMN
	var wide_enough := width > (STRIP_KEEP_WIDER if current == STRIP else STRIP_WIDER) * scale
	var short_enough := height < (STRIP_KEEP_BELOW if current == STRIP else STRIP_BELOW) * scale
	return STRIP if wide_enough and short_enough else FULL


func _set_shape(next: String) -> void:
	var was_compact := _shape == COLUMN
	_shape = next
	for view: SearchView in views():
		view.set_shape(next, PRIMARY_ACTIONS if next != FULL else [])
	if _make != null:
		_make.set_shape(next)
	_fit_tabs()
	_place_line()
	_render_line()
	shape_changed.emit(next)
	if was_compact != (next == COLUMN):
		layout_changed.emit(next == COLUMN)


# --- tabs --------------------------------------------------------------------

func _build_tabs() -> void:
	var bar := HBoxContainer.new()
	bar.name = "TabBar"
	bar.add_theme_constant_override("separation", 0)
	_brand = HBoxContainer.new()
	_brand.name = "Brand"
	_brand.visible = false
	_brand.add_theme_constant_override("separation", roundi(6 * _scale))
	var mark := TextureRect.new()
	mark.name = "Mark"
	mark.stretch_mode = TextureRect.STRETCH_KEEP_CENTERED
	mark.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	mark.texture = Brand.header_mark()
	_brand.add_child(mark)
	var word := Label.new()
	word.name = "Name"
	word.text = "soundza"
	word.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_brand.add_child(word)
	var gap := Control.new()
	gap.custom_minimum_size.x = 14 * _scale
	_brand.add_child(gap)
	bar.add_child(_brand)
	var tabs := HBoxContainer.new()
	tabs.name = "Tabs"
	tabs.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tabs.add_theme_constant_override("separation", roundi(TAB_GAP * _scale))
	var group := ButtonGroup.new()
	for entry: Array in [[SOUNDS, "Sounds"], [MUSIC, "Music"], [AMBIENCE, "Ambience"], [MAKE, "Make with AI"]]:
		var tab: String = entry[0]
		var button := Button.new()
		button.name = "Tab" + tab.capitalize()
		button.text = entry[1]
		button.toggle_mode = true
		button.button_group = group
		button.focus_mode = Control.FOCUS_NONE
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.pressed.connect(func() -> void: _show_tab(tab))
		tabs.add_child(button)
		_tab_buttons[tab] = button
	_tab_spacer = Control.new()
	_tab_spacer.name = "Spacer"
	_tab_spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tab_spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	tabs.add_child(_tab_spacer)
	# Deferred: during the resize the container hasn't settled its own width.
	tabs.resized.connect(func() -> void: _fit_tabs.call_deferred())
	bar.add_child(tabs)

	_menu = MenuButton.new()
	_menu.name = "DockMenu"
	_menu.text = "⋯"
	_menu.flat = true
	_menu.focus_mode = Control.FOCUS_NONE
	_menu.tooltip_text = "More options"
	var popup := _menu.get_popup()
	popup.about_to_popup.connect(_fill_menu)
	popup.id_pressed.connect(_on_menu)
	_settings_menu = PopupMenu.new()
	_settings_menu.name = "Settings"
	_settings_menu.id_pressed.connect(_on_menu)
	popup.add_child(_settings_menu)
	_volume_menu = PopupMenu.new()
	_volume_menu.name = "Volume"
	_volume_menu.id_pressed.connect(_on_menu)
	_settings_menu.add_child(_volume_menu)
	_menu_dot = _dot("UpdateDot")
	_menu_dot.visible = false
	_menu.add_child(_menu_dot)
	bar.add_child(_menu)
	var margin := MarginContainer.new()
	margin.name = "TabMargin"
	for side in ["left", "right"]:
		margin.add_theme_constant_override("margin_" + side, roundi(4 * _scale))
	margin.add_theme_constant_override("margin_top", roundi(2 * _scale))
	margin.add_child(bar)
	add_child(margin)
	_fit_tabs()
	_fill_menu()


func _show_tab(tab: String) -> void:
	if tab == MAKE and (_make == null or (_make.available_kinds().is_empty() and _make.kind != MakePanel.VARY)):
		tab = SOUNDS
	var changed := tab != _tab
	if tab == MAKE and changed and _make != null:
		# Make with AI starts from the search the person just made (G6).
		var from := current_view()
		if from != null:
			_make.prefill(from.query_text(), _tab == MUSIC)
	_tab = tab
	for key: String in _tab_buttons:
		_tab_buttons[key].set_pressed_no_signal(key == tab)
	_render()
	if changed:
		tab_changed.emit(tab)
		context_changed.emit(context())


## Tabs sit at the left at full length. When "Make with AI" doesn't fit
## whole it reads "Generate", then "AI" (a 250 px dock); narrower still,
## Ambience and AI trim. Only stretch
## ratios change (the trailing spacer takes what's left), so the tabs never
## set a minimum width that would stop the dock from being made narrower.
func _fit_tabs() -> void:
	var room: float = (_tab_spacer.get_parent() as Control).size.x
	if room <= 0.0:
		return
	var texts := _tab_texts(false)
	for shorter: String in [MAKE_SHORT, MAKE_SHORTEST]:
		if _tabs_width(texts) > room:
			texts[MAKE] = shorter
	var needed := 0.0
	for key: String in _tab_buttons:
		var button: Button = _tab_buttons[key]
		button.text = texts[key]
		button.size_flags_stretch_ratio = _tab_width(button, texts[key])
		# Always the same words, no counts. Whole from 250 px up; narrower,
		# only Ambience and Generate trim, so the tabs never hold the dock
		# wider than the person wants it.
		var trims := key in [AMBIENCE, MAKE]
		button.custom_minimum_size.x = 0.0 if trims else button.size_flags_stretch_ratio
		button.clip_text = trims
		button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS if trims else TextServer.OVERRUN_NO_TRIMMING
		button.tooltip_text = "Make sounds and music with AI" if key == MAKE else ""
		if button.visible:
			needed += button.size_flags_stretch_ratio + TAB_GAP * _scale
	_tab_spacer.size_flags_stretch_ratio = maxf(0.0, room - needed)


## The tab names. Counts were dropped: production search doesn't give a
## total, so they showed against the mock only.
func _tab_texts(_counts := false) -> Dictionary:
	return {SOUNDS: "Sounds", MUSIC: "Music", AMBIENCE: "Ambience", MAKE: "Make with AI"}


func _tabs_width(texts: Dictionary) -> float:
	var total := 0.0
	for key: String in _tab_buttons:
		if _tab_buttons[key].visible:
			total += _tab_width(_tab_buttons[key], texts[key]) + TAB_GAP * _scale
	return total


func _tab_width(button: Button, text: String) -> float:
	var font := button.get_theme_font("font")
	# The tab style's 3 px a side (_style_tabs()), and a little so rounding
	# never trims the last letter.
	var width := 8.0 * _scale
	if font != null:
		width += font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, button.get_theme_font_size("font_size")).x
	return width


## Results changed: the tabs are refit (their names never change now).
func _update_counts() -> void:
	_fit_tabs()


func _render() -> void:
	if _search == null or _music == null or _ambience == null:
		return
	var blocked := _config.gate == Config.Gate.BLOCKED
	_search.visible = not blocked and _tab == SOUNDS
	_music.visible = not blocked and _tab == MUSIC
	_ambience.visible = not blocked and _tab == AMBIENCE
	if _make != null:
		_make.visible = not blocked and _tab == MAKE
	_blocked.visible = blocked
	# The account offer is noise next to "update to keep using it".
	_footer.visible = not blocked
	if _pinned != null:
		_pinned.visible = not blocked and _tab != MAKE and not _pinned_sound.is_empty()
	for button: Button in _tab_buttons.values():
		button.disabled = blocked
	var version := update_version()
	_blocked_label.text = Words.blocked(_config.installed_version(), version)
	_blocked_button.text = "Update to %s" % version if not version.is_empty() else "Get the new version"
	if blocked:
		# The one accent button on the screen; applied here too, since the
		# theme can arrive before the button is in the tree.
		PrimaryButton.apply.call_deferred(_blocked_button)
	var make_visible := make_tab_available()
	if not make_visible and _tab == MAKE:
		# Generation was switched off on the server while it was showing.
		_show_tab(SOUNDS)
		return
	if _tab_buttons[MAKE].visible != make_visible:
		_tab_buttons[MAKE].visible = make_visible
		# The spacer's share was worked out without this tab: refit, or it
		# squeezes "Make with AI" to "Make" until the next resize.
		_fit_tabs()
	_render_line()


# --- On <node> now ---------------------------------------------------------------

## Pins the selected player's current sound at the top of the search tabs:
## "On JumpSound now: Coin Pickup", with play, to compare against the
## results (docs/godot-plugin-ux.md, Working alongside the person). A null
## `stream` takes it away.
func set_pinned(node_name: String, title: String, stream: AudioStream) -> void:
	var id := "on_node:%d:%d" % [hash(node_name), stream.get_instance_id()] if stream != null else ""
	# Another node (or none) now: the old pinned sound stops.
	if not _pinned_sound.is_empty() and _pinned_sound.id != id and _preview.current_id() == _pinned_sound.id:
		_preview.stop()
	if stream == null:
		_pinned_sound = {}
	else:
		_pinned_sound = {"id": id, "title": title, "stream": stream}
		_pinned_label.text = "On %s: %s" % [node_name, title]
		_pinned_label.tooltip_text = "%s is on %s now." % [title, node_name]
		_pinned_play.tooltip_text = "Play what's on %s now" % node_name
	if _pinned_progress != null:
		_pinned_progress.sound_id = id
		_pinned_progress.sync()
	_update_pinned_icon()
	_render()


## "On JumpSound now: Coin Pickup", or "" when nothing is pinned.
func pinned_text() -> String:
	return _pinned_label.text if _pinned.visible else ""


func pinned_play_button() -> Button:
	return _pinned_play


func _build_pinned() -> void:
	_pinned = HBoxContainer.new()
	_pinned.name = "Pinned"
	_pinned.visible = false
	_pinned.add_theme_constant_override("separation", roundi(4 * _scale))
	_pinned_play = Button.new()
	_pinned_play.name = "Play"
	_pinned_play.flat = true
	_pinned_play.focus_mode = Control.FOCUS_NONE
	_pinned_play.tooltip_text = "Play what's on it now"
	_pinned_play.custom_minimum_size = Vector2(26, 26) * _scale
	_pinned_play.pressed.connect(func() -> void:
		if not _pinned_sound.is_empty():
			_preview.toggle(_pinned_sound, self))
	_pinned.add_child(_pinned_play)
	_pinned_label = Label.new()
	_pinned_label.name = "Text"
	_pinned_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_pinned_label.clip_text = true
	_pinned_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_pinned_label.mouse_filter = Control.MOUSE_FILTER_PASS
	_pinned.add_child(_pinned_label)
	# Text first, ▶ after it: the sound's name gets the room.
	_pinned.move_child(_pinned_play, -1)
	_pinned.theme_changed.connect(_update_pinned_icon)
	_preview.state_changed.connect(func(_id: String, _state: String) -> void:
		_update_pinned_icon()
		if _pinned_progress != null:
			_pinned_progress.sync())


func _update_pinned_icon() -> void:
	# Out of the tree (the dock being moved) there's no editor theme to read;
	# theme_changed runs this again once it's back.
	if _pinned_play == null or not _pinned_play.is_inside_tree():
		return
	var id := String(_pinned_sound.get("id", ""))
	var active := not id.is_empty() and _preview.state_of(id) in ["loading", "playing"]
	var icon_name := "Stop" if active else "Play"
	if _pinned_play.has_theme_icon(icon_name, "EditorIcons"):
		_pinned_play.icon = _pinned_play.get_theme_icon(icon_name, "EditorIcons")
		_pinned_play.text = ""
	else:
		_pinned_play.icon = null
		_pinned_play.text = "■" if active else "▶"
	if _pinned_label != null:
		var font_color := _pinned_label.get_theme_color("font_color", "Label")
		_pinned_label.add_theme_color_override("font_color", Color(font_color, 0.75))


# --- the update or notice line ---------------------------------------------------

## The version the config offers, or "".
func update_version() -> String:
	var version := Config.str_or_empty(_config.update_info().get("version"))
	if version.is_empty() and _config.gate != Config.Gate.OK:
		version = _config.latest_version()
	return version


## Update, as the Sounds tab does: the editor's updater asks first and
## installs it in place; without one, the download page opens.
func start_update() -> void:
	if is_instance_valid(updater) and updater.has_method("start_update"):
		updater.start_update()
		_watch_updater()
	else:
		var url := _config.update_url()
		OS.shell_open(url if not url.is_empty() else _config.download_page())


## The updater finished and the plugin came back on (update_ui.gd's
## result_shown): "Updated to 1.2.0", plus Restart now when scripts changed.
func show_updated(version: String, scripts_changed: bool) -> void:
	_updated = {"version": version, "scripts_changed": scripts_changed}
	_render_line()
	# Said once: when the dock is on screen, its line replaces the updater's
	# dialog (Restart now is on the line). The updater checks again a moment
	# later (updated_line_seen) and falls back to its dialog if it isn't.
	_updated_dismissed = false
	if is_visible_in_tree() and line_kind() == "updated" and is_instance_valid(updater) and updater.has_method("take_result"):
		updater.take_result(self)


## The "Updated" line is on screen, or the person has already closed it.
func updated_line_seen() -> bool:
	return _updated_dismissed or (is_visible_in_tree() and line_kind() == "updated")


## The updater showed its dialog instead: the line goes, so it's said once.
func drop_updated_line() -> void:
	_forget_updated()
	_render_line()


## Later or ✕ on "Updated": a dock made again (Show Soundza dock off and on)
## doesn't bring it back.
func _forget_updated() -> void:
	_updated_dismissed = not _updated.is_empty()
	_updated = {}
	if is_instance_valid(updater) and "last_result" in updater:
		updater.last_result = {}


func line_kind() -> String:
	return _line_kind if _line.visible else ""


func line_text() -> String:
	return _line_text.text if _line.visible else ""


## The line's visible buttons ("Update", "What's new", "Close", ...).
func line_buttons() -> Array:
	return _line_buttons.get_children().filter(func(child: Node) -> bool: return child is Button and child.visible)


func has_menu_dot() -> bool:
	return _menu_dot.visible


func _updater_busy() -> bool:
	return is_instance_valid(updater) and "updater" in updater and updater.updater != null and bool(updater.updater.busy)


func _render_line() -> void:
	if _line == null:
		return
	var blocked := _config.gate == Config.Gate.BLOCKED
	var has_update := _config.gate == Config.Gate.UPDATE_AVAILABLE and not update_version().is_empty()
	_menu_dot.visible = has_update or blocked
	var kind := ""
	if _updater_busy():
		kind = "updating"
	elif not _updated.is_empty():
		kind = "updated"
	elif blocked:
		kind = ""
	elif has_update and dismissed_update != update_version():
		kind = "update"
	elif not _config.notice().is_empty():
		kind = "notice"
	_line_kind = kind
	_line.visible = not kind.is_empty()
	for child in _line_buttons.get_children():
		_line_buttons.remove_child(child)
		child.queue_free()
	_line_progress.visible = kind == "updating"
	match kind:
		"update":
			# Quiet: one muted line with a link-style Update. Dismissed, the
			# dot on ⋯ and its "Update to …" item are enough.
			# One link that says it all: "Update to 1.1.0", then ✕.
			_line_text.text = ""
			var update := _line_button("Update", start_update, true)
			update.text = "Update to %s" % update_version()
			update.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
			_link_style(update)
			var notes := Config.str_or_empty(_config.update_info().get("notes")).strip_edges()
			update.tooltip_text = "A new version of soundza is ready. You have %s." % _config.installed_version() + ("\n\n" + notes if not notes.is_empty() else "")
			_line_close(func() -> void:
				dismissed_update = update_version()
				_render_line())
		"updating":
			_line_text.text = "Updating to %s…" % update_version()
			_watch_updater()
		"updated":
			var version := String(_updated.get("version", ""))
			if bool(_updated.get("scripts_changed", false)):
				_line_text.text = "Updated to %s. Restart to finish." % version
				PrimaryButton.apply(_line_button("Restart now", func() -> void: EditorInterface.restart_editor(true), false), _shape == STRIP)
				_line_button("Later", func() -> void:
					_forget_updated()
					_render_line(), true)
			else:
				_line_text.text = "Updated to %s." % version
				_line_close(func() -> void:
					_forget_updated()
					_render_line())
		"notice":
			var notice := _config.notice()
			_line_text.text = Config.str_or_empty(notice.get("text"))
			var link := Config.str_or_empty(notice.get("link"))
			if not link.is_empty():
				_line_button("Learn more", func() -> void: OS.shell_open(link), true)
			_line_close(func() -> void: _config.dismiss_notice(Config.str_or_empty(notice.get("id"))))
	_line_buttons.visible = _line_buttons.get_child_count() > 0
	_line_text.visible = not _line_text.text.is_empty()
	_place_line()


## While the updater works, the line shows a bar that creeps along. The timer
## only runs from Update until the updater is done or the dialog is closed.
func _watch_updater() -> void:
	if _line_timer.is_inside_tree() and _line_timer.is_stopped():
		_line_progress.value = 5.0
		_line_timer.start()


func _on_line_tick() -> void:
	var dialog_open: bool = is_instance_valid(updater) and updater.has_method("dialog_text") and not String(updater.dialog_text()).is_empty()
	if _updater_busy():
		_line_progress.value = minf(95.0, _line_progress.value + (95.0 - _line_progress.value) * 0.08)
		if _line_kind != "updating":
			_render_line()
	elif not dialog_open:
		_line_timer.stop()
		if _line_kind == "updating":
			_render_line()


func _build_line() -> void:
	_line = PanelContainer.new()
	_line.name = "Line"
	_line.visible = false
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", roundi(4 * _scale))
	var top := HBoxContainer.new()
	top.add_theme_constant_override("separation", roundi(6 * _scale))
	_line_dot = _dot("Dot")
	_line_dot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	top.add_child(_line_dot)
	_line_text = Label.new()
	_line_text.name = "Text"
	_line_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_line_text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top.add_child(_line_text)
	box.add_child(top)
	_line_buttons = HBoxContainer.new()
	_line_buttons.name = "Buttons"
	_line_buttons.add_theme_constant_override("separation", roundi(6 * _scale))
	box.add_child(_line_buttons)
	_line_progress = ProgressBar.new()
	_line_progress.name = "Progress"
	_line_progress.show_percentage = false
	_line_progress.custom_minimum_size.y = 4 * _scale
	_line_progress.visible = false
	box.add_child(_line_progress)
	_line.add_child(box)
	add_child(_line)
	_line_timer = Timer.new()
	_line_timer.wait_time = 0.25
	_line_timer.timeout.connect(_on_line_tick)
	add_child(_line_timer)


## Where the update line goes for the shape. Column: its own rows above the
## tabs, buttons under the text. Full: one row above the tabs. Strip: inside
## the tab bar, between the tabs and ⋯, on one line that adds no height, so a
## 220 px bottom panel still shows six rows.
func _place_line() -> void:
	var in_bar := _shape == STRIP
	# The update line is one slim row in every shape.
	var beside := _shape != COLUMN or _line_kind == "update"
	var top: Node = _line_text.get_parent()
	var box: Node = top.get_parent()
	var target: Node = top if beside else box
	if _line_buttons.get_parent() != target:
		_line_buttons.get_parent().remove_child(_line_buttons)
		target.add_child(_line_buttons)
		if not beside:
			target.move_child(_line_buttons, 1)
	# The progress bar sits beside the text in the strip, under it elsewhere.
	var progress_parent: Node = top if in_bar else box
	if _line_progress.get_parent() != progress_parent:
		_line_progress.get_parent().remove_child(_line_progress)
		progress_parent.add_child(_line_progress)
	_line_progress.size_flags_horizontal = Control.SIZE_EXPAND_FILL if in_bar else Control.SIZE_FILL
	_line_progress.size_flags_vertical = Control.SIZE_SHRINK_CENTER if in_bar else Control.SIZE_FILL
	var bar: Node = _menu.get_parent()
	var line_parent: Node = bar if in_bar else self
	if _line.get_parent() != line_parent:
		_line.get_parent().remove_child(_line)
		line_parent.add_child(_line)
	line_parent.move_child(_line, _menu.get_index() if in_bar else 0)
	_line.size_flags_horizontal = Control.SIZE_EXPAND_FILL if in_bar else Control.SIZE_FILL
	# Beside the text (or alone, on the update line) the buttons take the
	# rest of the row, so ✕ sits at the right edge, over ⋯.
	_line_buttons.size_flags_horizontal = Control.SIZE_EXPAND_FILL if beside else Control.SIZE_FILL
	_line_text.autowrap_mode = TextServer.AUTOWRAP_OFF if in_bar or _line_kind == "update" else TextServer.AUTOWRAP_WORD_SMART
	_line_text.clip_text = in_bar or _line_kind == "update"
	_line_text.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS if in_bar or _line_kind == "update" else TextServer.OVERRUN_NO_TRIMMING
	_line_text.mouse_filter = Control.MOUSE_FILTER_PASS if in_bar else Control.MOUSE_FILTER_IGNORE
	_line_text.tooltip_text = _line_text.text if in_bar else ""
	_style_line()


func _line_button(text: String, on_pressed: Callable, flat: bool) -> Button:
	var button := Button.new()
	button.name = text.validate_node_name()
	button.text = text
	button.flat = flat
	button.focus_mode = Control.FOCUS_NONE
	button.pressed.connect(on_pressed)
	_line_buttons.add_child(button)
	return button


## A flat button that reads as a link: accent text, no fill.
func _link_style(button: Button) -> void:
	var accent := _accent()
	for state in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color", "font_hover_pressed_color"]:
		button.add_theme_color_override(state, accent.lightened(0.15) if state == "font_hover_color" else accent)


func _line_close(on_pressed: Callable) -> void:
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_line_buttons.add_child(spacer)
	var close := _line_button("Close", on_pressed, true)
	close.text = "✕"
	close.tooltip_text = "Hide"
	if has_theme_icon("Close", "EditorIcons"):
		close.icon = get_theme_icon("Close", "EditorIcons")
		close.text = ""


func _style_line() -> void:
	if not is_inside_tree():
		return
	var color := _accent()
	if _line_kind == "updated" and has_theme_color("success_color", "Editor"):
		color = get_theme_color("success_color", "Editor")
	var quiet := _line_kind == "update"
	var style := StyleBoxFlat.new()
	style.bg_color = Color(color, 0.15) if not quiet else Color(0, 0, 0, 0)
	style.set_content_margin_all(roundi(6 * _scale))
	if quiet:
		# The tab row's own rhythm: the row's left inset, no extra height.
		style.content_margin_top = 0
		style.content_margin_bottom = 0
		style.content_margin_right = roundi(4 * _scale)
	style.content_margin_left = roundi(8 * _scale)
	if _shape == STRIP:
		# In the tab bar: no taller than the tabs beside it.
		style.content_margin_top = 0
		style.content_margin_bottom = 0
	_line.add_theme_stylebox_override("panel", style)
	var text_color := get_theme_color("font_color", "Label")
	if quiet:
		_line_text.add_theme_color_override("font_color", Color(text_color, 0.6))
	else:
		_line_text.remove_theme_color_override("font_color")
	for dot: Panel in [_line_dot, _menu_dot]:
		var dot_style := StyleBoxFlat.new()
		dot_style.bg_color = color
		dot_style.set_corner_radius_all(roundi(4 * _scale))
		dot.add_theme_stylebox_override("panel", dot_style)


func _dot(node_name: String) -> Panel:
	var dot := Panel.new()
	dot.name = node_name
	dot.custom_minimum_size = Vector2(6, 6) * _scale
	dot.mouse_filter = Control.MOUSE_FILTER_IGNORE
	if node_name == "UpdateDot":
		# Over the ⋯ button's top-right corner.
		dot.set_anchors_preset(Control.PRESET_TOP_RIGHT)
		dot.offset_left = -8 * _scale
		dot.offset_right = -2 * _scale
		dot.offset_top = 3 * _scale
		dot.offset_bottom = 9 * _scale
	return dot


# --- the ⋯ menu ------------------------------------------------------------------

## Sounds in this project, Open in Sounds tab, Settings (autoplay, preview
## volume), Usage and account ↗, Tell us what's missing, an update when
## there is one, Sign out.
func _fill_menu() -> void:
	var popup := _menu.get_popup()
	popup.clear()
	if _config.gate != Config.Gate.OK and not update_version().is_empty():
		popup.add_item("Update to %s" % update_version(), MENU_UPDATE)
		popup.add_separator()
	popup.add_item(String(credits_label.call()), MENU_CREDITS)
	if in_tab:
		popup.add_item("Show in dock", MENU_SHOW_IN_DOCK)
	else:
		popup.add_item("Open in Sounds tab", MENU_OPEN_IN_TAB)
	_settings_menu.clear()
	_settings_menu.add_check_item("Play when selected", MENU_AUTOPLAY)
	_settings_menu.set_item_checked(_settings_menu.get_item_index(MENU_AUTOPLAY), autoplay)
	_volume_menu.clear()
	for i in VOLUMES.size():
		_volume_menu.add_radio_check_item("%d%%" % roundi(VOLUMES[i] * 100), MENU_VOLUME + i)
		_volume_menu.set_item_checked(i, is_equal_approx(VOLUMES[i], preview_volume))
	_settings_menu.add_submenu_item("Preview volume", "Volume")
	popup.add_submenu_item("Settings", "Settings")
	popup.add_separator()
	popup.add_item("Usage and account ↗", MENU_ACCOUNT)
	popup.add_item("Tell us what's missing", MENU_MISSING)
	if bool(signed_in.call()):
		popup.add_separator()
		popup.add_item("Sign out", MENU_SIGN_OUT)


## The ⋯ menu's labels, in order (for the tests).
func menu_labels() -> Array:
	_fill_menu()
	var popup := _menu.get_popup()
	var out := []
	for i in popup.item_count:
		if not popup.is_item_separator(i):
			out.append(popup.get_item_text(i))
	return out


func _on_menu(id: int) -> void:
	if id >= MENU_VOLUME:
		var index := id - MENU_VOLUME
		if index < VOLUMES.size():
			preview_volume = VOLUMES[index]
			if Engine.is_editor_hint():
				EditorInterface.get_editor_settings().set_setting("soundza/preview_volume", preview_volume)
		return
	match id:
		MENU_OPEN_IN_TAB:
			open_in_tab_requested.emit()
		MENU_SHOW_IN_DOCK:
			show_in_dock_requested.emit()
		MENU_AUTOPLAY:
			autoplay = not autoplay
			if Engine.is_editor_hint():
				EditorInterface.get_editor_settings().set_setting("soundza/autoplay_previews", autoplay)
		MENU_CREDITS:
			menu_action.emit("credits")
		MENU_ACCOUNT:
			OS.shell_open(ACCOUNT_PAGE)
		MENU_MISSING:
			_show_tab(SOUNDS)
			_search.ask_what_is_missing()
		MENU_SIGN_OUT:
			menu_action.emit("sign_out")
		MENU_UPDATE:
			start_update()


# --- rows ------------------------------------------------------------------------

## With autoplay on, a row picked by a click or the keyboard plays (unless it
## already is). The first row of new results is selected too, but never
## plays by itself.
func _on_row_selected(row: Control, by_user: bool) -> void:
	if not autoplay or not by_user:
		return
	var id := Preview.id_of(row.sound)
	if _preview.current_id() == id and _preview.state_of(id) in ["loading", "playing"]:
		return
	_preview.play(row.sound, current_view() if current_view() != null else _make)


func _accent() -> Color:
	if has_theme_color("accent_color", "Editor"):
		return get_theme_color("accent_color", "Editor")
	return Color(0.44, 0.73, 0.98)


func _notification(what: int) -> void:
	if what == NOTIFICATION_ENTER_TREE:
		# The line's Update and Restart now need the theme for their accent.
		_render_line.call_deferred()
	if what == NOTIFICATION_THEME_CHANGED:
		_style_line()
		_style_tabs()
		# The tabs were measured with the default font before the editor's
		# theme arrived, which clipped them ("Sou", "Make wi") until the
		# first search re-measured them.
		_fit_tabs.call_deferred()
		# Deferred: on entering the tree the panel hears this before its
		# children are in, and apply() would clear the button instead.
		PrimaryButton.apply.call_deferred(_blocked_button)
		_render_line()
		var font_color := get_theme_color("font_color", "Label")
		_blocked.get_node("Kept").add_theme_color_override("font_color", Color(font_color, 0.6))
		if has_theme_font("bold", "EditorFonts"):
			_blocked.get_node("Heading").add_theme_font_override("font", get_theme_font("bold", "EditorFonts"))
			_brand.get_node("Name").add_theme_font_override("font", get_theme_font("bold", "EditorFonts"))
		# Light or dark theme: the mark follows, as the editor's icons do.
		_brand.get_node("Mark").texture = Brand.header_mark()


## Tabs read like the editor's own: plain text, the chosen one bright with an
## accent line under it.
func _style_tabs() -> void:
	var accent := _accent()
	var font_color := get_theme_color("font_color", "Label")
	for button: Button in _tab_buttons.values():
		var on := StyleBoxFlat.new()
		on.bg_color = Color(0, 0, 0, 0)
		on.border_color = accent
		on.border_width_bottom = maxi(2, roundi(2 * _scale))
		# 3 px a side, so the tabs fit a 250 px dock (with Make with AI as "AI").
		on.content_margin_left = 3 * _scale
		on.content_margin_right = 3 * _scale
		on.content_margin_top = 3 * _scale
		on.content_margin_bottom = 3 * _scale
		var off := on.duplicate() as StyleBoxFlat
		off.border_width_bottom = 0
		var hover := off.duplicate() as StyleBoxFlat
		hover.bg_color = Color(font_color, 0.06)
		for state_name in ["normal", "disabled"]:
			button.add_theme_stylebox_override(state_name, off)
		button.add_theme_stylebox_override("hover", hover)
		button.add_theme_stylebox_override("pressed", on)
		button.add_theme_stylebox_override("hover_pressed", on)
		button.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
		button.add_theme_color_override("font_color", Color(font_color, 0.6))
		button.add_theme_color_override("font_hover_color", font_color)
		button.add_theme_color_override("font_pressed_color", font_color)
		button.add_theme_color_override("font_hover_pressed_color", font_color)
