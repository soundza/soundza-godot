@tool
extends RefCounted
## Which of the project's Soundza sounds were removed from Soundza.
##
## check() asks `GET /v1/removals?since=<last check>` at most once a day, for
## every sound id in `.soundza.json` (sets included, take by take), and keeps
## the ones it lists. What it found, and when it last asked, live in a state
## file under the project's .godot folder, so they stay with this project and
## never get committed. The first check, or one after that file is lost, asks
## from the oldest import in `.soundza.json`.
##
## The API lists a sound only while it is out, so each check also asks from
## the oldest flagged sound's removal and keeps only what is listed again: a
## sound that came back loses its flag. A sound added to `.soundza.json` since
## the last check (a teammate's import, say) is asked about from its import.
## A failed check is tried again the next day; only an offline one (the API
## never saw it) is tried again on the next editor start.

signal changed

const Client := preload("api/client.gd")
const Records := preload("import/records.gd")

const CHECK_EVERY_SEC := 24 * 3600.0
## Each check starts this long before the last one, so a removal written while
## the last check ran, or a clock a little off, isn't missed. A sound listed
## twice is only kept once.
const OVERLAP_SEC := 3600.0
## The API pages at 5,000 removals; more pages than this in one check means
## something is wrong, so the check stops and tries again tomorrow.
const MAX_PAGES := 10

## Seconds since the epoch. Tests replace it.
var clock := Callable(Time, "get_unix_time_from_system")
## The error code of the last failed check, or "".
var last_error := ""

var _client: Client
var _state_path: String
var _base_url: Callable
var _audio_root: Callable
var _checking := false


## `base_url` and `audio_root` are read on every check, so a changed setting
## is picked up: Callables returning the API base URL and the audio folder.
func _init(client: Client, state_path: String, base_url: Callable, audio_root: Callable) -> void:
	_client = client
	_state_path = state_path
	_base_url = base_url
	_audio_root = audio_root


## Asks the API when the last check, or the last failed one, is a day old (or
## `force`). Returns true when it asked and got an answer.
func check(force := false) -> bool:
	if _checking:
		return false
	var sounds := project_sound_ids()
	if sounds.is_empty():
		return false
	var state := _read_state()
	var now: float = clock.call()
	if not force and (_within_a_day(now, state.get("checked_at")) or _within_a_day(now, state.get("failed_at"))):
		return false

	var since := _since(sounds, state)
	_checking = true
	var found := {}
	var ok := false
	last_error = ""
	var query := {"since": _iso(since)}
	var seen_pages := {}
	for page in MAX_PAGES:
		var response := await _client.request_json(HTTPClient.METHOD_GET, "/removals", query)
		if not response.ok or not (response.data is Dictionary) or not (response.data.get("removals") is Array):
			last_error = response.error_code if not response.ok else "bad_response"
			break
		for item: Variant in response.data.removals:
			if item is Dictionary and sounds.has(String(item.get("id", ""))):
				found[String(item.id)] = String(item.get("removed_at", ""))
		var next_page: Variant = response.data.get("next_page")
		if not (next_page is String) or next_page.is_empty():
			ok = true
			break
		# The same next_page twice would ask for the same page forever: stop.
		if seen_pages.has(next_page):
			last_error = "stuck_paging"
			break
		seen_pages[next_page] = true
		# next_page is followed as it came (since, cursor, anything else), but
		# only on our API's removals route (C4: never another host).
		var next_query := _next_query(next_page)
		if next_query.is_empty():
			last_error = "bad_next_page"
			break
		query = next_query
	_checking = false
	state = _read_state()
	if not ok:
		if last_error.is_empty():
			last_error = "too_many_pages"
		# Offline or cancelled (the editor closing): the API never answered,
		# so the next start may try again.
		if not (last_error in ["offline", "cancelled"]):
			state["failed_at"] = now
			_write_state(state)
		return false

	# Every flagged sound was asked about again (since starts at or before its
	# removal), so what's listed now is the whole answer.
	var before: Variant = state.get("removed")
	var before_ids: Array = before.keys() if before is Dictionary else []
	state.erase("failed_at")
	state["removed"] = found
	state["checked"] = sounds.keys()
	state["checked_at"] = now
	_write_state(state)
	var after_ids := found.keys()
	before_ids.sort()
	after_ids.sort()
	if after_ids != before_ids:
		changed.emit()
	return true


## {sound id: removed_at} for every removed sound found so far.
func removed() -> Dictionary:
	var value: Variant = _read_state().get("removed")
	return value if value is Dictionary else {}


func is_removed(id: String) -> bool:
	return removed().has(id)


## When the API was last asked, in seconds since the epoch, or 0.
func checked_at() -> float:
	return float(_read_state().get("checked_at", 0.0))


