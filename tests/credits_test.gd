extends SceneTree
## Credits and removals (G7) tests that need no editor: the credits text for a
## 10-sound project, the daily removals check against the mock API, and the
## Credits view. tests/run.sh runs this after import_test.gd; the editor side
## (the Credits button, the window, Find a replacement) is tests/credits_check.
##
##   godot --headless --path <copy> -s res://tests/credits_test.gd

const Settings := preload("res://addons/soundza/settings.gd")
const Client := preload("res://addons/soundza/api/client.gd")
const Removals := preload("res://addons/soundza/removals.gd")
const Credits := preload("res://addons/soundza/ui/credits/credits.gd")
const CreditsView := preload("res://addons/soundza/ui/credits/credits_view.gd")

const AUDIO := "res://soundza_credits_audio"
const STATE := "user://soundza_credits_tests/removals.json"
const DEAD_URL := "http://127.0.0.1:9/v1"
const FOREST := "cmw7s360ii4nd3k00icvkfc8y"
const RAIN := "rain1"
const DAY := 24 * 3600.0
## 2026-12-10T12:00:00Z.
const NOW := 1796904000.0

## The credits text for the project below, with the thank-you line.
const EXPECTED := """Sounds
Boss Battle 5 V1
Bright Coin Pickup
Coins Pickup (some takes made with AI)
Door Creak by Ana Ruiz (made with AI)
Footsteps Gravel 2
Forest Birdsong Ambience by Field Notes
Laser Zap (made with AI)
Magic Chime by Pixel Choir (made with some AI)
Menu Click
Rain Loop by Field Notes

Thanks to soundza.com for the free sounds.
"""


class FakeStore extends RefCounted:
	var values := {}

	func has_setting(key: String) -> bool:
		return values.has(key)

	func get_setting(key: String) -> Variant:
		return values.get(key)

	func set_setting(key: String, value: Variant) -> void:
		values[key] = value


var _mock: String
var _failed := 0
var _passed := 0


func _initialize() -> void:
	_mock = OS.get_environment("SOUNDZA_MOCK_URL")
	if _mock.is_empty():
		_mock = "http://127.0.0.1:8787"
	_run.call_deferred()


func _run() -> void:
	_remove_tree(AUDIO)
	_remove_tree(STATE.get_base_dir())
	_write_project()

	_test_lines()
	_test_credits_text()
	_test_replacement_query()
	await _test_removals()
	await _test_removals_paging_and_errors()
	_test_view()

	_remove_tree(AUDIO)
	_remove_tree(STATE.get_base_dir())
	print("\n%d passed, %d failed" % [_passed, _failed])
	quit(1 if _failed > 0 else 0)


## Ten sounds, as import (G3) records them: a set with an AI take, an AI
## sound with `ai_content`, one from before it (only the `ai` flag), a some-AI
## sound, a sound recorded with its own `ai_content` "ai", creators, one sound imported twice, and one more whose file was
## deleted since.
func _write_project() -> void:
	var sounds := [
		_record("cmwx9eplk00em08jpj1lh18wc", "Coins Pickup", "sfx/coins_pickup.tres", null, false, [
			{"id": "cmwx9eplk00em08jpj1lh18wc", "file": AUDIO + "/sfx/coins_pickup_01.wav", "ai": false},
			{"id": "var-coins-1", "file": AUDIO + "/sfx/coins_pickup_02.wav", "ai": false},
			{"id": "var-coins-3", "file": AUDIO + "/sfx/coins_pickup_03.wav", "ai": true},
		], "2026-11-02T09:00:00"),
		_record("cmukc8kdxfng4cdvohnilvz9l", "Bright Coin Pickup", "ui/bright_coin_pickup.wav"),
		_record("cmv1bu89o001106l251tgztu9", "Boss Battle 5 V1", "music/boss_battle_5_v1.ogg"),
		_record(FOREST, "Forest Birdsong Ambience", "ambience/forest_birdsong_ambience.wav", "Field Notes"),
		_record("cmai0gen00000000000000001", "Laser Zap", "sfx/laser_zap.wav", null, true),
		_ai(_record("cmai0gen00000000000000002", "Magic Chime", "sfx/magic_chime.wav", "Pixel Choir", true), "some_ai"),
		_ai(_record("door1", "Door Creak", "sfx/door_creak.wav", "Ana Ruiz", true), "ai"),
		_record("steps2", "Footsteps Gravel 2", "sfx/footsteps_gravel_2.wav"),
		_record("click1", "Menu Click", "ui/menu_click.wav"),
		_record("rain1", "Rain Loop", "ambience/rain_loop.ogg", "Field Notes"),
		_record("click1", "Menu Click", "ui/menu_click_2.wav"),
		_record("gone1", "Old Whoosh", "sfx/old_whoosh.wav", null, false, [], "2026-11-20T12:00:00", false),
	]
	_write(AUDIO + "/.soundza.json", JSON.stringify({"version": 1, "sounds": sounds}, "\t"))


