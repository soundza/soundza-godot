@tool
extends Node
## Sign-in: the panel, the device flow, sign-out, and carrying on with
## whatever a guest limit stopped.
##
## plugin.gd adds one of these and hands it to the parts that need it.
##
## ## The retry hook, for import, generate and anything else
##
## When a guest reaches what a guest gets, the client emits `guest_limit` and
## this opens the sign-up pop-up by itself ("Sign up free to keep
## adding sounds"; Sign up free and Sign in both start the same browser flow).
## To have the blocked action carry on once the person is in, register it right
## after you get the guest_limit response:
##
##     var response := await client.download_to(url, path)
##     if response.error_code == "guest_limit":
##         sign_in.retry_after_sign_in(func() -> bool: return await add_sound(sound),
##             "%s goes on %s" % [sound.title, node.name], "", "%s is on %s." % [sound.title, node.name])
##         return
##
## - The action runs once, after the key is stored, so the retried request
##   carries the key. Make it start the whole action again (the same function
##   the button calls), not just the failed request.
## - `what` fills the pop-up's line "<what> as soon as you're in." Pass "" to
##   say nothing.
## - `done` confirms it once the action has run: a toast on Godot 4.4+, else
##   `confirmed` (the footer shows it for a moment). If the action returns
##   false, nothing is confirmed. With no `done`, "You're signed in." is.
## - If the person closes the panel without signing in, the action is dropped.
## - Several actions can wait at once; they run in the order they came. Pass
##   `id` (say "import:<sound id>") so the same action asked twice runs once.
## - A key typed into Editor Settings also runs the waiting actions.
## - Calling it while signed in runs the action straight away.

## A key was stored by sign-in. Waiting actions have been started.
signal signed_in
signal signed_out
## A blocked action finished after sign-in (`done`, see the notes at the top).
## On Godot 4.3, which has no editor toasts, the footer shows it.
## `toasted`: whether a toast already showed it.
signal confirmed(text: String, toasted: bool)

const Client := preload("../../api/client.gd")
const Settings := preload("../../settings.gd")
const DeviceFlow := preload("device_flow.gd")
const SignInPanel := preload("sign_in_panel.gd")
const Words := preload("../words.gd")
const Links := preload("../../links.gd")

const SIGNED_IN_TEXT := "You're signed in."

## Where keys are listed and revoked.
const KEYS_PAGE := "https://soundza.com/developers/keys"

var panel: SignInPanel
## Opens a link in the browser. The tests replace it.
var open_url := func(url: String) -> void: Links.open(url)
## Passed to each DeviceFlow as its `wait`, when set. The tests replace it.
var flow_wait := Callable()
## The flow in progress, or null.
var flow: DeviceFlow

var _client: Client
var _settings: Settings
## [{action: Callable, what: String}] waiting for sign-in.
var _waiting: Array[Dictionary] = []
var _reason := ""
## The key sign-in last finished for, so each new key finishes once.
var _signed_in_key := ""


func _init(client: Client, settings: Settings) -> void:
	_client = client
	_settings = settings
	name = "SoundzaSignIn"
	panel = SignInPanel.new()
	panel.primary_pressed.connect(_on_primary)
	panel.cancelled.connect(_on_cancelled)
	add_child(panel)
	_client.guest_limit.connect(_on_guest_limit)
	_settings.key_changed.connect(run_waiting_if_signed_in)
	_signed_in_key = _settings.api_key()


func _ready() -> void:
	if Engine.is_editor_hint() and EditorInterface.get_base_control() != null:
		panel.theme = EditorInterface.get_editor_theme()


## Opens the panel. `reason` is our own line for why something needs a key
## (ui/words.gd), or "" when the person asked to sign in. The sign-up pop-up
## stays if it's already showing.
func open(reason := "") -> void:
	if not reason.is_empty():
		_reason = reason
	if flow == null and not (panel.visible and panel.step == "sign_up"):
		panel.show_intro(_reason, _resume_text())
	if not panel.visible:
		panel.popup_centered()


## Opens the sign-up pop-up. `heading` is Words.sign_up_title().
func open_sign_up(heading := Words.SIGN_UP_TITLE) -> void:
	if flow == null:
		panel.show_sign_up(heading, _resume_text())
	if not panel.visible:
		panel.popup_centered()


## Runs `action` once the person has signed in. See the notes at the top.
func retry_after_sign_in(action: Callable, what := "", id := "", done := "") -> void:
	if _settings.is_signed_in():
		action.call()
		return
	if not id.is_empty():
		for entry: Dictionary in _waiting:
			if entry.id == id:
				return
	_waiting.append({"action": action, "what": what, "id": id, "done": done})
	panel.set_resume(_resume_text())
	if not panel.visible:
		open()


func is_signed_in() -> bool:
	return _settings.is_signed_in()


## How many actions are waiting for sign-in.
func waiting_count() -> int:
	return _waiting.size()


