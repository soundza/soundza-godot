extends SceneTree
## Plugin tests. Needs the mock API running (tests/mock_api.py); tests/run.sh
## starts it and runs this with: godot --headless --path <copy> -s res://tests/run.gd
##
## Prints one line per check and exits 1 if any failed.

const Settings := preload("res://addons/soundza/settings.gd")
const Client := preload("res://addons/soundza/api/client.gd")
const Config := preload("res://addons/soundza/config.gd")
const MainScreen := preload("res://addons/soundza/ui/main_screen.gd")
const Preview := preload("res://addons/soundza/ui/preview.gd")
const RowActions := preload("res://addons/soundza/ui/results/row_actions.gd")
const ResultRow := preload("res://addons/soundza/ui/results/result_row.gd")
const SearchView := preload("res://addons/soundza/ui/results/search_view.gd")
const SignInTests := preload("res://tests/sign_in_tests.gd")
const GenerateTests := preload("res://tests/generate_tests.gd")
const DockTests := preload("res://tests/dock_tests.gd")
const AudioBuses := preload("res://addons/soundza/runtime/audio_buses.gd")

const TEST_DIR := "user://soundza_tests"
## A port nothing listens on, for "offline".
const DEAD_URL := "http://127.0.0.1:9/v1"


## Stands in for EditorSettings.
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
	_clean_test_dir()
	_test_compare_versions()
	_test_settings()
	await _test_headers()
	await _test_error_mapping()
	await _test_redirects()
	await _test_download()
	await _test_config_cache_and_offline()
	await _test_version_gate()
	await _test_main_screen_states()
	await _test_fetch_bytes()
	await _test_result_row_text()
	await _test_row_actions()
	await _test_filter_bar()
	await _test_search_states()
	await _test_paging()
	await _test_preview()
	await _test_guest()
	await _test_guest_limit()
	await _test_missing_feedback()
	await SignInTests.new(self).run()
	await GenerateTests.new(self).run()
	await DockTests.new(self).run()
	_test_audio_buses()
	_clean_test_dir()
	print("\n%d passed, %d failed" % [_passed, _failed])
	quit(1 if _failed > 0 else 0)


func _test_compare_versions() -> void:
	_section("semver compare")
	for case: Array in [
		["1.0.0", "1.0.0", 0], ["1.0.0", "1.0.1", -1], ["1.10.0", "1.9.0", 1], ["1.0", "1.0.0", 0],
		["2.0.0", "1.99.99", 1], ["1.0.0-beta.1", "1.0.0", -1], ["1.0.0-beta.2", "1.0.0-beta.10", -1],
		["1.0.0-alpha", "1.0.0-alpha.1", -1], ["1.0.0-1", "1.0.0-alpha", -1], ["v1.2.0", "1.2.0", 0],
		["1.0.0+build.5", "1.0.0", 0],
	]:
		_check(Config.compare_versions(case[0], case[1]) == case[2], "compare(%s, %s) == %d" % case)
		_check(Config.compare_versions(case[1], case[0]) == -case[2], "compare(%s, %s) == %d" % [case[1], case[0], -case[2]])


func _test_settings() -> void:
	_section("settings")
	var store := FakeStore.new()
	var settings := Settings.new(store)
	var id := settings.install_id()
	_check(id.length() == 32 and id.is_valid_hex_number(), "install id is 32 random hex chars")
	_check(Settings.new(store).install_id() == id, "install id is made once and kept")
	_check(Settings.new(FakeStore.new()).install_id() != id, "each install gets its own id")
	_check(settings.base_url() == "https://api.soundza.com/v1", "base URL defaults to production")
	store.set_setting(Settings.BASE_URL, "http://localhost:3000/api/v1/")
	_check(settings.base_url() == "http://localhost:3000/api/v1", "base URL comes from the setting, trailing slash dropped")
	OS.set_environment("SOUNDZA_BASE_URL", "http://127.0.0.1:8787/guest/v1/")
	_check(settings.base_url() == "http://127.0.0.1:8787/guest/v1", "SOUNDZA_BASE_URL wins over the setting")
	_check(store.get_setting(Settings.BASE_URL) == "http://localhost:3000/api/v1/", "and isn't saved")
	OS.unset_environment("SOUNDZA_BASE_URL")
	_check(settings.base_url() == "http://localhost:3000/api/v1", "without it, the setting again")
	_check(Settings.new(FakeStore.new()).base_url() == "https://api.soundza.com/v1", "a new install without it uses production")
	_check(settings.api_key() == "", "no key by default")
	settings.set_api_key(" sk_stored ")
	_check(settings.api_key() == "sk_stored", "stored key is used")
	OS.set_environment("SOUNDZA_API_KEY", "sk_env")
	_check(settings.api_key() == "sk_env", "SOUNDZA_API_KEY wins over the stored key")
	OS.unset_environment("SOUNDZA_API_KEY")

	Settings.register_project_settings()
	_check(ProjectSettings.get_setting("soundza/audio_folder") == "", "audio_folder defaults to empty: automatic")
	_check(ProjectSettings.get_setting("soundza/music_format") == "ogg", "music_format defaults to ogg")
	_check(ProjectSettings.get_setting("soundza/set_volume_from_mix") == true, "set_volume_from_mix defaults on")
	_check(ProjectSettings.get_setting("soundza/use_buses") == true, "use_buses defaults on")
	_check(ProjectSettings.get_setting("soundza/license_file") == "SOUNDZA_LICENSE.txt", "license_file default")
	_check(not ProjectSettings.has_setting(Settings.API_KEY), "the key is never a project setting")


func _test_headers() -> void:
	_section("client headers")
	var settings := _settings(_mock + "/current/v1")
	var client := _client(settings)

	var echo := await client.request_json(HTTPClient.METHOD_GET, "/echo", {"q": "coin pickup"})
	_check(echo.ok, "echo request succeeds")
	var headers: Dictionary = echo.data.headers if echo.ok else {}
	var expected := RegEx.create_from_string("^godot-plugin/1\\.0\\.0 godot/\\d+\\.\\d+\\.\\d+(-\\w+)?$")
	_check(expected.search(String(headers.get("x-soundza-client", ""))) != null, "X-Soundza-Client is godot-plugin/<version> godot/<version>: %s" % headers.get("x-soundza-client"))
	_check(headers.get("x-soundza-install") == settings.install_id(), "X-Soundza-Install is the install id")
	_check(not headers.has("authorization"), "no Authorization without a key")
	_check(echo.ok and echo.data.query.get("q") == ["coin pickup"], "query string is encoded")

	settings.set_api_key("sk_test_123")
	echo = await client.request_json(HTTPClient.METHOD_GET, "/echo")
	_check(echo.ok and echo.data.headers.get("authorization") == "Bearer sk_test_123", "Authorization: Bearer <key> with a key")
	client.queue_free()