## `record` with `ai_content` set, as import writes it since G7.
func _ai(record: Dictionary, ai_content: String) -> Dictionary:
	record["ai_content"] = ai_content
	return record


func _record(id: String, title: String, file: String, creator: Variant = null, ai := false, takes := [], imported := "2026-11-15T12:00:00", exists := true) -> Dictionary:
	var path := AUDIO + "/" + file
	if exists:
		_write(path, "audio")
		for take: Dictionary in takes:
			_write(take.file, "audio")
	var record := {
		"id": id, "file": path, "title": title, "url": "https://soundza.com/sound/" + title.to_lower().replace(" ", "-"),
		"creator": creator, "ai": ai, "license": "https://soundza.com/license", "imported": imported,
	}
	if not takes.is_empty():
		record["takes"] = takes
	return record


func _test_lines() -> void:
	_section("credit lines")
	_check(Credits.line({"title": "Coin", "creator": "Jane Doe"}) == "Coin by Jane Doe", "a creator is credited by name")
	_check(Credits.line({"title": "Coin", "creator": ""}) == "Coin", "no creator: the title alone")
	_check(Credits.line({"title": "Zap", "ai": true}) == "Zap (made with AI)", "an AI sound says so")
	_check(Credits.line({"title": "Chime", "creator": "Pixel Choir", "ai": true}) == "Chime by Pixel Choir (made with AI)", "creator and AI together")
	_check(Credits.line({"title": "Coins", "some_ai_takes": true}) == "Coins (some takes made with AI)", "a set with an AI take says so")
	_check(Credits.line({"title": "Pad", "some_ai": true}) == "Pad (made with some AI)", "a some-AI sound says so")
	_check(Credits.line({"title": ""}) == "Untitled", "a record without a title")


func _test_credits_text() -> void:
	_section("credits text for a 10-sound project")
	var read := Credits.read(AUDIO)
	var entries: Array = read.entries
	_check(entries.size() == 10, "10 sounds, the one imported twice listed once (%d)" % entries.size())
	_check(read.missing == 1, "the record whose file was deleted is left out and counted")
	var click: Dictionary = entries.filter(func(e: Dictionary) -> bool: return e.id == "click1")[0]
	_check(click.files == [AUDIO + "/ui/menu_click.wav", AUDIO + "/ui/menu_click_2.wav"], "a sound imported twice keeps both files")
	var coins: Dictionary = entries.filter(func(e: Dictionary) -> bool: return e.id == "cmwx9eplk00em08jpj1lh18wc")[0]
	_check(coins.ids == ["cmwx9eplk00em08jpj1lh18wc", "var-coins-1", "var-coins-3"], "a set's take ids are part of its sound")
	var text := Credits.credits_text(entries, true)
	_check(text == EXPECTED, "copies a heading, one line per sound by title, and the thank-you line")
	if text != EXPECTED:
		print("    got:\n" + text)
	var without := Credits.credits_text(entries, false)
	_check(without == EXPECTED.replace("\nThanks to soundza.com for the free sounds.\n", ""), "the thank-you line is optional")
	_check(not without.contains("soundza"), "and without it the text doesn't name soundza")
	_check(Credits.credits_text([], true) == "", "no sounds, no text")
	_check(Credits.read("res://no_such_folder").entries.is_empty(), "a project without .soundza.json has no sounds")

	# The same sound imported more than once takes the strongest AI value.
	var mixed := AUDIO + "_mixed"
	_write(mixed + "/a.wav", "audio")
	_write(mixed + "/b.wav", "audio")
	_write(mixed + "/c.wav", "audio")
	_write(mixed + "/.soundza.json", JSON.stringify({"version": 1, "sounds": [
		{"id": "pad", "file": mixed + "/a.wav", "title": "Pad", "ai": true},
		{"id": "pad", "file": mixed + "/b.wav", "title": "Pad", "ai": true, "ai_content": "some_ai"},
		{"id": "hit", "file": mixed + "/a.wav", "title": "Hit", "ai": true, "ai_content": "some_ai"},
		{"id": "hit", "file": mixed + "/c.wav", "title": "Hit", "ai": true, "ai_content": "ai"},
		{"id": "hit", "file": mixed + "/b.wav", "title": "Hit", "ai": true},
	]}))
	var lines := Array(Credits.credits_text(Credits.read(mixed).entries, false).split("\n", false))
	_check(lines == ["Sounds", "Hit (made with AI)", "Pad (made with some AI)"], "imported twice: ai beats some_ai, some_ai beats the old flag (%s)" % str(lines))
	_remove_tree(mixed)


