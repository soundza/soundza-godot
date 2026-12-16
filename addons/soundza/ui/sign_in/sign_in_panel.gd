@tool
extends AcceptDialog
## The sign-in window. It only shows things; sign_in.gd runs the flow and
## tells it which step to show with show_sign_up / show_intro / show_starting /
## show_code / show_failure.
##
## The OK button is the step's main action (Sign up free, Sign in, Open the
## page again, Try again) and emits `primary_pressed`; Cancel ("Not now") or
## closing the window emits `cancelled`. On the sign-up step, "Already have an
## account? Sign in" emits `primary_pressed` too: signing up and signing in are
## the same browser flow (soundza.com/activate makes the account if there isn't
## one).

signal primary_pressed
signal cancelled

const Words := preload("../words.gd")
const PrimaryButton := preload("../primary_button.gd")

const CODE_FONT_SIZE := 28

var step := "intro"

var _heading: Label
var _have_account: HBoxContainer
var _reason: Label
var _pitch: Label
var _resume: Label
var _status: Label
var _code_box: VBoxContainer
var _code: Label
var _cancel: Button


func _init() -> void:
	about_to_popup.connect(func() -> void: PrimaryButton.apply.call_deferred(get_ok_button()))
	name = "SoundzaSignInPanel"
	title = "soundza"
	dialog_hide_on_ok = false
	exclusive = false
	min_size = Vector2i(_px(460), 0)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", _px(10))
	_heading = _label("Heading")
	_heading.add_theme_font_size_override("font_size", _px(16))
	_reason = _label("Reason")
	_pitch = _label("Pitch")
	_pitch.text = Words.sign_up_body()
	_have_account = HBoxContainer.new()
	_have_account.name = "HaveAccount"
	_have_account.add_theme_constant_override("separation", _px(4))
	var have := Label.new()
	have.text = Words.SIGN_UP_HAVE_ACCOUNT
	var sign_in := LinkButton.new()
	sign_in.name = "SignIn"
	sign_in.text = "Sign in"
	sign_in.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	sign_in.pressed.connect(func() -> void: primary_pressed.emit())
	_have_account.add_child(have)
	_have_account.add_child(sign_in)
	_resume = _label("Resume")
	_code_box = VBoxContainer.new()
	_code_box.name = "CodeBox"
	_code_box.add_theme_constant_override("separation", _px(4))
	var code_hint := _label("CodeHint")
	code_hint.text = "We opened soundza.com in your browser. Continue with Google, check that the page shows this code, then press Approve."
	_code = Label.new()
	_code.name = "Code"
	_code.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	var scale := EditorInterface.get_editor_scale() if Engine.is_editor_hint() else 1.0
	_code.add_theme_font_size_override("font_size", int(CODE_FONT_SIZE * scale))
	_code_box.add_child(code_hint)
	_code_box.add_child(_code)
	_status = _label("Status")
	for child in [_heading, _reason, _pitch, _have_account, _code_box, _status, _resume]:
		box.add_child(child)
	add_child(box)

	_cancel = add_cancel_button("Cancel")
	confirmed.connect(func() -> void: primary_pressed.emit())
	canceled.connect(func() -> void: cancelled.emit())
	show_intro("", "")


## The sign-up pop-up a guest gets on reaching what a guest gets (plan §3.3):
## `heading` (Words.sign_up_title), what a free account gets, Sign up free or
## Not now, "Already have an account? Sign in", and `resume`, what will carry on.
func show_sign_up(heading: String, resume: String) -> void:
	step = "sign_up"
	_set_text(_heading, heading)
	_set_text(_reason, "")
	_pitch.text = Words.sign_up_body()
	_pitch.visible = true
	_have_account.visible = true
	_set_resume(resume)
	_code_box.visible = false
	_set_text(_status, "")
	_cancel.text = "Not now"
	_primary("Sign up free", true)


## Before sign-in starts, when the person asked to sign in (or something needs
## a key). `reason` is our own line for why ("" for none), `resume` what will
## carry on afterwards ("" for nothing).
func show_intro(reason: String, resume: String) -> void:
	step = "intro"
	_set_text(_heading, "Sign in to soundza")
	_set_text(_reason, reason)
	_pitch.text = Words.sign_up_body()
	_pitch.visible = reason.is_empty()
	_have_account.visible = false
	_set_resume(resume)
	_code_box.visible = false
	_set_text(_status, "")
	_cancel.text = "Cancel"
	_primary("Sign in with your browser", true)


func show_starting() -> void:
	step = "starting"
	_have_account.visible = false
	_code_box.visible = false
	_set_text(_status, "Starting sign-in…")
	_cancel.text = "Cancel"
	_primary("Sign in with your browser", false)


func show_code(code: String) -> void:
	step = "waiting"
	_set_text(_heading, "Finish in your browser")
	_reason.visible = false
	_pitch.visible = false
	_have_account.visible = false
	_code.text = code
	_code_box.visible = true
	_set_text(_status, "Waiting for you…")
	_cancel.text = "Cancel"
	_primary("Open the page again", true)


## A status line under the code while waiting ("Can't reach soundza…").
func show_status(text: String) -> void:
	_set_text(_status, text)


func show_failure(message: String) -> void:
	step = "failed"
	_set_text(_heading, "Sign in to soundza")
	_reason.visible = false
	_pitch.visible = false
	_have_account.visible = false
	_code_box.visible = false
	_set_text(_status, message)
	_primary("Try again", true)


func set_resume(resume: String) -> void:
	_set_resume(resume)


func code_text() -> String:
	return _code.text if _code_box.visible else ""


func status_text() -> String:
	return _status.text if _status.visible else ""


func heading_text() -> String:
	return _heading.text if _heading.visible else ""


## The sign-up step's "Sign in" link.
func sign_in_link() -> LinkButton:
	return _have_account.get_node("SignIn")


func pitch_text() -> String:
	return _pitch.text if _pitch.visible else ""


func reason_text() -> String:
	return _reason.text if _reason.visible else ""


func resume_text() -> String:
	return _resume.text if _resume.visible else ""


func cancel_button() -> Button:
	return _cancel


func primary_text() -> String:
	return get_ok_button().text


func _set_resume(resume: String) -> void:
	_set_text(_resume, "" if resume.is_empty() else Words.SIGN_UP_RESUME % resume)


func _primary(text: String, enabled: bool) -> void:
	var ok := get_ok_button()
	ok.text = text
	ok.disabled = not enabled
	# The step's main action has the accent fill, like Update and Use on.
	PrimaryButton.apply.call_deferred(ok)
	# Keep the window as narrow as its text, step to step.
	reset_size.call_deferred()


func _set_text(label: Label, text: String) -> void:
	label.text = text
	label.visible = not text.is_empty()


func _label(node_name: String) -> Label:
	var label := Label.new()
	label.name = node_name
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.custom_minimum_size.x = _px(420)
	return label


## A size in pixels at 100% editor scale, scaled to the editor's scale.
static func _px(value: float) -> int:
	return roundi(value * (EditorInterface.get_editor_scale() if Engine.is_editor_hint() else 1.0))