func _test_error_mapping() -> void:
	_section("error mapping")
	var settings := _settings(_mock + "/current/v1")
	var client := _client(settings)
	var fired := {}
	for signal_name in ["guest_limit", "rate_limited", "key_rejected", "offline", "server_error"]:
		client.connect(signal_name, func(_r: Client.Response) -> void: fired[signal_name] = fired.get(signal_name, 0) + 1)

	for case: Array in [
		["guest_limit", 429, "guest_limit", "guest_limit"],
		["rate_limited", 429, "rate_limited", "rate_limited"],
		["bare_429", 429, "rate_limited", "rate_limited"],
		["server_error", 500, "server_error", "server_error"],
		["html_502", 502, "server_error", "server_error"],
		["not_found", 404, "not_found", ""],
	]:
		fired.clear()
		var response := await client.request_json(HTTPClient.METHOD_GET, "/errors/" + case[0])
		_check(not response.ok and response.status == case[1] and response.error_code == case[2],
			"%s -> HTTP %d, code %s (got %d, %s)" % [case[0], case[1], case[2], response.status, response.error_code])
		_check(not response.error_message.is_empty(), "%s has a message" % case[0])
		var expected_signals := {} if case[3] == "" else {case[3]: 1}
		_check(fired == expected_signals, "%s emits %s (got %s)" % [case[0], expected_signals, fired])

	for code in ["invalid_key", "revoked_key"]:
		fired.clear()
		settings.set_api_key("sk_bad")
		var response := await client.request_json(HTTPClient.METHOD_GET, "/errors/" + code)
		_check(response.error_code == code and response.status == 401, "%s -> HTTP 401, code %s" % [code, code])
		_check(fired == {"key_rejected": 1}, "%s emits key_rejected" % code)
		_check(settings.api_key() == "", "%s drops the stored key" % code)

	fired.clear()
	settings.set_api_key("sk_stored")
	OS.set_environment("SOUNDZA_API_KEY", "sk_env")
	await client.request_json(HTTPClient.METHOD_GET, "/errors/invalid_key")
	OS.unset_environment("SOUNDZA_API_KEY")
	_check(fired == {"key_rejected": 1}, "a rejected SOUNDZA_API_KEY emits key_rejected")
	_check(settings.api_key() == "sk_stored", "a rejected SOUNDZA_API_KEY leaves the stored key alone")

	# G6 polls a job with the key it started with: a rejection of an older key
	# isn't about the one in use.
	fired.clear()
	await client.request_json(HTTPClient.METHOD_GET, "/errors/invalid_key", {}, null, "", Client.TIMEOUT_SEC, "sk_older")
	_check(fired.is_empty() and settings.api_key() == "sk_stored", "a rejected key that isn't the stored one emits nothing and keeps the stored key (%s)" % [fired])

	settings.set_api_key("sk_old")
	var pending := {}
	var slow_request := func() -> void:
		pending.response = await client.request_json(HTTPClient.METHOD_GET, "/errors/invalid_key", {"delay": 0.5})
	slow_request.call()
	settings.set_api_key("sk_new")
	while not pending.has("response"):
		await process_frame
	_check(pending.response.error_code == "invalid_key", "the slow request is rejected")
	_check(settings.api_key() == "sk_new", "a key stored mid-request survives the old key's rejection")

	var good := await client.request_json(HTTPClient.METHOD_GET, "/echo")
	_check(good.ok and good.error_code == "" and good.data is Dictionary, "a 200 parses as JSON")
	client.queue_free()

	fired.clear()
	var offline_client := _client(_settings(DEAD_URL))
	offline_client.offline.connect(func(_r: Client.Response) -> void: fired["offline"] = 1)
	var offline := await offline_client.request_json(HTTPClient.METHOD_GET, "/echo")
	_check(not offline.ok and offline.error_code == "offline" and offline.status == 0, "no server -> code offline")
	_check(fired == {"offline": 1}, "no server emits offline")
	offline_client.queue_free()


func _test_redirects() -> void:
	_section("redirects")
	for case: Array in [
		["https://api.soundza.com/v1/sounds/1/file", "https://cdn.example.com/a.wav?sig=1", "https://cdn.example.com/a.wav?sig=1"],
		["https://api.soundza.com/v1/sounds/1/file", "/v1/x", "https://api.soundza.com/v1/x"],
		["https://api.soundza.com/v1/sounds/1/file?a=b", "other", "https://api.soundza.com/v1/sounds/1/other"],
		["http://127.0.0.1:8787/s/v1/a", "//cdn.example.com/b", "http://cdn.example.com/b"],
		["https://api.soundza.com", "x", "https://api.soundza.com/x"],
	]:
		_check(Client.resolve_url(case[0], case[1]) == case[2], "resolve %s against %s -> %s (got %s)" % [case[1], case[0], case[2], Client.resolve_url(case[0], case[1])])

	var settings := _settings(_mock + "/current/v1")
	settings.set_api_key("sk_secret")
	var client := _client(settings)

	var away := await client.request_json(HTTPClient.METHOD_GET, "/redirect/away/echo")
	_check(away.ok, "request_json follows a redirect to another host (%s)" % away.error_code)
	var away_headers: Dictionary = away.data.headers if away.ok else {}
	_check(away.ok and away_headers.get("host", "").begins_with("localhost"), "it reached the other host")
	_check(away.ok and not away_headers.has("authorization") and not away_headers.has("x-soundza-install") and not away_headers.has("x-soundza-client"),
		"request_json sends no key or plugin headers to the other host")

	var path := TEST_DIR.path_join("away.json")
	var download := await client.download_to(_mock + "/current/v1/redirect/away/echo", path)
	var echoed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	_check(download.ok and echoed is Dictionary and echoed.headers.get("host", "").begins_with("localhost"), "download_to follows a redirect to another host")
	_check(download.ok and echoed is Dictionary and not echoed.headers.has("authorization") and not echoed.headers.has("x-soundza-install"),
		"download_to sends no key or plugin headers to the other host")

	var here := await client.request_json(HTTPClient.METHOD_GET, "/redirect/here/echo")
	_check(here.ok and here.data.headers.get("authorization") == "Bearer sk_secret", "a redirect within the API keeps the headers")
	download = await client.download_to(_mock + "/current/v1/redirect/here/files/tone.wav", TEST_DIR.path_join("here.wav"))
	_check(download.ok and FileAccess.get_file_as_bytes(TEST_DIR.path_join("here.wav")).slice(0, 4).get_string_from_ascii() == "RIFF", "download_to follows a redirect within the API")

	var before := await _hits("/current/v1/redirect/loop")
	var loop := await client.request_json(HTTPClient.METHOD_GET, "/redirect/loop")
	_check(not loop.ok and loop.error_code == "too_many_redirects", "a redirect loop stops (%s)" % loop.error_code)
	_check(await _hits("/current/v1/redirect/loop") - before == Client.MAX_REDIRECTS + 1, "after %d redirects" % Client.MAX_REDIRECTS)
	client.queue_free()


func _test_download() -> void:
	_section("download_to")
	var client := _client(_settings(_mock + "/current/v1"))
	var path := TEST_DIR.path_join("tone.wav")

	var response := await client.download_to(_mock + "/current/v1/files/tone.wav", path)
	_check(response.ok, "download succeeds")
	_check(FileAccess.get_file_as_bytes(path).slice(0, 4).get_string_from_ascii() == "RIFF", "file is written to the path")
	_check(not FileAccess.file_exists(path + ".part"), "no .part file left behind")

	var missing_path := TEST_DIR.path_join("missing.wav")
	response = await client.download_to(_mock + "/current/v1/files/missing", missing_path)
	_check(not response.ok and response.error_code == "not_found", "a 404 maps to not_found")
	_check(not FileAccess.file_exists(missing_path) and not FileAccess.file_exists(missing_path + ".part"), "a failed download leaves no file")

	FileAccess.open(path, FileAccess.WRITE).store_string("OLD")
	response = await client.download_to(_mock + "/current/v1/files/missing", path)
	_check(not response.ok and FileAccess.get_file_as_string(path) == "OLD", "a failed download keeps the file already there")
	_check(not FileAccess.file_exists(path + ".part") and not FileAccess.file_exists(path + ".bak"), "and leaves no .part or .bak")
	response = await client.download_to(_mock + "/current/v1/files/tone.wav", path)
	_check(response.ok and FileAccess.get_file_as_bytes(path).slice(0, 4).get_string_from_ascii() == "RIFF", "a download replaces the file already there")
	_check(not FileAccess.file_exists(path + ".part") and not FileAccess.file_exists(path + ".bak"), "and leaves no .part or .bak")

	var echo_path := TEST_DIR.path_join("echo.json")
	response = await client.download_to(_mock + "/current/v1/echo", echo_path)
	var echoed: Variant = JSON.parse_string(FileAccess.get_file_as_string(echo_path))
	_check(response.ok and echoed is Dictionary and echoed.headers.has("x-soundza-install"), "downloads under the base URL carry our headers")

	response = await client.download_to(_mock + "/elsewhere/v1/echo", echo_path)
	echoed = JSON.parse_string(FileAccess.get_file_as_string(echo_path))
	_check(response.ok and echoed is Dictionary and not echoed.headers.has("x-soundza-install") and not echoed.headers.has("authorization"),
		"downloads from other URLs (signed storage links) carry no headers")
	client.queue_free()