func _test_replacement_query() -> void:
	_section("replacement search")
	for case: Array in [
		["Laser 3", "Laser"], ["Boss Battle 5 V1", "Boss Battle"], ["Forest Birdsong Ambience", "Forest Birdsong Ambience"],
		["404", "404"], ["Vortex", "Vortex"], ["Coins Pickup v2", "Coins Pickup"],
	]:
		_check(Credits.replacement_query({"title": case[0]}) == case[1], "%s -> %s" % case)


func _test_removals() -> void:
	_section("removals: at most once a day")
	var settings := _settings(_mock + "/guest/v1")
	var client := _client(settings)
	var removals := _removals(client, settings)
	var clock := [NOW]
	removals.clock = func() -> float: return clock[0]
	var changes := [0]
	removals.changed.connect(func() -> void: changes[0] += 1)

	var sinces_before: int = (await _last()).get("removals_since", []).size()
	_check(await removals.check(), "the first check asks the API")
	var sinces: Array = (await _last()).get("removals_since", [])
	_check(sinces.size() == sinces_before + 1, "once")
	_check(sinces.back() == "2026-11-02T08:00:00Z", "from the oldest import, less an hour (%s)" % sinces.back())
	_check(removals.removed() == {FOREST: "2026-12-05T10:00:00.000Z"}, "and keeps only the project's removed sounds (%s)" % removals.removed())
	_check(changes[0] == 1, "changed is emitted")
	_check(removals.is_removed(FOREST) and not removals.is_removed("not-in-the-project"), "is_removed")
	_check(removals.checked_at() == NOW, "the check time is kept")
	_check(FileAccess.file_exists(STATE), "in the state file")

	clock[0] = NOW + DAY - 60
	var again := _removals(client, settings)
	again.clock = func() -> float: return clock[0]
	_check(not await again.check(), "a new session within a day doesn't ask again")
	_check((await _last()).get("removals_since", []).size() == sinces.size(), "no request was made")
	_check(again.is_removed(FOREST), "and still knows what was removed")

	clock[0] = NOW + DAY + 60
	_check(await again.check(), "a day later it asks again")
	_check((await _last()).removals_since.back() == "2026-12-05T09:00:00Z", "from the flagged sound's removal (older than the last check), less an hour")
	_check(again.removed().size() == 1, "a sound listed again is kept once")
	var changes_before: int = changes[0]
	again.changed.connect(func() -> void: changes[0] += 1)
	var moved := _read_json(STATE)
	moved["removed"][FOREST] = "2026-12-04T00:00:00.000Z"
	_write(STATE, JSON.stringify(moved))
	_check(await again.check(true), "a check that finds the same sounds with another removed_at")
	_check(changes[0] == changes_before, "doesn't announce a change (same ids)")
	_check(await again.check(true), "force asks right away")

	# A flagged sound the API no longer lists came back: its flag goes, and
	# the check asked from its removal, not just from the last check.
	var state := _read_json(STATE)
	state["removed"][RAIN] = "2026-12-01T00:00:00.000Z"
	_write(STATE, JSON.stringify(state))
	clock[0] = NOW + 3 * DAY
	_check(await again.check(), "a check with an older flag succeeds")
	_check((await _last()).removals_since.back() == "2026-11-30T23:00:00Z", "and asks from the oldest flag, less an hour (%s)" % (await _last()).removals_since.back())
	_check(again.removed() == {FOREST: "2026-12-05T10:00:00.000Z"}, "a sound no longer listed loses its flag (%s)" % again.removed())

	# A sound in .soundza.json that no check asked about yet (a teammate's
	# import) is asked about from its import.
	state = _read_json(STATE)
	state["checked"].erase(RAIN)
	_write(STATE, JSON.stringify(state))
	clock[0] = NOW + 5 * DAY
	_check(await again.check(), "a check with a new sound succeeds")
	_check((await _last()).removals_since.back() == "2026-11-15T11:00:00Z", "and asks from its import, less an hour (%s)" % (await _last()).removals_since.back())

	# A check time in the future (a clock that was ahead) is ignored: ask
	# from the oldest import again.
	state = _read_json(STATE)
	state["checked_at"] = NOW + 30 * DAY
	_write(STATE, JSON.stringify(state))
	clock[0] = NOW + 6 * DAY
	_check(await again.check(), "a check time in the future doesn't hold the check back")
	_check((await _last()).removals_since.back() == "2026-11-02T08:00:00Z", "and asks from the oldest import (%s)" % (await _last()).removals_since.back())

	# A record with no readable import time: ask about everything.
	var odd := "res://soundza_credits_odd"
	_write(odd + "/x.wav", "audio")
	_write(odd + "/.soundza.json", JSON.stringify({"version": 1, "sounds": [
		{"id": "x1", "file": odd + "/x.wav", "title": "X", "imported": "yesterday"},
	]}))
	var odd_check := Removals.new(client, "user://soundza_credits_tests/odd.json", settings.base_url, func() -> String: return odd)
	odd_check.clock = func() -> float: return NOW
	_check(await odd_check.check(), "a record with a bad import time is still checked")
	_check((await _last()).removals_since.back() == "1970-01-01T00:00:00Z", "from the start (%s)" % (await _last()).removals_since.back())
	_remove_tree(odd)

	var empty_state := "user://soundza_credits_tests/empty.json"
	var none := Removals.new(client, empty_state, settings.base_url, func() -> String: return "res://no_such_folder")
	_check(not await none.check(true), "a project with no Soundza sounds never asks")
	_check(not FileAccess.file_exists(empty_state), "and writes nothing")

	_set_url(settings, _mock + "/current/v1")
	_check(removals.removed().is_empty() and removals.checked_at() == 0.0, "a state from another server is ignored")
	_set_url(settings, _mock + "/guest/v1")
	_check(removals.is_removed(FOREST), "and used again when the server is back")
	client.queue_free()


