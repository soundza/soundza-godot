@tool
extends VBoxContainer
## Make with AI (G6, G10b; docs/godot-plugin-ux.md "Make with AI"): the one
## Make component, in the dock and in the Sounds tab alike (each panel has
## its own, in whatever shape the panel has). Sound effect · Loop · Full
## track, what to make, one button, then the takes as result rows with the
## same main button as search results.
##
## Make variations runs here too, wherever it was started (a row's ⋯): the
## sound it starts from at the top with ▶, how many takes (4, 6 or 8) and how
## different (Subtle, Natural, Bold), Make, then the takes with the set's
## own button, "Use set on JumpSound" or "Add set (7 takes)", and each take's
## Add in its ⋯.
##
## It runs on G6's generator (generate/generator.gd), shared by every panel,
## so only one job runs at a time. A full track and variations need an
## account; a guest is asked to sign in first, and it starts by itself
## afterwards (`needs_sign_in`).
##
## `state` is "idle", "working", "done" or "error".

## Signing in comes first: `retry` makes it again, `what` says what it was,
## `id` keeps one per request (G5's retry_after_sign_in).
signal needs_sign_in(retry: Callable, what: String, id: String, message: String)
## Sound effect, Loop or Full track was picked (the footer's wording follows).
signal kind_changed(kind: String)
## A row was selected, by a click (`by_user`) or as the first take.
signal row_selected(row: Control, by_user: bool)
## `state` changed.
signal state_changed(state: String)

const Config := preload("../config.gd")
const Settings := preload("../settings.gd")
const Preview := preload("../ui/preview.gd")
const ResultRow := preload("../ui/results/result_row.gd")
const RowActions := preload("../ui/results/row_actions.gd")
const Takes := preload("../generate/takes.gd")
const PrimaryButton := preload("../ui/primary_button.gd")
const Generator := preload("../generate/generator.gd")

const SOUND := "sound"
const LOOP := "loop"
const TRACK := "track"
## Variations of a sound (open_variations()); not one of the kind buttons.
const VARY := "vary"
## The takes' side of a wide Make with AI, before anything is made.
const TAKES_HINT := "Your takes show up here."
const DEFAULT_DURATIONS := [1, 3, 5, 10]
const DEFAULT_TAKES := 3
## The music model for a loop; a full track is any other model in the config.
const LOOP_MODEL := "stable"
const NOTHING_MATCHED := "No match in the library. Make it here instead."
const TRACK_SIGN_IN := "Sign in for free to make a full track. It starts right after."
const BUSY_TEXT := "One is still being made. Try again when it's done."
const CANCELLED_TEXT := "Stopped. It still counts toward your limit."
const VARY_SIGN_IN := "Variations need a free account. Sign in and they start."
const PICKED_UP_TEXT := "One was already being made, so these are its takes."
const SPREAD_LABELS := {"subtle": "Subtle", "natural": "Natural", "bold": "Bold"}

var state := "idle"
var kind := SOUND
## Action ids to try, in order, for a take's main button (set by the dock).
var primary_ids: Array = []
## The sound variations are made from (open_variations()), or {}.
var source := {}

var _config: Config
var _settings: Settings
var _preview: Preview
var _row_actions: RowActions
## G6's generator, or null while Generate isn't loaded.
var _generator: Node
var _scale := 1.0
var _kinds: HBoxContainer
var _kind_buttons := {}
var _prompt: TextEdit
var _options: HBoxContainer
var _duration: OptionButton
var _make: Button
var _note: Label
var _status_row: HBoxContainer
var _status: Label
var _cancel: Button
var _error: Label
var _list: VBoxContainer
var _hint: Label
var _shape := ResultRow.COLUMN
# Variations.
var _vary_box: VBoxContainer
var _split: BoxContainer
## The Sounds tab: every take's main button has one width (ResultRow.even_buttons).
var even_buttons := false
var _empty_hint: Label
var _form: VBoxContainer
var _source_play: Button
var _source_label: Label
var _vary_takes: OptionButton
var _vary_spread: OptionButton
var _vary_make: Button
## The set the last variations run made (the source and its takes), or {}.
var _set := {}
var _set_bar: HBoxContainer
var _set_button: Button
var _set_more: MenuButton
## The kind to go back to when variations close.
var _kind_before := SOUND
var _selected: ResultRow
var _started_ms := 0
var _ticker: Timer
## Bumped by every run and cancel, so a stale answer is dropped.
var _run_id := 0