func _test_config_cache_and_offline() -> void:
	_section("config cache and offline fallback")
	var state_path := TEST_DIR.path_join("state.json")
	var settings := _settings(_mock + "/current/v1")
	var client := _client(settings)
	# Lambdas capture locals by value, so the clock reads a shared dictionary.
	var time := {"now": 1_000_000.0}
	var config := Config.new(client, settings, state_path, "1.0.0")
	config.clock = func() -> float: return time.now

	await config.refresh()
	_check(config.source == "network", "first refresh fetches (source %s)" % config.source)
	_check(config.feature("generate_sound") and config.feature("vary"), "features are exposed")
	_check(not config.feature("guest"), "guest is off until S3")
	_check(not config.feature("no_such_feature"), "unknown features are off")
	var filter_keys := config.filters().map(func(f: Dictionary) -> String: return f.key)
	_check(filter_keys == ["type", "mood"], "filters are type and mood (got %s)" % [filter_keys])
	_check(config.filters()[1].options.any(func(o: Dictionary) -> bool: return o.value == "cartoony"), "mood options come through")
	_check(int(config.generate().sound.max_takes) == 3 and config.generate().music_models[0].label == "Loop", "generate options are exposed")
	_check(int(config.guest_limits().imports_per_install) == 3 and int(config.guest_limits().previews_per_day) == 150, "guest limits are exposed")
	_check(config.update_info() == {} and config.notice() == {}, "null update and notice read as empty")

	time.now += 3000
	await config.refresh()
	_check(config.source == "cache", "within the hour it uses the cache (source %s)" % config.source)
	_check(config.feature("generate_sound"), "cached config keeps its features")

	await config.refresh(true)
	_check(config.source == "network", "force refresh fetches")

	time.now += 3601
	await config.refresh()
	_check(config.source == "network", "after an hour it fetches again (source %s)" % config.source)

	# Same base URL, but now unreachable: point the cache at the dead URL first.
	var state: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(state_path))
	state.base_url = DEAD_URL
	FileAccess.open(state_path, FileAccess.WRITE).store_string(JSON.stringify(state))
	settings._store.set_setting(Settings.BASE_URL, DEAD_URL)
	time.now += 7200
	await config.refresh()
	_check(config.source == "stale_cache" and config.last_error == "offline", "offline uses the last good copy (source %s, error %s)" % [config.source, config.last_error])
	_check(config.feature("generate_sound") and config.filters().size() == 2, "the last good copy is fully usable")

	DirAccess.remove_absolute(state_path)
	await config.refresh()
	_check(config.source == "none" and config.data == {} and config.gate == Config.Gate.OK, "offline with no cache: empty config, not blocked")

	settings._store.set_setting(Settings.BASE_URL, _mock + "/current/v1")
	await config.refresh()
	_check(config.source == "network", "back online it fetches")
	settings._store.set_setting(Settings.BASE_URL, _mock + "/newer/v1")
	await config.refresh()
	_check(config.source == "network" and config.latest_version() == "1.1.0", "a different base URL ignores the old cache")

	settings._store.set_setting(Settings.BASE_URL, _mock + "/blocked/v1")
	await config.refresh()
	_check(config.gate == Config.Gate.BLOCKED, "blocked config applies")
	var hits := await _hits("/blocked/v1/clients/godot/config")
	time.now += 60
	await config.refresh()
	_check(config.source == "network" and await _hits("/blocked/v1/clients/godot/config") == hits + 1, "a cached config that blocks is fetched again, even within the hour")

	DirAccess.remove_absolute(state_path)
	settings._store.set_setting(Settings.BASE_URL, _mock + "/numeric_latest/v1")
	await config.refresh()
	_check(config.source == "none" and config.last_error == "bad_response", "a non-string latest is a bad response (source %s, error %s)" % [config.source, config.last_error])
	_check(not FileAccess.file_exists(state_path), "and isn't cached")

	DirAccess.remove_absolute(state_path)
	settings._store.set_setting(Settings.BASE_URL, _mock + "/slow/v1")
	var done := {}
	var slow_refresh := func() -> void:
		await config.refresh()
		done.ok = true
	slow_refresh.call()
	config.dismiss_notice("welcome-1")
	while not done.has("ok"):
		await process_frame
	_check(config.source == "network" and config.notice() == {}, "a notice dismissed during a fetch stays dismissed")
	client.queue_free()


func _test_version_gate() -> void:
	_section("version gate and notice")
	var state_path := TEST_DIR.path_join("gate.json")
	for case: Array in [
		["current", "1.0.0", Config.Gate.OK],
		["newer", "1.0.0", Config.Gate.UPDATE_AVAILABLE],
		["newer", "1.1.0", Config.Gate.OK],
		["newer", "1.0.0-beta.1", Config.Gate.BLOCKED],
		["blocked", "1.0.0", Config.Gate.BLOCKED],
		["blocked", "2.0.0", Config.Gate.OK],
		["blocked_no_update", "1.0.0", Config.Gate.UPDATE_AVAILABLE],
		["blocked_no_url", "1.0.0", Config.Gate.BLOCKED],
	]:
		DirAccess.remove_absolute(state_path)
		var settings := _settings("%s/%s/v1" % [_mock, case[0]])
		var client := _client(settings)
		var config := Config.new(client, settings, state_path, case[1])
		await config.refresh()
		_check(config.gate == case[2], "%s config, installed %s -> %s (got %s)" % [case[0], case[1], Config.Gate.keys()[case[2]], Config.Gate.keys()[config.gate]])
		client.queue_free()

	DirAccess.remove_absolute(state_path)
	var settings := _settings(_mock + "/newer/v1")
	var client := _client(settings)
	var config := Config.new(client, settings, state_path, "1.0.0")
	await config.refresh()
	_check(config.notice().get("id") == "welcome-1", "the notice shows")
	_check(config.update_info().get("url") == "https://example.com/soundza-godot-1.1.0.zip", "update info is exposed")
	config.dismiss_notice("welcome-1")
	_check(config.notice() == {}, "a dismissed notice is hidden")
	var again := Config.new(client, settings, state_path, "1.0.0")
	await again.refresh()
	_check(again.notice() == {}, "dismissal is remembered by id")
	client.queue_free()


func _test_main_screen_states() -> void:
	_section("Sounds tab states")
	# scenario, update line, blocked, notice (the panel shows the update
	# line before a notice; the notice comes once it's dismissed)
	for case: Array in [
		["current", false, false, false],
		["newer", true, false, false],
		["blocked", false, true, false],
		["blocked_no_update", true, false, false],
		["blocked_no_url", false, true, false],
		["notice_no_link", false, false, true],
	]:
		var state_path := TEST_DIR.path_join("screen_%s.json" % case[0])
		var settings := _settings("%s/%s/v1" % [_mock, case[0]])
		var client := _client(settings)
		var config := Config.new(client, settings, state_path, "1.0.0")
		var screen := MainScreen.new(config, client, settings)
		root.add_child(screen)
		await config.refresh()
		_check(screen.is_banner_visible() == case[1], "%s: update line %s" % [case[0], "shown" if case[1] else "hidden"])
		_check(screen.is_blocked() == case[2], "%s: blocked state %s" % [case[0], "shown" if case[2] else "hidden"])
		_check(screen.is_notice_visible() == case[3], "%s: notice %s" % [case[0], "shown" if case[3] else "hidden"])
		_check(screen.panel().is_brand_visible() and screen.panel().in_tab, "%s: the tab's panel has the soundza mark and name" % case[0])
		if case[0] == "newer":
			screen.panel().line_buttons().back().pressed.emit()
			_check(screen.is_notice_visible(), "newer: with the update line closed, the notice shows")
		if case[0] == "blocked":
			var before := await _hits("/blocked/v1/clients/godot/config")
			screen.panel().blocked_check_again_button().pressed.emit()
			var deadline := Time.get_ticks_msec() + 3000
			while await _hits("/blocked/v1/clients/godot/config") == before and Time.get_ticks_msec() < deadline:
				await process_frame
			_check(await _hits("/blocked/v1/clients/godot/config") == before + 1, "blocked: Check again fetches the config")
		screen.queue_free()
		client.queue_free()