func _test_removals_paging_and_errors() -> void:
	_section("removals: paging and failures")
	var settings := _settings(_mock + "/paged/v1")
	var client := _client(settings)
	var paged := _removals(client, settings, "user://soundza_credits_tests/paged.json")
	paged.clock = func() -> float: return NOW
	_check(await paged.check(), "a check over two pages succeeds")
	var sinces: Array = (await _last()).removals_since
	var cursors: Array = (await _last()).removals_cursor
	_check(sinces.slice(-2) == ["2026-11-02T08:00:00Z", "2026-11-02T08:00:00Z"] and cursors.slice(-2) == [null, "1"],
		"it follows next_page as it came, since and cursor (%s, %s)" % [str(sinces.slice(-2)), str(cursors.slice(-2))])
	_check(paged.is_removed(FOREST), "and keeps what the first page listed")

	_set_url(settings, DEAD_URL)
	var offline := _removals(client, settings, "user://soundza_credits_tests/offline.json")
	offline.clock = func() -> float: return NOW
	_check(not await offline.check(), "offline: the check fails")
	_check(offline.last_error == "offline" and offline.checked_at() == 0.0, "and isn't counted as done, so the next start tries again")
	_check(not FileAccess.file_exists("user://soundza_credits_tests/offline.json"), "an offline check isn't held back")

	_set_url(settings, _mock + "/stuck/v1")
	var stuck := _removals(client, settings, "user://soundza_credits_tests/stuck.json")
	stuck.clock = func() -> float: return NOW
	var asked_before: int = (await _last()).removals_since.size()
	_check(not await stuck.check(), "the same next_page twice fails")
	_check(stuck.last_error == "stuck_paging", "as stuck_paging (%s)" % stuck.last_error)
	_check((await _last()).removals_since.size() == asked_before + 2, "after two requests, not ten")
	var restart := _removals(client, settings, "user://soundza_credits_tests/stuck.json")
	restart.clock = func() -> float: return NOW + 60
	_check(not await restart.check(), "the next editor start the same day")
	_check((await _last()).removals_since.size() == asked_before + 2, "doesn't ask again")
	restart.clock = func() -> float: return NOW + DAY + 60
	await restart.check()
	_check((await _last()).removals_since.size() == asked_before + 4, "a day later it tries again")

	_set_url(settings, _mock + "/elsewhere/v1")
	var elsewhere := _removals(client, settings, "user://soundza_credits_tests/elsewhere.json")
	elsewhere.clock = func() -> float: return NOW
	asked_before = (await _last()).removals_since.size()
	_check(not await elsewhere.check(), "a next_page on another host isn't followed")
	_check(elsewhere.last_error == "bad_next_page" and (await _last()).removals_since.size() == asked_before + 1, "the check stops after the first page (%s)" % elsewhere.last_error)

	var closed_client := _client(settings)
	closed_client.close()
	var cancelled := _removals(closed_client, settings, "user://soundza_credits_tests/cancelled.json")
	cancelled.clock = func() -> float: return NOW
	_check(not await cancelled.check(), "a cancelled check (the editor closing) fails")
	_check(cancelled.last_error == "cancelled" and not FileAccess.file_exists("user://soundza_credits_tests/cancelled.json"), "and, like offline, isn't held back")
	closed_client.queue_free()

	_set_url(settings, _mock + "/keyless/v1")
	var refused := _removals(client, settings, "user://soundza_credits_tests/keyless.json")
	refused.clock = func() -> float: return NOW
	_check(not await refused.check(), "a 401 (a server without guest access) fails quietly")
	_check(refused.last_error == "missing_key" and refused.removed().is_empty(), "and flags nothing")
	var retry := _removals(client, settings, "user://soundza_credits_tests/keyless.json")
	retry.clock = func() -> float: return NOW + 60
	var refused_before: int = (await _last()).removals_since.size()
	_check(not await retry.check(), "after a refused check, the next start the same day")
	_check((await _last()).removals_since.size() == refused_before, "doesn't ask again")
	client.queue_free()


