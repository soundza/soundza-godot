@tool
extends HBoxContainer
## The account line at the foot of the Sounds tab (plan §3.3; designs: the
## "Account, updates, what fits" page). Nothing counts down.
##
## - As a guest it's one link saying what a free account gets: "Sign in
##   free: 500 sounds a week". On Make with AI it's "… 250 AI sounds a
##   week", on a music loop "… 15 music loops a week"
##   (`set_context`). Sign in starts the browser sign-in, which makes the
##   account if there isn't one.
## - Signed in: "Signed in · <name> · Account ↗". Account opens
##   soundza.com/developers/keys, which shows what's left this week. "Signed
##   in" is a menu with the key's details and Sign out. A count shows, in
##   amber, only near a weekly limit ("40 sounds left this week").
## - On Godot 4.3, which has no editor toasts, it shows sign-in's confirmation
##   ("Jump Soft is on JumpSound.") for a few seconds.

const Client := preload("../../api/client.gd")
const Settings := preload("../../settings.gd")
const SignIn := preload("sign_in.gd")
const Words := preload("../words.gd")

enum Item { KEY_NAME, MANAGE_KEYS, SIGN_OUT }

## The key name the device flow gives a plugin key names a machine, not a
## person, so it isn't shown on the line.
const MACHINE_KEY_PREFIX := "Godot plugin on "
## A count shows once this little of a weekly limit is left: 10%, or 10.
const NEAR_LIMIT_SHARE := 0.1
const NEAR_LIMIT_MIN := 10
const CONFIRM_SECONDS := 6.0
const AMBER := Color(0.96, 0.72, 0.3)

## Where the person is, for the guest line: returns "sounds", "make" or
## "music". Set by plugin.gd; checked twice a second.
var context_provider := Callable()

var _settings: Settings
var _sign_in: SignIn
var _sign_up: LinkButton
var _offer: Label
var _guest_sign_in: Button
var _account: MenuButton
var _near_limit: Label
var _status: Label
var _keys_link: LinkButton
var _spacer: Control
var _context := "sounds"
## set_quiet(): the guest offer is hidden while a limit line shows.
var quiet := false
## The dock: signed in, the line hides unless it has something to say (a
## near-limit count, a status). Account and Sign out are in the dock's ⋯.
var hide_when_signed_in := false
var _context_timer: Timer
var _status_timer: Timer


func _init(settings: Settings, sign_in: SignIn, client: Client = null) -> void:
	_settings = settings
	_sign_in = sign_in
	name = "SoundzaAccount"
	add_theme_constant_override("separation", _px(4))

	# Kept for older callers; the offer says it now, so it's never shown.
	_sign_up = _link("SignUp", "Sign up free", _start_sign_in)
	_sign_up.visible = false
	add_child(_sign_up)
	_offer = _label("Offer")
	# Fits whole at 250 px; narrower, it trims before the line pushes the
	# dock wider, and Sign in stays whole.
	_offer.clip_text = true
	_offer.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_offer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_offer.mouse_filter = Control.MOUSE_FILTER_PASS
	add_child(_offer)

	_account = MenuButton.new()
	_account.name = "Account"
	_account.flat = true
	var popup := _account.get_popup()
	popup.add_item("", Item.KEY_NAME)
	popup.set_item_disabled(popup.get_item_index(Item.KEY_NAME), true)
	popup.add_separator()
	popup.add_item("Usage and account ↗", Item.MANAGE_KEYS)
	popup.add_item("Sign out", Item.SIGN_OUT)
	popup.id_pressed.connect(_on_item)
	add_child(_account)

	_near_limit = _label("NearLimit")
	_near_limit.add_theme_color_override("font_color", AMBER)
	_near_limit.visible = false
	add_child(_near_limit)

	_status = _label("Status")
	_status.visible = false
	_status.clip_text = true
	_status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_child(_status)

	_spacer = Control.new()
	var spacer := _spacer
	spacer.name = "Spacer"
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_child(spacer)

	# A guest's whole line is this one link: "Sign in free: 500 sounds a
	# week". A flat button, so a very narrow dock trims it instead of
	# widening.
	_guest_sign_in = Button.new()
	_guest_sign_in.name = "SignIn"
	_guest_sign_in.flat = true
	_guest_sign_in.focus_mode = Control.FOCUS_NONE
	_guest_sign_in.alignment = HORIZONTAL_ALIGNMENT_LEFT
	_guest_sign_in.clip_text = true
	_guest_sign_in.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_guest_sign_in.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_guest_sign_in.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	_guest_sign_in.pressed.connect(_start_sign_in)
	for state in ["normal", "hover", "pressed", "focus", "hover_pressed"]:
		_guest_sign_in.add_theme_stylebox_override(state, StyleBoxEmpty.new())
	add_child(_guest_sign_in)
	_keys_link = _link("AccountLink", "Account ↗", func() -> void: _sign_in.open_keys_page())
	_keys_link.tooltip_text = "See your usage, limits and keys on soundza.com."
	add_child(_keys_link)

	_context_timer = Timer.new()
	_context_timer.wait_time = 0.5
	_context_timer.autostart = true
	_context_timer.timeout.connect(_check_context)
	add_child(_context_timer)
	_status_timer = Timer.new()
	_status_timer.one_shot = true
	_status_timer.timeout.connect(func() -> void: show_status(""))
	add_child(_status_timer)

	_settings.key_changed.connect(refresh)
	if _sign_in != null:
		_sign_in.confirmed.connect(_on_confirmed)
	if client != null:
		client.allowance_seen.connect(_on_allowance)
	refresh()