func _init(config: Config, settings: Settings, preview: Preview, row_actions: RowActions) -> void:
	_config = config
	_settings = settings
	_preview = preview
	_row_actions = row_actions
	name = "Make"
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	if Engine.is_editor_hint():
		_scale = EditorInterface.get_editor_scale()
	add_theme_constant_override("separation", roundi(6 * _scale))
	_build()
	_config.changed.connect(refresh)
	_settings.key_changed.connect(refresh)
	_preview.state_changed.connect(_on_preview_state)
	# The set's button reads its label from row_actions, like a row.
	_row_actions.changed.connect(_update_set_bar)
	refresh()


func set_generator(generator: Node) -> void:
	if is_instance_valid(_generator) and _generator.progress.is_connected(_on_progress):
		_generator.progress.disconnect(_on_progress)
	_generator = generator
	if is_instance_valid(_generator):
		_generator.progress.connect(_on_progress)
	refresh()


## Shows `kind` (SOUND, LOOP or TRACK; "" keeps the current one) with
## `prompt` filled in. `from_no_results`: a search found nothing, so say why
## this opened.
func open(prompt := "", new_kind := "", from_no_results := false) -> void:
	if state != "working":
		if not new_kind.is_empty():
			set_kind(new_kind)
		if kind == VARY:
			close_variations()
		_note.visible = from_no_results
		_error.visible = false
	# A search that found nothing only fills an empty prompt: it never
	# replaces what someone already wrote here.
	var keep := from_no_results and not _prompt.text.strip_edges().is_empty()
	if not prompt.strip_edges().is_empty() and not keep:
		_prompt.text = prompt.strip_edges()
	_update_make_button()


## Fills an empty prompt with `text` (the search the person just made, plan
## G6), as a loop when they came from music. Never replaces what they wrote,
## and never while something is being made.
func prefill(text: String, music := false) -> void:
	if state == "working" or kind == VARY or not _prompt.text.strip_edges().is_empty() or text.strip_edges().is_empty():
		return
	_prompt.text = text.strip_edges()
	if music and kind == SOUND and available_kinds().has(LOOP):
		set_kind(LOOP)
	_update_make_button()


func set_kind(new_kind: String) -> void:
	if new_kind == VARY:
		return
	if not available_kinds().has(new_kind):
		new_kind = available_kinds()[0] if not available_kinds().is_empty() else SOUND
	var changed := new_kind != kind
	# Another kind: the last one's takes go, so a loop doesn't show sound takes.
	if changed and state != "working":
		_clear_rows()
		_error.visible = false
		_set = {}
		_set_state("idle")
	kind = new_kind
	source = {}
	for key: String in _kind_buttons:
		_kind_buttons[key].set_pressed_no_signal(key == kind)
	_duration.visible = kind == SOUND
	_prompt.placeholder_text = _placeholder()
	_show_form()
	_update_make_button()
	if changed:
		kind_changed.emit(kind)


## Make variations of `sound` (a result row's sound, or a take): shows it at
## the top with the takes and spread choices and Make. Nothing is made until
## Make is pressed. Not while something else is being made.
func open_variations(sound: Dictionary) -> void:
	if state == "working":
		return
	if kind != VARY:
		_kind_before = kind
	var changed := kind != VARY or String(source.get("id", "")) != String(sound.get("id", ""))
	if changed:
		_clear_rows()
		_error.visible = false
		_note.visible = false
		_set = {}
		_set_state("idle")
	kind = VARY
	source = sound
	_source_label.text = String(sound.get("title", "This sound"))
	_source_label.tooltip_text = "Variations of %s" % _source_label.text
	_source_play.disabled = Preview.preview_link(sound).is_empty()
	_update_source_icon()
	_show_form()
	_update_make_button()
	kind_changed.emit(kind)


## Back from variations to the form it came from.
func close_variations() -> void:
	if kind != VARY or state == "working":
		return
	if _preview.current_id() == Preview.id_of(source):
		_preview.stop()
	_clear_rows()
	_set = {}
	_error.visible = false
	kind = ""
	set_kind(_kind_before if available_kinds().has(_kind_before) else SOUND)


