@tool
extends PanelContainer
## One search result: play/stop, title, type · length · pack · creator, an AI
## badge, and the buttons other parts of the plugin add through row_actions.
##
## Reads only the generic fields every result has, so a new type or field on
## the server needs no change here.
##
## Three shapes (set_shape, docs/godot-plugin-ux.md "One panel, three shapes"):
##   full     the Sounds tab: two lines, one main button and a ⋯ menu with
##            the rest (docs/godot-plugin-ux.md: one primary action)
##   column   a narrow dock: title and length on one line; the selected row
##            adds its meta line and one main button with a ⋯ menu beside it
##   strip    a wide, short panel: everything on one line, the main button
##            and ⋯ on the selected or hovered row

signal play_pressed(sound: Dictionary)
## The result has no preview (searched without a key) and "Sign in to listen"
## was pressed.
signal listen_sign_in_pressed(sound: Dictionary)
## The row itself was clicked (not one of its buttons). The view selects it,
## which shows its main button in the column and strip shapes.
signal clicked(row: Control)
## One of the ⋯ menu's own items (see `extra_items`) was picked.
signal extra_pressed(id: String, sound: Dictionary)

const Preview := preload("../preview.gd")
const RowActions := preload("row_actions.gd")
const PrimaryButton := preload("../primary_button.gd")
const ProgressLine := preload("progress_line.gd")

const FULL := "full"
const COLUMN := "column"
const STRIP := "strip"
## The AI badge's slot in the strip (times the editor scale): room for "Some AI".
const STRIP_BADGE_WIDTH := 72.0
## Menu item metadata prefix for `extra_items` entries.
const EXTRA := "extra:"
## The full shape's main button when the view names none: the first of these
## that shows, else the first action that shows.
## The full shape's main button width, enough for "Use set on JumpSound".
const FULL_BUTTON_WIDTH := 180.0
const FULL_PRIMARY_IDS := ["use_set_on", "use_on", "add_to_player", "add_set", "add"]

var sound: Dictionary
## The ⋯ menu's own items after the actions, as [[label, id], ...] for this
## sound (More like this, Show in FileSystem, Open on soundza.com). Set by
## the search view.
var extra_items := func(_sound: Dictionary) -> Array: return []
## The dock's Music tab: every row is music, so the column's meta line leaves
## the type out. Set before set_shape().
var hide_type := false
## No main button in any shape: every action is in ⋯ (a variation take, whose
## set has the main button). Set before set_shape().
var menu_only := false
## The Sounds tab: the full shape's main button has one width on every row,
## so the buttons and ⋯ line up. The dock's full shape stays narrow enough to
## drag back into a column, so it keeps each button's own width.
var even_buttons := false:
	set(value):
		if value != even_buttons:
			even_buttons = value
			_sync_primary()

var _row_actions: RowActions
var _row: HBoxContainer
## The row's line, then the progress line under it while it plays.
var _body: VBoxContainer
var _progress: ProgressLine
var _play: Button
var _sign_in_to_listen: Button
var _unavailable: Label
var _title_line: HBoxContainer
var _title: Label
var _duration: Label
var _badge_slot: HBoxContainer
var _meta: Label
var _badge: PanelContainer
var _badge_label: Label
var _actions: HBoxContainer
var _text: VBoxContainer
var _state := "stopped"
var _has_preview := false
var _hovered := false
var _shape := FULL
var _selected := false
## Action ids to try, in order, for the main button.
var _primary_ids: Array = []
var _primary_id := ""
var _primary: Button
var _primary_line: HBoxContainer
var _more: MenuButton
var _style := StyleBoxFlat.new()
var _scale := 1.0
## Changing our own stylebox sends THEME_CHANGED back to us; this stops the loop.
var _applying_theme := false


