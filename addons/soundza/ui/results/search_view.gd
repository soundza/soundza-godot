@tool
extends VBoxContainer
## The search area of the Sounds tab: the search box, the filter bar from the
## server config, the guest counts, and the results with infinite scroll.
##
## Exactly one body state shows at a time (see `state`):
##   welcome   nothing searched yet: example searches
##   loading   the first page is on its way
##   results   the list; more pages load as it scrolls
##   empty     nothing found: Generate it, and Tell us what was missing
##   offline   Soundza couldn't be reached
##   error     any other failure, with its message
## A guest who hits a limit (format C1) gets a bar above the body, from any
## request the plugin makes, and `guest_limit` is emitted for sign-in (G5).

## A guest hit a guest limit (HTTP 429 guest_limit, format C1).
signal guest_limit(response: Client.Response)
## Something asked for sign-in. `fallback_url` is where to send the person if
## there's no sign-in panel yet: a sound's page, where they can listen.
signal sign_in_requested(fallback_url: String)
## "Generate it" was pressed on the no-results state (G6 wires it up).
signal generate_requested(query: String)
## A row was selected: by a click or the keyboard (`by_user`), or the first
## row of new results in the column and strip shapes.
signal row_selected(row: ResultRow, by_user: bool)
## The "Make … with AI" row under the results was pressed (G10b's dock).
signal make_requested(query: String)
## A search for words found nothing (the dock opens Make with AI with them).
signal no_results(query: String)
## The results, their count or the state changed (the dock's tab count).
signal results_changed
## Something worth remembering changed: the search, the selection or the
## scroll position (see save_state()). Sent at most twice a second.
signal state_saved(saved: Dictionary)

const Client := preload("../../api/client.gd")
const Config := preload("../../config.gd")
const Preview := preload("../preview.gd")
const FilterBar := preload("filter_bar.gd")
const ResultRow := preload("result_row.gd")
const RowActions := preload("row_actions.gd")
const Words := preload("../words.gd")
const Paths := preload("../../import/paths.gd")
const Records := preload("../../import/records.gd")

const PER_PAGE := 20
const EXAMPLE_SEARCHES: Array[String] = ["coin pickup", "forest ambience", "boss music"]
## The Music tab's (dock): music words only.
const MUSIC_EXAMPLE_SEARCHES: Array[String] = ["boss battle", "calm menu", "8-bit adventure"]
## The Ambience tab's.
const AMBIENCE_EXAMPLE_SEARCHES: Array[String] = ["forest", "rain on window", "dungeon"]
const PLACEHOLDER := "Search sound effects and music"
## The column (a narrow dock) has room for this one whole.
const SHORT_PLACEHOLDER := "Search sounds"
const MUSIC_PLACEHOLDER := "Search music"
const AMBIENCE_PLACEHOLDER := "Search ambience"
## Load the next page when the list is scrolled to within this many pixels of the end.
const LOAD_MORE_MARGIN := 300.0

var state := "welcome"
## The `source` sent with searches that don't name one: "" in the Sounds tab,
## "dock" in G10's dock.
var default_source := ""
## Filters every search here sends, whose dropdowns are hidden: the dock's
## Music tab is {"type": "music"}.
var fixed_filters := {}
## The welcome state's fixed example searches (use_words()).
var _fixed_examples: Array[String] = EXAMPLE_SEARCHES
## use_words() gave this view its own placeholder, kept in every shape.
var _own_placeholder := false
## A small switch above the results (Music: All · Loops · Tracks), from
## set_modes(): [[label, filters], ...]. The chosen one's filters go with
## every search, over fixed_filters.
var _modes: Array = []
var _mode := 0
var _mode_box: HBoxContainer
## Shows the "Make … with AI" row under results (the dock). It shows only
## while `make_available` says making is on.
var show_make_row := false
var make_available := func() -> bool: return false

## Main action ids to try for Enter in the Sounds tab (the dock sets its own).
const DEFAULT_PRIMARY := ["use_set_on", "use_on", "add_to_player", "add_set", "add"]
## The column shape puts the filters behind a button below this width (times
## the editor scale), and brings them back above the second.
const FILTERS_COLLAPSE_BELOW := 260.0
const FILTERS_EXPAND_ABOVE := 280.0

var _config: Config
var _client: Client
var _preview: Preview
var _row_actions: RowActions

var _query: LineEdit
var _search_row: HBoxContainer
var _filter_row: HBoxContainer
var _status_row: HBoxContainer
var _filters: FilterBar
var _count: Label
var _guest: Label
var _limit_bar: PanelContainer
var _limit_label: Label
var _bodies := {}
var _list: VBoxContainer
var _scroll: ScrollContainer
var _footer: Label
var _footer_sign_in: Button
var _footer_retry: Button
var _empty_title: Label
var _generate: Button
var _missing_toggle: Button
var _missing_form: HBoxContainer
var _missing_text: LineEdit
var _missing_send: Button
var _missing_status: Label
var _error_label: Label
var _relaxed: Label
## A "Send" of missing-sound feedback is in flight.
var _sending := false

## What the current results are for.
var _searched_q := ""
var _searched_filters := {}
## Where in the editor the current search started (client_header()), or "".
var _searched_source := ""
## Bumped on every new search, so answers to an older one are dropped.
var _generation := 0
var _page := 0
var _has_more := false
var _loading_more := false
var _more_failed := false
## The last page came from a keyless search, which stops early (format C1).
var _keyless := false
var _total := 0
## sound id -> ResultRow
var _rows := {}
## The compact layout (G10's dock, see set_compact()).
var _compact := false
var _primary_ids: Array = []
var _selected_row: ResultRow
## FULL, COLUMN or STRIP (ResultRow's shapes, see set_shape()).
var _shape := ResultRow.FULL
## The column shape below about 260 px: the filters sit behind one button.
var _filters_collapsed := false
var _filters_button: Button
var _search_button: Button
## The search and filters (_side) and the results (_main): stacked, or side
## by side in the strip shape.
var _split: BoxContainer
## The Sounds tab: every row's main button has one width (ResultRow.even_buttons).
var even_buttons := false
var _side: VBoxContainer
var _main: VBoxContainer
var _divider: VSeparator
var _make_row: Button
var _make_label: Label
var _examples_box: BoxContainer
var _make_free: Label
## Search as you type, in the dock's shapes (they have no Search button).
var _type_timer: Timer
## The next search() was sent: Enter, the Search button, or another part of
## the editor (submit()). Typing, filters, example chips, More like this and
## restores aren't.
var _sent := false
## Whether the last Esc press did something (so its key repeats are ours too).
var _esc_handled := false
## Tests: true or false to stand in for where the pointer is; null for real.
var pointer_over_override: Variant = null
## The last search was sent. Only a sent search that finds nothing emits
## no_results, so the dock never jumps to Make with AI on its own.
var _searched_sent := false
var _save_timer: Timer
## What restore_state() still has to put back once results arrive.
var _restore := {}
var _scale := 1.0