## Makes variations with the choices showing (or `takes` and `spread`).
func run_variations(takes: Variant = null, spread: Variant = null) -> void:
	if kind != VARY or source.is_empty():
		return
	if takes != null:
		_select_meta(_vary_takes, int(takes))
	if spread != null:
		_select_meta(_vary_spread, String(spread))
	await _run_vary(source, int(_vary_takes.get_selected_metadata()), String(_vary_spread.get_selected_metadata()))


## The takes and spread choices' labels, for the tests.
func variation_options() -> Array:
	var out := []
	for option: OptionButton in [_vary_takes, _vary_spread]:
		var labels := []
		for i in option.item_count:
			labels.append(option.get_item_text(i))
		out.append(labels)
	return out


func vary_make_button() -> Button:
	return _vary_make


func source_play_button() -> Button:
	return _source_play


## The set's own button ("Use set on JumpSound", "Add set (7 takes)"), shown
## once variations are made.
func set_button() -> Button:
	return _set_button if _set_bar.visible else null


func set_sound() -> Dictionary:
	return _set


## The row shape the takes use, from the panel's (COLUMN, STRIP or FULL).
func set_shape(shape: String) -> void:
	_shape = shape
	var wide := shape != ResultRow.COLUMN
	_split.vertical = not wide
	_split.add_theme_constant_override("separation", roundi((12 if wide else 6) * _scale))
	_form.custom_minimum_size.x = (340.0 if shape == ResultRow.FULL else 280.0) * _scale if wide else 0.0
	_form.size_flags_horizontal = Control.SIZE_FILL
	_update_empty_hint()
	for row: ResultRow in rows():
		row.set_shape(_row_shape(), primary_ids)


func _row_shape() -> String:
	return ResultRow.FULL if _shape == ResultRow.FULL else ResultRow.COLUMN


## What the config lets people make: a sound effect, a loop, a full track.
func available_kinds() -> Array:
	var out := []
	if _config.feature("generate_sound"):
		out.append(SOUND)
	if _config.feature("generate_music"):
		out.append(LOOP)
		if not track_model().is_empty():
			out.append(TRACK)
	return out


## The config's full-track music model ("lyria"), or "" when there's none.
func track_model() -> String:
	var models: Variant = _config.generate().get("music_models")
	if models is Array:
		for model: Variant in models:
			if model is Dictionary and model.get("id") is String and model.id != LOOP_MODEL:
				return model.id
	return ""


## Makes what's in the form.
func run() -> void:
	if kind == VARY:
		await run_variations()
		return
	await _run_with(kind, _prompt.text.strip_edges())


## Stops waiting for the job. It keeps running on the server and counts.
func cancel() -> void:
	if state != "working":
		return
	_run_id += 1
	if is_instance_valid(_generator):
		_generator.cancel()
	_ticker.stop()
	_error.text = CANCELLED_TEXT
	_error.visible = true
	_set_state("idle")
	_update_set_bar()


func rows() -> Array:
	var out := []
	for child in _list.get_children():
		if child is ResultRow and not child.is_queued_for_deletion():
			out.append(child)
	return out


func selected_row() -> ResultRow:
	return _selected if is_instance_valid(_selected) else null


func kind_buttons() -> Dictionary:
	return _kind_buttons


func make_button() -> Button:
	return _vary_make if kind == VARY else _make


func prompt_text() -> String:
	return _prompt.text


func note_text() -> String:
	return _note.text if _note.visible else ""


func status_text() -> String:
	return _status.text if _status_row.visible else ""


func error_text() -> String:
	return _error.text if _error.visible else ""


func focus_prompt() -> void:
	if kind != VARY and _prompt.is_visible_in_tree():
		_prompt.grab_focus.call_deferred()


## Shows the kinds the config offers, and marks a full track for guests.
func refresh() -> void:
	var kinds := available_kinds()
	for key: String in _kind_buttons:
		_kind_buttons[key].visible = kinds.has(key)
	if _kind_buttons.has(TRACK):
		_kind_buttons[TRACK].tooltip_text = "A full track made with AI. Needs a free account." if not _settings.is_signed_in() else "A full track made with AI."
	var options: Dictionary = _config.generate()
	var sound: Variant = options.get("sound")
	var durations: Variant = sound.get("durations") if sound is Dictionary else null
	if not (durations is Array and not durations.is_empty()):
		durations = DEFAULT_DURATIONS
	var keep: Variant = _duration.get_selected_metadata() if _duration.item_count > 0 else 1.0
	_duration.clear()
	for seconds: Variant in durations:
		if seconds is int or seconds is float:
			_duration.add_item("%s s" % str(snappedf(float(seconds), 0.1)).trim_suffix(".0"))
			_duration.set_item_metadata(_duration.item_count - 1, float(seconds))
	for i in _duration.item_count:
		if is_equal_approx(float(_duration.get_item_metadata(i)), float(keep)):
			_duration.select(i)
	if kind != VARY and not kinds.has(kind) and not kinds.is_empty():
		set_kind(kinds[0])
	_update_make_button()
	_update_set_bar()


