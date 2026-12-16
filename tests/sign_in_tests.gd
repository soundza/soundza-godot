extends RefCounted
## Sign-in tests, run from tests/run.gd with its helpers and the mock API.

const Settings := preload("res://addons/soundza/settings.gd")
const Client := preload("res://addons/soundza/api/client.gd")
const DeviceFlow := preload("res://addons/soundza/ui/sign_in/device_flow.gd")
const Links := preload("res://addons/soundza/links.gd")
const SignIn := preload("res://addons/soundza/ui/sign_in/sign_in.gd")
const AccountBar := preload("res://addons/soundza/ui/sign_in/account_bar.gd")
const Words := preload("res://addons/soundza/ui/words.gd")

## The key the mock hands over (MOCK_KEY in mock_api.py).
const MOCK_KEY := "sk_live_mocksignin0123456789"
const DEAD_URL := "http://127.0.0.1:9/v1"

## The runner (tests/run.gd): _check, _section, _settings, _client, _screen, ...
## Untyped, so its own functions can be called.
var t


func _init(runner) -> void:
	t = runner


func run() -> void:
	await _test_safe_urls()
	await _test_oauth_errors()
	_test_key_settings()
	_test_client_name()
	await _test_flow_approved()
	await _test_flow_errors()
	await _test_flow_slow_down_and_hiccup()
	await _test_flow_local_expiry_and_cancel()
	await _test_flow_key_after_cancel()
	await _test_flow_client_closed()
	await _test_typed_key_wins()
	await _test_flow_offline_start()
	await _test_panel_steps()
	await _test_guest_limit_retry()
	await _test_account_bar()


func _test_safe_urls() -> void:
	t._section("sign-in: which links open in the browser")
	for url in ["https://soundza.com/activate?code=X", "HTTPS://soundza.com/activate", "http://localhost:8787/activate", "http://127.0.0.1/activate", "http://[::1]:8787/activate", "HTTP://LOCALHOST/activate"]:
		t._check(Links.is_safe_url(url), "%s opens" % url)
	for url in ["http://soundza.com/activate", "file:///tmp/x.exe", "javascript:alert(1)", "http://localhost.evil.com/x", "http://localhost.evil.com", "soundza://x",
			"http://localhost:x@evil.com/", "http://127.0.0.1:x@evil.com/", "https://", "https:///x", "https://soundza.com@evil.com", "https://soundza.com:x/", "http://localhost\\@evil.com/"]:
		t._check(not Links.is_safe_url(url), "%s doesn't" % url)
		# Every non-constant link (notices, updates, sound pages, credits) opens
		# through Links.open(), which refuses these without calling the OS.
		t._check(not Links.open(url), "Links.open() refuses %s" % url)
	# Only links.gd calls OS.shell_open with a link that isn't a constant.
	var direct := _shell_open_calls("res://addons/soundza")
	t._check(direct == ["res://addons/soundza/dock/dock_panel.gd: OS.shell_open(ACCOUNT_PAGE)", "res://addons/soundza/links.gd: OS.shell_open(url)"], "every other link opens through Links.open() (%s)" % ", ".join(direct))


## Lines that call OS.shell_open in the .gd files under `dir`, as "path: line".
func _shell_open_calls(dir: String) -> Array[String]:
	var out: Array[String] = []
	for name in DirAccess.get_files_at(dir):
		if name.ends_with(".gd"):
			var path := dir.path_join(name)
			for line in FileAccess.get_file_as_string(path).split("\n"):
				var code := line.strip_edges()
				if code.contains("OS.shell_open(") and not code.begins_with("#"):
					out.append("%s: %s" % [path, code])
	for sub in DirAccess.get_directories_at(dir):
		out.append_array(_shell_open_calls(dir.path_join(sub)))
	out.sort()
	return out


func _test_oauth_errors() -> void:
	t._section("sign-in: OAuth errors from POST /auth/token")
	var client: Client = t._client(t._settings(t._mock + "/current/v1"))
	var response := await client.request_json(HTTPClient.METHOD_POST, "/auth/token", {}, {"device_code": "nope"})
	t._check(response.status == 400 and response.error_code == "invalid_grant", "an OAuth error's string `error` is the code (%s)" % response.error_code)
	t._check(response.error_message.begins_with("This device_code is unknown"), "error_description is the message")
	var guest := await client.request_json(HTTPClient.METHOD_GET, "/errors/guest_limit")
	t._check(guest.data is Dictionary and guest.data.get("limit") == "imports_per_install", "an error's body stays readable (a guest_limit's `limit`)")
	client.queue_free()