func _init(result: Dictionary, row_actions: RowActions) -> void:
	sound = result
	_row_actions = row_actions
	name = "Row"
	mouse_filter = Control.MOUSE_FILTER_PASS
	if Engine.is_editor_hint():
		_scale = EditorInterface.get_editor_scale()
	_style.set_corner_radius_all(roundi(4 * _scale))
	add_theme_stylebox_override("panel", _style)

	_body = VBoxContainer.new()
	_body.name = "Body"
	_body.add_theme_constant_override("separation", 0)
	_body.mouse_filter = Control.MOUSE_FILTER_PASS
	add_child(_body)
	_row = HBoxContainer.new()
	_row.name = "Line"
	_body.add_child(_row)

	_play = Button.new()
	_play.name = "Play"
	_play.flat = true
	_play.focus_mode = Control.FOCUS_NONE
	_play.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_play.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_play.tooltip_text = "Play"
	_play.pressed.connect(func() -> void:
		if _has_preview:
			play_pressed.emit(sound)
		else:
			# The column's dimmed ▶ for a guest (_sync_listen()).
			listen_sign_in_pressed.emit(sound))
	_row.add_child(_play)

	_text = VBoxContainer.new()
	_text.name = "Text"
	_text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_text.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_text.add_theme_constant_override("separation", 0)
	_row.add_child(_text)

	_title_line = HBoxContainer.new()
	_title_line.name = "TitleLine"
	_title_line.add_theme_constant_override("separation", roundi(6 * _scale))
	_text.add_child(_title_line)

	_title = Label.new()
	_title.name = "Title"
	var title: Variant = sound.get("title")
	_title.text = title if title is String and not title.is_empty() else "Untitled"
	_title.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_title.clip_text = true
	_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title_line.add_child(_title)

	_duration = Label.new()
	_duration.name = "Duration"
	_duration.text = format_duration(sound.get("duration"))
	_duration.visible = false
	_title_line.add_child(_duration)

	_meta = Label.new()
	_meta.name = "Meta"
	_meta.text = meta_line(sound)
	_meta.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_meta.clip_text = true
	_meta.resized.connect(_fit_meta)
	_text.add_child(_meta)

	_badge_label = Label.new()
	_badge_label.text = ai_badge(sound)
	_badge_label.tooltip_text = "Made with AI" if sound.get("ai_content") == "ai" else "Made partly with AI"
	_badge_label.mouse_filter = Control.MOUSE_FILTER_STOP
	_badge = PanelContainer.new()
	_badge.name = "AiBadge"
	_badge.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_badge.visible = false
	_badge.add_child(_badge_label)
	_row.add_child(_badge)
	# The strip's fixed-width slot for the badge (hidden in other shapes).
	_badge_slot = HBoxContainer.new()
	_badge_slot.name = "BadgeSlot"
	_badge_slot.alignment = BoxContainer.ALIGNMENT_END
	_badge_slot.visible = false
	_row.add_child(_badge_slot)

	_sign_in_to_listen = Button.new()
	_sign_in_to_listen.name = "SignInToListen"
	_sign_in_to_listen.text = "Sign in to listen"
	_sign_in_to_listen.flat = true
	_sign_in_to_listen.focus_mode = Control.FOCUS_NONE
	_sign_in_to_listen.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_sign_in_to_listen.tooltip_text = "Sign in for free to hear previews."
	_sign_in_to_listen.pressed.connect(func() -> void: listen_sign_in_pressed.emit(sound))
	_row.add_child(_sign_in_to_listen)

	_unavailable = Label.new()
	_unavailable.name = "Unavailable"
	_unavailable.text = "Preview not available"
	_unavailable.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_unavailable.visible = false
	_row.add_child(_unavailable)

	_has_preview = not Preview.preview_link(sound).is_empty()
	_play.disabled = not _has_preview
	_sign_in_to_listen.visible = not _has_preview

	_actions = HBoxContainer.new()
	_actions.name = "Actions"
	_actions.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_actions.add_theme_constant_override("separation", 6)
	_row.add_child(_actions)
	_build_primary()
	# Places ⋯ and the meta for the full shape; a view in another shape calls
	# set_shape() again. Without it ⋯ stayed in the dock's hidden main-button
	# line, so the Sounds tab had no ⋯.
	set_shape(FULL)
	sync_actions()
	_row_actions.changed.connect(sync_actions)
	gui_input.connect(_on_gui_input)

	mouse_entered.connect(func() -> void: _set_hovered(true))
	mouse_exited.connect(func() -> void: _set_hovered(false))