func _test_fetch_bytes() -> void:
	_section("preview fetch (format C4)")
	var settings := _settings(_mock + "/guest/v1")
	settings.set_api_key("sk_secret")
	var client := _client(settings)
	var link := _media_url("/media/l/coins-pickup.mp3")
	var response := await client.fetch_bytes(link)
	_check(response.ok and response.data is PackedByteArray and response.data.size() > 100, "fetch_bytes returns the file's bytes")
	var last := await _last()
	var headers: Dictionary = last.get("preview_headers", {})
	_check(last.get("preview_path") == "/media/l/coins-pickup.mp3", "it fetched the preview link")
	_check(not headers.has("authorization") and not headers.has("x-soundza-client") and not headers.has("x-soundza-install"),
		"the preview fetch sends no key and no plugin headers (got %s)" % [headers.keys()])

	# Even a link under the API's own base URL gets none.
	var echo := await client.fetch_bytes(_mock + "/guest/v1/echo")
	var echoed: Variant = JSON.parse_string(echo.data.get_string_from_utf8()) if echo.ok else null
	_check(echoed is Dictionary and not echoed.headers.has("authorization") and not echoed.headers.has("x-soundza-install"),
		"fetch_bytes sends no headers even to the API")
	var fired := []
	for signal_name in ["guest_limit", "rate_limited", "key_rejected", "offline", "server_error"]:
		client.connect(signal_name, func(_r: Client.Response) -> void: fired.append(signal_name))
	var missing := await client.fetch_bytes(_mock + "/guest/v1/files/missing")
	_check(not missing.ok and missing.error_code == "preview_unavailable", "a non-2xx preview is preview_unavailable (got %s)" % missing.error_code)
	var broken := await client.fetch_bytes(_mock + "/guest/v1/errors/server_error")
	_check(broken.error_code == "preview_unavailable", "a 500 from the storage host is preview_unavailable too")
	var dead := await client.fetch_bytes("http://127.0.0.1:9/l/x.mp3")
	_check(not dead.ok, "an unreachable preview host fails")
	_check(fired.is_empty(), "and none of them fires the client's signals: a CDN problem never reads as soundza offline (got %s)" % [fired])

	# Cancelling frees the HTTP slot at once.
	var job := Client.FetchJob.new()
	var result := {}
	var slow_fetch := func() -> void:
		result.response = await client.fetch_bytes(_mock + "/guest/v1/echo?delay=3", job)
	slow_fetch.call()
	await process_frame
	var started := Time.get_ticks_msec()
	client.cancel(job)
	_check(Time.get_ticks_msec() - started < 200, "cancel() doesn't block the editor (%d ms)" % (Time.get_ticks_msec() - started))
	await _wait_until(func() -> bool: return result.has("response"))
	_check(result.has("response") and result.response.error_code == "cancelled" and Time.get_ticks_msec() - started < 500, "cancel() ends a fetch at once with code cancelled (%s, %d ms)" % [result.response.error_code if result.has("response") else "none", Time.get_ticks_msec() - started])
	_check(client._idle.size() == Client.POOL_SIZE, "and gives its HTTPRequest back")

	# close() (the plugin turned off) ends every request at once, including
	# one still waiting for a free HTTPRequest, and refuses new ones.
	var codes := []
	var slow_json := func() -> void:
		codes.append((await client.request_json(HTTPClient.METHOD_GET, "/echo", {"delay": 3})).error_code)
	for i in Client.POOL_SIZE + 1:
		slow_json.call()
	await process_frame
	started = Time.get_ticks_msec()
	client.close()
	_check(Time.get_ticks_msec() - started < 200 and codes.size() == Client.POOL_SIZE + 1 and codes.all(func(c: String) -> bool: return c == "cancelled"),
		"close() ends every request at once with code cancelled (%s, %d ms)" % [codes, Time.get_ticks_msec() - started])
	var after := await client.request_json(HTTPClient.METHOD_GET, "/echo")
	_check(after.error_code == "cancelled", "and later requests are cancelled too")
	client.queue_free()


func _test_result_row_text() -> void:
	_section("result row")
	_check(ResultRow.format_duration(0.14) == "0.1 s", "0.14 s reads 0.1 s")
	_check(ResultRow.format_duration(12.4) == "12 s", "12.4 s reads 12 s")
	_check(ResultRow.format_duration(158.67) == "2:39", "158.67 s reads 2:39")
	_check(ResultRow.format_duration(null) == "", "no duration reads empty")
	_check(ResultRow.humanize("sound_effect") == "Sound effect", "type sound_effect reads Sound effect")
	var sound := {
		"id": "a", "title": "Coins", "type": "sound_effect", "duration": 1.02,
		"pack": {"name": "Household Foley Sounds"}, "creator": {"name": "Field Notes", "url": null},
	}
	_check(ResultRow.meta_line(sound) == "1.0 s  ·  Household Foley Sounds  ·  by Field Notes  ·  Not AI", "meta line: length, pack, creator, then Not AI; no \"Sound effect\" (got %s)" % ResultRow.meta_line(sound))
	_check(ResultRow.meta_line({"id": "b", "creator": null, "pack": null}) == "Not AI", "a result with nothing but an id still renders, and says Not AI")
	_check(ResultRow.ai_badge({"ai_content": "ai"}) == "AI", "ai_content ai -> AI badge")
	_check(ResultRow.ai_badge({"ai_content": "some_ai"}) == "Some AI", "ai_content some_ai -> Some AI badge")
	_check(ResultRow.ai_badge({}) == "", "no ai_content -> no badge")
	_check(ResultRow.ai_label({}) == "Not AI" and ResultRow.ai_label({"ai_content": "ai"}) == "AI" and ResultRow.ai_label({"ai_content": "some_ai"}) == "Some AI", "every row says AI, Some AI or Not AI")
	var some_ai := ResultRow.column_meta_line({"ai_content": "some_ai", "duration": 2.4, "type": "sound_effect"})
	_check(some_ai == "2.4 s · Some AI", "the AI label is last (got %s)" % some_ai)
	var music := {"duration": 72.0, "type": "music", "loop_seamless": true}
	_check(ResultRow.column_meta_line(music) == "1:12 · Music · Loop · Not AI", "a seamless loop says Loop; a type that isn't a sound effect shows (got %s)" % ResultRow.column_meta_line(music))
	_check(ResultRow.column_meta_line(music, true) == "1:12 · Loop · Not AI", "the Music tab leaves out Music")
	var with_takes := {"id": "t", "title": "Coins", "type": "sound_effect", "duration": 0.4, "variations": {"recorded": 2, "ai": 3}}
	_check(ResultRow.takes_count(with_takes) == 6 and ResultRow.takes_text(with_takes) == "6 takes", "a sound with 2 recorded and 3 AI variations comes in 6 takes")
	_check(ResultRow.takes_text({"variations": {"recorded": 0, "ai": 0}}) == "" and ResultRow.takes_text({}) == "", "no variations: no takes count")
	_check(ResultRow.column_meta_line(with_takes) == "0.4 s · 6 takes · Not AI", "column meta line: length, takes, Not AI (got %s)" % ResultRow.column_meta_line(with_takes))
	_check(ResultRow.meta_line(with_takes) == "0.4 s  ·  6 takes  ·  Not AI", "full meta line (got %s)" % ResultRow.meta_line(with_takes))
	# A narrow row: the type trims, then Loop goes, then the takes; the
	# length and Not AI stay.
	var actions := RowActions.new()
	var ambience := {"id": "amb", "title": "Rain", "type": "ambience", "duration": 30.0, "loop_seamless": true, "variations": {"recorded": 3, "ai": 0}}
	var whole := ResultRow.column_meta_line(ambience)
	_check(whole == "30 s · Ambience · Loop · 4 takes · Not AI", "the whole line (got %s)" % whole)
	var narrow := ResultRow.new(ambience, actions)
	root.add_child(narrow)
	narrow.set_shape(ResultRow.COLUMN)
	var seen := []
	for width in [400, 190, 150, 115, 90]:
		narrow.size = Vector2(width, 40)
		narrow._meta.size.x = width
		narrow._fit_meta()
		seen.append(narrow.meta_text())
	_check(seen[0] == whole, "wide enough: all of it (got %s)" % seen[0])
	_check(seen.all(func(text: String) -> bool: return text.begins_with("30 s") and text.ends_with("Not AI")), "the length and Not AI never go (got %s)" % [seen])
	var order_ok := true
	for text: String in seen:
		if not text.contains("Ambience") and (text.contains("Ambi") and not text.contains("…")):
			order_ok = false
		if text.contains("4 takes") and not text.contains("Loop") and text.contains("Ambi"):
			order_ok = false
		if not text.contains("Loop") and text.contains("Ambi"):
			order_ok = false
		if not text.contains("4 takes") and (text.contains("Loop") or text.contains("Ambi")):
			order_ok = false
	_check(order_ok and seen[-1] == "30 s · Not AI", "the type goes first, then Loop, then the takes (got %s)" % [seen])
	narrow.queue_free()