func _init(config: Config, client: Client, preview: Preview, row_actions: RowActions) -> void:
	_config = config
	_client = client
	_preview = preview
	_row_actions = row_actions
	name = "Search"
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	focus_mode = Control.FOCUS_ALL
	add_theme_constant_override("separation", 8)
	if Engine.is_editor_hint():
		_scale = EditorInterface.get_editor_scale()
	_split = BoxContainer.new()
	_split.name = "Split"
	_split.vertical = true
	_split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_split.add_theme_constant_override("separation", 8)
	add_child(_split)
	_side = VBoxContainer.new()
	_side.name = "Side"
	_side.add_theme_constant_override("separation", 8)
	_split.add_child(_side)
	_divider = VSeparator.new()
	_divider.visible = false
	_split.add_child(_divider)
	_main = VBoxContainer.new()
	_main.name = "Main"
	_main.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_main.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_main.add_theme_constant_override("separation", 8)
	_split.add_child(_main)

	_build_search_row()
	_build_filter_row()
	_build_limit_bar()
	_build_welcome()
	_build_loading()
	_build_results()
	_build_empty()
	_build_offline()
	_build_error()
	_build_make_row()
	_type_timer = Timer.new()
	_type_timer.one_shot = true
	_type_timer.wait_time = 0.6
	_type_timer.timeout.connect(_on_typed)
	add_child(_type_timer)
	_save_timer = Timer.new()
	_save_timer.one_shot = true
	_save_timer.wait_time = 0.5
	_save_timer.timeout.connect(func() -> void:
		if _restore.is_empty():
			state_saved.emit(save_state()))
	add_child(_save_timer)

	_config.changed.connect(_on_config_changed)
	_client.guest_limit.connect(_on_guest_limit)
	_preview.state_changed.connect(_on_preview_state)
	_on_config_changed()
	_set_state("welcome")


# --- public, also used by the tests ----------------------------------------

## Searches for `text` with the chosen filters. With no text and no filters,
## goes back to the welcome state. `source`: where in the editor it started
## (G4's entry points), sent with the request; "" for a search typed here.
## A search the person sent: Enter, the Search button, or another part of
## the editor (the Inspector button, the command palette). If it finds
## nothing, no_results is emitted.
func submit(text: Variant = null, source := "") -> void:
	_sent = true
	await search(text, source)


func search(text: Variant = null, source := "") -> void:
	if text is String:
		_query.text = text
	var q := _query.text.strip_edges()
	var filters := _filters.values()
	_generation += 1
	var generation := _generation
	_preview.stop()
	_clear_rows()
	_page = 0
	_has_more = false
	_loading_more = false
	_more_failed = false
	_searched_q = q
	_searched_filters = filters
	_searched_source = source if not source.is_empty() else default_source
	_searched_sent = _sent
	_sent = false
	if not _restore.is_empty() and q != String(_restore.get("q", q)):
		_restore = {}
	_queue_save()
	if q.is_empty() and filters.is_empty():
		_count.text = ""
		_set_state("welcome")
		results_changed.emit()
		return
	_set_state("loading")
	await _load_page(1, generation)


## Loads the next page, if there is one and none is loading.
func load_more() -> void:
	if state != "results" or not _has_more or _loading_more:
		return
	_loading_more = true
	_more_failed = false
	_update_footer()
	await _load_page(_page + 1, _generation)


func query_text() -> String:
	return _query.text


## Puts the cursor in the search field with its text selected (G4's palette
## "Find a sound").
func focus_search() -> void:
	if _query.is_visible_in_tree():
		_query.grab_focus.call_deferred()
		_query.select_all.call_deferred()


func filter_bar() -> FilterBar:
	return _filters


func rows() -> Array:
	var out := []
	for child in _list.get_children():
		if child is ResultRow and not child.is_queued_for_deletion():
			out.append(child)
	return out


func has_more() -> bool:
	return _has_more


func guest_text() -> String:
	return _guest.text if _guest.visible else ""


func is_limit_bar_visible() -> bool:
	return _limit_bar.visible


func limit_text() -> String:
	return _limit_label.text


## Hides the guest-limit bar and the guest counts, for once a key is set.
func clear_guest_state() -> void:
	_limit_bar.visible = false
	set_guest_remaining(null)


func footer_text() -> String:
	return _footer.text if _footer.visible else ""


func error_text() -> String:
	return _error_label.text


func example_buttons() -> Array:
	return _bodies.welcome.find_children("Example*", "Button", true, false)


func generate_button() -> Button:
	return _generate


func missing_toggle() -> Button:
	return _missing_toggle


func missing_text() -> LineEdit:
	return _missing_text


func missing_send_button() -> Button:
	return _missing_send


func missing_status() -> String:
	return _missing_status.text


## Nothing counts down (plan §3.3, S3b): the API no longer sends what a guest
## has left, and the tab's footer says what a free account gets instead. Kept
## as a hook that hides the old guest line.
func set_guest_remaining(_guest_block: Variant) -> void:
	_guest.visible = false


func guest_tooltip() -> String:
	return _guest.tooltip_text


func relaxed_text() -> String:
	return _relaxed.text if _relaxed.visible else ""


# --- loading ---------------------------------------------------------------

func _load_page(page: int, generation: int) -> void:
	var params := _searched_filters.duplicate()
	params.merge(fixed_filters, true)
	params.merge(mode_filters(), true)
	if not _searched_q.is_empty():
		params["q"] = _searched_q
	params["page"] = page
	params["per_page"] = PER_PAGE
	var response := await _client.request_json(HTTPClient.METHOD_GET, "/sounds/search", params, null, _searched_source)
	# "cancelled": the plugin is being turned off.
	if generation != _generation or response.error_code == "cancelled":
		return
	_loading_more = false

	if not response.ok:
		if page == 1:
			_show_failure(response)
		elif response.error_code == "key_required":
			# A keyless search past its last page (format C1): no more pages.
			_has_more = false
			_keyless = true
		else:
			_more_failed = true
		_update_footer()
		return

	var data: Dictionary = response.data if response.data is Dictionary else {}
	set_guest_remaining(data.get("guest"))
	var sounds: Array = data.get("sounds") if data.get("sounds") is Array else []
	var next_page: Variant = data.get("next_page")
	_has_more = next_page is String and not next_page.is_empty() and not sounds.is_empty()
	_keyless = data.has("keyless")
	_total = int(data.get("total_results", 0)) if _is_number(data.get("total_results")) else 0
	_page = page
	if page == 1:
		_show_relaxed(data.get("relaxed_filters"))
	for sound: Variant in sounds:
		if sound is Dictionary:
			_add_row(sound)
	if page == 1 and not rows().is_empty():
		_restore_selection()

	if page == 1 and rows().is_empty():
		_restore = {}
		_show_empty()
		results_changed.emit()
		return
	_count.text = _count_of(_total, "sound") if _total > 0 else ""
	_set_state("results")
	_update_footer()
	results_changed.emit()
	_fill_viewport.call_deferred(generation)


## Keeps loading while the list doesn't fill the view yet, since there's
## nothing to scroll.
func _fill_viewport(generation: int) -> void:
	if not is_inside_tree():
		return
	await get_tree().process_frame
	if generation != _generation or state != "results":
		return
	var bar := _scroll.get_v_scroll_bar()
	if _has_more and not _loading_more and not _more_failed and bar.max_value <= bar.page + 1.0 and _scroll.size.y > 0:
		await load_more()