## How many takes a sound effect gets (the config's most, 3 by default).
func takes_count() -> int:
	var sound: Variant = _config.generate().get("sound")
	var most: Variant = sound.get("max_takes") if sound is Dictionary else null
	return clampi(int(most), 1, 10) if most is int or most is float else DEFAULT_TAKES


# --- running -----------------------------------------------------------------

func _run_with(what_kind: String, text: String) -> void:
	if text.is_empty() or state == "working" or not available_kinds().has(what_kind):
		return
	if not is_instance_valid(_generator):
		return
	if _generator.is_busy():
		_show_error(BUSY_TEXT)
		return
	if what_kind != kind:
		set_kind(what_kind)
	_prompt.text = text
	var retry := _run_with.bind(what_kind, text)
	var what := "We start making \"%s\"" % text
	var id := "make:%s:%s" % [what_kind, text]
	if what_kind == TRACK and not _settings.is_signed_in():
		_show_error(TRACK_SIGN_IN)
		needs_sign_in.emit(retry, what, id, TRACK_SIGN_IN)
		return
	if not _settings.is_signed_in() and not _config.feature("guest"):
		_show_error(Takes.SIGN_IN_TEXT)
		needs_sign_in.emit(retry, what, id, Takes.SIGN_IN_TEXT)
		return
	_run_id += 1
	var run_id := _run_id
	_start()
	var result: Dictionary
	match what_kind:
		SOUND:
			result = await _generator.generate_sound(text, float(_duration.get_selected_metadata()), takes_count())
		LOOP:
			result = await _generator.generate_music(text, LOOP_MODEL)
		TRACK:
			result = await _generator.generate_music(text, track_model())
	if run_id != _run_id or result.get("error_code") == "cancelled":
		return
	_ticker.stop()
	_finish(result, retry, what, id)


func _run_vary(from: Dictionary, takes: int, spread: String) -> void:
	if state == "working" or not is_instance_valid(_generator) or not _config.feature("vary"):
		return
	if _generator.is_busy():
		_show_error(BUSY_TEXT)
		return
	if kind != VARY or source != from:
		open_variations(from)
	var title := String(from.get("title", "this sound"))
	var retry := func() -> void:
		open_variations(from)
		await _run_vary(from, takes, spread)
	var what := "We start making variations of \"%s\"" % title
	var id := "make:vary:%s" % String(from.get("id", ""))
	if not _settings.is_signed_in():
		_show_error(VARY_SIGN_IN)
		needs_sign_in.emit(retry, what, id, VARY_SIGN_IN)
		return
	_run_id += 1
	var run_id := _run_id
	_set = {}
	_start()
	var result: Dictionary = await _generator.make_variations(from, takes, spread)
	if run_id != _run_id or result.get("error_code") == "cancelled":
		return
	_ticker.stop()
	if result.ok:
		_set = result.get("set", {})
	_finish(result, retry, what, id)


func _finish(result: Dictionary, retry: Callable, what: String, id: String) -> void:
	if result.ok:
		for sound: Dictionary in result.sounds:
			_add_row(sound)
		if not rows().is_empty():
			_select(rows()[0], false)
		# "Already generating": these are the takes of the job that was running.
		_note.text = PICKED_UP_TEXT
		_note.visible = result.get("picked_up") == true
		_set_state("done")
		_update_set_bar()
		return
	_show_error(String(result.get("error", "")))
	_set_state("error")
	_update_set_bar()
	# Only a refused start: a poll's refusal isn't fixed by starting again.
	if result.error_code in ["guest_limit", "key_required", "missing_key"] and result.get("stage") == "post":
		needs_sign_in.emit(retry, what, id, String(result.get("error", "")))


