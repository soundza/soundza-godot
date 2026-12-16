@tool
extends RefCounted
## The server-side config from GET /v1/clients/godot/config: the version gate,
## the notice, feature switches, filters, generate options and guest limits.
##
## Fetched when the plugin is enabled and cached for an hour in a state file in
## the user's editor config dir. When Soundza can't be reached, the last good
## copy is used, however old. A cached config that blocks the plugin is never
## trusted: it's fetched again every time, so a lowered minimum gets through.

signal changed

enum Gate { OK, UPDATE_AVAILABLE, BLOCKED }

const Client := preload("api/client.gd")
## Until soundza.com/godot exists (download_page()).
const DOWNLOAD_PAGE := "https://github.com/soundza/soundza-godot/releases"
const Settings := preload("settings.gd")
const Words := preload("ui/words.gd")

const CACHE_TTL_SEC := 3600.0

var gate := Gate.OK
## The config in use, or {} when there has never been one.
var data := {}
## Where data came from: "network", "cache", "stale_cache" (offline), or "none".
var source := "none"
## The error code of the last failed fetch, or "".
var last_error := ""
## Seconds since the epoch. Tests replace it to age the cache.
var clock := Callable(Time, "get_unix_time_from_system")

var _client: Client
var _settings: Settings
var _state_path: String
var _installed: String


func _init(client: Client, settings: Settings, state_path: String, installed_version: String) -> void:
	_client = client
	_settings = settings
	_state_path = state_path
	_installed = installed_version


func installed_version() -> String:
	return _installed


func refresh(force := false) -> void:
	var state := _read_state()
	var cached: Variant = state.get("config")
	if not (cached is Dictionary) or state.get("base_url") != _settings.base_url():
		cached = null
	var age: float = clock.call() - float(state.get("fetched_at", 0.0))
	var fresh := age >= 0.0 and age < CACHE_TTL_SEC
	if cached != null and not force and fresh and _gate_for(cached) != Gate.BLOCKED:
		_apply(cached, "cache")
		return

	var response := await _client.request_json(HTTPClient.METHOD_GET, "/clients/godot/config", {
		"version": _installed,
		"godot": Client.godot_version(),
	})
	if response.error_code == "cancelled":
		# The plugin is being turned off.
		return
	if response.ok and _is_valid(response.data):
		last_error = ""
		# Read the file again: a notice dismissed during the fetch must survive.
		state = _read_state()
		state["config"] = response.data
		state["fetched_at"] = clock.call()
		state["base_url"] = _settings.base_url()
		_write_state(state)
		_apply(response.data, "network")
	else:
		last_error = response.error_code if not response.ok else "bad_response"
		if cached != null:
			_apply(cached, "stale_cache")
		else:
			_apply({}, "none")


func feature(name: String) -> bool:
	return _section("features", {}).get(name) == true


func features() -> Dictionary:
	return _section("features", {})


func filters() -> Array:
	return _section("filters", [])


func generate() -> Dictionary:
	return _section("generate", {})


func guest_limits() -> Dictionary:
	return _section("guest_limits", {})


## {"version", "url", "sha256", "notes"}, or {} when the server has none.
func update_info() -> Dictionary:
	return _section("update", {})


func latest_version() -> String:
	return str_or_empty(data.get("latest"))


## The update's download link, or "" when there's nothing to download.
func update_url() -> String:
	return str_or_empty(update_info().get("url"))


## Where a person can download the plugin by hand: the config's
## "download_page" (soundza.com/godot once it exists), else the mirror's
## GitHub releases.
func download_page() -> String:
	var page := str_or_empty(data.get("download_page"))
	return page if not page.is_empty() else DOWNLOAD_PAGE


## The notice to show, or {} when there is none or it was dismissed.
func notice() -> Dictionary:
	var current: Dictionary = _section("notice", {})
	if str_or_empty(current.get("text")).is_empty():
		return {}
	if str_or_empty(current.get("id")) in _read_state().get("dismissed_notices", []):
		return {}
	return current