## What a row's details line says, in order, each with when it goes as
## the row narrows (`_fit_meta()`): 0 never (the length, and AI or Not AI,
## which is last), 1 the pack and creator, 2 the type, 3 Loop, 4 the takes.
## "Sound effect" isn't said: nearly every row is one. Not AI is a fact: the
## API leaves `ai_content` out on every sound that isn't AI.
##   full:   "0.2 s · 10 takes · RPG Sound Pack · Not AI"
##   column: "1:12 · Music · Loop · Not AI"
##   strip:  the same as full without the length (its own label there).
static func meta_parts(result: Dictionary, shape := FULL, hide_type := false) -> Array:
	var parts := []
	var duration := format_duration(result.get("duration"))
	if shape != STRIP and not duration.is_empty():
		parts.append([duration, 0])
	var kind := kind_label(result, hide_type)
	if not kind.is_empty():
		parts.append([kind, 2])
	if result.get("loop_seamless") == true:
		parts.append(["Loop", 3])
	var takes := takes_text(result)
	if not takes.is_empty():
		parts.append([takes, 4])
	if shape != COLUMN:
		var pack: Variant = result.get("pack")
		if pack is Dictionary and pack.get("name") is String:
			parts.append([pack.name, 1])
		var creator: Variant = result.get("creator")
		if shape == FULL and creator is Dictionary and creator.get("name") is String:
			parts.append(["by " + creator.name, 1])
	parts.append([ai_label(result), 0])
	return parts


static func meta_separator(shape: String) -> String:
	return "  ·  " if shape == FULL else " · "


static func _join(parts: Array, shape: String) -> String:
	return meta_separator(shape).join(PackedStringArray(parts.map(func(part: Array) -> String: return part[0])))


## The full shape's details line: "1.0 s · 6 takes · Household Foley Sounds · Not AI".
static func meta_line(result: Dictionary) -> String:
	return _join(meta_parts(result, FULL), FULL)


## The strip's details line (its length has its own label): "Loop · Pack · Not AI".
static func short_meta_line(result: Dictionary) -> String:
	return _join(meta_parts(result, STRIP), STRIP)


## A column row's second line: "0.2 s · 10 takes · Not AI", "1:12 · Music ·
## Loop · Not AI", "0.7 s · AI". On the Music tab (`hide_type`) no "Music".
static func column_meta_line(result: Dictionary, hide_type := false) -> String:
	return _join(meta_parts(result, COLUMN, hide_type), COLUMN)


## How many takes the sound comes in: itself and its variations, recorded
## and AI (search results carry the counts). 0 or 1: just the one.
static func takes_count(result: Dictionary) -> int:
	var variations: Variant = result.get("variations")
	if not variations is Dictionary:
		return 0
	var count := 1
	for kind in ["recorded", "ai"]:
		var n: Variant = variations.get(kind)
		if n is int or n is float:
			count += int(n)
	return count


## "6 takes" for a sound with variations, else "".
static func takes_text(result: Dictionary) -> String:
	var count := takes_count(result)
	return "%d takes" % count if count >= 2 else ""


## What a row says for its kind: "Take 2" for a numbered AI take (the title's
## own number is trimmed away in a narrow dock), else the type ("Sound
## effect"), or "" when `hide_type` (the dock's Music tab, where every row is
## music).
static func kind_label(result: Dictionary, hide_type := false) -> String:
	var generated: Variant = result.get("generated")
	if generated is Dictionary and (generated.get("take") is int or generated.get("take") is float):
		# "Jump 1" already numbers the take: "Take 1" under it only repeats it.
		if String(result.get("title", "")).ends_with(" %d" % int(generated.take)):
			return ""
		return "Take %d" % int(generated.take)
	var type: Variant = result.get("type")
	if hide_type or not (type is String and not type.is_empty()) or type == "sound_effect":
		return ""
	return humanize(type)


## "sound_effect" -> "Sound effect".
static func humanize(value: String) -> String:
	var words := value.replace("_", " ").strip_edges()
	return words.left(1).to_upper() + words.substr(1)


## 0.14 -> "0.1 s", 12.4 -> "12 s", 158.7 -> "2:39", null -> "".
static func format_duration(seconds: Variant) -> String:
	if not (seconds is float or seconds is int):
		return ""
	var value := float(seconds)
	if value < 10.0:
		return "%.1f s" % value
	if value < 60.0:
		return "%d s" % roundi(value)
	var total := roundi(value)
	return "%d:%02d" % [total / 60, total % 60]


## "AI", "Some AI", or "" for a sound not made with AI (ai_content is missing).
## A take made with AI here (it has `generated`): its AI label is quiet text
## at the end of its meta line, not a chip beside its buttons.
static func is_take(result: Dictionary) -> bool:
	return result.get("generated") is Dictionary


## "AI", "Some AI" or "Not AI": every row says which, last on its line.
static func ai_label(result: Dictionary) -> String:
	var badge := ai_badge(result)
	return badge if not badge.is_empty() else "Not AI"


