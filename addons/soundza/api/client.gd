@tool
extends Node
## Talks to the Soundza API. Add it to the tree (HTTPRequest nodes need one),
## then await request_json() or download_to().
##
## When it leaves the tree (the plugin is turned off) it cancels every request
## still running, and each one returns at once with error_code "cancelled",
## so nothing is left waiting on a freed HTTPRequest.
##
## Every request to the API carries the client and install headers, and the
## key when there is one. Errors come back as Response.error_code using the
## API's {"error": {"code", "message"}} shape, and the ones the rest of the
## plugin reacts to are also emitted as signals.

## A guest hit a guest limit; the sign-in panel should open (G5).
signal guest_limit(response: Response)
signal rate_limited(response: Response)
## The key was invalid or revoked. If it was the stored key, it's been dropped.
signal key_rejected(response: Response)
## Soundza couldn't be reached at all.
signal offline(response: Response)
signal server_error(response: Response)
## An API answer carried X-RateLimit-* headers (signed in): what's left of
## `policy`'s window. The footer shows a count near a weekly limit.
signal allowance_seen(policy: String, remaining: int, limit: int)
## A pooled HTTPRequest was returned; wakes a request waiting for one.
signal _slot_freed

const Settings := preload("../settings.gd")

const POOL_SIZE := 4
const TIMEOUT_SEC := 30.0
const DOWNLOAD_TIMEOUT_SEC := 300.0
const MAX_REDIRECTS := 5
## fetch_bytes() refuses bodies bigger than this (a preview MP3 is well under).
const MAX_FETCH_BYTES := 32 * 1024 * 1024


## A fetch_bytes() call that can be cancelled.
class FetchJob extends RefCounted:
	var cancelled := false
	## The HTTPRequest in use, while there is one.
	var http: HTTPRequest = null


class Response extends RefCounted:
	var ok := false
	## HTTP status, or 0 when no answer came back.
	var status := 0
	## The parsed JSON body: the result when ok, the error body when not
	## (null when there was no JSON).
	var data: Variant = null
	## "" when ok. Otherwise the API's code, or "offline", "server_error",
	## "bad_response" or "http_<status>".
	var error_code := ""
	var error_message := ""
	## From the API's X-RateLimit-* headers: "" and -1 when it sent none.
	var limit_policy := ""
	var limit_remaining := -1
	var limit_total := -1


var _settings: Settings
var _version: String
var _idle: Array[HTTPRequest] = []
## res:// path -> the HTTPRequest downloading to it (download_progress()).
var _downloads := {}
## Set when the client leaves the tree: no new requests start.
var _closed := false


func _init(settings: Settings, plugin_version: String) -> void:
	_settings = settings
	_version = plugin_version
	name = "SoundzaClient"
	# Built here, not in _ready: a parent's _enter_tree can call us before our
	# _ready runs (the plugin fetches the config from its _enter_tree).
	for i in POOL_SIZE:
		var http := HTTPRequest.new()
		# Without a thread, cancel_request() returns at once; with one it waits
		# for the thread, which froze the editor until a slow host answered
		# (on a cancelled preview, or turning the plugin off mid-request).
		# Only download_to() uses one, for large files.
		http.use_threads = false
		add_child(http)
		_idle.append(http)


func _exit_tree() -> void:
	close()


## Cancels every request in flight; each returns with error_code "cancelled".
## Requests made after this return "cancelled" too. Called when the client
## leaves the tree, while the nodes waiting on it still exist.
func close() -> void:
	if _closed:
		return
	_closed = true
	# Wakes requests waiting for a free HTTPRequest; _acquire() gives them none.
	_slot_freed.emit()
	for child in get_children():
		var http := child as HTTPRequest
		if http == null or _idle.has(http):
			continue
		http.cancel_request()
		# cancel_request() doesn't emit request_completed; the waiting _send
		# needs it to return (see cancel()).
		http.request_completed.emit(HTTPRequest.RESULT_CANT_CONNECT, 0, PackedStringArray(), PackedByteArray())