func _on_scrolled(_value: float) -> void:
	_queue_save()
	var bar := _scroll.get_v_scroll_bar()
	if bar.value + bar.page >= bar.max_value - LOAD_MORE_MARGIN:
		load_more()


## The API drops a style or type filter that matched nothing (with a q) and
## lists it in relaxed_filters. Say so, keep the dropdown as the person set
## it, and leave the filter out of later pages, as the API's next_page does.
func _show_relaxed(relaxed: Variant) -> void:
	var names := PackedStringArray()
	if relaxed is Array:
		for key: Variant in relaxed:
			if key is String and _searched_filters.has(key):
				names.append("%s: %s" % [_filters.label_for(key), _filters.option_label(key, str(_searched_filters[key]))])
				_searched_filters.erase(key)
	_relaxed.visible = not names.is_empty()
	_relaxed.text = "Nothing matched %s, so these results ignore %s." % [" or ".join(names), "it" if names.size() == 1 else "them"] if _relaxed.visible else ""


func _show_failure(response: Client.Response) -> void:
	_count.text = ""
	if response.error_code == "offline":
		_set_state("offline")
		return
	# Our own words (ui/words.gd), never the server's.
	_error_label.text = Words.for_response(response, "search")
	_set_state("error")


func _show_empty() -> void:
	_count.text = ""
	_empty_title.text = "Nothing matched \"%s\"." % _searched_q if not _searched_q.is_empty() else "Nothing matched those filters."
	_generate.visible = _config.feature("generate_sound") and not _searched_q.is_empty()
	_missing_toggle.visible = true
	_missing_form.visible = false
	_missing_text.text = ""
	_missing_status.text = ""
	_set_state("empty")
	if not _searched_q.is_empty() and _searched_sent:
		no_results.emit(_searched_q)


func _add_row(sound: Dictionary) -> void:
	var id := Preview.id_of(sound)
	if id.is_empty() or _rows.has(id):
		return
	var row := ResultRow.new(sound, _row_actions)
	row.play_pressed.connect(func(result: Dictionary) -> void: _preview.toggle(result, self))
	row.listen_sign_in_pressed.connect(func(result: Dictionary) -> void:
		var url: Variant = result.get("url")
		sign_in_requested.emit(url if url is String else ""))
	row.hide_type = fixed_filters.has("type")
	row.even_buttons = even_buttons
	row.attach_progress(_preview)
	row.set_state(_preview.state_of(id))
	if _shape != ResultRow.FULL:
		row.set_shape(_shape, _primary_ids)
	row.extra_items = _extra_items
	row.extra_pressed.connect(_on_extra)
	row.clicked.connect(func(clicked: Control) -> void:
		grab_focus()
		_select_row(clicked, true))
	_list.add_child(row)
	_rows[id] = row


func _clear_rows() -> void:
	for child in _list.get_children():
		_list.remove_child(child)
		child.queue_free()
	_rows.clear()
	_selected_row = null
	_relaxed.visible = false
	_scroll.scroll_vertical = 0
	_sync_make_row()


func _on_preview_state(sound_id: String, preview_state: String) -> void:
	var row: ResultRow = _rows.get(sound_id)
	if row != null:
		row.set_state(preview_state)


func _on_config_changed() -> void:
	_filters.set_filters(_config.filters())
	for key: String in fixed_filters:
		var menu := _filters.menu_for(key)
		if menu != null:
			menu.visible = false
	_filters.visible = _filters.get_children().any(func(child: Node) -> bool: return child is Control and child.visible)
	_layout_filters()
	_sync_make_row()


## The sign-up pop-up (G5) says what happened; nothing shows here.
func _on_guest_limit(response: Client.Response) -> void:
	guest_limit.emit(response)


func _update_footer() -> void:
	_footer_sign_in.visible = false
	_footer_retry.visible = false
	if _loading_more:
		_footer.text = "Loading more…"
	elif _more_failed:
		_footer.text = "Couldn't load more results."
		_footer_retry.visible = true
	elif _has_more:
		_footer.text = ""
	elif _keyless and _total > rows().size():
		_footer.text = "Sign in to see all %s." % _count_of(_total, "result")
		_footer_sign_in.visible = true
	else:
		_footer.text = "No more results." if rows().size() > 0 else ""
	_footer.visible = not _footer.text.is_empty()


func _set_state(name_: String) -> void:
	state = name_
	for key: String in _bodies:
		_bodies[key].visible = key == name_
	_sync_make_row()


# --- feedback ----------------------------------------------------------------

## The dock's "Tell us what's missing": the no-results form on its own, with
## the words searched last (if any) sent along.
func ask_what_is_missing() -> void:
	_type_timer.stop()
	_count.text = ""
	_empty_title.text = "What sound couldn't you find?"
	_generate.visible = false
	_missing_status.text = ""
	_set_state("empty")
	_open_missing_form()
	results_changed.emit()


func _open_missing_form() -> void:
	_missing_toggle.visible = false
	_missing_form.visible = true
	_missing_status.text = ""
	_missing_text.grab_focus.call_deferred()


func _send_missing() -> void:
	var message := _missing_text.text.strip_edges()
	if message.is_empty() or _sending:
		return
	_sending = true
	_missing_send.disabled = true
	_missing_status.text = "Sending…"
	var body := {
		"kind": "missing_sound",
		"source": "person_said",
		"message": message,
	}
	if not _searched_q.is_empty():
		body["query"] = _searched_q.left(200)
	var response := await _client.request_json(HTTPClient.METHOD_POST, "/feedback", {}, body)
	if response.error_code == "cancelled":
		# The plugin is being turned off.
		return
	_sending = false
	_missing_send.disabled = false
	if response.ok:
		set_guest_remaining(response.data.get("guest") if response.data is Dictionary else null)
		_missing_form.visible = false
		_missing_status.text = "Sent. Thank you."
	elif response.error_code == "offline":
		_missing_status.text = "Couldn't send it. Check your connection and try again."
	elif response.error_code == "rate_limited":
		# The server's message is written for agents; this one is for people.
		_missing_status.text = "Couldn't send it right now. Try again later."
	else:
		_missing_status.text = "Couldn't send it. Try again later."


# --- building ----------------------------------------------------------------

func _build_search_row() -> void:
	var row := HBoxContainer.new()
	_search_row = row
	row.add_theme_constant_override("separation", 6)
	_query = LineEdit.new()
	_query.name = "Query"
	_query.placeholder_text = PLACEHOLDER
	_query.clear_button_enabled = true
	_query.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_query.max_length = 200
	_query.text_submitted.connect(func(_text: String) -> void:
		_type_timer.stop()
		submit())
	# Every shape searches as you type (and on Enter): no Search button.
	_query.text_changed.connect(func(_text: String) -> void:
		_type_timer.start())
	_query.gui_input.connect(func(event: InputEvent) -> void:
		if event is InputEventKey and event.pressed and _handle_key(event, true):
			_query.accept_event())
	row.add_child(_query)
	_search_button = Button.new()
	_search_button.name = "SearchButton"
	_search_button.text = "Search"
	_search_button.pressed.connect(func() -> void: submit())
	# Hidden in every shape: searches run as you type and on Enter.
	_search_button.visible = false
	row.add_child(_search_button)
	_filters_button = Button.new()
	_filters_button.name = "FiltersButton"
	_filters_button.toggle_mode = true
	_filters_button.flat = true
	_filters_button.focus_mode = Control.FOCUS_NONE
	_filters_button.tooltip_text = "Filters"
	_filters_button.visible = false
	_filters_button.toggled.connect(func(_on: bool) -> void: _layout_filters())
	row.add_child(_filters_button)
	_side.add_child(row)