static func ai_badge(result: Dictionary) -> String:
	match result.get("ai_content"):
		"ai":
			return "AI"
		"some_ai":
			return "Some AI"
	return ""


## "AI · 1.0 s · Sound effect": what fits on a narrow row. The AI label
## comes first so a narrow dock never trims it away.
static func compact_meta_line(result: Dictionary) -> String:
	return column_meta_line(result)


func set_state(state: String) -> void:
	_state = state
	_sync_listen()
	if _progress != null:
		_progress.sync()


## Adds the progress line under the row, which shows while it plays (the
## search view and Make with AI call it with their preview player).
func attach_progress(preview: Preview) -> void:
	if _progress == null:
		_progress = ProgressLine.new(preview, Preview.id_of(sound))
		_body.add_child(_progress)
		_progress.sync()


func progress_line() -> ProgressLine:
	return _progress


func state() -> String:
	return _state


func has_preview() -> bool:
	return _has_preview


## Where a row without a preview says so: the full and strip shapes have
## "Sign in to listen" and "Preview not available" on the line; the column
## keeps its ▶, dimmed, with that in its tooltip, and the ▶ signs in.
func _sync_listen() -> void:
	var column := _shape == COLUMN
	_sign_in_to_listen.visible = not _has_preview and not column
	_unavailable.visible = _state == "unavailable" and not column
	_play.disabled = (not _has_preview and not column) or (column and _state == "unavailable")
	_update_play_icon()


func play_button() -> Button:
	return _play


func sign_in_to_listen_button() -> Button:
	return _sign_in_to_listen


## "AI", "Some AI" or "": a tag in the full and strip shapes, the start of
## the meta line in a column.
func badge_text() -> String:
	return _badge_label.text


func meta_text() -> String:
	return _meta.text


func is_meta_visible() -> bool:
	return _meta.visible


func duration_text() -> String:
	return _duration.text if _duration.visible else ""


func action_buttons() -> Array[Button]:
	var out: Array[Button] = []
	for child in _actions.get_children():
		if child is Button and child.has_meta("action_id") and child.visible and not child.is_queued_for_deletion():
			out.append(child)
	return out


func is_unavailable_visible() -> bool:
	return _unavailable.visible


## Updates the row_actions buttons in place (see RowActions.sync_buttons).
## In the full shape only the main one shows; the rest are in ⋯.
func sync_actions() -> void:
	_row_actions.sync_buttons(_actions, sound)
	_sync_primary()
	_style_primary()


# --- shapes --------------------------------------------------------------------

## FULL, COLUMN or STRIP. `primary_ids`: action ids to try, in order, for the
## main button of the column and strip shapes (the first visible one wins).
func set_shape(shape: String, primary_ids: Array = []) -> void:
	_shape = shape
	_primary_ids = primary_ids
	var full := shape == FULL
	_meta.text = meta_line(sound) if full else short_meta_line(sound)
	_fit_meta.call_deferred()
	# In a column every row has two lines: the title and length, then
	# "AI · Sound effect" (pack and creator are in the tooltip). The AI label
	# goes first, so a narrow row trims the type before it, and the title
	# isn't cut short beside a tag.
	var column := shape == COLUMN
	if column:
		_meta.text = column_meta_line(sound, hide_type)
		_fit_meta()
	# The column has the length on its meta line, so the title gets the width.
	_duration.visible = not full and not column and not _duration.text.is_empty()
	tooltip_text = "" if full else "%s\n%s" % [_title.text, meta_line(sound)]
	_actions.visible = full
	# ⋯ follows the main button: at the end of the full row's buttons, or
	# beside the main button under a column row or at the end of a strip row.
	# A row with no main button (a take beside its set) keeps ⋯ on its title
	# line, so it doesn't grow a line of its own.
	if full:
		_move(_more, _actions, -1)
	elif menu_only:
		_move(_more, _title_line, -1)
	else:
		_move(_more, _primary_line, -1)

	# The AI badge sits by the length in the column and strip shapes.
	if full:
		_move(_badge, _row, _text.get_index() + 1)
		_move(_meta, _text, 1)
	else:
		_move(_badge, _title_line, _duration.get_index())
		if shape == STRIP:
			# One line: the meta goes after the length and takes what's left.
			# The AI badge goes last, so the length and meta start at the same
			# x on every row whether or not it has one.
			_move(_meta, _title_line, -1)
			_move(_badge_slot, _title_line, -1)
			_move(_badge, _badge_slot, 0)
		else:
			_move(_meta, _text, 1)
	_meta.size_flags_horizontal = Control.SIZE_EXPAND_FILL if shape == STRIP else Control.SIZE_FILL
	# The length and the AI badge are fixed-width slots in the strip (the badge
	# slot is there even when empty), so the length and meta line up on every
	# row that isn't showing its main button.
	_duration.custom_minimum_size.x = (44.0 * _scale) if shape == STRIP else 0.0
	_badge_slot.custom_minimum_size.x = STRIP_BADGE_WIDTH * _scale
	_badge_slot.visible = false
	# AI / Some AI / Not AI is quiet text at the end of the details line in
	# every shape, never a chip beside the buttons.
	_badge.visible = false
	_duration.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT if shape == STRIP else HORIZONTAL_ALIGNMENT_LEFT
	# Play stays level with the title when the selected row grows in a column.
	_play.size_flags_vertical = Control.SIZE_SHRINK_BEGIN if shape == COLUMN else Control.SIZE_SHRINK_CENTER
	# "Sign in to listen" and "Preview not available": on the line in the full
	# and strip shapes. A column has no room for another line: its ▶ stays,
	# dimmed, and says it in its tooltip (_update_play_icon()).
	var controls: Array[Control] = [_sign_in_to_listen, _unavailable]
	for i in controls.size():
		var after: Control = _badge if full else _text
		_move(controls[i], _row, after.get_index() + 1 + i)
	_sync_listen()
	# The main button: under the text in a column, at the end of the line in a strip.
	if shape == STRIP:
		_move(_primary_line, _row, -1)
		_primary.size_flags_horizontal = Control.SIZE_FILL
	else:
		_move(_primary_line, _text, -1)
		_primary.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_apply_sizes()
	_sync_primary()
	_update_row_style()