func _test_view() -> void:
	_section("credits view")
	var view := CreditsView.new()
	root.add_child(view)
	view.refresh(AUDIO, {FOREST: "2026-12-05T10:00:00.000Z"})
	_check(view.entries().size() == 10, "lists the 10 sounds")
	_check(view.summary_text() == "This project uses 10 sounds from soundza. 1 more was deleted, so it isn't listed.", "summary: %s" % view.summary_text())
	_check(view.removed_text() == "1 sound was removed from soundza. Replace it.", "the removed sound is flagged above the list")
	var forest: Node = view.rows().filter(func(row: Node) -> bool: return row.get_meta("entry").id == FOREST)[0]
	var flag: Label = forest.find_child("Removed", true, false)
	_check(flag != null and flag.text == "Removed Dec 5, 2026", "and on its row, with the date")
	var find: Button = forest.find_child("FindReplacement", true, false)
	_check(find != null, "with Find a replacement")
	var asked := []
	view.replacement_requested.connect(func(query: String) -> void: asked.append(query))
	if find != null:
		find.pressed.emit()
	_check(asked == ["Forest Birdsong Ambience"], "which asks for a search by its title (%s)" % str(asked))
	var others := view.rows().filter(func(row: Node) -> bool: return row.find_child("Removed", true, false) != null)
	_check(others.size() == 1, "no other row is flagged")

	_check(view.thank_you_box().button_pressed, "the thank-you line is offered, on by default")
	_check(view.credits_text() == EXPECTED, "the text to copy matches")
	view.thank_you_box().button_pressed = false
	_check(not view.credits_text().contains("Thanks to soundza.com"), "unticked, it's left out")
	view.thank_you_box().button_pressed = true

	view.refresh("res://no_such_folder", {})
	_check(view.entries().is_empty() and view.removed_text().is_empty(), "an empty project shows the empty state")
	view.free()


# --- helpers -------------------------------------------------------------------

func _settings(base_url: String) -> Settings:
	var settings := Settings.new(FakeStore.new())
	_set_url(settings, base_url)
	return settings


func _set_url(settings: Settings, url: String) -> void:
	settings._store.set_setting(Settings.BASE_URL, url)


func _client(settings: Settings) -> Client:
	var client := Client.new(settings, "1.0.0")
	root.add_child(client)
	return client


func _removals(client: Client, settings: Settings, state := STATE) -> Removals:
	return Removals.new(client, state, settings.base_url, func() -> String: return AUDIO)


func _read_json(path: String) -> Dictionary:
	var json := JSON.new()
	return json.data if json.parse(FileAccess.get_file_as_string(path)) == OK and json.data is Dictionary else {}


## The mock's /_mock/last.
func _last() -> Dictionary:
	var http := HTTPRequest.new()
	root.add_child(http)
	http.request(_mock + "/_mock/last")
	var result: Array = await http.request_completed
	http.queue_free()
	var json := JSON.new()
	return json.data if json.parse(result[3].get_string_from_utf8()) == OK and json.data is Dictionary else {}


func _write(path: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(text)
	file.close()


func _remove_tree(path: String) -> void:
	var dir := DirAccess.open(path)
	if dir == null:
		return
	for sub in dir.get_directories():
		_remove_tree(path.path_join(sub))
	for file in dir.get_files():
		dir.remove(file)
	DirAccess.remove_absolute(path)


func _section(title: String) -> void:
	print("\n# " + title)


func _check(ok: bool, label: String) -> void:
	if ok:
		_passed += 1
		print("  ok   " + label)
	else:
		_failed += 1
		print("  FAIL " + label)