## "godot-plugin/1.0.0 godot/4.3.0". Godot's own version string has spaces
## ("4.3-stable (official)"), so it's rebuilt from the numbers. With a
## `source` (where in the editor a search started: "inspector", "palette",
## "filesystem") it ends " from/<source>"; the API keeps the header as sent on
## ApiRequest.client, so plugin searches can be counted by where they began.
func client_header(source := "") -> String:
	var header := "godot-plugin/%s godot/%s" % [_version, godot_version()]
	return header if source.is_empty() else "%s from/%s" % [header, source]


static func godot_version() -> String:
	var info := Engine.get_version_info()
	var version := "%d.%d.%d" % [info.major, info.minor, info.patch]
	if info.status != "stable":
		version += "-" + String(info.status)
	return version


## Our headers for a request that sends `key` ("" for none).
func headers(key: String, source := "") -> PackedStringArray:
	var out := PackedStringArray([
		"X-Soundza-Client: " + client_header(source),
		"X-Soundza-Install: " + _settings.install_id(),
	])
	if not key.is_empty():
		out.append("Authorization: Bearer " + key)
	return out


## GET/POST a path under the base URL ("/sounds", {"q": "jump"}). `source`:
## see client_header(). `timeout_sec` is for calls the server holds open on
## purpose: POST /music waits up to 55 s for the track before answering (G6).
## `key_override` replaces the stored key ("" sends none): G6 polls a job with
## the key that started it, since the server finds a guest's job by address
## and a keyed one by account.
func request_json(method: HTTPClient.Method, path: String, query := {}, body: Variant = null, source := "", timeout_sec := TIMEOUT_SEC, key_override: Variant = null) -> Response:
	var url: String = _settings.base_url() + path
	if not query.is_empty():
		url += "?" + _query_string(query)
	var payload := "" if body == null else JSON.stringify(body)
	var key: String = _settings.api_key() if key_override == null else String(key_override)

	var http := await _acquire()
	if http == null:
		return _cancelled_response()
	http.download_file = ""
	http.timeout = timeout_sec
	var sent := await _send(http, url, method, payload, key, PackedStringArray(["Accept: application/json"]), true, null, source)
	_release(http)
	var response: Response = sent.response if sent.response != null else _to_response(sent.result, sent.status, sent.body)
	_note_allowance(response, sent)
	_emit_for(response, key)
	return response


## How far download_to(…, `path`) has got: [bytes so far, total bytes or -1
## when the server didn't say], or [] when nothing is downloading to `path`.
## 0 bytes so far: the server hasn't started answering (converting a long
## track to OGG takes a while).
func download_progress(path: String) -> Array:
	var http: Variant = _downloads.get(path)
	if not (http is HTTPRequest and is_instance_valid(http)):
		return []
	return [http.get_downloaded_bytes(), http.get_body_size()]


## Saves a file straight to disk. Writes to <path>.part, then swaps it in, so
## a failed download never leaves a half file or loses the file already there.
func download_to(url: String, path: String) -> Response:
	var part := path + ".part"
	var key := _settings.api_key()

	var http := await _acquire()
	if http == null:
		return _cancelled_response()
	http.download_file = part
	http.timeout = DOWNLOAD_TIMEOUT_SEC
	http.use_threads = true
	_downloads[path] = http
	var sent := await _send(http, url, HTTPClient.METHOD_GET, "", key, PackedStringArray())
	_downloads.erase(path)
	http.use_threads = false
	http.download_file = ""
	_release(http)

	var response: Response = sent.response
	if response == null:
		var ok: bool = sent.result == HTTPRequest.RESULT_SUCCESS and sent.status >= 200 and sent.status < 300
		# On an error the body went to the file; read it back for the error code.
		var body := PackedByteArray() if ok else FileAccess.get_file_as_bytes(part)
		response = _to_response(sent.result, sent.status, body, false)
	if response.ok:
		var err := _replace_file(part, path)
		if err != OK:
			response.ok = false
			response.error_code = "write_failed"
			response.error_message = "Couldn't save %s (error %d)." % [path, err]
	DirAccess.remove_absolute(part)
	_note_allowance(response, sent)
	_emit_for(response, key)
	return response