func shape() -> String:
	return _shape


## The column shape on or off (the strip and full shapes: set_shape).
func set_compact(on: bool, primary_ids: Array = []) -> void:
	set_shape(COLUMN if on else FULL, primary_ids)


func is_compact() -> bool:
	return _shape == COLUMN


## Selects the row (the column and strip shapes show its main button).
func set_selected(on: bool) -> void:
	_selected = on
	_sync_primary()
	_update_row_style()
	_style_title()
	_style_primary()


func is_selected() -> bool:
	return _selected


## The main button, and the action id it runs ("" for none).
func primary_button() -> Button:
	return _primary


func primary_action() -> String:
	return _primary_id


## The ⋯ menu next to the main button.
func more_button() -> MenuButton:
	return _more


## Opens the ⋯ menu under its button (the keyboard's menu key).
func open_more() -> void:
	if not _more.is_visible_in_tree():
		return
	_fill_more()
	var popup := _more.get_popup()
	popup.position = Vector2i(_more.get_screen_position() + Vector2(0, _more.size.y))
	popup.popup()


func _build_primary() -> void:
	_primary = Button.new()
	_primary.name = "Primary"
	_primary.focus_mode = Control.FOCUS_NONE
	_primary.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_primary.clip_text = true
	_primary.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_primary.visible = false
	_primary.pressed.connect(func() -> void:
		if not _primary_id.is_empty():
			_row_actions.press(_primary_id, sound, _primary))
	_primary_line = HBoxContainer.new()
	_primary_line.name = "PrimaryLine"
	_primary_line.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_primary_line.add_theme_constant_override("separation", roundi(4 * _scale))
	_primary_line.add_child(_primary)
	_text.add_child(_primary_line)

	_more = MenuButton.new()
	_more.name = "More"
	_more.text = "⋯"
	_more.flat = true
	_more.focus_mode = Control.FOCUS_NONE
	_more.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_more.tooltip_text = "More options"
	_more.visible = false
	_more.about_to_popup.connect(_fill_more)
	_more.get_popup().id_pressed.connect(func(index: int) -> void:
		var id := String(_more.get_popup().get_item_metadata(index))
		if id.begins_with(EXTRA):
			extra_pressed.emit(id.trim_prefix(EXTRA), sound)
		else:
			# ⋯ itself stands in for the button: it's in the row, so the
			# action finds its view (the 4.3 line, the folder question).
			_row_actions.press(id, sound, _more))
	_primary_line.add_child(_more)


