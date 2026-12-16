@tool
extends RefCounted
## The row_actions hook (format C5): lets other parts of the plugin add buttons
## to each search result row without editing the results code. Import (G3)
## adds Add and Use on, Generate (G6) adds its own.
##
## Register from plugin.gd, after the Sounds tab exists:
##
##   _main_screen.row_actions.add("add", "Add", _import_sound, {
##       "disabled": func(sound: Dictionary) -> bool: return _importing.has(sound.id),
##   })
##   _main_screen.row_actions.add("use_on", _use_on_label, _use_on, {
##       "visible": func(sound: Dictionary) -> bool: return _selected_player() != null,
##       "tooltip": "Add it and put it on the selected node",
##       "order": 20,
##   })
##
## - `id`: unique; adding the same id again replaces it.
## - `label`: a String, or a Callable(sound: Dictionary) -> Variant for text
##   that changes ("Use on JumpSound"). Whatever it returns is shown as text.
## - `on_pressed`: Callable(sound: Dictionary, button: Button). `sound` is the
##   result as the API returned it.
## - options:
##   - "visible": Callable(sound: Dictionary) -> bool. Shown for every sound
##     when missing.
##   - "disabled": Callable(sound: Dictionary) -> bool. Enabled when missing.
##   - "tooltip": String, or Callable(sound: Dictionary) -> String for one
##     that changes with the label.
##   - "icon": Texture2D.
##   - "order": int, lower first (default 100). Ties keep the order added.
##
## Keep an action's state (an import in progress, say) yourself, keyed by the
## sound's id, and let "disabled" and `label` read it; then call refresh().
## Don't hold on to the button: rows keep their buttons across refresh() and
## only add or remove one when the set of actions changes, but a new search
## makes new rows.
##
## Call refresh() when something a label, "visible" or "disabled" reads has
## changed (the selected node, an import finishing). Buttons are updated in
## place, once per frame however many times it's called (a selection change
## and an undo in the same frame update the rows once).

## An action was added or removed, or refresh() was called.
signal changed

const DEFAULT_ORDER := 100

## id -> {"id", "label", "on_pressed", "visible", "disabled", "tooltip", "icon", "order", "seq"}
var _actions := {}
var _seq := 0
var _refresh_pending := false


func add(id: String, label: Variant, on_pressed: Callable, options := {}) -> void:
	assert(label is String or label is Callable, "row_actions: label must be a String or a Callable")
	_seq += 1
	var tooltip: Variant = options.get("tooltip", "")
	if not tooltip is Callable:
		tooltip = tooltip if tooltip is String else str(tooltip)
	_actions[id] = {
		"id": id,
		"label": label,
		"on_pressed": on_pressed,
		"visible": options.get("visible", Callable()),
		"disabled": options.get("disabled", Callable()),
		"tooltip": tooltip,
		"icon": options.get("icon"),
		"order": int(options.get("order", DEFAULT_ORDER)),
		"seq": _seq,
	}
	changed.emit()


func remove(id: String) -> void:
	if _actions.erase(id):
		changed.emit()


func has(id: String) -> bool:
	return _actions.has(id)


func refresh() -> void:
	if _refresh_pending:
		return
	_refresh_pending = true
	_emit_refresh.call_deferred()


## Updates the rows now if a refresh() is waiting for the end of the frame.
func flush() -> void:
	if _refresh_pending:
		_emit_refresh()


func _emit_refresh() -> void:
	if not _refresh_pending:
		return
	_refresh_pending = false
	changed.emit()


## Every action, in order, as it applies to `sound`:
## [{"id", "label": String, "visible": bool, "disabled": bool, "tooltip", "icon"}].
func resolve(sound: Dictionary) -> Array[Dictionary]:
	var sorted := _actions.values()
	sorted.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return a.order < b.order if a.order != b.order else a.seq < b.seq)
	var out: Array[Dictionary] = []
	for action: Dictionary in sorted:
		var visible: Callable = action.visible
		var disabled: Callable = action.disabled
		var label: Variant = action.label.call(sound) if action.label is Callable else action.label
		out.append({
			"id": action.id,
			"label": label if label is String else str(label),
			"visible": not visible.is_valid() or bool(visible.call(sound)),
			"disabled": disabled.is_valid() and bool(disabled.call(sound)),
			"tooltip": str(action.tooltip.call(sound)) if action.tooltip is Callable else action.tooltip,
			"icon": action.icon,
		})
	return out


## The visible actions for `sound`, in order.
func for_sound(sound: Dictionary) -> Array[Dictionary]:
	return resolve(sound).filter(func(action: Dictionary) -> bool: return action.visible)


## Runs action `id` for `sound`, as its button does.
func press(id: String, sound: Dictionary, button: Button) -> void:
	var action: Dictionary = _actions.get(id, {})
	var on_pressed: Callable = action.get("on_pressed", Callable())
	if on_pressed.is_valid():
		on_pressed.call(sound, button)


## Brings `container`'s buttons for `sound` up to date: existing buttons are
## updated in place, and buttons are only made or freed for actions added or
## removed since.
func sync_buttons(container: Container, sound: Dictionary) -> void:
	var existing := {}
	for child in container.get_children():
		if child is Button and child.has_meta("action_id") and not child.is_queued_for_deletion():
			existing[child.get_meta("action_id")] = child
	var index := 0
	for action in resolve(sound):
		var button: Button = existing.get(action.id)
		existing.erase(action.id)
		if button == null:
			button = Button.new()
			button.name = "Action_" + String(action.id).validate_node_name()
			button.set_meta("action_id", action.id)
			button.focus_mode = Control.FOCUS_NONE
			var id: String = action.id
			button.pressed.connect(func() -> void: press(id, sound, button))
			container.add_child(button)
		container.move_child(button, index)
		index += 1
		button.text = action.label
		button.tooltip_text = action.tooltip
		button.icon = action.icon if action.icon is Texture2D else null
		button.visible = action.visible
		if _actions[action.id].disabled.is_valid():
			button.disabled = action.disabled
	for button: Button in existing.values():
		container.remove_child(button)
		button.queue_free()
