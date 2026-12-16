@tool
extends VBoxContainer
## The Credits view: every Soundza sound in the project, who made it, which
## were made with AI, and which were removed from Soundza, with "Copy for
## credits screen" and an optional thank-you line. Shown in a window by
## credits_window.gd.

## "Find a replacement" on a removed sound: search the Sounds tab for `query`.
signal replacement_requested(query: String)

const Credits := preload("credits.gd")
const Links := preload("../../links.gd")

## Where the thank-you choice is kept: the editor's per-project metadata, so it
## never lands in the project files.
const META_SECTION := "soundza"
const META_THANK_YOU := "credits_thank_you"

var _root: String
var _removed := {}
var _entries: Array = []
var _missing := 0

var _summary: Label
var _removed_bar: PanelContainer
var _removed_label: Label
var _list: VBoxContainer
var _scroll: ScrollContainer
var _empty: Label
var _text: TextEdit
var _thank_you: CheckBox
var _copy: Button
var _status: Label


func _init() -> void:
	name = "SoundzaCreditsView"
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_theme_constant_override("separation", _px(8))

	_summary = Label.new()
	_summary.name = "Summary"
	_summary.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(_summary)

	_removed_bar = PanelContainer.new()
	_removed_bar.name = "RemovedBar"
	_removed_label = Label.new()
	_removed_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_removed_bar.add_child(_removed_label)
	add_child(_removed_bar)

	_scroll = ScrollContainer.new()
	_scroll.name = "List"
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_list = VBoxContainer.new()
	_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list.add_theme_constant_override("separation", _px(2))
	_scroll.add_child(_list)
	add_child(_scroll)

	_empty = Label.new()
	_empty.name = "Empty"
	_empty.text = "No soundza sounds in this project yet. Add one from the Sounds tab and it will show up here."
	_empty.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_empty.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_empty.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(_empty)

	var preview_label := Label.new()
	preview_label.name = "PreviewHeading"
	preview_label.text = "For your credits screen"
	add_child(preview_label)
	_text = TextEdit.new()
	_text.name = "CreditsText"
	_text.editable = false
	_text.custom_minimum_size.y = _px(200)
	_text.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	add_child(_text)

	var row := HBoxContainer.new()
	row.name = "Actions"
	row.add_theme_constant_override("separation", _px(12))
	_thank_you = CheckBox.new()
	_thank_you.name = "ThankYou"
	_thank_you.text = "Add an optional thank-you line for soundza.com"
	_thank_you.button_pressed = _thank_you_saved()
	_thank_you.toggled.connect(_on_thank_you_toggled)
	row.add_child(_thank_you)
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(spacer)
	_status = Label.new()
	_status.name = "Status"
	_status.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	row.add_child(_status)
	_copy = Button.new()
	_copy.name = "Copy"
	_copy.text = "Copy for credits screen"
	_copy.pressed.connect(copy)
	row.add_child(_copy)
	add_child(row)


## Reads `.soundza.json` in `root` again. `removed` is {id: removed_at}.
func refresh(root: String, removed: Dictionary) -> void:
	_root = root
	_removed = removed
	var read := Credits.read(root, removed)
	_entries = read.entries
	_missing = read.missing
	_render()


## Puts the credits text on the clipboard.
func copy() -> void:
	var text := credits_text()
	if text.is_empty():
		return
	DisplayServer.clipboard_set(text)
	_status.text = "Copied"


func credits_text() -> String:
	return Credits.credits_text(_entries, _thank_you.button_pressed)


func entries() -> Array:
	return _entries


func summary_text() -> String:
	return _summary.text


func removed_text() -> String:
	return _removed_label.text if _removed_bar.visible else ""


## The list's rows, one per sound, in order.
func rows() -> Array[Node]:
	return _list.get_children()


func thank_you_box() -> CheckBox:
	return _thank_you


func _render() -> void:
	for child in _list.get_children():
		_list.remove_child(child)
		child.queue_free()
	_status.text = ""
	var removed_count := 0
	for entry: Dictionary in _entries:
		if not String(entry.removed_at).is_empty():
			removed_count += 1
		_list.add_child(_row(entry))

	var has_sounds := not _entries.is_empty()
	_scroll.visible = has_sounds
	_empty.visible = not has_sounds
	_copy.disabled = not has_sounds
	_summary.text = _summary_for(_entries.size(), _missing)
	_summary.visible = has_sounds or _missing > 0
	_removed_bar.visible = removed_count > 0
	_removed_label.text = (
		"%s was removed from soundza. Replace it." % _count_of(removed_count, "sound")
		if removed_count == 1 else
		"%s were removed from soundza. Replace them." % _count_of(removed_count, "sound")
	)
	_text.text = credits_text()
	_apply_theme()