func _sync_primary() -> void:
	if _primary == null:
		return
	if _shape == FULL:
		_sync_full()
		return
	_primary_id = ""
	var visible_actions: Array[Dictionary] = _row_actions.for_sound(sound)
	for id: Variant in ([] if menu_only else _primary_ids):
		for action: Dictionary in visible_actions:
			if action.id == id:
				_primary_id = id
				_primary.text = action.label
				_primary.tooltip_text = action.tooltip
				_primary.disabled = action.disabled
				break
		if not _primary_id.is_empty():
			break
	# An action run from ⋯ shows its "Adding…" on the main button while it works.
	if not _primary_id.is_empty():
		for action: Dictionary in visible_actions:
			if action.id != _primary_id and String(action.label).contains("…"):
				_primary.text = action.label
				_primary.disabled = true
				break
	var shown := _selected or (_shape == STRIP and _hovered)
	_primary.visible = shown and not _primary_id.is_empty()
	var has_more: bool = visible_actions.size() > (1 if not _primary_id.is_empty() else 0) or not extra_items.call(sound).is_empty()
	_more.visible = (shown or menu_only) and has_more
	_primary_line.visible = _primary.visible or (_more.visible and _more.get_parent() == _primary_line)
	_meta.visible = true


## The full shape: the main action's own button, the others hidden (they're
## in ⋯), and ⋯ when it has anything the button doesn't.
func _sync_full() -> void:
	_primary.visible = false
	_primary_line.visible = false
	_meta.visible = true
	var visible_actions: Array[Dictionary] = _row_actions.for_sound(sound)
	_primary_id = ""
	for id: Variant in (_primary_ids if not _primary_ids.is_empty() else FULL_PRIMARY_IDS):
		if visible_actions.any(func(action: Dictionary) -> bool: return action.id == id):
			_primary_id = id
			break
	if _primary_id.is_empty() and not visible_actions.is_empty():
		_primary_id = visible_actions[0].id
	if menu_only:
		_primary_id = ""
	# An action run from ⋯ shows its "Adding…" in the main button's place
	# while it works.
	var shown_id := _primary_id
	for action: Dictionary in visible_actions:
		if not menu_only and action.id != _primary_id and String(action.label).contains("…"):
			shown_id = action.id
			break
	for child in _actions.get_children():
		if child is Button and child.has_meta("action_id"):
			child.visible = child.get_meta("action_id") == shown_id
			# One width for every row's main button ("Replace", "Use set on
			# JumpSound"), so the buttons and ⋯ line up down the list; a long
			# node name trims, and the tooltip has it whole.
			child.custom_minimum_size.x = FULL_BUTTON_WIDTH * _scale if even_buttons else 0.0
			child.clip_text = even_buttons
			child.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_more.visible = visible_actions.size() > (0 if menu_only else 1) or not extra_items.call(sound).is_empty()


## The ⋯ menu: every visible action but the main button's, then the view's
## own items. "Add" reads "Add to project only" when it isn't the main button.
func _fill_more() -> void:
	var popup := _more.get_popup()
	popup.clear()
	var main_shown := _primary.visible if _shape != FULL else _primary_id != ""
	for action: Dictionary in _row_actions.for_sound(sound):
		if main_shown and action.id == _primary_id:
			continue
		var label: String = action.label
		if action.id == "add" and _primary_id != "add" and label == "Add":
			label = "Add to project only"
		popup.add_item(label)
		var index := popup.item_count - 1
		popup.set_item_metadata(index, action.id)
		popup.set_item_id(index, index)
		popup.set_item_disabled(index, action.disabled)
		popup.set_item_tooltip(index, action.tooltip)
	var extras: Array = extra_items.call(sound)
	if not extras.is_empty() and popup.item_count > 0:
		popup.add_separator()
	for item: Array in extras:
		popup.add_item(String(item[0]))
		var index := popup.item_count - 1
		popup.set_item_metadata(index, EXTRA + String(item[1]))
		popup.set_item_id(index, index)