func _test_row_actions() -> void:
	_section("row_actions hook (format C5)")
	var actions := RowActions.new()
	var pressed := []
	actions.add("fake_add", "Add", func(sound: Dictionary, button: Button) -> void:
		pressed.append([sound.id, button.text]))
	var sound := {"id": "s1", "title": "Jump", "type": "sound_effect"}
	var row := ResultRow.new(sound, actions)
	root.add_child(row)
	var buttons := row.action_buttons()
	var first_button: Button = buttons[0] if not buttons.is_empty() else null
	_check(buttons.size() == 1 and buttons[0].text == "Add", "a registered action shows on the row")
	buttons[0].pressed.emit()
	_check(pressed == [["s1", "Add"]], "pressing it calls the action with the sound and the button")

	var changes := {"n": 0}
	actions.changed.connect(func() -> void: changes.n += 1)
	actions.add("fake_use_on", func(s: Dictionary) -> String: return "Use on JumpSound", func(_s: Dictionary, _b: Button) -> void: pass,
		{"order": 10, "tooltip": "Put it on the node", "visible": func(s: Dictionary) -> bool: return s.type == "sound_effect"})
	_check(changes.n == 1, "adding an action emits changed")
	row.sync_actions()
	buttons = _all_action_buttons(row)
	_check(buttons.map(func(b: Button) -> String: return b.text) == ["Use on JumpSound", "Add"], "actions sort by order; labels can be callables")
	_check(row.action_buttons() == [buttons[0]] and row.more_button().visible, "the full shape shows one main button, the rest in ⋯ (%s)" % [row.action_buttons().map(func(b: Button) -> String: return b.text)])
	_check(buttons[1] == first_button, "adding an action keeps the buttons already there")
	_check(buttons[0].tooltip_text == "Put it on the node", "the tooltip is set")
	_check(actions.for_sound({"id": "m", "type": "music"}).map(func(a: Dictionary) -> String: return a.id) == ["fake_add"], "visible() hides an action for some sounds")
	actions.add("fake_add", "Add again", func(_s: Dictionary, _b: Button) -> void: pass)
	_check(actions.for_sound(sound).map(func(a: Dictionary) -> String: return a.label) == ["Use on JumpSound", "Add again"], "adding the same id replaces it")
	actions.remove("fake_use_on")
	_check(not actions.has("fake_use_on") and actions.for_sound(sound).size() == 1, "remove() takes it off")
	row.sync_actions()
	_check(_all_action_buttons(row) == [first_button] and first_button.text == "Add again" and first_button.visible, "and the row keeps its other button, relabelled in place")
	_check(not row.more_button().visible, "with one action and nothing else, no ⋯")
	row.queue_free()

	# An action in progress, the way G3's Add will work: state kept by sound id.
	var importing := {}
	var pending := RowActions.new()
	pending.add("import", func(s: Dictionary) -> String: return "Adding…" if importing.has(s.id) else "Add",
		func(s: Dictionary, button: Button) -> void:
			importing[s.id] = true
			button.disabled = true,
		{"disabled": func(s: Dictionary) -> bool: return importing.has(s.id)})
	pending.add("manual", "Manual", func(_s: Dictionary, button: Button) -> void: button.disabled = true)
	row = ResultRow.new(sound, pending)
	root.add_child(row)
	var import_button: Button = _all_action_buttons(row)[0]
	var manual_button: Button = _all_action_buttons(row)[1]
	import_button.pressed.emit()
	manual_button.pressed.emit()
	pending.refresh()
	pending.refresh()
	_check(import_button.text == "Add", "refresh() waits for the end of the frame")
	pending.flush()
	_check(_all_action_buttons(row)[0] == import_button and import_button.disabled and import_button.text == "Adding…",
		"a refresh during an action keeps the same button, disabled, with its new label")
	_check(_all_action_buttons(row)[1] == manual_button and manual_button.disabled, "a button the action disabled itself stays disabled")
	importing.erase("s1")
	pending.refresh()
	await process_frame
	_check(not import_button.disabled and import_button.text == "Add", "when the action is done, a refresh enables it again")
	row.queue_free()

	# The full shape: one button, the rest in ⋯. An action run from ⋯ gets
	# the ⋯ button (so it finds its view) and shows "Adding…" in the main
	# button's place while it works.
	var full := RowActions.new()
	var adding := {}
	var got := []
	full.add("use_on", "Use on JumpSound", func(_s: Dictionary, _b: Button) -> void: pass)
	# The action doesn't call full.refresh() itself: a lambda stored in
	# `full` that holds `full` is a reference cycle, and Godot 4.3 reports
	# it as resources still in use at exit. The test refreshes after the press.
	full.add("add", func(_s: Dictionary) -> String: return "Adding…" if adding.has("s1") else "Add",
		func(_s: Dictionary, b: Button) -> void:
			got.append(b)
			adding["s1"] = true)
	row = ResultRow.new(sound, full)
	root.add_child(row)
	row.set_shape(ResultRow.FULL)
	var shown := func() -> Array: return _all_action_buttons(row).filter(func(b: Button) -> bool: return b.visible).map(func(b: Button) -> String: return b.text)
	_check(shown.call() == ["Use on JumpSound"], "full shape: only the main button shows (%s)" % [shown.call()])
	var menu := row.more_button().get_popup()
	row._fill_more()
	for i in menu.item_count:
		if menu.get_item_metadata(i) == "add":
			menu.id_pressed.emit(menu.get_item_id(i))
	_check(got.size() == 1 and got[0] == row.more_button(), "an action from ⋯ is passed the ⋯ button, so it finds its view")
	full.refresh()
	full.flush()
	_check(shown.call() == ["Adding…"], "and its Adding… shows in the main button's place (%s)" % [shown.call()])
	adding.erase("s1")
	full.refresh()
	full.flush()
	_check(shown.call() == ["Use on JumpSound"], "then the main button comes back (%s)" % [shown.call()])
	row.queue_free()

	# A project stream on a node previews once: a looping copy, the node's own left alone.
	var wav := AudioStreamWAV.new()
	wav.loop_mode = AudioStreamWAV.LOOP_FORWARD
	var once: AudioStream = Preview._once(wav)
	_check(once != wav and (once as AudioStreamWAV).loop_mode == AudioStreamWAV.LOOP_DISABLED and wav.loop_mode == AudioStreamWAV.LOOP_FORWARD, "a looping WAV previews from a copy that doesn't loop")
	var ogg := AudioStreamOggVorbis.new()
	ogg.loop = true
	_check(not bool(Preview._once(ogg).get("loop")) and ogg.loop, "and a looping Ogg too")
	var flat := AudioStreamWAV.new()
	_check(Preview._once(flat) == flat, "a stream that doesn't loop plays as it is")

	# Values from JSON and from callables are shown, never cast.
	var odd := RowActions.new()
	odd.add("count", func(_s: Dictionary) -> int: return 42, func(_s: Dictionary, _b: Button) -> void: pass, {"tooltip": 7})
	row = ResultRow.new({"id": "x", "title": null, "type": 3, "duration": "long", "creator": {"name": null}}, odd)
	root.add_child(row)
	_check(row._title.text == "Untitled" and row.action_buttons()[0].text == "42" and row.action_buttons()[0].tooltip_text == "7",
		"a null title and a numeric label or tooltip render without a script error")
	row.queue_free()

	# Through the Sounds tab, the way plugin.gd will use it.
	var screen := await _screen("guest")
	await screen.search("coin")
	var calls := []
	screen.row_actions.add("fake_import", "Import", func(s: Dictionary, _b: Button) -> void: calls.append(s.id))
	var rows: Array = screen.search_view().rows()
	_check(not rows.is_empty() and rows.all(func(r: ResultRow) -> bool: return r.action_buttons().size() == 1),
		"an action added after results are shown appears on every row")
	rows[0].action_buttons()[0].pressed.emit()
	_check(calls == [rows[0].sound.id], "and gets that row's sound")
	await _free_screen(screen)


## A row's action buttons, shown or not (the full shape hides all but the main one).
func _all_action_buttons(row: ResultRow) -> Array[Button]:
	var out: Array[Button] = []
	for child in row.find_child("Actions", true, false).get_children():
		if child is Button and child.has_meta("action_id") and not child.is_queued_for_deletion():
			out.append(child)
	return out