func _start() -> void:
	_preview.stop()
	_clear_rows()
	_error.visible = false
	_note.visible = false
	_update_set_bar()
	_started_ms = Time.get_ticks_msec()
	_set_state("working")
	_status.text = _progress_text()
	if is_inside_tree():
		_ticker.start()


func _show_error(text: String) -> void:
	_error.text = text if not text.is_empty() else "Something went wrong. Try again."
	_error.visible = true


func _on_progress(_kind: String, _status_name: String) -> void:
	if state == "working":
		_status.text = _progress_text()


func _progress_text() -> String:
	var elapsed := (Time.get_ticks_msec() - _started_ms) / 1000
	var clock := "%d:%02d" % [elapsed / 60, elapsed % 60]
	match kind:
		LOOP:
			return "Making your loop, about a minute. %s" % clock
		TRACK:
			return "Making your track, 1 to 2 minutes. %s" % clock
		VARY:
			return "Making %d variations… %s" % [int(_vary_takes.get_selected_metadata()), clock]
	return "Making %d takes… %s" % [takes_count(), clock]


## The hint shows on the takes' side of a wide shape while it's empty.
func _update_empty_hint() -> void:
	if _empty_hint == null:
		return
	_empty_hint.visible = _shape != ResultRow.COLUMN and state == "idle" and _list.get_child_count() == 0


func empty_hint_visible() -> bool:
	return _empty_hint != null and _empty_hint.visible


func _set_state(new_state: String) -> void:
	var changed := new_state != state
	state = new_state
	_status_row.visible = state == "working"
	_update_make_button()
	_update_empty_hint()
	if changed:
		state_changed.emit(state)


func _update_make_button() -> void:
	match kind:
		LOOP:
			_make.text = "Make the loop"
		TRACK:
			_make.text = "Make the track" if _settings.is_signed_in() else "Sign in to make it"
		_:
			var count := takes_count()
			_make.text = "Make %d %s" % [count, "take" if count == 1 else "takes"]
	_make.disabled = state == "working" or _prompt.text.strip_edges().is_empty() or not is_instance_valid(_generator)
	for key: String in _kind_buttons:
		_kind_buttons[key].disabled = state == "working"
	if _vary_make != null:
		var count := int(_vary_takes.get_selected_metadata()) if _vary_takes.item_count > 0 else Generator.VARIATION_TAKES
		_vary_make.text = "Make %d variations" % count
		_vary_make.disabled = state == "working" or source.is_empty() or not is_instance_valid(_generator)


func _placeholder() -> String:
	match kind:
		LOOP:
			return "Describe the loop, like \"calm forest, light flute\""
		TRACK:
			return "Describe the track, like \"boss fight, fast drums\""
	return "Describe the sound, like \"slime squish\""


# --- takes -------------------------------------------------------------------

func _add_row(sound: Dictionary) -> void:
	var row := ResultRow.new(sound, _row_actions)
	# A variation's own buttons are in its ⋯: the set has the main button.
	row.menu_only = kind == VARY
	row.even_buttons = even_buttons
	row.set_shape(_row_shape(), primary_ids)
	row.play_pressed.connect(func(result: Dictionary) -> void: _preview.toggle(result, self))
	row.clicked.connect(func(clicked: Control) -> void: _select(clicked, true))
	row.attach_progress(_preview)
	row.set_state(_preview.state_of(String(sound.get("id", ""))))
	_list.add_child(row)
	_update_empty_hint()


func _select(row: Control, by_user: bool) -> void:
	if not row is ResultRow:
		return
	if is_instance_valid(_selected) and _selected != row:
		_selected.set_selected(false)
	_selected = row
	_selected.set_selected(true)
	row_selected.emit(row, by_user)


func _clear_rows() -> void:
	for child in _list.get_children():
		_list.remove_child(child)
		child.queue_free()
	_selected = null
	_update_empty_hint()


func _on_preview_state(sound_id: String, preview_state: String) -> void:
	for row: ResultRow in rows():
		if Preview.id_of(row.sound) == sound_id:
			row.set_state(preview_state)
	_update_source_icon()


# --- the set -------------------------------------------------------------------