## Fixed sizes follow the editor scale. The strip's rows are short, so six
## fit in a 220 px bottom panel.
func _apply_sizes() -> void:
	var tight := _shape == STRIP
	var play := (22.0 if tight else 26.0 if _shape == COLUMN else 32.0) * _scale
	_play.custom_minimum_size = Vector2(play, play)
	_style.content_margin_left = (4 if _shape != FULL else 6) * _scale
	_style.content_margin_right = (4 if _shape != FULL else 8) * _scale
	_style.content_margin_top = (0 if tight else 2 if _shape == COLUMN else 5) * _scale
	_style.content_margin_bottom = _style.content_margin_top
	_row.add_theme_constant_override("separation", roundi((6 if _shape != FULL else 10) * _scale))
	_primary.custom_minimum_size.x = (150.0 if tight else 0.0) * _scale
	# The title and meta drop the theme's label padding, so their text starts
	# where the main button under them does (one left edge in a column).
	for label: Label in [_title, _meta]:
		if _shape == COLUMN:
			label.add_theme_stylebox_override("normal", StyleBoxEmpty.new())
		else:
			label.remove_theme_stylebox_override("normal")
	# The main button's padding is set by PrimaryButton (_style_primary).
	for button: Button in [_play, _more, _sign_in_to_listen]:
		_tighten(button, tight)
	_style_primary()
	_style_title()
	_style_badge()
	# One text line, without the editor's extra line spacing.
	for label: Label in [_title, _meta, _duration]:
		if tight:
			label.add_theme_constant_override("line_spacing", 0)
		else:
			label.remove_theme_constant_override("line_spacing")


## In a column too narrow for the whole meta line, the type trims first
## ("0.4 s · Sound eff… · 6 takes"), then goes ("0.4 s · 6 takes"): the
## takes count is what says there's a set.
func _fit_meta() -> void:
	var parts := meta_parts(sound, _shape, hide_type)
	var whole := _join(parts, _shape)
	var font := _meta.get_theme_font("font")
	var room := _meta.size.x
	if font == null or room <= 0.0 or not _meta.is_visible_in_tree():
		_meta.text = whole
		return
	var font_size := _meta.get_theme_font_size("font_size")
	var fits := func(text: String) -> bool:
		return font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x <= room
	if fits.call(whole):
		_meta.text = whole
		return
	# Drop the pack and creator, then the type (trimmed first: "Ambie…"),
	# then Loop, then the takes. The length and AI / Not AI always stay.
	for rank in [1, 2, 3, 4]:
		for i in range(parts.size() - 1, -1, -1):
			if parts[i][1] != rank:
				continue
			if rank == 2:
				var word: String = parts[i][0]
				for keep in range(word.length() - 1, 2, -1):
					parts[i] = [word.left(keep).strip_edges() + "…", 2]
					if fits.call(_join(parts, _shape)):
						_meta.text = _join(parts, _shape)
						return
			parts.remove_at(i)
			if fits.call(_join(parts, _shape)):
				_meta.text = _join(parts, _shape)
				return
	_meta.text = _join(parts, _shape)


## The strip's rows are one text line tall: its buttons lose their top and
## bottom padding (the theme's own styles, with less margin).
func _tighten(button: Button, on: bool) -> void:
	for state_name in ["normal", "hover", "pressed", "disabled", "hover_pressed"]:
		if not on:
			button.remove_theme_stylebox_override(state_name)
			continue
		button.remove_theme_stylebox_override(state_name)
		var base := button.get_theme_stylebox(state_name)
		var tight: StyleBox = base.duplicate() if base != null else StyleBoxEmpty.new()
		tight.content_margin_top = 0
		tight.content_margin_bottom = 0
		button.add_theme_stylebox_override(state_name, tight)


static func _move(node: Node, parent: Node, index: int) -> void:
	if node.get_parent() != parent:
		node.get_parent().remove_child(node)
		parent.add_child(node)
	parent.move_child(node, index if index >= 0 else parent.get_child_count() - 1)


func _on_gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		clicked.emit(self)
	elif event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_RIGHT:
		# Right-click: the ⋯ menu, in every shape (selecting the row first
		# shows ⋯ in the dock's shapes).
		clicked.emit(self)
		open_more.call_deferred()
		accept_event()


func _notification(what: int) -> void:
	if what == NOTIFICATION_READY:
		_style_primary()
	if what == NOTIFICATION_THEME_CHANGED and not _applying_theme:
		_applying_theme = true
		_apply_theme()
		_applying_theme = false


## Titles are regular weight in the dock's shapes; the selected row's is bold.
## The full shape (the Sounds tab) keeps bold titles.
func _style_title() -> void:
	if not is_inside_tree():
		return
	if (_shape == FULL or _selected) and has_theme_font("bold", "EditorFonts"):
		_title.add_theme_font_override("font", get_theme_font("bold", "EditorFonts"))
	else:
		_title.remove_theme_font_override("font")


