@tool
extends RefCounted
## One device sign-in (format C3), the way `gh auth login` works:
##
## 1. POST /v1/auth/device with the client name, "game" and the project name.
##    The answer has a secret device_code, a short user_code, the /activate
##    link, expires_in (600 s) and interval (5 s).
## 2. The person opens the link and approves. Meanwhile this polls
##    POST /v1/auth/token {"device_code"} every `interval` seconds. Until a
##    decision it answers 400 with an OAuth error (RFC 8628):
##      authorization_pending  keep polling
##      slow_down              polling too fast: use the `interval` it sends
##      expired_token          the code ran out
##      access_denied          turned down, or the account is at its key cap
##      invalid_grant          unknown or already used
## 3. On approval the poll answers {access_token, token_type, key_prefix,
##    name} once, and the key is stored.
## The fields and errors are read from src/server/public-api/device-sign-in.ts.
##
## Losing the connection while polling isn't the end: it keeps trying until
## the code expires.

## The code to show and the page to open.
signal code_ready(user_code: String, verification_url: String)
## A poll couldn't reach soundza; it's still trying.
signal connection_trouble(message: String)
## The flow ended. `result` is one of the RESULT_ values.
signal finished(result: String, message: String)

const Client := preload("../../api/client.gd")
const Settings := preload("../../settings.gd")
const Words := preload("../words.gd")

const RESULT_SIGNED_IN := "signed_in"
const RESULT_EXPIRED := "expired"
const RESULT_DENIED := "denied"
const RESULT_CANCELLED := "cancelled"
const RESULT_FAILED := "failed"

## /activate shows Godot wording only for names that start with exactly this
## (src/lib/sign-in-wording.ts).
const CLIENT_NAME_PREFIX := "Godot plugin on "
## The server keeps 100 characters of the name.
const MAX_CLIENT_NAME := 100
## Used when the server's answer has none. RFC 8628 says 5.
const DEFAULT_INTERVAL_SEC := 5.0
## RFC 8628 §3.5: slow_down without an interval means add 5 seconds.
const SLOW_DOWN_STEP_SEC := 5.0
## Polling never goes faster than this, whatever an answer says.
const MIN_INTERVAL_SEC := 1.0

var state := "idle"
var user_code := ""
var verification_url := ""
## Seconds between polls, as the server last set it.
var interval := DEFAULT_INTERVAL_SEC
## How many polls were sent, for the tests.
var polls := 0

## Waits `seconds`; the tests replace it to run fast. Must be awaitable.
var wait: Callable
## Seconds since the epoch; the tests replace it to expire a code.
var clock := Callable(Time, "get_unix_time_from_system")

var _client: Client
var _settings: Settings
var _cancelled := false
## The stored key when the flow started, so a key set meanwhile is never
## overwritten.
var _key_at_start := ""
## True while this flow writes its key, so sign_in.gd can tell its own
## key_changed from a key typed into Editor Settings.
var storing_key := false
var _expires_at := 0.0


func _init(client: Client, settings: Settings) -> void:
	_client = client
	_settings = settings
	wait = _wait_seconds


## Starts the sign-in and returns when it has finished (see `finished`).
func run(project_name: String, machine: String) -> void:
	state = "starting"
	_key_at_start = _settings.api_key()
	var start := await _client.request_json(HTTPClient.METHOD_POST, "/auth/device", {}, {
		"client_name": client_name(machine),
		"project_kind": "game",
		"project": project_name.strip_edges().left(160),
	})
	# "cancelled" from the client: it closed, so the plugin is being turned off.
	if _cancelled or start.error_code == "cancelled":
		_finish(RESULT_CANCELLED, "")
		return
	if not start.ok:
		_finish(RESULT_FAILED, _start_failure(start))
		return
	var data: Dictionary = start.data if start.data is Dictionary else {}
	var device_code: Variant = data.get("device_code")
	var code: Variant = data.get("user_code")
	var url: Variant = data.get("verification_uri_complete")
	if not url is String:
		url = data.get("verification_uri")
	if not (device_code is String and code is String and url is String) or device_code.is_empty():
		_finish(RESULT_FAILED, "Sign-in got a reply it couldn't read. Try again in a few minutes.")
		return
	if not is_safe_url(url):
		_finish(RESULT_FAILED, "The sign-in link looked wrong, so it wasn't opened. Try again in a few minutes.")
		return
	user_code = code
	verification_url = url
	interval = _seconds(data.get("interval"), DEFAULT_INTERVAL_SEC)
	_expires_at = clock.call() + _seconds(data.get("expires_in"), 600.0)
	state = "waiting"
	code_ready.emit(user_code, verification_url)

	while true:
		await wait.call(interval)
		# The client is gone once the plugin is turned off.
		if _cancelled or not is_instance_valid(_client):
			_finish(RESULT_CANCELLED, "")
			return
		if clock.call() >= _expires_at:
			_finish(RESULT_EXPIRED, "")
			return
		polls += 1
		var poll := await _client.request_json(HTTPClient.METHOD_POST, "/auth/token", {}, {"device_code": device_code})
		var body: Dictionary = poll.data if poll.data is Dictionary else {}
		if not poll.ok and (_cancelled or poll.error_code == "cancelled"):
			_finish(RESULT_CANCELLED, "")
			return
		if poll.ok:
			var key: Variant = body.get("access_token")
			if not key is String or key.is_empty():
				_finish(RESULT_FAILED, "Sign-in got a reply it couldn't read. Try again in a few minutes.")
				return
			# A key set some other way since the flow started wins, and a
			# cancelled flow's key is kept only while the person is still a
			# guest (the code is used up, so they did approve). A dropped key
			# stays on the account, listed at soundza.com/developers/keys;
			# there's nothing to undo here.
			if _settings.api_key() != _key_at_start or (_cancelled and _settings.is_signed_in()):
				_finish(RESULT_CANCELLED, "")
				return
			var key_name: Variant = body.get("name")
			storing_key = true
			_settings.sign_in(key, key_name if key_name is String else "")
			storing_key = false
			_finish(RESULT_SIGNED_IN, "")
			return
		match poll.error_code:
			"authorization_pending":
				# Never lower it: a slow_down increase lasts (RFC 8628 §3.5).
				interval = maxf(interval, _seconds(body.get("interval"), interval))
			"slow_down":
				interval = _seconds(body.get("interval"), interval + SLOW_DOWN_STEP_SEC)
			"expired_token":
				_finish(RESULT_EXPIRED, "")
				return
			"access_denied":
				Words.log_details(poll, "sign-in")
				_finish(RESULT_DENIED, Words.line("access_denied", poll.data))
				return
			"invalid_grant":
				_finish(RESULT_EXPIRED, "")
				return
			"offline", "server_error", "bad_response", "rate_limited":
				connection_trouble.emit("Can't reach soundza. Still trying.")
			_:
				if poll.status >= 500:
					connection_trouble.emit("Can't reach soundza. Still trying.")
				else:
					_finish(RESULT_FAILED, "Sign-in failed. Try again.")
					return