func _test_filter_bar() -> void:
	_section("filter bar from config")
	var screen := await _screen("guest")
	var view: SearchView = screen.search_view()
	var bar := view.filter_bar()
	_check(bar.keys() == ["type", "mood"], "a dropdown per config filter (got %s)" % [bar.keys()])
	var type_menu := bar.menu_for("type")
	_check(type_menu.item_count == 4 and type_menu.get_item_text(0) == "Any type" and type_menu.get_item_text(2) == "Sound effects",
		"options come from the config, after Any")
	_check(bar.values() == {}, "nothing chosen by default")

	bar.set_filters([{"key": "type", "label": "Type", "options": [{"value": "music", "label": "Music"}]},
		{"key": "tempo", "label": "Tempo", "options": [{"value": "fast", "label": "Fast"}]}, "junk"])
	_check(bar.keys() == ["type", "tempo"], "a new filter from the server shows with no plugin change; junk is skipped")
	screen._config.changed.emit()
	_check(bar.keys() == ["type", "mood"], "a config change rebuilds the bar")

	await view.search("coin")
	_check(bar.set_value("type", "music"), "choosing a filter")
	await _wait_until(func() -> bool: return view.state == "results")
	await _wait_until(func() -> bool: return view.rows().size() > 0)
	var last := await _last()
	_check(last.search.get("type") == "music" and last.search.get("q") == "coin", "the search sends the filter (got %s)" % [last.search])
	_check(view.rows().all(func(r: ResultRow) -> bool: return r.sound.type == "music"), "and shows its results")
	bar.set_value("mood", "retro")
	await _wait_until(func() -> bool: return view.state != "loading")
	last = await _last()
	_check(last.search.get("mood") == "retro" and last.search.get("type") == "music", "filters combine")
	# No sound is both, so the API drops type and says so, as production does.
	_check(view.state == "results" and view.rows().all(func(r: ResultRow) -> bool: return "retro" in r.sound.mood),
		"a type that matched nothing is relaxed: results for the other filters")
	_check(view.relaxed_text() == "Nothing matched Type: Music, so these results ignore it.", "with a line saying so (got %s)" % view.relaxed_text())
	_check(bar.values() == {"type": "music", "mood": "retro"}, "and the dropdowns stay as the person set them")
	await view.load_more()
	last = await _last()
	_check(last.search.get("page") == "2" and not last.search.has("type"), "later pages leave the relaxed filter out, like next_page")

	screen._config.changed.emit()
	_check(bar.values() == {"type": "music", "mood": "retro"}, "choices survive a config refresh")
	await _free_screen(screen)


func _test_search_states() -> void:
	_section("search states")
	var screen := await _screen("guest")
	var view: SearchView = screen.search_view()
	_check(view.state == "welcome", "first run shows the welcome state")
	var examples: Array = view.example_buttons().map(func(b: Button) -> String: return b.text)
	_check(examples == ["coin pickup", "forest ambience", "boss music"], "with example searches (got %s)" % [examples])

	view.example_buttons()[1].pressed.emit()
	_check(view.query_text() == "forest ambience", "an example fills the search box")
	_check(view.state == "loading", "loading state while the search runs")
	await _wait_until(func() -> bool: return view.state != "loading")
	_check(view.state == "results" and view.rows().size() > 0, "results state with rows")
	var last := await _last()
	_check(last.search.get("q") == "forest ambience" and last.search.get("page") == "1" and last.search.get("per_page") == str(SearchView.PER_PAGE),
		"GET /sounds/search with q, page and per_page (got %s)" % [last.search])

	var slow := {}
	var run_slow := func() -> void:
		await view.search("slow")
		slow.done = true
	run_slow.call()
	await process_frame
	_check(view.state == "loading" and view.rows().is_empty(), "a new search clears the old results and shows loading")
	await view.search("coin")
	await _wait_until(func() -> bool: return slow.has("done"))
	_check(view.state == "results" and view.rows().all(func(r: ResultRow) -> bool: return "-coin-" in r.sound.id),
		"a slower earlier search doesn't overwrite a newer one")

	await view.search("slow pages")
	view.load_more()
	await view.search("coin")
	await _wait_for_ms(1500)
	_check(view.rows().size() == 20 and view.rows().all(func(r: ResultRow) -> bool: return "-coin-" in r.sound.id),
		"a page still loading when a new search starts never joins its results")

	await view.search("slow pages")
	view.load_more()
	view.filter_bar().set_value("type", "music")
	await _wait_for_ms(1500)
	_check(view.rows().size() == 20 and view.rows().all(func(r: ResultRow) -> bool: return r.sound.type == "music"),
		"a filter change while a page loads leaves no old rows")
	view.filter_bar().set_value("type", "")

	await view.search("nothing")
	_check(view.state == "empty", "no results shows the empty state")
	_check(view._empty_title.text == "Nothing matched \"nothing\".", "saying what was searched")
	_check(view.generate_button().visible and view.missing_toggle().visible, "with Generate it and Tell us what was missing")
	var generated := []
	view.generate_requested.connect(func(q: String) -> void: generated.append(q))
	view.generate_button().pressed.emit()
	_check(generated == ["nothing"], "Generate it emits generate_requested with the search (the panel opens Make with AI)")

	screen._config.data.features.generate_sound = false
	await view.search("nothing")
	_check(not view.generate_button().visible, "Generate it hides when the config turns generate_sound off")

	await view.search("broken")
	_check(view.state == "error" and view.error_text() == "Something went wrong. Try again.", "a server error shows the error state (%s)" % view.error_text())
	await view.search("rate limit")
	_check(view.state == "error" and view.error_text() == "Too many searches at once. Try again in a minute.", "a 429 says it in our words, no raw seconds (%s)" % view.error_text())

	await view.search("")
	_check(view.state == "welcome", "an empty search goes back to the welcome state")
	await _free_screen(screen)

	var offline_settings := _settings(DEAD_URL)
	var offline_client := _client(offline_settings)
	var offline_config := Config.new(offline_client, offline_settings, TEST_DIR.path_join("offline.json"), "1.0.0")
	var offline_screen := MainScreen.new(offline_config, offline_client, offline_settings)
	offline_screen.size = Vector2(1000, 700)
	root.add_child(offline_screen)
	await offline_config.refresh()
	await offline_screen.search("coin")
	_check(offline_screen.search_view().state == "offline", "no connection shows the offline state")
	_check(offline_screen.search_view().filter_bar().keys().is_empty(), "with no config there are no filters, and search still works")
	offline_screen.queue_free()
	offline_client.queue_free()


func _test_paging() -> void:
	_section("infinite scroll")
	var screen := await _screen("guest")
	var view: SearchView = screen.search_view()
	await view.search("coin")
	_check(view.rows().size() == 20 and view.has_more(), "page 1: 20 results and more to come")
	await view.load_more()
	var last := await _last()
	_check(view.rows().size() == 40 and last.search.get("page") == "2", "the next page is appended (page %s)" % last.search.get("page"))
	await view.load_more()
	_check(view.rows().size() == 45 and not view.has_more(), "the last page ends it (next_page null)")
	var before := await _hits("/guest/v1/sounds/search")
	await view.load_more()
	_check(await _hits("/guest/v1/sounds/search") == before, "no request past the last page")
	_check(view.footer_text() == "No more results.", "the footer says so")
	var ids := {}
	for row: ResultRow in view.rows():
		ids[row.sound.id] = true
	_check(ids.size() == 45, "no result is shown twice")
	await _free_screen(screen)

	# Today's keyless search: no previews and three pages (docs/godot-plugin-workplan.md C1).
	screen = await _screen("keyless")
	view = screen.search_view()
	await view.search("coin")
	await view.load_more()
	await view.load_more()
	_check(view.rows().size() == 60 and not view.has_more(), "keyless: stops after page 3 when next_page is null")
	_check(view.footer_text() == "Sign in to see all 100 results.", "and offers sign-in for the rest (got %s)" % view.footer_text())
	view._has_more = true
	await view.load_more()
	_check(not view.has_more() and view.rows().size() == 60 and view.state == "results", "a 401 key_required past the last page just ends the list")
	await _free_screen(screen)