func _build_filter_row() -> void:
	var row := HBoxContainer.new()
	_filter_row = row
	row.add_theme_constant_override("separation", 12)
	_mode_box = HBoxContainer.new()
	_mode_box.name = "Modes"
	_mode_box.visible = false
	_mode_box.add_theme_constant_override("separation", 0)
	row.add_child(_mode_box)
	_filters = FilterBar.new()
	_filters.changed.connect(func() -> void:
		if state != "welcome" or not _query.text.strip_edges().is_empty() or not _filters.values().is_empty():
			search())
	row.add_child(_filters)
	_count = _secondary_label("Count")
	row.add_child(_count)
	_guest = _secondary_label("Guest")
	var spacer := Control.new()
	spacer.name = "Spacer"
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(spacer)
	_guest.mouse_filter = Control.MOUSE_FILTER_STOP
	_guest.visible = false
	row.add_child(_guest)
	_side.add_child(row)
	# The count and guest line go here in the column and strip shapes.
	_status_row = HBoxContainer.new()
	_status_row.name = "Status"
	_status_row.add_theme_constant_override("separation", 8)
	_status_row.visible = false
	_side.add_child(_status_row)
	_guest.visibility_changed.connect(_sync_status_row)


func _build_limit_bar() -> void:
	_limit_bar = PanelContainer.new()
	_limit_bar.name = "LimitBar"
	_limit_bar.visible = false
	# A BoxContainer (horizontal) rather than an HBox: set_compact() stacks it.
	var row := BoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	_limit_label = Label.new()
	_limit_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_limit_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_limit_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	row.add_child(_limit_label)
	var sign_in := Button.new()
	sign_in.name = "SignIn"
	sign_in.text = "Sign in"
	sign_in.pressed.connect(func() -> void: sign_in_requested.emit(""))
	row.add_child(sign_in)
	var dismiss := Button.new()
	dismiss.name = "Dismiss"
	dismiss.text = "Dismiss"
	dismiss.flat = true
	dismiss.pressed.connect(func() -> void: _limit_bar.visible = false)
	row.add_child(dismiss)
	_limit_bar.add_child(row)
	_main.add_child(_limit_bar)


func _build_welcome() -> void:
	var box := _body_box("welcome")
	var title := Label.new()
	title.name = "Heading"
	title.text = "Find sound effects and music for your game."
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(title)
	var hint := _secondary_label("Hint")
	hint.text = "Search above, or try one of these:"
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(hint)
	var examples := BoxContainer.new()
	examples.name = "Examples"
	examples.alignment = BoxContainer.ALIGNMENT_CENTER
	examples.add_theme_constant_override("separation", 8)
	box.add_child(examples)
	_examples_box = examples
	set_examples([])


## Makes this a music-only view (the Music tab): its own placeholder and
## example searches.
func use_music_words() -> void:
	use_words("Find music for your game.", MUSIC_PLACEHOLDER, MUSIC_EXAMPLE_SEARCHES)


## The welcome heading, placeholder and fixed example searches of a view
## that searches one kind of sound (Music, Ambience).
func use_words(heading_text: String, placeholder: String, examples: Array[String]) -> void:
	_fixed_examples = examples
	_own_placeholder = true
	_query.placeholder_text = placeholder
	var heading: Label = find_child("Heading", true, false)
	if heading != null:
		heading.text = heading_text
	set_examples([])


## The switch above the results: [[label, filters], ...], the first chosen.
## Music's is All · Loops · Tracks. An empty list takes it away.
func set_modes(modes: Array) -> void:
	_modes = modes
	_mode = 0
	for child in _mode_box.get_children():
		_mode_box.remove_child(child)
		child.queue_free()
	var group := ButtonGroup.new()
	for i in modes.size():
		var button := Button.new()
		button.name = "Mode_" + String(modes[i][0]).validate_node_name()
		button.text = modes[i][0]
		button.toggle_mode = true
		button.flat = true
		button.button_group = group
		button.focus_mode = Control.FOCUS_NONE
		button.button_pressed = i == 0
		button.pressed.connect(set_mode.bind(i))
		_mode_box.add_child(button)
	_mode_box.visible = not modes.is_empty()
	_style_modes()


## Chooses the switch's `index`th entry, and searches again if there's a
## search (unless `search_again` is false).
func set_mode(index: int, search_again := true) -> void:
	if index < 0 or index >= _modes.size():
		return
	var changed := index != _mode
	_mode = index
	for i in _mode_box.get_child_count():
		(_mode_box.get_child(i) as Button).set_pressed_no_signal(i == index)
	_style_modes()
	if changed and search_again and (state != "welcome" or not _query.text.strip_edges().is_empty()):
		search()


func mode() -> int:
	return _mode


## The switch's label for the chosen entry ("All"), or "".
func mode_label() -> String:
	return String(_modes[_mode][0]) if _mode < _modes.size() else ""


func mode_buttons() -> Array:
	return _mode_box.get_children()


## The chosen switch entry's search parameters, or {}.
func mode_filters() -> Dictionary:
	return (_modes[_mode][1] as Dictionary).duplicate() if _mode < _modes.size() else {}


## The chosen entry reads as chosen: full colour, the others dimmed.
func _style_modes() -> void:
	for child in _mode_box.get_children():
		var button := child as Button
		button.modulate = Color.WHITE if button.button_pressed else Color(1, 1, 1, 0.6)


## The example searches on the welcome state: `examples` first (the dock's
## guesses from the open scene), then the fixed ones, three in all.
func set_examples(examples: Array) -> void:
	if _examples_box == null:
		return
	var picked: Array[String] = []
	for example: Variant in examples + _fixed_examples:
		var text := String(example).strip_edges() if example is String else ""
		if not text.is_empty() and not text in picked and picked.size() < 3:
			picked.append(text)
	var shown: Array[String] = []
	for child in _examples_box.get_children():
		shown.append(child.text)
	if shown == picked:
		return
	for child in _examples_box.get_children():
		_examples_box.remove_child(child)
		child.queue_free()
	for example in picked:
		var button := Button.new()
		button.name = "Example_" + example.validate_node_name()
		button.text = example
		button.pressed.connect(func() -> void: search(example))
		_examples_box.add_child(button)
	_fit_examples()


## Example buttons trim only when stacked (column shape), where each gets the
## full width. A Button that clips or trims has no minimum width, so side by
## side in the centered row they shrank to empty pills (#1114).
func _fit_examples() -> void:
	var stacked := _examples_box.vertical
	for child in _examples_box.get_children():
		var button := child as Button
		button.clip_text = stacked
		button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS if stacked else TextServer.OVERRUN_NO_TRIMMING