## Only https links go to the browser (plus http on this machine, for local
## servers): OS.shell_open would also run a file:// path or a custom scheme.
static func is_safe_url(url: String) -> bool:
	var sep := url.find("://")
	if sep <= 0:
		return false
	var scheme := url.left(sep).to_lower()
	var rest := url.substr(sep + 3)
	var end := rest.length()
	for c in ["/", "?", "#"]:
		var at := rest.find(c)
		if at != -1 and at < end:
			end = at
	var authority := rest.left(end)
	# No userinfo ("soundza.com@evil.com") and nothing odd in the host part.
	for bad in ["@", "\\", " ", "\t"]:
		if authority.contains(bad):
			return false
	var host := authority
	if authority.begins_with("["):
		var close := authority.find("]")
		if close == -1:
			return false
		host = authority.left(close + 1)
	elif authority.contains(":"):
		host = authority.left(authority.find(":"))
	var port := authority.substr(host.length())
	if not port.is_empty() and not (port.begins_with(":") and port.substr(1).is_valid_int()):
		return false
	if host.is_empty():
		return false
	if scheme == "https":
		return true
	return scheme == "http" and host.to_lower() in ["localhost", "127.0.0.1", "[::1]"]


## Stops polling. `finished` fires with "cancelled" once the current wait or
## request ends.
func cancel() -> void:
	_cancelled = true


## "Godot plugin on <machine>", cut to what the server keeps.
static func client_name(machine: String) -> String:
	var cleaned := " ".join(machine.strip_edges().split(" ", false))
	if cleaned.is_empty():
		cleaned = OS.get_name()
	return (CLIENT_NAME_PREFIX + cleaned).left(MAX_CLIENT_NAME)


## The computer's name, for the client name: COMPUTERNAME on Windows, the Mac's
## Computer Name, the hostname on Linux, else the OS name.
static func machine_name() -> String:
	for variable in ["COMPUTERNAME", "HOSTNAME"]:
		var value := OS.get_environment(variable).strip_edges()
		if not value.is_empty():
			return value
	var output := []
	if OS.get_name() == "macOS" and OS.execute("scutil", ["--get", "ComputerName"], output) == 0 and not output.is_empty():
		var mac := String(output[0]).strip_edges()
		if not mac.is_empty():
			return mac
	if FileAccess.file_exists("/etc/hostname"):
		var host := FileAccess.get_file_as_string("/etc/hostname").strip_edges()
		if not host.is_empty():
			return host
	return OS.get_name()


func _finish(result: String, message: String) -> void:
	state = result
	finished.emit(result, message)


func _start_failure(response: Client.Response) -> String:
	Words.log_details(response, "sign-in")
	if response.error_code in ["offline", "rate_limited"]:
		return Words.line(response.error_code, response.data, "sign_in")
	return "Couldn't start sign-in. Try again in a moment."


static func _seconds(value: Variant, fallback: float) -> float:
	if value is int or value is float:
		return maxf(float(value), MIN_INTERVAL_SEC)
	return fallback


func _wait_seconds(seconds: float) -> void:
	await (Engine.get_main_loop() as SceneTree).create_timer(seconds).timeout