func _test_key_settings() -> void:
	t._section("sign-in: key handling in settings")
	var settings: Settings = t._settings(t._mock)
	var changes := [0]
	settings.key_changed.connect(func() -> void: changes[0] += 1)
	t._check(not settings.is_signed_in() and settings.key_name() == "", "starts as a guest")
	settings.sign_in(" sk_new ", "Godot plugin on Test Mac")
	t._check(settings.is_signed_in() and settings.api_key() == "sk_new", "sign_in stores the key")
	t._check(settings.key_name() == "Godot plugin on Test Mac", "and the key's name, for the header")
	settings.sign_out()
	t._check(not settings.is_signed_in() and settings.key_name() == "", "sign_out forgets both")
	t._check(changes[0] == 2, "each emits key_changed")
	settings.sign_in("sk_dropped", "Godot plugin on Test Mac")
	settings.drop_rejected_key("sk_dropped")
	t._check(not settings.is_signed_in() and settings.key_name() == "" and changes[0] == 4, "a rejected key is forgotten with its name, and emits key_changed")

	OS.set_environment("SOUNDZA_API_KEY", "sk_env")
	settings.sign_in("sk_stored", "Godot plugin on Test Mac")
	t._check(settings.key_from_env() and settings.key_name() == "", "with SOUNDZA_API_KEY, the stored key's name isn't shown")
	settings.sign_out()
	t._check(settings.is_signed_in() and settings.api_key() == "sk_env", "signing out can't drop SOUNDZA_API_KEY")
	OS.unset_environment("SOUNDZA_API_KEY")


func _test_client_name() -> void:
	t._section("sign-in: client name")
	t._check(DeviceFlow.client_name("Sam's  MacBook") == "Godot plugin on Sam's MacBook", "\"Godot plugin on <machine>\" (%s)" % DeviceFlow.client_name("Sam's  MacBook"))
	t._check(DeviceFlow.client_name("x".repeat(300)).length() == 100, "cut to the 100 characters the server keeps")
	t._check(DeviceFlow.client_name("").begins_with("Godot plugin on ") and DeviceFlow.client_name("").length() > 16, "no machine name falls back to the OS name")
	t._check(not DeviceFlow.machine_name().is_empty(), "this machine has a name (%s)" % DeviceFlow.machine_name())


func _test_flow_approved() -> void:
	t._section("sign-in: approved")
	await _setup_mock({"outcome": "approve", "pending": 2, "interval": 5})
	var settings: Settings = t._settings(t._mock + "/current/v1")
	var client: Client = t._client(settings)
	var flow := DeviceFlow.new(client, settings)
	var waits := []
	flow.wait = _fast_wait(waits)
	var got := {}
	flow.code_ready.connect(func(code: String, url: String) -> void: got["code"] = [code, url])
	flow.finished.connect(func(result: String, message: String) -> void: got["finished"] = [result, message])
	await flow.run("Moon Platformer", "Test Mac")

	var last: Dictionary = await t._last()
	var start: Dictionary = last.get("device_start", {})
	t._check(start.get("client_name") == "Godot plugin on Test Mac", "client_name is \"Godot plugin on <machine>\"")
	t._check(start.get("project_kind") == "game" and start.get("project") == "Moon Platformer", "project_kind is game, project is the Godot project's name")
	t._check(String(last.get("device_start_headers", {}).get("x-soundza-client", "")).begins_with("godot-plugin/"), "the start carries the plugin's client header")
	t._check(not last.get("device_start_headers", {}).has("authorization"), "and no key")
	t._check(got.get("code", [])[0] == "WDJB-MJHT" and String(got.code[1]).ends_with("/activate?code=WDJB-MJHT"), "code_ready gives the code and the link with the code in it")
	t._check(waits == [5.0, 5.0, 5.0], "polls at the server's interval (%s)" % [waits])
	t._check(flow.polls == 3 and last.get("polls", []).size() == 3, "two pending polls, then the key")
	t._check(got.get("finished") == ["signed_in", ""], "finishes signed in")
	t._check(settings.api_key() == MOCK_KEY and settings.key_name() == "Godot plugin on Test Mac", "the key and its name are stored")
	client.queue_free()