func _test_preview() -> void:
	_section("preview")
	var screen := await _screen("guest")
	screen._config._client._settings.set_api_key("")
	var view: SearchView = screen.search_view()
	var preview: Preview = screen.preview
	await view.search("coin")
	var rows: Array = view.rows()
	var first: ResultRow = rows[0]
	var second: ResultRow = rows[1]
	var files_before := _user_files()
	_check(first.has_preview() and not first.sign_in_to_listen_button().visible, "a guest result has a play button")

	first.play_button().pressed.emit()
	_check(first.state() == "loading", "pressing play shows loading")
	await _wait_until(func() -> bool: return first.state() != "loading")
	_check(first.state() == "playing" and preview.current_id() == first.sound.id, "then plays")
	var player := preview.player()
	_check(player.stream is AudioStreamMP3 and player.stream.get_length() > 0.0, "from an AudioStreamMP3 made in memory")
	_check(player.get_parent() == preview and preview.get_parent() == screen, "the player belongs to the Sounds tab, not to a scene")
	_check(_user_files() == files_before, "nothing is written to disk")
	var last := await _last()
	_check(not last.preview_headers.has("authorization") and not last.preview_headers.has("x-soundza-install"), "the preview fetch sends no headers")

	second.play_button().pressed.emit()
	await _wait_until(func() -> bool: return second.state() != "loading")
	_check(second.state() == "playing" and first.state() == "stopped", "playing another stops the first: one at a time")
	_check(preview.current_id() == second.sound.id, "only the second is current")

	second.play_button().pressed.emit()
	_check(second.state() == "stopped" and not preview.is_playing(), "pressing it again stops it")
	first.play_button().pressed.emit()
	_check(first.state() == "playing", "a preview played before starts at once, from memory")
	preview.stop()
	_check(first.state() == "stopped" and not preview.is_playing(), "stop() stops it")

	first.play_button().pressed.emit()
	var first_id: String = first.sound.id
	await view.search("forest")
	_check(not preview.is_playing() and preview.state_of(first_id) == "stopped", "a new search stops the preview")

	# Stopped previews give their HTTP slot back: a search right after isn't held up.
	for i in Client.POOL_SIZE:
		preview.play({"id": "slow%d" % i, "preview_files": [{"link": _mock + "/guest/v1/echo?delay=3"}]})
		await process_frame
	var started := Time.get_ticks_msec()
	preview.stop()
	await view.search("coin")
	_check(Time.get_ticks_msec() - started < 1000, "a search isn't delayed by stopped previews (%d ms)" % (Time.get_ticks_msec() - started))
	_check(not preview.is_fetching(), "and no preview fetch is left running")

	# A preview link that answers with an error.
	var broken_row: ResultRow = view.rows()[2]
	broken_row.sound.preview_files[0].link = _mock + "/guest/v1/files/missing"
	var offline_fired := []
	screen._config._client.offline.connect(func(_r: Client.Response) -> void: offline_fired.append(true))
	broken_row.play_button().pressed.emit()
	await _wait_until(func() -> bool: return broken_row.state() != "loading")
	_check(broken_row.state() == "unavailable" and broken_row.is_unavailable_visible(), "a preview that fails shows Preview not available on its row")
	_check(offline_fired.is_empty(), "without marking soundza offline")

	# Hiding the tab stops a preview.
	first = view.rows()[0]
	first.play_button().pressed.emit()
	await _wait_until(func() -> bool: return first.state() != "loading")
	_check(preview.is_playing(), "a preview plays")
	screen.visible = false
	_check(not preview.is_playing() and first.state() == "stopped", "hiding the Sounds tab stops it")
	screen.visible = true

	var stale := {}
	var play_slow := func() -> void:
		await preview.play({"id": "slow", "preview_files": [{"link": _mock + "/guest/v1/echo?delay=0.5"}]})
		stale.done = true
	play_slow.call()
	preview.stop()
	await _wait_until(func() -> bool: return stale.has("done"))
	_check(not preview.is_playing() and preview.state_of("slow") == "stopped", "a preview stopped while loading doesn't start later")
	await _free_screen(screen)

	screen = await _screen("keyless")
	view = screen.search_view()
	await view.search("coin")
	first = view.rows()[0]
	_check(not first.has_preview() and first.play_button().disabled, "keyless results today have no preview")
	_check(first.sign_in_to_listen_button().visible and first.sign_in_to_listen_button().text == "Sign in to listen", "so the row says Sign in to listen")
	var asked := []
	screen.sign_in_requested.connect(func() -> void: asked.append(true))
	first.sign_in_to_listen_button().pressed.emit()
	_check(asked.size() == 1, "which asks for sign-in (G5)")
	await _free_screen(screen)


func _test_guest() -> void:
	_section("no guest counts (S3b)")
	var screen := await _screen("guest")
	var view: SearchView = screen.search_view()
	_check(view.guest_text() == "", "nothing shows before a response")
	await view.search("coin")
	_check(view.guest_text() == "", "nothing counts down after one either (got %s)" % view.guest_text())
	await _free_screen(screen)


func _test_guest_limit() -> void:
	_section("guest_limit")
	var screen := await _screen("guest")
	var view: SearchView = screen.search_view()
	var got := []
	screen._config._client.guest_limit.connect(func(response: Client.Response) -> void: got.append(response))
	await view.search("guest limit")
	_check(got.size() == 1 and got[0].error_code == "guest_limit" and got[0].status == 429, "a 429 guest_limit emits guest_limit for sign-in (G5)")
	_check(not view.is_limit_bar_visible(), "the sign-up pop-up says it, not a bar over the results")
	_check(view.error_text().contains("Sign up free to keep adding"), "and the search area says it in our words (%s)" % view.error_text())

	got.clear()
	await screen._config._client.request_json(HTTPClient.METHOD_GET, "/errors/guest_limit")
	_check(got.size() == 1, "a guest_limit from any request the plugin makes (an import, G3) does the same")
	await _free_screen(screen)


func _test_missing_feedback() -> void:
	_section("tell us what was missing")
	var screen := await _screen("guest")
	var view: SearchView = screen.search_view()
	await view.search("nothing")
	view.missing_toggle().pressed.emit()
	_check(view.missing_text().is_visible_in_tree() and view.missing_send_button().disabled, "the form opens, Send waits for text")
	view.missing_text().text = "A frog croak, cartoony"
	view.missing_text().text_changed.emit(view.missing_text().text)
	_check(not view.missing_send_button().disabled, "typing enables Send")
	view.missing_send_button().pressed.emit()
	await _wait_until(func() -> bool: return view.missing_status() != "Sending…")
	var last := await _last()
	_check(last.get("feedback") == {"kind": "missing_sound", "source": "person_said", "message": "A frog croak, cartoony", "query": "nothing"},
		"POST /feedback with kind missing_sound, source person_said, the search and what they typed (got %s)" % [last.get("feedback")])
	_check(view.missing_status() == "Sent. Thank you.", "it says it was sent")

	await view.search("nothing")
	view.missing_toggle().pressed.emit()
	view.missing_text().text = "A door creak"
	view.missing_text().text_changed.emit(view.missing_text().text)
	var before := await _hits("/guest/v1/feedback")
	for i in 3:
		view.missing_text().text_submitted.emit(view.missing_text().text)
	view.missing_send_button().pressed.emit()
	await _wait_until(func() -> bool: return view.missing_status() != "Sending…")
	_check(await _hits("/guest/v1/feedback") == before + 1, "pressing Enter again while it sends doesn't send it twice")

	await view.search("nothing")
	view.missing_toggle().pressed.emit()
	view.missing_text().text = "too many"
	view.missing_send_button().pressed.emit()
	await _wait_until(func() -> bool: return view.missing_status() != "Sending…")
	_check(view.missing_status() == "Couldn't send it right now. Try again later.", "a refused report says it wasn't sent, in our words (%s)" % view.missing_status())
	await _free_screen(screen)


## A Sounds tab on `scenario`, with its config loaded.
func _screen(scenario: String) -> MainScreen:
	var settings := _settings("%s/%s/v1" % [_mock, scenario])
	var client := _client(settings)
	var config := Config.new(client, settings, TEST_DIR.path_join("screen_%s.json" % scenario), "1.0.0")
	var screen := MainScreen.new(config, client, settings)
	screen.size = Vector2(1000, 700)
	root.add_child(screen)
	await config.refresh(true)
	return screen


func _free_screen(screen: MainScreen) -> void:
	screen.preview.stop()
	var client: Node = screen._config._client
	screen.queue_free()
	client.queue_free()
	await process_frame


func _wait_for_ms(ms: int) -> void:
	var deadline := Time.get_ticks_msec() + ms
	while Time.get_ticks_msec() < deadline:
		await process_frame


func _wait_until(condition: Callable, timeout_ms := 5000) -> void:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while not condition.call() and Time.get_ticks_msec() < deadline:
		await process_frame


## What the mock saw last: search query, preview headers, feedback body.
func _last() -> Dictionary:
	var client := _client(_settings(_mock))
	var response := await client.request_json(HTTPClient.METHOD_GET, "/_mock/last")
	client.queue_free()
	return response.data if response.ok else {}