func examples() -> Array[String]:
	var out: Array[String] = []
	if _examples_box != null:
		for child in _examples_box.get_children():
			if not child.is_queued_for_deletion():
				out.append(child.text)
	return out


func _build_loading() -> void:
	var box := _body_box("loading")
	var label := _secondary_label("Searching")
	label.text = "Searching…"
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(label)


func _build_results() -> void:
	_scroll = ScrollContainer.new()
	_scroll.name = "Results"
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.get_v_scroll_bar().value_changed.connect(_on_scrolled)
	var content := VBoxContainer.new()
	content.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	content.add_theme_constant_override("separation", 2)
	_relaxed = _secondary_label("Relaxed")
	_relaxed.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_relaxed.visible = false
	content.add_child(_relaxed)
	_list = VBoxContainer.new()
	_list.name = "List"
	_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list.add_theme_constant_override("separation", 2)
	content.add_child(_list)

	var footer := BoxContainer.new()
	footer.name = "Footer"
	footer.alignment = BoxContainer.ALIGNMENT_CENTER
	footer.add_theme_constant_override("separation", 8)
	footer.custom_minimum_size.y = 40
	_footer = _secondary_label("FooterText")
	footer.add_child(_footer)
	_footer_sign_in = Button.new()
	_footer_sign_in.name = "FooterSignIn"
	_footer_sign_in.text = "Sign in"
	_footer_sign_in.pressed.connect(func() -> void: sign_in_requested.emit(""))
	footer.add_child(_footer_sign_in)
	_footer_retry = Button.new()
	_footer_retry.name = "FooterRetry"
	_footer_retry.text = "Try again"
	_footer_retry.pressed.connect(func() -> void:
		_more_failed = false
		load_more())
	footer.add_child(_footer_retry)
	content.add_child(footer)

	_scroll.add_child(content)
	_main.add_child(_scroll)
	_bodies["results"] = _scroll


func _build_empty() -> void:
	var box := _body_box("empty")
	_empty_title = Label.new()
	_empty_title.name = "Heading"
	_empty_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_empty_title.custom_minimum_size.x = 420
	box.add_child(_empty_title)

	var actions := BoxContainer.new()
	actions.name = "Actions"
	actions.alignment = BoxContainer.ALIGNMENT_CENTER
	actions.add_theme_constant_override("separation", 8)
	_generate = Button.new()
	_generate.name = "Generate"
	_generate.text = "Generate it"
	_generate.tooltip_text = "Make this sound with AI"
	_generate.pressed.connect(func() -> void: generate_requested.emit(_searched_q))
	actions.add_child(_generate)
	_missing_toggle = Button.new()
	_missing_toggle.name = "TellUs"
	_missing_toggle.text = "Tell us what was missing"
	_missing_toggle.pressed.connect(_open_missing_form)
	actions.add_child(_missing_toggle)
	box.add_child(actions)

	_missing_form = HBoxContainer.new()
	_missing_form.name = "MissingForm"
	_missing_form.add_theme_constant_override("separation", 6)
	_missing_text = LineEdit.new()
	_missing_text.name = "MissingText"
	_missing_text.placeholder_text = "What sound did you need?"
	_missing_text.max_length = 2000
	_missing_text.custom_minimum_size.x = 340
	_missing_text.text_submitted.connect(func(_text: String) -> void: _send_missing())
	_missing_text.text_changed.connect(func(text: String) -> void: _missing_send.disabled = text.strip_edges().is_empty())
	_missing_form.add_child(_missing_text)
	_missing_send = Button.new()
	_missing_send.name = "Send"
	_missing_send.text = "Send"
	_missing_send.disabled = true
	_missing_send.pressed.connect(_send_missing)
	_missing_form.add_child(_missing_send)
	_missing_form.visible = false
	var form_row := CenterContainer.new()
	form_row.add_child(_missing_form)
	box.add_child(form_row)

	_missing_status = _secondary_label("MissingStatus")
	_missing_status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(_missing_status)


func _build_offline() -> void:
	var box := _body_box("offline")
	var label := Label.new()
	label.name = "Heading"
	label.text = "Can't reach soundza. Check your connection and try again."
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(label)
	box.add_child(_centered_button("Try again", func() -> void: search()))


func _build_error() -> void:
	var box := _body_box("error")
	_error_label = Label.new()
	_error_label.name = "Heading"
	_error_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_error_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_error_label.custom_minimum_size.x = 420
	box.add_child(_error_label)
	box.add_child(_centered_button("Try again", func() -> void: search()))


## A centered column for a body state, registered under `key`. In the
## column and strip shapes it fills the width instead, so its text wraps to
## whatever room there is (_fit_messages).
func _body_box(key: String) -> VBoxContainer:
	var center := MarginContainer.new()
	center.name = key.capitalize().replace(" ", "")
	center.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var box := VBoxContainer.new()
	box.name = "Box"
	box.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	box.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	box.add_theme_constant_override("separation", 10)
	center.add_child(box)
	_main.add_child(center)
	_bodies[key] = center
	return box


func _centered_button(text: String, on_pressed: Callable) -> CenterContainer:
	var center := CenterContainer.new()
	var button := Button.new()
	button.name = text.validate_node_name()
	button.text = text
	button.pressed.connect(on_pressed)
	center.add_child(button)
	return center


func _secondary_label(node_name: String) -> Label:
	var label := Label.new()
	label.name = node_name
	label.set_meta("secondary", true)
	return label


func _apply_theme() -> void:
	var font_color := get_theme_color("font_color", "Label")
	for label: Label in find_children("*", "Label", true, false):
		if label.has_meta("secondary"):
			label.add_theme_color_override("font_color", Color(font_color, 0.6))
	if has_theme_icon("Search", "EditorIcons"):
		_query.right_icon = get_theme_icon("Search", "EditorIcons")
	# The filter icon the editor's own docks use; text where there's none.
	if has_theme_icon("AnimationFilter", "EditorIcons"):
		_filters_button.icon = get_theme_icon("AnimationFilter", "EditorIcons")
		_filters_button.text = ""
	else:
		_filters_button.text = "Filters"
	var accent := Color(0.44, 0.73, 0.98)
	if has_theme_color("accent_color", "Editor"):
		accent = get_theme_color("accent_color", "Editor")
	var style := StyleBoxFlat.new()
	style.bg_color = Color(accent, 0.15)
	style.border_color = Color(accent, 0.5)
	style.set_border_width_all(1)
	style.set_corner_radius_all(4)
	style.set_content_margin_all(8)
	_limit_bar.add_theme_stylebox_override("panel", style)
	if _make_label != null:
		_make_label.add_theme_color_override("font_color", accent)
		_make_row.queue_redraw()


# --- shapes (G10's dock, docs/godot-plugin-ux.md "One panel, three shapes") ---