func _test_flow_errors() -> void:
	t._section("sign-in: denied, key cap, expired")
	for case: Array in [
		["deny", "denied", ""],
		["key_cap", "denied", "This account has too many keys"],
		["expire", "expired", ""],
	]:
		await _setup_mock({"outcome": case[0], "pending": 1, "interval": 5})
		var settings: Settings = t._settings(t._mock + "/current/v1")
		var client: Client = t._client(settings)
		var flow := DeviceFlow.new(client, settings)
		flow.wait = _fast_wait([])
		var got := []
		flow.finished.connect(func(result: String, message: String) -> void: got.append_array([result, message]))
		await flow.run("Game", "Test Mac")
		t._check(got.size() == 2 and got[0] == case[1] and String(got[1]).begins_with(case[2]), "%s -> %s (%s)" % [case[0], case[1], got])
		t._check(not settings.is_signed_in(), "%s stores no key" % case[0])
		client.queue_free()


func _test_flow_slow_down_and_hiccup() -> void:
	t._section("sign-in: slow_down and a failed poll")
	await _setup_mock({"outcome": "slow_down", "pending": 1, "interval": 5})
	var settings: Settings = t._settings(t._mock + "/current/v1")
	var client: Client = t._client(settings)
	var flow := DeviceFlow.new(client, settings)
	var waits := []
	flow.wait = _fast_wait(waits)
	await flow.run("Game", "Test Mac")
	t._check(waits.size() >= 3 and waits[1] == 10.0, "slow_down's interval is used for the next poll (%s)" % [waits])
	t._check(waits[2] == 10.0, "and a later pending answer doesn't lower it (%s)" % [waits])
	t._check(settings.api_key() == MOCK_KEY, "and the sign-in still finishes")
	settings.sign_out()

	await _setup_mock({"outcome": "hiccup", "pending": 0, "interval": 5})
	flow = DeviceFlow.new(client, settings)
	flow.wait = _fast_wait([])
	var trouble := []
	flow.connection_trouble.connect(func(message: String) -> void: trouble.append(message))
	await flow.run("Game", "Test Mac")
	t._check(trouble.size() == 1, "a poll that fails says so (%s)" % [trouble])
	t._check(flow.state == "signed_in" and settings.api_key() == MOCK_KEY, "and keeps polling until the key comes")
	client.queue_free()


func _test_flow_local_expiry_and_cancel() -> void:
	t._section("sign-in: the code runs out, cancel")
	await _setup_mock({"outcome": "approve", "pending": 100, "interval": 5})
	var settings: Settings = t._settings(t._mock + "/current/v1")
	var client: Client = t._client(settings)
	var flow := DeviceFlow.new(client, settings)
	var now := [1000.0]
	flow.clock = func() -> float: return now[0]
	flow.wait = func(seconds: float) -> void:
		now[0] += 300.0
		await t.process_frame
	await flow.run("Game", "Test Mac")
	t._check(flow.state == "expired" and flow.polls == 1, "stops at expires_in without the server saying so (%d polls)" % flow.polls)

	flow = DeviceFlow.new(client, settings)
	flow.wait = _fast_wait([])
	# Through a weakref: a lambda holding the flow it's connected to would leak both.
	var weak: WeakRef = weakref(flow)
	flow.code_ready.connect(func(_c: String, _u: String) -> void: weak.get_ref().cancel())
	await flow.run("Game", "Test Mac")
	t._check(flow.state == "cancelled" and flow.polls == 0 and not settings.is_signed_in(), "cancel stops before the next poll")
	client.queue_free()