## Fetches a URL into memory (preview MP3s) and returns the bytes as
## Response.data. Sends no headers at all, not even to the API, and never the
## key: preview links point at another host (format C4). Emits none of the
## client's signals, so a storage host that's down never reads as Soundza
## being offline. A non-2xx answer or a body over MAX_FETCH_BYTES is
## "preview_unavailable"; a cancelled fetch is "cancelled".
##
## Pass a FetchJob to be able to cancel() it: that stops the transfer and
## frees its HTTPRequest for other requests at once.
func fetch_bytes(url: String, job: FetchJob = null) -> Response:
	if job == null:
		job = FetchJob.new()
	var http := await _acquire()
	if http == null:
		return _cancelled_response()
	if job.cancelled:
		_release(http)
		return _cancelled_response()
	job.http = http
	http.download_file = ""
	http.timeout = TIMEOUT_SEC
	http.body_size_limit = MAX_FETCH_BYTES
	var sent := await _send(http, url, HTTPClient.METHOD_GET, "", "", PackedStringArray(), false, job)
	job.http = null
	http.body_size_limit = -1
	_release(http)
	if job.cancelled:
		return _cancelled_response()
	var response: Response = sent.response
	if response != null:
		return response
	if sent.result == HTTPRequest.RESULT_BODY_SIZE_LIMIT_EXCEEDED or (sent.result == HTTPRequest.RESULT_SUCCESS and (sent.status < 200 or sent.status >= 300)):
		response = Response.new()
		response.status = sent.status
		response.error_code = "preview_unavailable"
		response.error_message = "The preview isn't available."
		return response
	response = _to_response(sent.result, sent.status, sent.body, false)
	if response.ok:
		response.data = sent.body
	return response


## Stops a fetch_bytes() call. It returns with error_code "cancelled".
func cancel(job: FetchJob) -> void:
	if job == null or job.cancelled:
		return
	job.cancelled = true
	var http: HTTPRequest = job.http
	if http != null:
		http.cancel_request()
		# cancel_request() doesn't emit request_completed; the waiting _send
		# needs it to return and give the HTTPRequest back.
		http.request_completed.emit(HTTPRequest.RESULT_CANT_CONNECT, 0, PackedStringArray(), PackedByteArray())


## Sends a request, following redirects ourselves (HTTPRequest's own redirects
## would re-send our headers, key included, to whatever host the Location
## names). Our headers, and `extra`, only go to URLs under the base URL; a
## signed storage link gets no headers at all, and with `ours` false nothing does.
## Returns {result, status, body} from the last hop, or {response} when the
## request couldn't be made.
func _send(http: HTTPRequest, url: String, method: HTTPClient.Method, payload: String, key: String, extra: PackedStringArray, ours := true, job: FetchJob = null, source := "") -> Dictionary:
	http.max_redirects = 0
	# The API hop's X-RateLimit-* headers (a file's 302 carries them; the storage hop doesn't).
	var allowance := {}
	for hop in MAX_REDIRECTS + 1:
		var request_headers := PackedStringArray()
		if ours and is_api_url(url):
			request_headers = headers(key, source) + extra
			if not payload.is_empty():
				request_headers.append("Content-Type: application/json")
		var err := http.request(url, request_headers, method, payload)
		if err != OK:
			return {"response": _offline_response("Couldn't start the request (error %d)." % err)}
		var result: Array = await http.request_completed
		if _closed or (job != null and job.cancelled):
			return {"response": _cancelled_response()}
		var status: int = result[1]
		if ours and is_api_url(url):
			allowance = _allowance_of(result[2], allowance)
		var location := _header(result[2], "location")
		# With max_redirects at 0, HTTPRequest reports a 3xx as REDIRECT_LIMIT_REACHED.
		var redirected: bool = result[0] in [HTTPRequest.RESULT_SUCCESS, HTTPRequest.RESULT_REDIRECT_LIMIT_REACHED] \
			and status in [301, 302, 303, 307, 308] and not location.is_empty()
		if not redirected:
			return {"result": result[0], "status": status, "body": result[3], "response": null, "allowance": allowance}
		url = resolve_url(url, location)
		# 303, and 301/302 after a POST, turn into a GET as browsers do.
		if status == 303 or (status in [301, 302] and method != HTTPClient.METHOD_GET):
			method = HTTPClient.METHOD_GET
			payload = ""
	var response := Response.new()
	response.error_code = "too_many_redirects"
	response.error_message = "Soundza redirected more than %d times." % MAX_REDIRECTS
	return {"response": response}