## Every file under user://, to check nothing new was written.
func _user_files(dir := "user://") -> PackedStringArray:
	var out := PackedStringArray()
	for file in DirAccess.get_files_at(dir):
		out.append(dir.path_join(file))
	for sub in DirAccess.get_directories_at(dir):
		out.append_array(_user_files(dir.path_join(sub)))
	return out


## The mock's address under the host name preview links use (another host).
func _media_url(path: String) -> String:
	return _mock.replace("127.0.0.1", "localhost") + path


func _test_audio_buses() -> void:
	_section("Add audio buses")
	var saved_layout := AudioServer.generate_bus_layout()
	var saved_path: Variant = ProjectSettings.get_setting(AudioBuses.LAYOUT_SETTING)
	_check(AudioBuses.layout_path() == "res://default_bus_layout.tres", "layout path defaults to res://default_bus_layout.tres")
	var path := TEST_DIR.path_join("buses.tres")
	ProjectSettings.set_setting(AudioBuses.LAYOUT_SETTING, path)
	_check(AudioBuses.layout_path() == path, "layout path follows the project's audio/buses/default_bus_layout")

	# A fresh project: only Master, no effects, no layout file.
	AudioServer.set_bus_layout(AudioBusLayout.new())
	_check(AudioServer.bus_count == 1 and not FileAccess.file_exists(path), "fresh project: only Master, no layout file")
	_check(not AudioBuses.is_set_up(), "fresh project: not set up")
	var added := AudioBuses.add_buses()
	_check(added == PackedStringArray(["SFX", "UI", "Music", "Ambience", "Limiter"]), "fresh project: adds the four buses and the limiter (got %s)" % [added])
	_check(_bus_names() == ["Master", "SFX", "UI", "Music", "Ambience"], "fresh project: buses in order (got %s)" % [_bus_names()])
	var sends_to_master := true
	for i in range(1, AudioServer.bus_count):
		sends_to_master = sends_to_master and AudioServer.get_bus_send(i) == "Master"
	_check(sends_to_master, "fresh project: every new bus sends to Master")
	_check(AudioServer.get_bus_effect_count(0) == 1 and AudioServer.get_bus_effect(0, 0) is AudioEffectHardLimiter, "fresh project: a Hard Limiter on Master")
	_check(AudioBuses.is_set_up(), "fresh project: set up afterwards")
	var saved := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE) as AudioBusLayout
	AudioServer.set_bus_layout(AudioBusLayout.new())
	if saved != null:
		AudioServer.set_bus_layout(saved)
	_check(_bus_names() == ["Master", "SFX", "UI", "Music", "Ambience"] and AudioBuses.is_set_up(), "fresh project: the saved layout file has the buses and the limiter")
	_check(AudioBuses.describe(added) == "Added the SFX, UI, Music and Ambience buses and a limiter on Master, and saved the bus layout to %s." % path, "fresh project: message (got %s)" % AudioBuses.describe(added))

	# A second run changes nothing and doesn't touch the file. A comment line
	# marks the file, so a rewrite would drop it.
	var file_before := FileAccess.get_file_as_string(path) + "\n; marker\n"
	FileAccess.open(path, FileAccess.WRITE).store_string(file_before)
	var again := AudioBuses.add_buses()
	_check(again.is_empty(), "second run: adds nothing")
	_check(_bus_names() == ["Master", "SFX", "UI", "Music", "Ambience"] and AudioServer.get_bus_effect_count(0) == 1, "second run: buses and Master effects unchanged")
	_check(FileAccess.get_file_as_string(path) == file_before, "second run: layout file not rewritten")
	_check(AudioBuses.describe(again) == "Your project already has the SFX, UI, Music and Ambience buses and a limiter on Master.", "second run: message")

	# A project with its own buses: they and their effects stay, only the
	# missing ones are added, and an old-style Limiter counts as a limiter.
	var own := AudioBusLayout.new()
	AudioServer.set_bus_layout(own)
	AudioServer.add_bus_effect(0, AudioEffectLimiter.new())
	for bus: String in ["Music", "Voices"]:
		AudioServer.add_bus()
		AudioServer.set_bus_name(AudioServer.bus_count - 1, bus)
	var music := AudioServer.get_bus_index("Music")
	AudioServer.set_bus_volume_db(music, -6.0)
	AudioServer.set_bus_send(music, "Voices")
	var reverb := AudioEffectReverb.new()
	AudioServer.add_bus_effect(music, reverb)
	var existing := AudioBuses.add_buses()
	_check(existing == PackedStringArray(["SFX", "UI", "Ambience"]), "own buses: adds only the missing ones, no second limiter (got %s)" % [existing])
	_check(_bus_names() == ["Master", "Music", "Voices", "SFX", "UI", "Ambience"], "own buses: kept in place, new ones after (got %s)" % [_bus_names()])
	music = AudioServer.get_bus_index("Music")
	_check(AudioServer.get_bus_volume_db(music) == -6.0 and AudioServer.get_bus_send(music) == "Voices", "own buses: Music keeps its volume and send")
	_check(AudioServer.get_bus_effect_count(music) == 1 and AudioServer.get_bus_effect(music, 0) == reverb, "own buses: Music keeps its reverb")
	_check(AudioServer.get_bus_effect_count(0) == 1 and AudioServer.get_bus_effect(0, 0) is AudioEffectLimiter, "own buses: Master keeps its own limiter")
	_check(AudioBuses.describe(existing) == "Added the SFX, UI and Ambience buses and saved the bus layout to %s." % path, "own buses: message")
	_check(AudioBuses.add_buses().is_empty(), "own buses: a second run adds nothing")

	# Only the limiter missing.
	AudioServer.remove_bus_effect(0, 0)
	_check(AudioBuses.add_buses() == PackedStringArray(["Limiter"]), "no limiter: adds just the limiter")
	_check(AudioBuses.describe(PackedStringArray(["Music"])) == "Added the Music bus and saved the bus layout to %s." % path, "one bus: message")
	_check(AudioBuses.describe(PackedStringArray(["Limiter"])) == "Added a limiter on Master and saved the bus layout to %s." % path, "limiter only: message")
	_check(AudioBuses.describe(PackedStringArray(["SFX", "Limiter"]), false) == "Added the SFX bus and a limiter on Master.", "toast: no path")

	# A layout path in a folder that doesn't exist yet: the folder is made.
	var nested := TEST_DIR.path_join("new_folder/buses.tres")
	ProjectSettings.set_setting(AudioBuses.LAYOUT_SETTING, nested)
	AudioServer.set_bus_layout(AudioBusLayout.new())
	_check(AudioBuses.add_buses().size() == 5 and AudioBuses.last_save_error == OK and FileAccess.file_exists(nested), "new folder: made, and the layout saved there")

	# A failed save (checked by hand: Godot logs its own ERROR line, which
	# run.sh counts as a failure) returns nothing, sets last_save_error and
	# puts the live buses back.

	AudioServer.set_bus_layout(saved_layout)
	ProjectSettings.set_setting(AudioBuses.LAYOUT_SETTING, saved_path)


func _bus_names() -> Array[String]:
	var names: Array[String] = []
	for i in AudioServer.bus_count:
		names.append(AudioServer.get_bus_name(i))
	return names


## How many times the mock has served `path`.
func _hits(path: String) -> int:
	var client := _client(_settings(_mock))
	var response := await client.request_json(HTTPClient.METHOD_GET, "/_mock/hits")
	client.queue_free()
	return int(response.data.get(path, 0)) if response.ok else -1


func _settings(base_url: String) -> Settings:
	var store := FakeStore.new()
	store.set_setting(Settings.BASE_URL, base_url)
	return Settings.new(store)


func _client(settings: Settings) -> Client:
	var client := Client.new(settings, "1.0.0")
	root.add_child(client)
	return client


func _section(title: String) -> void:
	print("\n# " + title)


func _check(ok: bool, what: String) -> void:
	if ok:
		_passed += 1
		print("  ok    " + what)
	else:
		_failed += 1
		print("  FAIL  " + what)


func _clean_test_dir() -> void:
	var dir := DirAccess.open("user://")
	if dir and dir.dir_exists("soundza_tests"):
		for file in DirAccess.get_files_at(TEST_DIR):
			DirAccess.remove_absolute(TEST_DIR.path_join(file))
		dir.remove("soundza_tests")
	DirAccess.make_dir_recursive_absolute(TEST_DIR)