## The poll in flight when the person cancels brings the key back.
func _test_flow_key_after_cancel() -> void:
	t._section("sign-in: a key that arrives after cancel")
	var cases := [
		["still a guest", "", "signed_in", MOCK_KEY],
		["a key typed meanwhile", "sk_typed", "cancelled", "sk_typed"],
	]
	for case: Array in cases:
		await _setup_mock({"outcome": "approve", "pending": 0, "interval": 5, "token_delay": 0.5})
		var settings: Settings = t._settings(t._mock + "/current/v1")
		var client: Client = t._client(settings)
		var flow := DeviceFlow.new(client, settings)
		var weak: WeakRef = weakref(flow)
		var typed: String = case[1]
		# Cancel (and maybe type a key) 0.2 s into the 0.5 s poll.
		flow.wait = func(_seconds: float) -> void:
			await t.process_frame
			t.create_timer(0.2).timeout.connect(func() -> void:
				if not typed.is_empty():
					settings.set_api_key(typed)
				weak.get_ref().cancel())
		await flow.run("Game", "Test Mac")
		t._check(flow.polls == 1 and flow.state == case[2], "%s: finishes %s (%s)" % [case[0], case[2], flow.state])
		t._check(settings.api_key() == case[3], "%s: the stored key is %s" % [case[0], case[3]])
		client.queue_free()

	# Not cancelled, but a key typed while the poll was out: that key wins.
	await _setup_mock({"outcome": "approve", "pending": 0, "interval": 5, "token_delay": 0.5})
	var settings: Settings = t._settings(t._mock + "/current/v1")
	var client: Client = t._client(settings)
	var flow := DeviceFlow.new(client, settings)
	flow.wait = func(_seconds: float) -> void:
		await t.process_frame
		t.create_timer(0.2).timeout.connect(func() -> void: settings.set_api_key("sk_typed"))
	await flow.run("Game", "Test Mac")
	t._check(flow.state == "cancelled" and settings.api_key() == "sk_typed", "a key typed during the flow isn't overwritten")
	client.queue_free()
	await _setup_mock({})


## The plugin turned off mid-sign-in: the client closes and every request
## returns "cancelled". The flow ends quietly, not with "Sign-in failed".
func _test_flow_client_closed() -> void:
	t._section("sign-in: the client closes mid-flow")
	await _setup_mock({"outcome": "approve", "pending": 100, "interval": 5})
	var settings: Settings = t._settings(t._mock + "/current/v1")
	var client: Client = t._client(settings)
	var flow := DeviceFlow.new(client, settings)
	flow.run("Game", "Test Mac")
	client.close()
	await _until(func() -> bool: return flow.state != "starting")
	t._check(flow.state == "cancelled", "while starting: finishes cancelled (%s)" % flow.state)
	client.queue_free()

	await _setup_mock({"outcome": "approve", "pending": 100, "interval": 5, "token_delay": 0.5})
	client = t._client(settings)
	flow = DeviceFlow.new(client, settings)
	var weak_client: WeakRef = weakref(client)
	flow.wait = func(_seconds: float) -> void:
		await t.process_frame
		t.create_timer(0.2).timeout.connect(func() -> void: weak_client.get_ref().close())
	await flow.run("Game", "Test Mac")
	t._check(flow.polls == 1 and flow.state == "cancelled", "while polling: finishes cancelled after one poll (%s, %d polls)" % [flow.state, flow.polls])
	client.queue_free()
	await _setup_mock({})


## A key typed into Editor Settings while a sign-in runs: the flow stops and
## what was waiting runs with that key, after signed_in.
func _test_typed_key_wins() -> void:
	t._section("sign-in: a typed key wins over a running sign-in")
	await _setup_mock({"outcome": "approve", "pending": 100, "interval": 5})
	var settings: Settings = t._settings(t._mock + "/current/v1")
	var client: Client = t._client(settings)
	var sign_in := _sign_in(client, settings)
	var order := []
	sign_in.signed_in.connect(func() -> void: order.append("signed_in"))
	sign_in.retry_after_sign_in(func() -> void: order.append("action:" + settings.api_key()), "x")
	sign_in.panel.get_ok_button().pressed.emit()
	await _until(func() -> bool: return sign_in.panel.step == "waiting")
	var flow := sign_in.flow
	settings.set_api_key("sk_typed")
	t._check(order == ["signed_in", "action:sk_typed"], "signed_in, then the action with the typed key (%s)" % [order])
	t._check(sign_in.flow == null and sign_in.waiting_count() == 0, "the running flow is dropped")
	await _until(func() -> bool: return flow.state == "cancelled")
	t._check(flow.state == "cancelled" and settings.api_key() == "sk_typed", "and stops, leaving the typed key")
	await t.process_frame
	t._check(not sign_in.panel.visible, "the panel closes")
	settings.set_api_key("sk_typed")
	t._check(order.size() == 2, "the same key again does nothing")
	sign_in.queue_free()
	client.queue_free()