## True for URLs under the base URL: the only ones that get our headers.
func is_api_url(url: String) -> bool:
	return url.begins_with(_settings.base_url() + "/")


## A Location header resolved against the URL that sent it.
static func resolve_url(from: String, location: String) -> String:
	if location.begins_with("http://") or location.begins_with("https://"):
		return location
	var scheme_end := from.find("://") + 3
	var path_start := from.find("/", scheme_end)
	var origin := from if path_start == -1 else from.substr(0, path_start)
	if location.begins_with("//"):
		return from.substr(0, scheme_end - 2) + location
	if location.begins_with("/"):
		return origin + location
	var path := "/" if path_start == -1 else from.substr(path_start).split("?")[0].split("#")[0]
	return origin + path.get_base_dir().trim_suffix("/") + "/" + location


## `previous` with the X-RateLimit-* headers of `response_headers` on top, when they're there.
static func _allowance_of(response_headers: PackedStringArray, previous: Dictionary) -> Dictionary:
	var policy := _header(response_headers, "x-ratelimit-policy")
	var remaining := _header(response_headers, "x-ratelimit-remaining")
	var limit := _header(response_headers, "x-ratelimit-limit")
	if policy.is_empty() or not remaining.is_valid_int() or not limit.is_valid_int():
		return previous
	return {"policy": policy, "remaining": remaining.to_int(), "limit": limit.to_int()}


func _note_allowance(response: Response, sent: Dictionary) -> void:
	var allowance: Variant = sent.get("allowance")
	if not allowance is Dictionary or allowance.is_empty():
		return
	response.limit_policy = allowance.policy
	response.limit_remaining = allowance.remaining
	response.limit_total = allowance.limit
	allowance_seen.emit(response.limit_policy, response.limit_remaining, response.limit_total)


static func _header(response_headers: PackedStringArray, name: String) -> String:
	for line in response_headers:
		var colon := line.find(":")
		if colon > 0 and line.substr(0, colon).strip_edges().to_lower() == name:
			return line.substr(colon + 1).strip_edges()
	return ""


## Moves `part` to `path`. An existing file is kept as a backup until the move
## works, and put back if it doesn't.
static func _replace_file(part: String, path: String) -> Error:
	var backup := path + ".bak"
	var had_old := FileAccess.file_exists(path)
	if had_old:
		DirAccess.remove_absolute(backup)
		var err := DirAccess.rename_absolute(path, backup)
		if err != OK:
			return err
	var moved := DirAccess.rename_absolute(part, path)
	if moved != OK:
		if had_old:
			DirAccess.rename_absolute(backup, path)
		return moved
	if had_old:
		DirAccess.remove_absolute(backup)
	return OK