## Starts the device flow: the panel's main button on its first step.
func start() -> void:
	if flow != null:
		return
	flow = DeviceFlow.new(_client, _settings)
	if flow_wait.is_valid():
		flow.wait = flow_wait
	# Bound by id, not the flow itself: a flow holding a reference to itself
	# through its own signal would never be freed.
	var id := flow.get_instance_id()
	flow.code_ready.connect(_on_code_ready.bind(id))
	flow.connection_trouble.connect(_on_connection_trouble.bind(id))
	flow.finished.connect(_on_finished.bind(id))
	panel.show_starting()
	var project: Variant = ProjectSettings.get_setting("application/config/name", "")
	await flow.run(project if project is String else "", DeviceFlow.machine_name())


## Stops a sign-in in progress and closes the panel, dropping waiting actions.
func cancel() -> void:
	_on_cancelled()
	panel.hide()


func sign_out() -> void:
	_settings.sign_out()
	signed_out.emit()


func open_keys_page() -> void:
	open_url.call(KEYS_PAGE)


## Starts sign-in straight away, with the panel showing its progress: the
## footer's Sign up free and Sign in.
func start_now() -> void:
	if not panel.visible:
		panel.popup_centered()
	if flow == null:
		start()


func _on_primary() -> void:
	match panel.step:
		"waiting":
			if flow != null:
				open_url.call(flow.verification_url)
		"starting":
			pass
		_:
			start()


## Drops the flow at once, so reopening the panel starts fresh. The old flow
## stops by itself; if its last poll brings a key, _on_finished still keeps it.
func _on_cancelled() -> void:
	if flow != null:
		flow.cancel()
		flow = null
	_waiting.clear()
	_reason = ""


func _on_guest_limit(response: Client.Response) -> void:
	if _settings.is_signed_in():
		return
	Words.log_details(response, "guest limit")
	open_sign_up(Words.sign_up_title(response.data))


func _is_current(id: int) -> bool:
	return flow != null and flow.get_instance_id() == id


func _on_code_ready(code: String, url: String, id: int) -> void:
	if not _is_current(id):
		return
	panel.show_code(code)
	open_url.call(url)


func _on_connection_trouble(message: String, id: int) -> void:
	if _is_current(id):
		panel.show_status(message)


func _on_finished(result: String, message: String, id: int) -> void:
	var current := _is_current(id)
	if current:
		flow = null
	if result == DeviceFlow.RESULT_SIGNED_IN:
		# Usually already done from key_changed; this covers the rest.
		run_waiting_if_signed_in()
		return
	if not current:
		return
	match result:
		DeviceFlow.RESULT_CANCELLED:
			pass
		DeviceFlow.RESULT_EXPIRED:
			panel.show_failure(Words.line("expired_token"))
		DeviceFlow.RESULT_DENIED:
			panel.show_failure(message if not message.is_empty() else Words.line("access_denied"))
		_:
			panel.show_failure(message)


## Finishes sign-in once per new key, however it came: the device flow, a
## cancelled flow's late key, or a key typed into Editor Settings. A typed key
## stops a flow in progress. Order: the panel closes, `signed_in` fires (the
## plugin clears the guest bar and searches again), then the waiting actions
## run, with the key.
func run_waiting_if_signed_in() -> void:
	if not _settings.is_signed_in():
		_signed_in_key = ""
		return
	var key := _settings.api_key()
	if key == _signed_in_key:
		return
	_signed_in_key = key
	if flow != null and not flow.storing_key:
		flow.cancel()
		flow = null
	panel.hide()
	_reason = ""
	signed_in.emit()
	_run_waiting()


func _run_waiting() -> void:
	var waiting := _waiting.duplicate()
	_waiting.clear()
	if waiting.is_empty():
		return
	# Each runs at once, as before; each confirms when it's done.
	for entry: Dictionary in waiting:
		_run_and_confirm(entry)


func _run_and_confirm(entry: Dictionary) -> void:
	var action: Callable = entry.action
	if not action.is_valid():
		return
	var ok: Variant = await action.call()
	if ok is bool and not ok:
		return
	var done := String(entry.get("done", ""))
	confirm(done if not done.is_empty() else SIGNED_IN_TEXT)


## Says a blocked action finished: a toast on Godot 4.4+, and `confirmed` for
## the footer's status line (which shows it on 4.3, where there are no toasts).
func confirm(text: String) -> void:
	# Outside the editor (the tests' -s scripts) EditorInterface can't be asked for.
	var editor := Engine.get_singleton("EditorInterface") if Engine.is_editor_hint() and Engine.has_singleton("EditorInterface") else null
	var toasted := false
	if editor != null and editor.has_method("get_editor_toaster"):
		var toaster: Variant = editor.call("get_editor_toaster")
		if toaster != null:
			toaster.call("push_toast", text)
			toasted = true
	confirmed.emit(text, toasted)


func _resume_text() -> String:
	var parts := PackedStringArray()
	for entry: Dictionary in _waiting:
		var what: String = entry.what
		if not what.is_empty() and not what in parts:
			parts.append(what)
	if parts.is_empty():
		return ""
	if parts.size() == 1:
		return parts[0]
	return ", ".join(parts.slice(0, parts.size() - 1)) + " and " + parts[parts.size() - 1]