func _test_flow_offline_start() -> void:
	t._section("sign-in: can't start")
	var settings: Settings = t._settings(DEAD_URL)
	var client: Client = t._client(settings)
	var flow := DeviceFlow.new(client, settings)
	var got := []
	flow.finished.connect(func(result: String, message: String) -> void: got.append_array([result, message]))
	await flow.run("Game", "Test Mac")
	t._check(got.size() == 2 and got[0] == "failed" and got[1] == "Can't reach soundza. Check your connection.", "offline -> failed, says why (%s)" % [got])
	client.queue_free()


func _test_panel_steps() -> void:
	t._section("sign-in panel")
	await _setup_mock({"outcome": "deny", "pending": 1, "interval": 5})
	var settings: Settings = t._settings(t._mock + "/current/v1")
	var client: Client = t._client(settings)
	var sign_in := _sign_in(client, settings)
	var opened: Array = sign_in.get_meta("opened")
	sign_in.open()
	var panel := sign_in.panel
	t._check(panel.visible and panel.step == "intro", "open() shows the panel")
	t._check(panel.reason_text() == "" and panel.resume_text() == "", "with no reason and nothing to resume when asked for")
	t._check(panel.primary_text() == "Sign in with your browser", "the main button signs in")
	panel.get_ok_button().pressed.emit()
	await _until(func() -> bool: return panel.step == "failed")
	t._check(opened.size() == 1 and String(opened[0]).ends_with("?code=WDJB-MJHT"), "the browser opens the link with the code")
	t._check(panel.status_text().begins_with("Sign-in was denied"), "a denied sign-in says so (%s)" % panel.status_text())
	t._check(panel.primary_text() == "Try again", "and offers to try again")

	await _setup_mock({"outcome": "approve", "pending": 100, "interval": 5})
	panel.get_ok_button().pressed.emit()
	await _until(func() -> bool: return panel.step == "waiting")
	t._check(panel.code_text() == "WDJB-MJHT", "the code shows while waiting")
	t._check(panel.primary_text() == "Open the page again", "the main button opens the page again")
	panel.get_ok_button().pressed.emit()
	t._check(opened.size() == 3 and opened[2] == opened[1], "and does")
	var flow := sign_in.flow
	panel.cancel_button().pressed.emit()
	t._check(sign_in.flow == null, "Cancel drops the flow at once")
	await t.process_frame
	t._check(not panel.visible, "and closes the panel")
	sign_in.open()
	t._check(panel.visible and panel.step == "intro", "reopening straight away starts fresh (%s)" % panel.step)
	await _until(func() -> bool: return flow.state == "cancelled")
	t._check(flow.state == "cancelled" and panel.step == "intro", "the old flow stops polling and leaves the new panel alone")
	sign_in.cancel()
	t._check(not settings.is_signed_in(), "with no key")
	sign_in.queue_free()
	client.queue_free()