func _to_response(result: int, status: int, body: PackedByteArray, parse_body := true) -> Response:
	if result != HTTPRequest.RESULT_SUCCESS:
		return _offline_response("Couldn't reach Soundza (%s)." % _result_name(result))

	var response := Response.new()
	response.status = status
	# JSON.new().parse(), unlike JSON.parse_string(), doesn't print an engine
	# error when a proxy answers with an HTML page.
	var parsed: Variant = null
	var json := JSON.new()
	# A 2xx body we weren't asked to parse is audio: decoding it as UTF-8
	# prints "Unicode parsing error" lines to the Output panel.
	var wants_json := parse_body or status < 200 or status >= 300
	if wants_json and not body.is_empty() and json.parse(body.get_string_from_utf8()) == OK:
		parsed = json.data

	if status >= 200 and status < 300:
		if not parse_body:
			response.ok = true
		elif parsed == null:
			response.error_code = "bad_response"
			response.error_message = "Soundza sent a response the plugin couldn't read."
		else:
			response.ok = true
			response.data = parsed
		return response

	# The whole error body stays readable: a guest_limit's `limit`, a
	# slow_down's `interval` (G5).
	response.data = parsed
	var error: Variant = parsed.get("error") if parsed is Dictionary else null
	if error is Dictionary and error.get("code") is String:
		response.error_code = error.code
		response.error_message = String(error.get("message", ""))
	elif error is String and not error.is_empty():
		# The OAuth shape POST /v1/auth/token answers with (RFC 6749 §5.2):
		# {"error": "slow_down", "error_description": "..."}.
		response.error_code = error
		var description: Variant = parsed.get("error_description")
		response.error_message = description if description is String else ""
	elif status == 429:
		response.error_code = "rate_limited"
	elif status >= 500:
		response.error_code = "server_error"
	else:
		response.error_code = "http_%d" % status
	if response.error_message.is_empty():
		response.error_message = "Soundza answered with HTTP %d." % status
	return response


## `sent_key` is the key the request carried, for deciding whether a rejection
## should drop the stored key.
func _emit_for(response: Response, sent_key: String) -> void:
	match response.error_code:
		"":
			pass
		"guest_limit":
			guest_limit.emit(response)
		"rate_limited":
			rate_limited.emit(response)
		"invalid_key", "revoked_key":
			# Only the key in use: an older one (G6 polls with the key a job
			# started with) being rejected says nothing about the current one.
			if sent_key == _settings.api_key():
				_settings.drop_rejected_key(sent_key)
				key_rejected.emit(response)
		"offline":
			offline.emit(response)
		_:
			if response.status >= 500 or response.error_code in ["server_error", "bad_response"]:
				server_error.emit(response)


func _cancelled_response() -> Response:
	var response := Response.new()
	response.error_code = "cancelled"
	return response


func _offline_response(message: String) -> Response:
	var response := Response.new()
	response.error_code = "offline"
	response.error_message = message
	return response


## A free HTTPRequest, or null once the client is closed.
func _acquire() -> HTTPRequest:
	while _idle.is_empty() and not _closed:
		await _slot_freed
	return null if _closed else _idle.pop_back()


func _release(http: HTTPRequest) -> void:
	_idle.append(http)
	_slot_freed.emit()


static func _query_string(query: Dictionary) -> String:
	var parts := PackedStringArray()
	for key: String in query:
		parts.append(key.uri_encode() + "=" + str(query[key]).uri_encode())
	return "&".join(parts)


static func _result_name(result: int) -> String:
	match result:
		HTTPRequest.RESULT_CANT_CONNECT, HTTPRequest.RESULT_CONNECTION_ERROR:
			return "can't connect"
		HTTPRequest.RESULT_CANT_RESOLVE:
			return "can't resolve host"
		HTTPRequest.RESULT_TLS_HANDSHAKE_ERROR:
			return "TLS handshake failed"
		HTTPRequest.RESULT_TIMEOUT:
			return "timed out"
		_:
			return "error %d" % result