## {sound id: imported time} for every sound in `.soundza.json`, takes of a
## set included (they carry the set's time).
func project_sound_ids() -> Dictionary:
	var out := {}
	for entry: Variant in Records.read_record(_audio_root.call()).get("sounds", []):
		if not (entry is Dictionary):
			continue
		var imported := String(entry.get("imported", ""))
		var id := String(entry.get("id", ""))
		if not id.is_empty():
			out[id] = imported
		for take: Variant in entry.get("takes", []):
			if take is Dictionary and not String(take.get("id", "")).is_empty():
				out[String(take.id)] = imported
	return out


## The query of a `next_page` link, every param as it came, or {} when the
## link isn't our API's removals route.
func _next_query(next_page: String) -> Dictionary:
	var prefix: String = _base_url.call() + "/removals?"
	if not next_page.begins_with(prefix):
		return {}
	var query := {}
	for part in next_page.substr(prefix.length()).split("#")[0].split("&", false):
		var eq := part.find("=")
		if eq <= 0:
			continue
		query[part.substr(0, eq).uri_decode()] = part.substr(eq + 1).uri_decode()
	return query if query.has("since") else {}


## Where a check starts: the last check, the oldest flagged removal, and the
## import of any sound not asked about yet, whichever is oldest, less the
## overlap. With no last check (or one in the future: a clock that was
## ahead), the oldest import. Never later than an hour ago, never before 1970.
func _since(sounds: Dictionary, state: Dictionary) -> float:
	var now: float = clock.call()
	return clampf(_since_unclamped(sounds, state, now), 0.0, now - OVERLAP_SEC)


func _since_unclamped(sounds: Dictionary, state: Dictionary, now: float) -> float:
	var checked_at: Variant = state.get("checked_at")
	var last := float(checked_at) if (checked_at is float or checked_at is int) else 0.0
	if last <= 0.0 or last > now:
		return _oldest_import(sounds, sounds.keys()) - OVERLAP_SEC
	var since := last
	var removed: Variant = state.get("removed")
	if removed is Dictionary:
		for id: String in removed:
			if sounds.has(id):
				var at := _unix(String(removed[id]))
				if at > 0.0 and at < since:
					since = at
	var checked: Variant = state.get("checked")
	var checked_ids: Array = checked if checked is Array else []
	var new_ids := sounds.keys().filter(func(id: String) -> bool: return not checked_ids.has(id))
	if not new_ids.is_empty():
		since = minf(since, _oldest_import(sounds, new_ids))
	return since - OVERLAP_SEC


## The oldest `imported` time among `ids`. One that is missing or can't be
## read gives 0 (ask about everything), so a hand-edited record is never
## skipped.
func _oldest_import(sounds: Dictionary, ids: Array) -> float:
	var oldest: float = clock.call()
	for id: String in ids:
		var at := _unix(String(sounds.get(id, "")))
		if at <= 0.0:
			return 0.0
		oldest = minf(oldest, at)
	return oldest


## Seconds since the epoch for an ISO time ("2026-12-05T10:00:00.000Z"), or 0.
static func _unix(iso: String) -> float:
	if not _looks_like_iso(iso):
		return 0.0
	return float(Time.get_unix_time_from_datetime_string(iso.substr(0, 19)))


## "YYYY-MM-DDTHH:MM:SS" at the start, so Time doesn't log an error on junk.
static func _looks_like_iso(text: String) -> bool:
	if text.length() < 19:
		return false
	for i in 19:
		var c := text[i]
		var want := "-" if i in [4, 7] else ("T" if i == 10 else (":" if i in [13, 16] else ""))
		if want.is_empty():
			if not c.is_valid_int():
				return false
		elif c != want:
			return false
	return true


## True when `at` (seconds, or null) is less than a day before `now`. A time
## after `now` (the clock went back) doesn't count.
static func _within_a_day(now: float, at: Variant) -> bool:
	var value := float(at) if (at is float or at is int) else 0.0
	return value > 0.0 and now - value >= 0.0 and now - value < CHECK_EVERY_SEC


## "2026-12-10T12:00:00Z": the time in UTC, as the API reads it.
static func _iso(unix: float) -> String:
	return Time.get_datetime_string_from_unix_time(int(unix)) + "Z"


func _read_state() -> Dictionary:
	if not FileAccess.file_exists(_state_path):
		return {}
	var json := JSON.new()
	if json.parse(FileAccess.get_file_as_string(_state_path)) != OK or not (json.data is Dictionary):
		return {}
	var state: Dictionary = json.data
	# Found against another server (a test or staging one): start over.
	if state.get("base_url") != _base_url.call():
		return {}
	return state


func _write_state(state: Dictionary) -> void:
	state["base_url"] = _base_url.call()
	DirAccess.make_dir_recursive_absolute(_state_path.get_base_dir())
	var file := FileAccess.open(_state_path, FileAccess.WRITE)
	if file != null:
		file.store_string(JSON.stringify(state, "\t") + "\n")
		file.close()