## The set's button: its main action (Use set on <node>, else Add set), the
## other in ⋯. Labels and busy states come from row_actions, as on a row.
func _update_set_bar() -> void:
	if _set_bar == null:
		return
	var actions: Array[Dictionary] = []
	if kind == VARY and not _set.is_empty() and state != "working":
		actions = _row_actions.for_sound(_set).filter(func(action: Dictionary) -> bool: return action.id in ["use_set_on", "add_set"])
	_set_bar.visible = not actions.is_empty()
	_sync_primaries()
	if actions.is_empty():
		return
	# Use set on <node> when a player is selected, else Add set.
	actions.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.id == "use_set_on" and b.id != "use_set_on")
	var main: Dictionary = actions[0]
	_set_button.text = main.label
	_set_button.tooltip_text = main.tooltip
	_set_button.disabled = main.disabled
	_set_button.set_meta("action_id", main.id)
	var popup := _set_more.get_popup()
	popup.clear()
	for i in range(1, actions.size()):
		popup.add_item(actions[i].label, i)
		popup.set_item_metadata(popup.item_count - 1, actions[i].id)
		popup.set_item_disabled(popup.item_count - 1, actions[i].disabled)
	_set_more.visible = popup.item_count > 0


## One primary button per state: Make variations until the set is there,
## then the set's button.
func _sync_primaries() -> void:
	if _make == null or not is_inside_tree():
		return
	PrimaryButton.apply(_make)
	PrimaryButton.apply(_set_button)
	if _set_bar != null and _set_bar.visible:
		PrimaryButton.clear(_vary_make)
	else:
		PrimaryButton.apply(_vary_make)


func _update_source_icon() -> void:
	if _source_play == null or not _source_play.is_inside_tree():
		return
	var id := Preview.id_of(source) if not source.is_empty() else ""
	var active := not id.is_empty() and _preview.state_of(id) in ["loading", "playing"]
	var icon_name := "Stop" if active else "Play"
	if _source_play.has_theme_icon(icon_name, "EditorIcons"):
		_source_play.icon = _source_play.get_theme_icon(icon_name, "EditorIcons")
		_source_play.text = ""
	else:
		_source_play.text = "■" if active else "▶"


## The form for the kind showing: the prompt for a sound, loop or track; the
## source and its choices for variations.
func _show_form() -> void:
	var vary := kind == VARY
	_kinds.visible = not vary
	_prompt.visible = not vary
	_hint.visible = not vary
	_options.visible = not vary
	_vary_box.visible = vary
	_update_set_bar()


static func _select_meta(option: OptionButton, value: Variant) -> void:
	for i in option.item_count:
		if option.get_item_metadata(i) == value:
			option.select(i)
			return


# --- building ----------------------------------------------------------------