func _test_guest_limit_retry() -> void:
	t._section("sign-in: a guest at a limit carries on after signing in")
	await _setup_mock({"outcome": "approve", "pending": 1, "interval": 5})
	var screen: Control = await t._screen("guest")
	var client: Client = screen._config._client
	var settings: Settings = client._settings
	var sign_in := _sign_in(client, settings)
	var path := "user://soundza_tests/blocked_import.wav"
	var done := []
	# Stands in for Add: it registers itself to run again after sign-in.
	# (Lambdas capture locals by value, so it finds itself through an array.)
	var import_sound := []
	import_sound.append(func() -> bool:
		var response := await client.download_to(t._mock + "/guest/v1/sounds/limited/file", path)
		if response.error_code == "guest_limit":
			sign_in.retry_after_sign_in(import_sound[0], "Coin Pickup goes on CoinSound", "", "Coin Pickup is on CoinSound.")
			return false
		done.append(response)
		return true)
	var confirmed := []
	sign_in.confirmed.connect(func(text: String, toasted: bool) -> void: confirmed.append([text, toasted]))
	await import_sound[0].call()

	var panel := sign_in.panel
	t._check(panel.visible and panel.step == "sign_up", "guest_limit opens the sign-up pop-up")
	t._check(panel.heading_text().contains("Sign up free to keep adding"), "headed in our words, not the server's (%s)" % panel.heading_text())
	t._check(panel.pitch_text() == "A free account gets you 500 sounds a week and 250 AI sounds, for any game, commercial too.", "says what a free account gets")
	t._check(panel.primary_text() == "Sign up free" and panel.cancel_button().text == "Not now", "Sign up free or Not now")
	t._check(panel.sign_in_link().is_visible_in_tree() and panel.sign_in_link().text == "Sign in", "with \"Already have an account? Sign in\"")
	t._check(panel.resume_text() == "Coin Pickup goes on CoinSound as soon as you're in.", "and what will carry on (%s)" % panel.resume_text())
	t._check(sign_in.waiting_count() == 1 and done.is_empty(), "the import waits")

	panel.get_ok_button().pressed.emit()
	await _until(func() -> bool: return not done.is_empty())
	t._check(settings.api_key() == MOCK_KEY, "signing in stores the key")
	t._check(not panel.visible and sign_in.waiting_count() == 0, "the panel closes")
	t._check(done.size() == 1 and done[0].ok and FileAccess.file_exists(path), "the import runs again by itself and finishes")
	var last: Dictionary = await t._last()
	t._check(last.get("file_headers", {}).get("authorization") == "Bearer " + MOCK_KEY, "with the new key")
	await _until(func() -> bool: return not confirmed.is_empty())
	t._check(confirmed.size() == 1 and confirmed[0][0] == "Coin Pickup is on CoinSound.", "and confirms it once done (%s)" % [confirmed])

	var ran := []
	sign_in.retry_after_sign_in(func() -> void: ran.append(1), "x")
	t._check(ran == [1] and not panel.visible, "registering while signed in runs the action at once")

	settings.sign_out()
	var dropped := []
	sign_in.retry_after_sign_in(func() -> void: dropped.append(1), "Laser goes into your project", "import:snd_laser")
	t._check(panel.visible and sign_in.waiting_count() == 1, "registering as a guest opens the panel")
	sign_in.retry_after_sign_in(func() -> void: dropped.append(1), "Laser goes into your project", "import:snd_laser")
	t._check(sign_in.waiting_count() == 1, "the same action asked twice waits once")
	panel.cancel_button().pressed.emit()
	t._check(sign_in.waiting_count() == 0 and dropped.is_empty(), "closing the panel drops what was waiting")
	import_sound.clear()
	sign_in.queue_free()
	await t._free_screen(screen)