func refresh() -> void:
	var signed_in := _settings.is_signed_in()
	var busy := _status.visible
	visible = not (hide_when_signed_in and signed_in and not busy and not _near_limit.visible)
	_sign_up.visible = false
	_offer.visible = false
	_guest_sign_in.visible = not signed_in and not busy and not quiet
	_account.visible = signed_in
	_keys_link.visible = signed_in
	# The guest link fills the line itself, so the spacer is only for signed in.
	_spacer.visible = signed_in
	if not signed_in:
		_near_limit.visible = false
		_guest_sign_in.text = Words.footer_offer(_context)
		_guest_sign_in.tooltip_text = "A free soundza account gets you %s. Sign in makes one if you don't have one." % Words.footer_offer(_context).trim_prefix("Sign in free: ")
		_style_guest_link()
		return
	var popup := _account.get_popup()
	var from_env := _settings.key_from_env()
	var key_name := _settings.key_name()
	var shown_name := "" if from_env or key_name.begins_with(MACHINE_KEY_PREFIX) else key_name
	_account.text = "Signed in · %s" % shown_name if not shown_name.is_empty() else "Signed in"
	var detail := "Your key comes from SOUNDZA_API_KEY." if from_env else "Your key is %s." % key_name if not key_name.is_empty() else "Your key is stored in Editor Settings."
	popup.set_item_text(popup.get_item_index(Item.KEY_NAME), detail)
	var sign_out := popup.get_item_index(Item.SIGN_OUT)
	popup.set_item_disabled(sign_out, from_env)
	popup.set_item_tooltip(sign_out, "Unset SOUNDZA_API_KEY to sign out." if from_env else "")
	_account.tooltip_text = detail


## Where the person is: "sounds", "make" (Make with AI) or "music" (a loop).
func set_context(context: String) -> void:
	if context == _context:
		return
	_context = context
	refresh()


## A short status in the line for a few seconds ("" clears it).
func show_status(text: String) -> void:
	_status.text = text
	_status.visible = not text.is_empty()
	if not text.is_empty():
		_status_timer.start(CONFIRM_SECONDS)
	refresh()


## The line as it reads, for the tests: "Sign in free: 500 sounds a week", "Signed in · Account ↗".
func shown() -> String:
	var parts := PackedStringArray()
	for child in get_children():
		if not child is Control or not child.visible:
			continue
		if child is Label or child is BaseButton:
			var text := String(child.get("text"))
			if not text.is_empty():
				parts.append(text)
	return " · ".join(parts)


func status_text() -> String:
	return _status.text if _status.visible else ""


func near_limit_text() -> String:
	return _near_limit.text if _near_limit.visible else ""


func account_menu() -> PopupMenu:
	return _account.get_popup()


func sign_up_link() -> LinkButton:
	return _sign_up


func sign_in_link() -> Button:
	return _guest_sign_in


func account_link() -> LinkButton:
	return _keys_link


func _start_sign_in() -> void:
	if _sign_in != null:
		_sign_in.start_now()


func _check_context() -> void:
	if context_provider.is_valid():
		set_context(String(context_provider.call()))
	# The numbers can change with a new config (Words.set_account).
	if not _settings.is_signed_in():
		_offer.text = Words.footer_offer(_context)


func _on_confirmed(text: String, toasted: bool) -> void:
	if not toasted:
		show_status(text)


## Near a weekly limit, signed in: the count, in amber. Further off, nothing.
func _on_allowance(policy: String, remaining: int, limit: int) -> void:
	if not _settings.is_signed_in() or not policy.contains("week"):
		return
	var near := remaining <= maxi(NEAR_LIMIT_MIN, int(limit * NEAR_LIMIT_SHARE))
	_near_limit.visible = near
	_near_limit.text = Words.left_this_week(policy, remaining) if near else ""
	refresh()


func _on_item(id: int) -> void:
	match id:
		Item.MANAGE_KEYS:
			_sign_in.open_keys_page()
		Item.SIGN_OUT:
			_sign_in.sign_out()


## A size in pixels at 100% editor scale, scaled to the editor's scale.
static func _px(value: float) -> int:
	return roundi(value * (EditorInterface.get_editor_scale() if Engine.is_editor_hint() else 1.0))


## Hides the guest offer while a message on the view already says what to
## do (a limit line with its own Sign in), so there's one Sign in, not two.
func set_quiet(on: bool) -> void:
	if quiet == on:
		return
	quiet = on
	refresh()


func _style_guest_link() -> void:
	if not is_inside_tree():
		return
	var accent := get_theme_color("accent_color", "Editor") if has_theme_color("accent_color", "Editor") else Color(0.44, 0.73, 0.98)
	for color in ["font_color", "font_pressed_color", "font_focus_color", "font_hover_pressed_color"]:
		_guest_sign_in.add_theme_color_override(color, accent)
	_guest_sign_in.add_theme_color_override("font_hover_color", accent.lightened(0.15))


func _notification(what: int) -> void:
	if what == NOTIFICATION_THEME_CHANGED and _guest_sign_in != null:
		_style_guest_link()


func _link(node_name: String, text: String, on_pressed: Callable) -> LinkButton:
	var link := LinkButton.new()
	link.name = node_name
	link.text = text
	link.underline = LinkButton.UNDERLINE_MODE_ON_HOVER
	link.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	link.pressed.connect(on_pressed)
	return link


func _label(node_name: String) -> Label:
	var label := Label.new()
	label.name = node_name
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return label