func _build() -> void:
	# The form and the takes: stacked in a column, side by side when the
	# panel is wide (the bottom strip, the Sounds tab), like the search.
	_split = BoxContainer.new()
	_split.name = "Split"
	_split.vertical = true
	_split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_split.add_theme_constant_override("separation", roundi(8 * _scale))
	add_child(_split)
	_form = VBoxContainer.new()
	_form.name = "Form"
	_form.add_theme_constant_override("separation", roundi(6 * _scale))
	_split.add_child(_form)
	_kinds = HBoxContainer.new()
	_kinds.name = "Kinds"
	_kinds.add_theme_constant_override("separation", 0)
	var group := ButtonGroup.new()
	for entry: Array in [[SOUND, "Sound effect"], [LOOP, "Loop"], [TRACK, "Full track"]]:
		var button := Button.new()
		button.name = String(entry[0]).capitalize()
		button.text = entry[1]
		button.toggle_mode = true
		button.button_group = group
		button.focus_mode = Control.FOCUS_NONE
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var key: String = entry[0]
		button.pressed.connect(func() -> void: set_kind(key))
		_kinds.add_child(button)
		_kind_buttons[key] = button
	_form.add_child(_kinds)

	_prompt = TextEdit.new()
	_prompt.name = "Prompt"
	_prompt.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	_prompt.scroll_fit_content_height = false
	_prompt.custom_minimum_size = Vector2(0, 50 * _scale)
	_prompt.text_changed.connect(_update_make_button)
	_prompt.gui_input.connect(_on_prompt_input)
	_form.add_child(_prompt)
	_hint = _caption("Hint")
	_hint.text = make_hint()
	_form.add_child(_hint)
	_build_vary()

	_options = HBoxContainer.new()
	_options.name = "Options"
	_options.add_theme_constant_override("separation", roundi(6 * _scale))
	_duration = OptionButton.new()
	_duration.name = "Duration"
	_duration.tooltip_text = "Length"
	_duration.focus_mode = Control.FOCUS_NONE
	_options.add_child(_duration)
	_make = Button.new()
	_make.name = "MakeButton"
	_make.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_make.clip_text = true
	_make.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_make.pressed.connect(run)
	_options.add_child(_make)
	_form.add_child(_options)

	_note = _caption("Note")
	_note.text = NOTHING_MATCHED
	_note.visible = false
	_form.add_child(_note)

	_status_row = HBoxContainer.new()
	_status_row.name = "Working"
	_status_row.visible = false
	_status = _caption("Status")
	_status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_status_row.add_child(_status)
	_cancel = Button.new()
	_cancel.name = "Cancel"
	_cancel.text = "Cancel"
	_cancel.flat = true
	_cancel.pressed.connect(cancel)
	_status_row.add_child(_cancel)
	_form.add_child(_status_row)

	_error = Label.new()
	_error.name = "Error"
	_error.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_error.visible = false
	_form.add_child(_error)

	_set_bar = HBoxContainer.new()
	_set_bar.name = "Set"
	_set_bar.visible = false
	_set_bar.add_theme_constant_override("separation", roundi(4 * _scale))
	_set_button = Button.new()
	_set_button.name = "SetButton"
	_set_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_set_button.clip_text = true
	_set_button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_set_button.focus_mode = Control.FOCUS_NONE
	_set_button.pressed.connect(func() -> void:
		if _set_button.has_meta("action_id") and not _set.is_empty():
			_row_actions.press(String(_set_button.get_meta("action_id")), _set, _set_button))
	_set_bar.add_child(_set_button)
	_set_more = MenuButton.new()
	_set_more.name = "SetMore"
	_set_more.text = "⋯"
	_set_more.flat = true
	_set_more.focus_mode = Control.FOCUS_NONE
	_set_more.tooltip_text = "More options"
	_set_more.get_popup().id_pressed.connect(func(item_id: int) -> void:
		var popup := _set_more.get_popup()
		var index := popup.get_item_index(item_id)
		if index >= 0 and not _set.is_empty():
			_row_actions.press(String(popup.get_item_metadata(index)), _set, _set_button))
	_set_bar.add_child(_set_more)
	_form.add_child(_set_bar)

	var scroll := ScrollContainer.new()
	scroll.name = "Takes"
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	var content := VBoxContainer.new()
	content.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list = VBoxContainer.new()
	_list.name = "List"
	_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list.add_theme_constant_override("separation", 2)
	content.add_child(_list)
	scroll.add_child(content)
	# Wide shapes: the takes' side says what will be there before the first Make.
	var takes_side := Control.new()
	takes_side.name = "TakesSide"
	takes_side.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	takes_side.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	takes_side.add_child(scroll)
	_empty_hint = _caption("EmptyHint")
	_empty_hint.text = TAKES_HINT
	_empty_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty_hint.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_empty_hint.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_empty_hint.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_empty_hint.visible = false
	takes_side.add_child(_empty_hint)
	_split.add_child(takes_side)

	_ticker = Timer.new()
	_ticker.wait_time = 1.0
	_ticker.timeout.connect(func() -> void:
		if state == "working":
			_status.text = _progress_text())
	add_child(_ticker)
	set_kind(SOUND)