## FULL (the Sounds tab), COLUMN (a narrow dock) or STRIP (a wide, short
## panel). Column and strip hide the Search button (searches run as you
## type), give the count its own line, wrap messages and select a row, whose
## main button shows. Strip puts the search and filters in a column on the
## left and the results, one line each, on the right. `primary_ids`: action
## ids to try, in order, for that button.
func set_shape(shape: String, primary_ids: Array = []) -> void:
	if shape == _shape and primary_ids == _primary_ids:
		return
	_shape = shape
	_primary_ids = primary_ids
	_compact = shape != ResultRow.FULL
	var full := shape == ResultRow.FULL
	var strip := shape == ResultRow.STRIP
	for label: Label in [_count, _guest]:
		var parent: Node = _filter_row if full else _status_row
		if label.get_parent() != parent:
			label.get_parent().remove_child(label)
			parent.add_child(label)
	if full:
		_filter_row.move_child(_count, _filters.get_index() + 1)
	# The switch: first in the filter row when there's room, else its own
	# line under the search box, so it never goes behind the Filters button.
	var mode_parent: Node = _filter_row if full else _side
	if _mode_box.get_parent() != mode_parent:
		_mode_box.get_parent().remove_child(_mode_box)
		mode_parent.add_child(_mode_box)
	if full:
		_filter_row.move_child(_mode_box, 0)
	else:
		_side.move_child(_mode_box, _search_row.get_index() + 1)
	_guest.clip_text = not full
	_guest.size_flags_horizontal = Control.SIZE_FILL if full else Control.SIZE_EXPAND_FILL
	_guest.text_overrun_behavior = TextServer.OVERRUN_NO_TRIMMING if full else TextServer.OVERRUN_TRIM_ELLIPSIS
	_search_button.visible = false
	if not _own_placeholder:
		_query.placeholder_text = SHORT_PLACEHOLDER if shape == ResultRow.COLUMN else PLACEHOLDER
	_split.vertical = not strip
	_divider.visible = strip
	_side.custom_minimum_size.x = 260.0 * _scale if strip else 0.0
	# Strip rows sit flush, so six fit in a 220 px bottom panel.
	_list.add_theme_constant_override("separation", 0 if strip else 2)
	_side.size_flags_stretch_ratio = 1.0
	_side.size_flags_horizontal = Control.SIZE_FILL
	_side.size_flags_vertical = Control.SIZE_EXPAND_FILL if strip else Control.SIZE_FILL
	# The make row: under the results, or at the foot of the strip's left column.
	var make_parent: Node = _side if strip else _main
	if _make_row.get_parent() != make_parent:
		_make_row.get_parent().remove_child(_make_row)
		make_parent.add_child(_make_row)
	if not full:
		_filters_collapsed = size.x > 0.0 and size.x < FILTERS_COLLAPSE_BELOW * _scale and shape == ResultRow.COLUMN
	else:
		_filters_collapsed = false
	_layout_filters()
	for box: BoxContainer in _stacking_boxes():
		box.vertical = shape == ResultRow.COLUMN
	_fit_examples()
	for row: ResultRow in rows():
		row.set_shape(shape, primary_ids)
	if not full and _selected_row == null and not rows().is_empty():
		_select_row(rows()[0], false)
	_sync_status_row()
	_fit_messages()


func shape() -> String:
	return _shape


## The column shape on or off (G10's first dock): set_shape(COLUMN or FULL).
func set_compact(on: bool, primary_ids: Array = []) -> void:
	set_shape(ResultRow.COLUMN if on else ResultRow.FULL, primary_ids)


func is_compact() -> bool:
	return _shape == ResultRow.COLUMN


func filters_collapsed() -> bool:
	return _filters_collapsed


func filters_button() -> Button:
	return _filters_button


func make_row() -> Button:
	return _make_row


## The total the API reported for the current results (0 when there are none).
func total_results() -> int:
	return _total if state == "results" else 0


## The selected row, or null.
func selected_row() -> ResultRow:
	return _selected_row if is_instance_valid(_selected_row) else null


func _select_row(row: Control, by_user: bool) -> void:
	if not row is ResultRow:
		return
	if is_instance_valid(_selected_row) and _selected_row != row:
		_selected_row.set_selected(false)
	_selected_row = row
	row.set_selected(true)
	if by_user:
		_queue_save()
		# A selected row grows (its button line); once it has, scroll it all
		# into view, so its button never sits under the bar below the list.
		_reveal_row.call_deferred(row)
	row_selected.emit(row, by_user)


func _reveal_row(row: Control) -> void:
	if not is_inside_tree():
		return
	await get_tree().process_frame
	if is_instance_valid(row) and row == _selected_row and is_instance_valid(_scroll):
		_scroll.ensure_control_visible(row)


## Filters: their own row, each dropdown an equal share of the width in the
## column and strip shapes. Below about 260 px they go behind the Filters
## button.
func _layout_filters() -> void:
	var full := _shape == ResultRow.FULL
	for key: String in _filters.keys():
		var menu := _filters.menu_for(key)
		# Never as wide as the longest item: in a dock that would hold the
		# full shape above the width where it turns back into a column, so
		# a widened dock could never be made narrow again.
		menu.clip_text = true
		menu.fit_to_longest_item = false
		menu.custom_minimum_size.x = (110.0 if full else 0.0) * _scale
		menu.size_flags_horizontal = Control.SIZE_FILL if full else Control.SIZE_EXPAND_FILL
	_filters.size_flags_horizontal = Control.SIZE_FILL if full else Control.SIZE_EXPAND_FILL
	_filter_row.get_node("Spacer").visible = full
	var has_filters := _filters.visible
	_filters_button.visible = _filters_collapsed and has_filters
	_filter_row.visible = not _filters_collapsed or _filters_button.button_pressed
	# A dot of the accent colour says filters are on while they're hidden.
	_filters_button.modulate = Color.WHITE
	if _filters_collapsed and not _filters.values().is_empty() and has_theme_color("accent_color", "Editor"):
		_filters_button.modulate = get_theme_color("accent_color", "Editor").lightened(0.3)


## Column: only the guest line (no room for a count). Strip: the
## count and guest line under the search. Full: neither (they're in the
## filter row).
func _sync_status_row() -> void:
	match _shape:
		ResultRow.COLUMN:
			_count.visible = false
			_status_row.visible = _guest.visible
		ResultRow.STRIP:
			_count.visible = true
			_status_row.visible = true
		_:
			_count.visible = true
			_status_row.visible = false


## Rows of buttons that stack in the column shape: the example searches,
## the no-results actions, the results footer and the guest-limit bar.
func _stacking_boxes() -> Array[BoxContainer]:
	var out: Array[BoxContainer] = [_limit_bar.get_child(0), _list.get_parent().get_node("Footer")]
	out.append(_bodies.welcome.get_node("Box/Examples"))
	out.append(_bodies.empty.get_node("Box/Actions"))
	return out