## The main button is the accent button: the one under a column row or at the
## end of a strip row. In the full shape (the Sounds tab), where every row
## shows its button, only the hovered or selected row's is the accent; the
## rest are the theme's plain button, so a list isn't a wall of accent
## buttons.
func _style_primary() -> void:
	if not is_inside_tree():
		return
	PrimaryButton.apply(_primary, _shape == STRIP)
	var first := true
	var accent := _shape != FULL or _selected or _hovered
	for child in _actions.get_children():
		if child is Button and child.has_meta("action_id"):
			if first and child.visible and accent:
				PrimaryButton.apply(child)
				first = false
			else:
				PrimaryButton.clear(child)


## The AI badge: a filled pill in the full shape, a small outlined tag in the
## dock's shapes, so it doesn't crowd the title.
func _style_badge() -> void:
	if not is_inside_tree():
		return
	var accent := _accent()
	var small_tag := _shape != FULL
	var badge_style := StyleBoxFlat.new()
	badge_style.bg_color = Color(accent, 0.0 if small_tag else 0.18)
	if small_tag:
		badge_style.set_border_width_all(maxi(1, roundi(_scale)))
		badge_style.border_color = Color(accent, 0.7)
	badge_style.set_corner_radius_all(roundi(3 * _scale))
	badge_style.content_margin_left = (3 if small_tag else 6) * _scale
	badge_style.content_margin_right = badge_style.content_margin_left
	badge_style.content_margin_top = (0 if small_tag else 1) * _scale
	badge_style.content_margin_bottom = badge_style.content_margin_top
	_badge.add_theme_stylebox_override("panel", badge_style)
	_badge_label.add_theme_color_override("font_color", accent)
	if has_theme_font_size("font_size", "Label"):
		var base_size := get_theme_font_size("font_size", "Label")
		_badge_label.add_theme_font_size_override("font_size", maxi(8, base_size - (4 if small_tag else 2)))


func _apply_theme() -> void:
	_style_title()
	var font_color := get_theme_color("font_color", "Label")
	_meta.add_theme_color_override("font_color", Color(font_color, 0.6))
	_duration.add_theme_color_override("font_color", Color(font_color, 0.6))
	_style_badge()
	if has_theme_font_size("font_size", "Label"):
		var small := maxi(8, get_theme_font_size("font_size", "Label") - 2)
		_duration.add_theme_font_size_override("font_size", small)
	_sign_in_to_listen.add_theme_color_override("font_color", Color(font_color, 0.6))
	_unavailable.add_theme_color_override("font_color", Color(font_color, 0.6))
	_update_row_style()
	_update_play_icon()
	if _shape == STRIP:
		for button: Button in [_play, _more, _sign_in_to_listen]:
			_tighten(button, true)
	_style_primary()


func _accent() -> Color:
	if has_theme_color("accent_color", "Editor"):
		return get_theme_color("accent_color", "Editor")
	return Color(0.44, 0.73, 0.98)


func _set_hovered(hovered: bool) -> void:
	_hovered = hovered
	if _shape == STRIP:
		_sync_primary()
	_update_row_style()
	if _shape == FULL:
		_style_primary()


func _update_row_style() -> void:
	var font_color := get_theme_color("font_color", "Label")
	var bg := Color(font_color, 0.07 if _hovered or _state in ["loading", "playing"] else 0.0)
	if _selected:
		bg = Color(_accent(), 0.16)
	if _style.bg_color != bg:
		_style.bg_color = bg


func _update_play_icon() -> void:
	if _play == null:
		return
	var active := _state in ["loading", "playing"]
	var icon_name := "Stop" if active else "Play"
	var column := _shape == COLUMN
	_play.modulate.a = 0.4 if column and (not _has_preview or _state == "unavailable") else 1.0
	if _play.disabled and not column:
		# No preview: the button keeps its place so titles line up, and
		# "Sign in to listen" says why.
		_play.icon = null
		_play.text = ""
	elif has_theme_icon(icon_name, "EditorIcons"):
		_play.icon = get_theme_icon(icon_name, "EditorIcons")
		_play.text = ""
	else:
		_play.icon = null
		_play.text = "■" if active else "▶"
	_play.tooltip_text = "Stop" if active else ("Play" if not _play.disabled else "")
	if not _has_preview:
		_play.tooltip_text = "Sign in to listen" if column else ""
	if _state == "unavailable" and column:
		_play.tooltip_text = "Preview not available"
	if _state == "error":
		_play.tooltip_text = "Couldn't load the preview. Try again."
	_update_row_style()