func dismiss_notice(id: String) -> void:
	var state := _read_state()
	var dismissed: Array = state.get("dismissed_notices", [])
	if not id in dismissed:
		dismissed.append(id)
	state["dismissed_notices"] = dismissed
	_write_state(state)
	changed.emit()


## -1, 0 or 1, comparing semantic versions ("1.2.0", "1.10.0", "1.0.0-beta.2").
## Missing parts count as 0, and a pre-release sorts before its release.
static func compare_versions(a: String, b: String) -> int:
	var a_parts := a.strip_edges().trim_prefix("v").split("+")[0].split("-", true, 1)
	var b_parts := b.strip_edges().trim_prefix("v").split("+")[0].split("-", true, 1)
	var a_core := a_parts[0].split(".")
	var b_core := b_parts[0].split(".")
	for i in maxi(a_core.size(), b_core.size()):
		var x := a_core[i].to_int() if i < a_core.size() else 0
		var y := b_core[i].to_int() if i < b_core.size() else 0
		if x != y:
			return -1 if x < y else 1
	var a_pre := a_parts[1] if a_parts.size() > 1 else ""
	var b_pre := b_parts[1] if b_parts.size() > 1 else ""
	if a_pre == b_pre:
		return 0
	if a_pre.is_empty():
		return 1
	if b_pre.is_empty():
		return -1
	var a_ids := a_pre.split(".")
	var b_ids := b_pre.split(".")
	for i in mini(a_ids.size(), b_ids.size()):
		if a_ids[i] == b_ids[i]:
			continue
		var both_numeric := a_ids[i].is_valid_int() and b_ids[i].is_valid_int()
		if both_numeric:
			return -1 if a_ids[i].to_int() < b_ids[i].to_int() else 1
		if a_ids[i].is_valid_int() != b_ids[i].is_valid_int():
			return -1 if a_ids[i].is_valid_int() else 1
		return -1 if a_ids[i] < b_ids[i] else 1
	return signi(a_ids.size() - b_ids.size())


## The value if it's a String, else "". Config values can be null (a notice
## without a link) or the wrong type, and String(null) is a script error.
static func str_or_empty(value: Variant) -> String:
	return value if value is String else ""


func _apply(config: Dictionary, from: String) -> void:
	data = config
	source = from
	gate = _gate_for(config)
	# What a free account gets, for the footer and the sign-up pop-up.
	Words.set_account(config.get("account"))
	Words.set_guest_limits(config.get("guest_limits"))
	Words.set_making(feature("generate_sound") or feature("generate_music"))
	changed.emit()


## Below min_supported only blocks when an update is offered, as the server
## rules it (a raised minimum with nothing to download is ignored), so a
## blocked plugin always has somewhere to go.
func _gate_for(config: Dictionary) -> Gate:
	var minimum := str_or_empty(config.get("min_supported"))
	var latest := str_or_empty(config.get("latest"))
	if not minimum.is_empty() and config.get("update") is Dictionary and compare_versions(_installed, minimum) < 0:
		return Gate.BLOCKED
	if not latest.is_empty() and compare_versions(_installed, latest) < 0:
		return Gate.UPDATE_AVAILABLE
	return Gate.OK


## A config worth caching: a dictionary whose versions are strings.
static func _is_valid(config: Variant) -> bool:
	return config is Dictionary and config.get("latest") is String and config.get("min_supported") is String


## A section of the config, or the fallback when it's missing or null
## (update and notice are null when the server has none).
func _section(key: String, fallback: Variant) -> Variant:
	var value: Variant = data.get(key)
	return value if typeof(value) == typeof(fallback) else fallback


func _read_state() -> Dictionary:
	if not FileAccess.file_exists(_state_path):
		return {}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(_state_path))
	return parsed if parsed is Dictionary else {}


func _write_state(state: Dictionary) -> void:
	DirAccess.make_dir_recursive_absolute(_state_path.get_base_dir())
	var file := FileAccess.open(_state_path, FileAccess.WRITE)
	if file == null:
		push_warning("soundza: couldn't save %s (error %d)." % [_state_path, FileAccess.get_open_error()])
		return
	file.store_string(JSON.stringify(state, "\t"))