## In the column and strip shapes the centered states fill the width, so
## their messages wrap to whatever room there is.
func _fit_messages() -> void:
	# No width taken from the current size: a minimum that follows the size
	# would stop the dock from being made narrower again.
	var wrap := _shape != ResultRow.FULL
	for key: String in ["welcome", "loading", "empty", "offline", "error"]:
		var body: MarginContainer = _bodies[key]
		var box: Control = body.get_node("Box")
		box.size_flags_horizontal = Control.SIZE_FILL if wrap else Control.SIZE_SHRINK_CENTER
		for side in ["left", "right"]:
			body.add_theme_constant_override("margin_" + side, roundi((8 if wrap else 0) * _scale))
		var heading: Label = box.get_node_or_null("Heading")
		if heading == null:
			continue
		if not heading.has_meta("wide_min_width"):
			heading.set_meta("wide_min_width", heading.custom_minimum_size.x)
			heading.set_meta("wide_autowrap", heading.autowrap_mode)
		heading.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART if wrap else heading.get_meta("wide_autowrap")
		heading.custom_minimum_size.x = 0.0 if wrap else float(heading.get_meta("wide_min_width"))
	var hint: Label = _bodies.welcome.get_node("Box/Hint")
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART if wrap else TextServer.AUTOWRAP_OFF
	hint.custom_minimum_size.x = 0.0
	_missing_text.custom_minimum_size.x = 120.0 * _scale if wrap else 340.0


## Narrow enough to put the filters behind their button (with some slack,
## so it doesn't flicker while a splitter moves).
func _fit_filters() -> void:
	if _shape != ResultRow.COLUMN or size.x <= 0.0:
		return
	var collapse := size.x < FILTERS_COLLAPSE_BELOW * _scale if not _filters_collapsed else size.x < FILTERS_EXPAND_ABOVE * _scale
	if collapse != _filters_collapsed:
		_filters_collapsed = collapse
		_layout_filters()


func _notification(what: int) -> void:
	if what == NOTIFICATION_THEME_CHANGED:
		_apply_theme()
	elif what == NOTIFICATION_RESIZED and _shape != ResultRow.FULL:
		_fit_filters()
		_fit_messages()


# --- the "Make … with AI" row ------------------------------------------------

func _build_make_row() -> void:
	_make_row = Button.new()
	_make_row.name = "MakeRow"
	_make_row.flat = true
	_make_row.focus_mode = Control.FOCUS_NONE
	_make_row.visible = false
	_make_row.tooltip_text = "Make this sound with AI"
	var line := HBoxContainer.new()
	line.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	line.add_theme_constant_override("separation", 6)
	_make_label = Label.new()
	_make_label.name = "Text"
	_make_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_make_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_make_label.clip_text = true
	_make_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_make_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	line.add_child(_make_label)
	_make_free = Label.new()
	_make_free.name = "Free"
	_make_free.text = "free"
	_make_free.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_make_free.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_make_free.set_meta("secondary", true)
	line.add_child(_make_free)
	_make_row.add_child(line)
	_make_row.pressed.connect(func() -> void: make_requested.emit(_searched_q))
	_make_row.draw.connect(_draw_make_row)
	_make_row.mouse_entered.connect(_make_row.queue_redraw)
	_make_row.mouse_exited.connect(_make_row.queue_redraw)
	_main.add_child(_make_row)


## The Make row is a plain flat row: a hairline above it to set it apart
## from the results, accent text, and the editor's hover tint.
func _draw_make_row() -> void:
	var accent := Color(0.44, 0.73, 0.98)
	if has_theme_color("accent_color", "Editor"):
		accent = get_theme_color("accent_color", "Editor")
	var rect := Rect2(Vector2.ZERO, _make_row.size)
	if _make_row.is_hovered():
		_make_row.draw_rect(rect, Color(accent, 0.1))
	var line := Color(get_theme_color("font_color", "Label"), 0.12)
	_make_row.draw_line(Vector2(0, 0.5), Vector2(rect.size.x, 0.5), line, maxf(1.0, _scale))


## Shown under results for words, while making is on.
func _sync_make_row() -> void:
	if _make_row == null:
		return
	var words := _searched_q.strip_edges()
	_make_row.visible = show_make_row and state == "results" and not words.is_empty() and bool(make_available.call())
	_make_label.text = "Make \"%s\" with AI" % (words if words.length() <= 40 else words.left(39) + "…")
	var height := 28.0 * _scale
	_make_row.custom_minimum_size = Vector2(0, height)
	var margin := 8.0 * _scale
	var line: Control = _make_row.get_child(0)
	line.offset_left = margin
	line.offset_right = -margin


# --- keyboard (only while this view has focus) --------------------------------

## ↑/↓ move between results, Space plays and stops, Enter runs the main
## action and Ctrl+Enter just adds, the menu key opens the row's ⋯, Esc stops
## the preview and then clears the search, Ctrl+F or / goes to the search box.
## In the search box, Space and Enter type as usual.
func _gui_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and _handle_key(event, false):
		accept_event()


func _handle_key(event: InputEventKey, in_box: bool) -> bool:
	var key := event.keycode
	var ctrl := event.is_command_or_control_pressed()
	# Only plain keys (and exactly Ctrl+Enter, Ctrl+F) are ours; anything with
	# other modifiers (Ctrl+Shift+F, Alt+Enter, ...) goes on to the editor.
	var other_mods := event.shift_pressed or event.alt_pressed or (event.meta_pressed and not ctrl) or (event.ctrl_pressed and not ctrl)
	var plain := not ctrl and not other_mods
	# Typing a character in the results (Shift for capitals) carries on in the
	# search box, but only with the pointer over this view: otherwise the key
	# belongs to the editor (W, E, R, F and the rest of its shortcuts).
	if not in_box and _carries_into_search(event):
		_query.grab_focus()
		_query.deselect()
		_query.caret_column = _query.text.length()
		_query.insert_text_at_caret(char(event.unicode))
		# Starts the type-ahead search on every version (4.3 included).
		_query.text_changed.emit(_query.text)
		return true
	if key == KEY_F10 and event.shift_pressed and not ctrl and not event.alt_pressed and selected_row() != null and not in_box:
		selected_row().open_more()
		return true
	if not plain and not (ctrl and not other_mods and key in [KEY_ENTER, KEY_KP_ENTER, KEY_F]):
		return false
	match key:
		KEY_DOWN, KEY_UP:
			if rows().is_empty():
				return false
			move_selection(1 if key == KEY_DOWN else -1)
			if in_box:
				grab_focus()
			return true
		KEY_ESCAPE:
			# A held Esc after one that did something is ours too.
			if event.echo:
				return _esc_handled
			_esc_handled = escape()
			return _esc_handled
	if in_box:
		return false
	# Holding Space or Enter mustn't toggle or run over and over.
	if event.echo and key != KEY_F:
		return key in [KEY_SPACE, KEY_ENTER, KEY_KP_ENTER]
	match key:
		KEY_SPACE:
			var row := selected_row()
			if row != null and row.has_preview():
				_preview.toggle(row.sound, self)
			return true
		KEY_ENTER, KEY_KP_ENTER:
			run_selected("add" if ctrl else "")
			return true
		KEY_MENU:
			if selected_row() != null:
				selected_row().open_more()
			return true
		KEY_F:
			if ctrl:
				focus_search()
				return true
		KEY_SLASH:
			focus_search()
			return true
	return false


func _carries_into_search(event: InputEventKey) -> bool:
	if event.echo or event.unicode <= 32 or event.unicode == 47:  # "/" focuses the box
		return false
	if event.alt_pressed or event.is_command_or_control_pressed() or event.ctrl_pressed or event.meta_pressed:
		return false
	if not (_query.is_visible_in_tree() and _query.editable and is_visible_in_tree()):
		return false
	return pointer_over()


