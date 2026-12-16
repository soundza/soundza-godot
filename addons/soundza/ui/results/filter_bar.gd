@tool
extends HBoxContainer
## One dropdown per filter in the server config (config.filters, format:
## [{"key", "label", "options": [{"value", "label"}]}]). Nothing here knows
## which filters exist: a new one on the server shows up with no release.
## Each key is sent as a search parameter with the chosen option's value.

signal changed

## key -> OptionButton
var _menus := {}
## key -> the filter's label ("Mood")
var _labels := {}


func _init() -> void:
	name = "FilterBar"
	add_theme_constant_override("separation", _px(6))


## Rebuilds the dropdowns from `filters`, keeping choices that still exist.
func set_filters(filters: Array) -> void:
	var kept := values()
	for child in get_children():
		remove_child(child)
		child.queue_free()
	_menus.clear()
	_labels.clear()
	for filter: Variant in filters:
		if not (filter is Dictionary and filter.get("key") is String and filter.get("options") is Array):
			continue
		var key: String = filter.key
		var label: String = filter.label if filter.get("label") is String else key.capitalize()
		var dropdown := OptionButton.new()
		dropdown.name = "Filter_" + key.validate_node_name()
		dropdown.focus_mode = Control.FOCUS_NONE
		dropdown.tooltip_text = label
		dropdown.add_item("Any " + label.to_lower())
		dropdown.set_item_metadata(0, "")
		for option: Variant in filter.options:
			if not (option is Dictionary and option.get("value") is String):
				continue
			var option_label: String = option.label if option.get("label") is String else option.value.capitalize()
			dropdown.add_item(option_label)
			dropdown.set_item_metadata(dropdown.item_count - 1, option.value)
		dropdown.select(0)
		_select_value(dropdown, str(kept.get(key, "")))
		dropdown.item_selected.connect(func(_index: int) -> void: changed.emit())
		add_child(dropdown)
		_menus[key] = dropdown
		_labels[key] = label


## The chosen filters as search parameters: {"type": "music"}. Filters left
## on "Any" are left out.
func values() -> Dictionary:
	var out := {}
	for key: String in _menus:
		var found: OptionButton = _menus[key]
		var value := str(found.get_item_metadata(found.selected)) if found.selected >= 0 else ""
		if not value.is_empty():
			out[key] = value
	return out


func keys() -> Array:
	return _menus.keys()


## Chooses `value` for `key` ("" for Any). Returns false if there's no such option.
func set_value(key: String, value: String) -> bool:
	var found: OptionButton = _menus.get(key)
	if found == null or not _select_value(found, value):
		return false
	changed.emit()
	return true


func label_for(key: String) -> String:
	return _labels.get(key, key.capitalize())


## The option's label for `value` ("Retro" for "retro").
func option_label(key: String, value: String) -> String:
	var found: OptionButton = _menus.get(key)
	if found != null:
		for i in found.item_count:
			if str(found.get_item_metadata(i)) == value:
				return found.get_item_text(i)
	return value.capitalize()


func menu_for(key: String) -> OptionButton:
	return _menus.get(key)


func clear() -> void:
	for found: OptionButton in _menus.values():
		found.select(0)
	changed.emit()


static func _select_value(dropdown: OptionButton, value: String) -> bool:
	for i in dropdown.item_count:
		if str(dropdown.get_item_metadata(i)) == value:
			dropdown.select(i)
			return true
	return false


## A size in pixels at 100% editor scale, scaled to the editor's scale.
static func _px(value: float) -> int:
	return roundi(value * (EditorInterface.get_editor_scale() if Engine.is_editor_hint() else 1.0))