## Variations' form: the sound they start from (▶, its name, ✕ back), how
## many takes and how different, and Make.
func _build_vary() -> void:
	_vary_box = VBoxContainer.new()
	_vary_box.name = "Variations"
	_vary_box.visible = false
	_vary_box.add_theme_constant_override("separation", roundi(6 * _scale))
	var heading := _caption("VaryHeading")
	heading.text = "Variations of"
	heading.autowrap_mode = TextServer.AUTOWRAP_OFF
	_vary_box.add_child(heading)
	var line := HBoxContainer.new()
	line.name = "Source"
	line.add_theme_constant_override("separation", roundi(4 * _scale))
	_source_play = Button.new()
	_source_play.name = "Play"
	_source_play.flat = true
	_source_play.focus_mode = Control.FOCUS_NONE
	_source_play.tooltip_text = "Play the original"
	_source_play.custom_minimum_size = Vector2(26, 26) * _scale
	_source_play.text = "▶"
	_source_play.pressed.connect(func() -> void:
		if not source.is_empty():
			_preview.toggle(source, self))
	_source_play.theme_changed.connect(_update_source_icon)
	line.add_child(_source_play)
	_source_label = Label.new()
	_source_label.name = "Title"
	_source_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_source_label.clip_text = true
	_source_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_source_label.mouse_filter = Control.MOUSE_FILTER_PASS
	line.add_child(_source_label)
	var close := Button.new()
	close.name = "Close"
	close.flat = true
	close.focus_mode = Control.FOCUS_NONE
	close.text = "✕"
	close.tooltip_text = "Back to Make with AI"
	close.pressed.connect(close_variations)
	close.theme_changed.connect(func() -> void:
		if close.has_theme_icon("Close", "EditorIcons"):
			close.icon = close.get_theme_icon("Close", "EditorIcons")
			close.text = "")
	line.add_child(close)
	_vary_box.add_child(line)

	var choices := HBoxContainer.new()
	choices.name = "Choices"
	choices.add_theme_constant_override("separation", roundi(6 * _scale))
	_vary_takes = OptionButton.new()
	_vary_takes.name = "Takes"
	_vary_takes.tooltip_text = "How many takes"
	_vary_takes.focus_mode = Control.FOCUS_NONE
	_vary_takes.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	# Narrow docks share the row: the labels trim, the row never pushes wider.
	_vary_takes.fit_to_longest_item = false
	_vary_takes.clip_text = true
	for count: int in Generator.VARIATION_TAKE_CHOICES:
		_vary_takes.add_item("%d takes" % count)
		_vary_takes.set_item_metadata(_vary_takes.item_count - 1, count)
	_select_meta(_vary_takes, Generator.VARIATION_TAKES)
	_vary_takes.item_selected.connect(func(_index: int) -> void: _update_make_button())
	choices.add_child(_vary_takes)
	_vary_spread = OptionButton.new()
	_vary_spread.name = "Spread"
	_vary_spread.tooltip_text = "How different from the original:\nSubtle stays close, Bold goes further."
	_vary_spread.focus_mode = Control.FOCUS_NONE
	_vary_spread.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	# Narrow docks share the row: the labels trim, the row never pushes wider.
	_vary_spread.fit_to_longest_item = false
	_vary_spread.clip_text = true
	for spread: String in Generator.SPREADS:
		_vary_spread.add_item(SPREAD_LABELS[spread])
		_vary_spread.set_item_metadata(_vary_spread.item_count - 1, spread)
	_select_meta(_vary_spread, Generator.DEFAULT_SPREAD)
	choices.add_child(_vary_spread)
	_vary_box.add_child(choices)

	_vary_make = Button.new()
	_vary_make.name = "VaryMakeButton"
	_vary_make.clip_text = true
	_vary_make.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_vary_make.pressed.connect(run_variations)
	_vary_box.add_child(_vary_make)
	_form.add_child(_vary_box)


## "Ctrl+Enter to make" ("Cmd+Enter" on a Mac), under the prompt.
static func make_hint() -> String:
	return "%s+Enter to make" % ("Cmd" if OS.get_name() == "macOS" else "Ctrl")


## Ctrl+Enter (Cmd+Enter on a Mac) makes it, once per press. A plain Enter
## does nothing, so a stray one never spends a make; Shift+Enter is a new line.
func _on_prompt_input(event: InputEvent) -> void:
	if not (event is InputEventKey and event.pressed and event.keycode in [KEY_ENTER, KEY_KP_ENTER]):
		return
	if event.shift_pressed or event.alt_pressed:
		return
	_prompt.accept_event()
	if event.is_command_or_control_pressed() and not event.echo:
		run()


func _caption(node_name: String) -> Label:
	var label := Label.new()
	label.name = node_name
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.set_meta("secondary", true)
	return label


func _notification(what: int) -> void:
	if what == NOTIFICATION_READY and _make != null:
		_sync_primaries()
	if what == NOTIFICATION_THEME_CHANGED:
		if _make != null:
			_sync_primaries.call_deferred()
		var font_color := get_theme_color("font_color", "Label")
		for label: Label in find_children("*", "Label", true, false):
			if label.has_meta("secondary"):
				label.add_theme_color_override("font_color", Color(font_color, 0.6))
		if has_theme_color("error_color", "Editor") and _error != null:
			_error.add_theme_color_override("font_color", get_theme_color("error_color", "Editor"))