## Whether the mouse pointer is over this view (a hook so tests can say yes).
func pointer_over() -> bool:
	if pointer_over_override != null:
		return bool(pointer_over_override)
	return get_global_rect().has_point(get_global_mouse_position())


## Selects the next (1) or previous (-1) row and scrolls to it.
func move_selection(step: int) -> void:
	var list := rows()
	if list.is_empty():
		return
	var at := list.find(selected_row())
	var next: int = clampi(at + step, 0, list.size() - 1) if at != -1 else 0
	_select_row(list[next], true)
	_scroll.ensure_control_visible(list[next])


## Runs `id` on the selected row, or its main action when `id` is "": the
## row's main button, else the first of use_on, add_to_player and add.
func run_selected(id := "") -> void:
	var row := selected_row()
	if row == null:
		return
	if id.is_empty():
		id = row.primary_action()
	var ids: Array = [id] if not id.is_empty() else (_primary_ids if not _primary_ids.is_empty() else DEFAULT_PRIMARY)
	for action: Dictionary in _row_actions.for_sound(row.sound):
		if action.id in ids and not action.disabled:
			_row_actions.press(action.id, row.sound, null)
			return


## Esc: stops the preview, or else clears the search. False when there was
## nothing to do.
func escape() -> bool:
	if _preview.current_id() != "" and _preview.state_of(_preview.current_id()) in ["loading", "playing"]:
		_preview.stop()
		return true
	# Nothing typed: nothing to clear, so Esc goes on to the editor.
	if _query.text.strip_edges().is_empty() and _searched_q.is_empty():
		return false
	_query.text = ""
	_type_timer.stop()
	search()
	focus_search()
	return true


func _on_typed() -> void:
	var text := _query.text.strip_edges()
	if text == _searched_q or (text.length() == 1):
		return
	search()


# --- remembered state ----------------------------------------------------------

## What to remember about this view: {"q", "filters", "scroll", "selected"}.
func save_state() -> Dictionary:
	var selected := selected_row()
	return {
		"q": _searched_q,
		"filters": _filters.values(),
		"scroll": _scroll.scroll_vertical if state == "results" else 0,
		"selected": Preview.id_of(selected.sound) if selected != null else "",
		"mode": _mode,
	}


## Puts back what save_state() returned and searches again. The selected row
## and scroll position come back once the first page arrives (if they're on it).
func restore_state(saved: Variant) -> void:
	if not saved is Dictionary:
		return
	var q := String(saved.get("q", "")) if saved.get("q") is String else ""
	var filters: Variant = saved.get("filters")
	var saved_mode: Variant = saved.get("mode")
	if (saved_mode is int or saved_mode is float) and int(saved_mode) >= 0 and int(saved_mode) < _modes.size():
		_mode = int(saved_mode)
		for i in _mode_box.get_child_count():
			(_mode_box.get_child(i) as Button).set_pressed_no_signal(i == _mode)
		_style_modes()
	if q.is_empty() and not (filters is Dictionary and not filters.is_empty()):
		return
	if filters is Dictionary:
		_filters.set_block_signals(true)
		for key: Variant in filters:
			if key is String and not fixed_filters.has(key):
				_filters.set_value(key, str(filters[key]))
		_filters.set_block_signals(false)
	_restore = {"q": q, "scroll": int(saved.get("scroll", 0)) if saved.get("scroll") is float or saved.get("scroll") is int else 0, "selected": String(saved.get("selected", "")) if saved.get("selected") is String else ""}
	await search(q)
	# Welcome, failed or offline: nothing to put the selection back on.
	if state != "results" and state != "loading":
		_restore = {}


func _restore_selection() -> void:
	var restore := _restore
	_restore = {}
	var picked: ResultRow = _rows.get(String(restore.get("selected", "")))
	if picked != null:
		_select_row(picked, false)
	elif _shape != ResultRow.FULL:
		_select_row(rows()[0], false)
	var scroll := int(restore.get("scroll", 0))
	if scroll > 0:
		# After layout, or the scroll is clamped to 0; and only if no other
		# search has started since.
		var generation := _generation
		if is_inside_tree():
			await get_tree().process_frame
		if is_instance_valid(self) and is_instance_valid(_scroll) and generation == _generation:
			_scroll.scroll_vertical = scroll


func _queue_save() -> void:
	# Until a restore has landed, saving would overwrite what it's restoring.
	if is_inside_tree() and _save_timer.is_stopped() and _restore.is_empty():
		_save_timer.start()


# --- row ⋯ items ---------------------------------------------------------------

## The row ⋯ menu's own items: More like this, Show in FileSystem (when the
## sound is already in the project) and Open on soundza.com.
func _extra_items(sound: Dictionary) -> Array:
	var out := []
	if sound.get("title") is String and not String(sound.title).is_empty():
		out.append(["More like this", "more_like_this"])
	if Engine.is_editor_hint() and not file_in_project(sound).is_empty():
		out.append(["Show in FileSystem", "show_in_filesystem"])
	if sound.get("url") is String and String(sound.url).begins_with("https://"):
		out.append(["Open on soundza.com", "open_page"])
	return out


func _on_extra(id: String, sound: Dictionary) -> void:
	match id:
		"more_like_this":
			search(similar_query(String(sound.get("title", ""))))
		"show_in_filesystem":
			var file := file_in_project(sound)
			if not file.is_empty() and Engine.is_editor_hint():
				EditorInterface.get_file_system_dock().navigate_to_path(file)
		"open_page":
			OS.shell_open(String(sound.url))


## "Jump Soft 3" -> "jump soft": a title's words, without a take number.
static func similar_query(title: String) -> String:
	var words := PackedStringArray()
	for word in title.to_lower().split(" ", false):
		if not word.is_valid_int():
			words.append(word)
	return " ".join(words)


## The sound's file in this project (from .soundza.json, G3), or "".
static func file_in_project(sound: Dictionary) -> String:
	var id := Preview.id_of(sound)
	if id.is_empty():
		return ""
	var root := Paths.audio_root(ProjectSettings.get_setting("soundza/audio_folder", "res://audio/"))
	var entry := Records.find_existing(root, id, PackedStringArray(["wav", "ogg", "mp3"]), false)
	if entry.is_empty():
		entry = Records.find_existing(root, id, PackedStringArray(), true)
	return String(entry.get("file", "")) if entry.get("file") is String else ""


static func _is_number(value: Variant) -> bool:
	return value is int or value is float


## "1 import", "3 imports".
static func _count_of(count: int, noun: String) -> String:
	return "%d %s%s" % [count, noun, "" if count == 1 else "s"]


## Hook for G3/G4 (C5, editor/notify.gd): shows `line` (one line of text and
## buttons) under the filters, in place of the one shown before. Not at the
## foot: editor toasts cover that corner. Import confirmations on Godot 4.3
## and the first-run line use it.
func show_line(line: Control) -> void:
	var old := get_node_or_null(NodePath(line.name))
	if old != null and old != line:
		remove_child(old)
		old.queue_free()
	add_child(line)
	move_child(line, _filter_row.get_index() + 1)