static func _summary_for(count: int, missing: int) -> String:
	var text := "This project uses %s from soundza." % _count_of(count, "sound")
	if missing == 1:
		text += " 1 more was deleted, so it isn't listed."
	elif missing > 1:
		text += " %d more were deleted, so they aren't listed." % missing
	return text


func _row(entry: Dictionary) -> Control:
	var row := HBoxContainer.new()
	row.name = "Row_" + String(entry.id).validate_node_name()
	row.set_meta("entry", entry)
	row.add_theme_constant_override("separation", _px(8))
	var text := VBoxContainer.new()
	text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	text.add_theme_constant_override("separation", 0)
	var title := Label.new()
	title.name = "Title"
	title.text = Credits.line(entry)
	title.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	text.add_child(title)
	var detail := Label.new()
	detail.name = "Detail"
	detail.set_meta("secondary", true)
	detail.text = ", ".join(entry.files)
	detail.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	text.add_child(detail)
	row.add_child(text)

	var removed_at := String(entry.removed_at)
	if not removed_at.is_empty():
		var flag := Label.new()
		flag.name = "Removed"
		flag.set_meta("warning", true)
		flag.text = "Removed %s" % _date(removed_at) if not _date(removed_at).is_empty() else "Removed"
		flag.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		row.add_child(flag)
		var find := Button.new()
		find.name = "FindReplacement"
		find.text = "Find a replacement"
		find.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		find.pressed.connect(func() -> void: replacement_requested.emit(Credits.replacement_query(entry)))
		row.add_child(find)
	elif not String(entry.url).is_empty():
		var page := LinkButton.new()
		page.name = "Page"
		page.text = "Sound page"
		page.tooltip_text = String(entry.url)
		page.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		page.pressed.connect(func() -> void: Links.open(String(entry.url)))
		row.add_child(page)
	return row


## "Dec 5, 2026" from "2026-12-05T10:00:00.000Z", or "".
static func _date(iso: String) -> String:
	var parts := iso.substr(0, 10).split("-")
	if parts.size() != 3 or not parts[1].is_valid_int():
		return ""
	var months := ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
	var month := parts[1].to_int()
	if month < 1 or month > 12:
		return ""
	return "%s %d, %s" % [months[month - 1], parts[2].to_int(), parts[0]]


static func _count_of(count: int, noun: String) -> String:
	return "1 %s" % noun if count == 1 else "%d %ss" % [count, noun]


func _thank_you_saved() -> bool:
	if not Engine.is_editor_hint():
		return true
	return EditorInterface.get_editor_settings().get_project_metadata(META_SECTION, META_THANK_YOU, true) == true


func _on_thank_you_toggled(on: bool) -> void:
	if Engine.is_editor_hint():
		EditorInterface.get_editor_settings().set_project_metadata(META_SECTION, META_THANK_YOU, on)
	_text.text = credits_text()
	_status.text = ""


func _notification(what: int) -> void:
	if what == NOTIFICATION_THEME_CHANGED:
		_apply_theme()


func _apply_theme() -> void:
	var font_color := get_theme_color("font_color", "Label")
	var warning := Color(1.0, 0.8, 0.4)
	if has_theme_color("warning_color", "Editor"):
		warning = get_theme_color("warning_color", "Editor")
	for label: Label in find_children("*", "Label", true, false):
		if label.has_meta("secondary"):
			label.add_theme_color_override("font_color", Color(font_color, 0.6))
		elif label.has_meta("warning"):
			label.add_theme_color_override("font_color", warning)
	var style := StyleBoxFlat.new()
	style.bg_color = Color(warning, 0.15)
	style.border_color = Color(warning, 0.5)
	style.set_border_width_all(1)
	style.set_corner_radius_all(_px(4))
	style.set_content_margin_all(_px(8))
	_removed_bar.add_theme_stylebox_override("panel", style)


## A size in pixels at 100% editor scale, scaled to the editor's scale.
static func _px(value: float) -> int:
	return roundi(value * (EditorInterface.get_editor_scale() if Engine.is_editor_hint() else 1.0))
