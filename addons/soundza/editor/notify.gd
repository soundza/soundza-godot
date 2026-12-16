@tool
extends RefCounted
## Confirmations and small questions that never move the person around
## (docs/godot-plugin-ux.md, "Working alongside the person"):
## - Godot 4.4+: an editor toast, seen whatever panel is open, with our
##   buttons (Undo, Show in FileSystem) added to it.
## - Godot 4.3, which has no toasts: one line in the view that started it
##   (a search view's show_line() hook, G2's file).
## - A question (the audio folder) is always a line in that view: a toast
##   goes away by itself.
## Nothing here selects a file, switches screens or takes focus.

const LINE_NAME := "SoundzaStatusLine"
## How long a confirmation line stays on 4.3.
const LINE_SECONDS := 10.0
const TOAST_ACTIONS := "SoundzaToastActions"
## EditorToaster.SEVERITY_INFO, a number so this file loads on 4.3.
const SEVERITY_INFO := 0

## The last thing shown, for the tests: {"kind": "toast" | "line" | "",
## "message", "actions": the Control holding our buttons, or null}.
static var last := {}


## Whether this editor has toasts (Godot 4.4+).
static func toasts_available() -> bool:
	return Engine.is_editor_hint() and EditorInterface.has_method("get_editor_toaster")


## Confirms something: a toast on 4.4+, else a line in `view`. `actions` is
## [[text, Callable], ...], or [text, Callable, after] where `after` replaces
## the toast's message once that button is pressed ("Undone"), and the toast's
## buttons go. Returns "toast", "line" or "".
static func confirm(message: String, actions: Array, view: Control) -> String:
	if toasts_available():
		var toaster: Node = EditorInterface.call("get_editor_toaster")
		toaster.call("push_toast", message, SEVERITY_INFO, "")
		last = {"kind": "toast", "message": message, "actions": _add_toast_buttons(toaster, message, actions)}
		return "toast"
	if is_instance_valid(view) and view.has_method("show_line"):
		var line := make_line(message, actions, LINE_SECONDS)
		view.show_line(line)
		last = {"kind": "line", "message": message, "actions": line}
		return "line"
	last = {"kind": "", "message": message, "actions": null}
	return ""


## Shows `message` as a line in `view` on every version (a first-run hint, a
## question). `on_close` runs when ✕ is pressed. Returns the line, or null
## when there's no view to show it in.
static func line_in(view: Control, message: String, actions: Array, seconds := 0.0, on_close := Callable()) -> Control:
	if not is_instance_valid(view) or not view.has_method("show_line"):
		return null
	var line := make_line(message, actions, seconds, on_close)
	view.show_line(line)
	last = {"kind": "line", "message": message, "actions": line}
	return line


## One line: the message (cut with … when narrow, full text in its tooltip),
## then flat buttons, then ✕. Pressing a button runs it and closes the line.
## `seconds` > 0 closes it by itself after that long. `on_close` runs when ✕
## is pressed.
static func make_line(message: String, actions: Array, seconds := 0.0, on_close := Callable()) -> HBoxContainer:
	var box := HBoxContainer.new()
	box.name = LINE_NAME
	var label := Label.new()
	label.name = "Message"
	label.text = message
	label.tooltip_text = message
	label.mouse_filter = Control.MOUSE_FILTER_PASS
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	label.clip_text = true
	box.add_child(label)
	for action: Array in actions:
		var button := _button(action)
		button.pressed.connect(func() -> void:
			if is_instance_valid(box):
				box.queue_free())
		box.add_child(button)
	var close := Button.new()
	close.name = "Close"
	close.flat = true
	close.tooltip_text = "Dismiss"
	close.pressed.connect(func() -> void:
		if on_close.is_valid():
			on_close.call()
		if is_instance_valid(box):
			box.queue_free())
	box.add_child(close)
	box.theme_changed.connect(func() -> void:
		if box.has_theme_icon("Close", "EditorIcons"):
			close.icon = box.get_theme_icon("Close", "EditorIcons")
		else:
			close.text = "✕")
	if seconds > 0.0:
		var timer := Timer.new()
		timer.wait_time = seconds
		timer.one_shot = true
		timer.autostart = true
		timer.timeout.connect(box.queue_free)
		box.add_child(timer)
	return box


## The buttons inside a line or toast, by text (for the tests).
static func button_in(actions: Control, text: String) -> Button:
	if not is_instance_valid(actions):
		return null
	for button: Button in actions.find_children("*", "Button", true, false):
		if button.text == text or button.tooltip_text == text:
			return button
	return null


## Puts our buttons in the toast just pushed for `message`, after its text.
## Godot has no API for toast buttons, so this finds the toast by its label;
## if the toaster is built differently, the toast stays as plain text.
static func _add_toast_buttons(toaster: Node, message: String, actions: Array) -> Control:
	if actions.is_empty():
		return null
	var found: Label = null
	for label: Label in toaster.find_children("*", "Label", true, false):
		if label.text == message:
			found = label
	if found == null or found.get_parent() == null or not found.get_parent().get_parent() is HBoxContainer:
		return null
	var content: Control = found.get_parent()
	var row: HBoxContainer = content.get_parent()
	var old := row.get_node_or_null(TOAST_ACTIONS)
	if old != null:
		row.remove_child(old)
		old.queue_free()
	var box := HBoxContainer.new()
	box.name = TOAST_ACTIONS
	for action: Array in actions:
		var button := _button(action)
		var after := String(action[2]) if action.size() > 2 else ""
		# Done once: Undo twice would undo something else.
		button.pressed.connect(func() -> void:
			button.disabled = true
			if not after.is_empty():
				# Say what happened instead of leaving "Added …" with a grey Undo.
				if is_instance_valid(found):
					found.text = after
				if is_instance_valid(box):
					box.visible = false)
		box.add_child(button)
	row.add_child(box)
	row.move_child(box, content.get_index() + 1)
	return box


## A flat button for [text, Callable].
static func _button(action: Array) -> Button:
	var button := Button.new()
	button.flat = true
	button.text = String(action[0])
	button.name = String(action[0]).validate_node_name()
	var on_pressed: Callable = action[1]
	button.pressed.connect(func() -> void:
		if on_pressed.is_valid():
			on_pressed.call())
	return button