func _test_account_bar() -> void:
	t._section("sign-in: the account line at the foot of the tab")
	var settings: Settings = t._settings(t._mock + "/current/v1")
	var client: Client = t._client(settings)
	var sign_in := _sign_in(client, settings)
	var bar := AccountBar.new(settings, sign_in, client)
	t.root.add_child(bar)
	t._check(bar.shown() == "Sign in free: 500 sounds a week", "a guest sees what a free account gets, no count (%s)" % bar.shown())
	bar.set_context("make")
	t._check(bar.shown() == "Sign in free: 250 AI sounds a week", "on Make with AI (%s)" % bar.shown())
	bar.set_context("music")
	t._check(bar.shown() == "Sign in free: 15 music loops a week", "on a music loop (%s)" % bar.shown())
	bar.set_context("sounds")
	# The numbers follow the config's `account` block, with today's as the fallback.
	Words.set_account({"sounds_week": 600, "ai_sounds_week": 300, "music_loops_week": 20})
	bar.set_context("music")
	t._check(bar.shown() == "Sign in free: 20 music loops a week", "the footer takes the config's numbers (%s)" % bar.shown())
	t._check(Words.sign_up_body() == "A free account gets you 600 sounds a week and 300 AI sounds, for any game, commercial too.", "and so does the pop-up (%s)" % Words.sign_up_body())
	Words.set_account({"sounds_week": "lots"})
	t._check(Words.footer_offer("sounds") == "Sign in free: 500 sounds a week", "an odd value falls back to today's number")
	Words.set_account(null)
	bar.set_context("sounds")
	t._check(bar.shown() == "Sign in free: 500 sounds a week", "no account block: today's numbers (%s)" % bar.shown())
	settings.sign_in("sk_x", "Godot plugin on Test Mac")
	t._check(bar.shown() == "Signed in · Account ↗", "signed in with a plugin key: no machine name, no count (%s)" % bar.shown())
	settings.sign_in("sk_x", "Mossbyte Games")
	t._check(bar.shown() == "Signed in · Mossbyte Games · Account ↗", "a named key shows its name (%s)" % bar.shown())
	settings.sign_in("sk_x", "Godot plugin on Test Mac")
	client.allowance_seen.emit("downloads_per_week", 400, 500)
	t._check(bar.near_limit_text() == "", "far from the weekly limit, no count")
	client.allowance_seen.emit("downloads_per_week", 40, 500)
	t._check(bar.near_limit_text() == "40 sounds left this week", "near it, a count (%s)" % bar.near_limit_text())
	client.allowance_seen.emit("searches_per_minute", 1, 60)
	t._check(bar.near_limit_text() == "40 sounds left this week", "a per-minute window doesn't change it")
	bar.account_link().pressed.emit()
	var opened: Array = sign_in.get_meta("opened")
	t._check(opened == [SignIn.KEYS_PAGE], "Account opens soundza.com/developers/keys")
	var menu := bar.account_menu()
	t._check(menu.get_item_text(0) == "Your key is Godot plugin on Test Mac.", "the menu names the key (%s)" % menu.get_item_text(0))
	var signed_out := []
	sign_in.signed_out.connect(func() -> void: signed_out.append(1))
	menu.id_pressed.emit(AccountBar.Item.SIGN_OUT)
	t._check(not settings.is_signed_in() and bar.shown().begins_with("Sign in free: ") and signed_out == [1], "Sign out forgets the key and shows the guest line again")
	t._check(bar.near_limit_text() == "", "and no count")

	sign_in.confirmed.emit("Coin Pickup is on CoinSound.", false)
	t._check(bar.status_text() == "Coin Pickup is on CoinSound.", "without a toast (4.3), the line confirms what finished")
	sign_in.confirmed.emit("Laser is in your project.", true)
	t._check(bar.status_text() == "Coin Pickup is on CoinSound.", "a toast already said it: not repeated")
	bar.show_status("")

	OS.set_environment("SOUNDZA_API_KEY", "sk_env")
	bar.refresh()
	var sign_out_index := menu.get_item_index(AccountBar.Item.SIGN_OUT)
	t._check(bar.shown() == "Signed in · Account ↗" and menu.is_item_disabled(sign_out_index), "with SOUNDZA_API_KEY, signed in and Sign out is off")
	OS.unset_environment("SOUNDZA_API_KEY")
	bar.queue_free()
	sign_in.queue_free()
	client.queue_free()


# --- helpers -------------------------------------------------------------------

## A SignIn that records the links it would open instead of opening them, and
## doesn't wait between polls.
func _sign_in(client: Client, settings: Settings) -> SignIn:
	var sign_in := SignIn.new(client, settings)
	var opened := []
	sign_in.set_meta("opened", opened)
	sign_in.open_url = func(url: String) -> void: opened.append(url)
	sign_in.flow_wait = _fast_wait([])
	t.root.add_child(sign_in)
	return sign_in


## A DeviceFlow.wait that records the interval and waits one frame.
func _fast_wait(record: Array) -> Callable:
	return func(seconds: float) -> void:
		record.append(seconds)
		await t.process_frame


func _setup_mock(setup: Dictionary) -> void:
	var full := {"token_delay": 0}
	full.merge(setup, true)
	var client: Client = t._client(t._settings(t._mock))
	await client.request_json(HTTPClient.METHOD_POST, "/_mock/sign_in", {}, full)
	client.queue_free()


func _until(condition: Callable) -> void:
	await t._wait_until(condition)
