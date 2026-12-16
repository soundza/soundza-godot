@tool
extends EditorPlugin
## Test only. tests/run.sh starts a headless editor with this plugin enabled.
## It points the Soundza plugin at the mock (SOUNDZA_MOCK_URL, SOUNDZA_SCENARIO),
## enables and disables it twice, checks the Sounds tab state for the scenario,
## then quits with 0 or 1. In the "guest" scenario it also searches and plays a
## preview in the editor. The "teardown" scenario turns it off mid-request
## instead (_check_teardown). With SOUNDZA_SCREENSHOT set (and a real display) it
## also saves a PNG of the Sounds tab, after searching for SOUNDZA_SEARCH if
## set (and playing the first result with SOUNDZA_PLAY=1). With
## SOUNDZA_SIGN_IN_SHOTS set to a path prefix, it shoots the sign-in steps
## instead: <prefix>-limit.png, -code.png, -signed-in.png and -menu.png (run
## the mock with sign-ins left pending for the code shot).

const Isolation := preload("res://tests/isolation.gd")

var _failed := 0


func _enter_tree() -> void:
	_run.call_deferred()


func _run() -> void:
	if Isolation.refuse("EDITOR_CHECK"):
		get_tree().quit(1)
		return
	var scenario := OS.get_environment("SOUNDZA_SCENARIO")
	await _frames(10)
	var base_url := "%s/%s/v1" % [OS.get_environment("SOUNDZA_MOCK_URL"), scenario]
	if not OS.get_environment("SOUNDZA_BASE_URL").is_empty():
		# For screenshots against a real server.
		base_url = OS.get_environment("SOUNDZA_BASE_URL")
	# The plugin reads it first and never saves it (tests/isolation.gd).
	OS.set_environment("SOUNDZA_BASE_URL", base_url)

	if scenario == "teardown":
		await _check_teardown(base_url)
		print("EDITOR_CHECK %s" % ("OK" if _failed == 0 else "FAILED"))
		get_tree().quit(0 if _failed == 0 else 1)
		return

	for round in 2:
		print("editor check: enable (round %d, %s)" % [round + 1, scenario])
		EditorInterface.set_plugin_enabled("soundza", true)
		_check(EditorInterface.is_plugin_enabled("soundza"), "plugin is enabled")
		var screen := await _wait_for_screen()
		_check(screen != null, "the Sounds tab is added")
		if screen != null:
			var loaded := await _wait_for_config(screen)
			_check(loaded, "config loads from the mock")
			match scenario:
				"newer":
					_check(screen.is_banner_visible() and not screen.is_blocked(), "newer latest -> update banner")
					_check(not screen.is_notice_visible(), "the notice waits until the update line is closed, as in the dock")
				"blocked":
					_check(screen.is_blocked() and not screen.is_banner_visible(), "below min_supported -> blocked")
				"guest":
					_check(not screen.is_banner_visible() and not screen.is_blocked(), "current -> no banner")
					await _check_search(screen)
					if OS.get_environment("SOUNDZA_SIGN_IN_SHOTS").is_empty():
						await _check_sign_in(screen)
					elif round == 0:
						await _sign_in_shots(screen, OS.get_environment("SOUNDZA_SIGN_IN_SHOTS"))
				_:
					_check(not screen.is_banner_visible() and not screen.is_blocked(), "current -> no banner")
			if round == 0 and scenario == "current":
				await _check_audio_buses()
			if round == 0 and not OS.get_environment("SOUNDZA_SCREENSHOT").is_empty():
				await _screenshot(screen, OS.get_environment("SOUNDZA_SCREENSHOT"))

		print("editor check: disable (round %d)" % [round + 1])
		EditorInterface.set_plugin_enabled("soundza", false)
		await _frames(5)
		_check(not EditorInterface.is_plugin_enabled("soundza"), "plugin is disabled")
		_check(_find_screen() == null, "the Sounds tab is removed")
		_check(EditorInterface.get_base_control().get_tree().root.find_child("SoundzaClient", true, false) == null, "the API client is removed")
		_check(_find_sign_in() == null, "sign-in is removed")

	print("EDITOR_CHECK %s" % ("OK" if _failed == 0 else "FAILED"))
	get_tree().quit(0 if _failed == 0 else 1)


## Turns the plugin off while the config, a search, a preview and an update
## download are all still waiting on the mock, then on again: run.sh fails the
## run on any error or leak this prints. The mock answers the config 2 s late.
func _check_teardown(base_url: String) -> void:
	print("editor check: enable, start requests, disable mid-request")
	EditorInterface.set_plugin_enabled("soundza", true)
	var screen := await _wait_for_screen()
	_check(screen != null, "teardown: the Sounds tab is added")
	if screen == null:
		return
	# Hiding the tab stops a preview, so show it first.
	EditorInterface.set_main_screen_editor("Sounds")
	await _frames(5)
	screen.search("slow")
	screen.preview.play({"id": "slow", "preview_files": [{"link": base_url + "/echo?delay=3"}]})
	var updater: Node = get_tree().get_first_node_in_group(&"soundza_updater")
	# A download runs on a thread, and turning the plugin off waits for its
	# next chunk: this one answers after half a second.
	updater.updater.install({"version": "99.0.0", "url": base_url + "/echo?delay=0.5", "sha256": "0".repeat(64)})
	# A sign-in that polls every 0.3 s (the mock keeps it pending).
	var sign_in: Node = _find_sign_in()
	sign_in.open_url = func(_url: String) -> void: pass
	sign_in.flow_wait = func(_seconds: float) -> void: await get_tree().create_timer(0.3).timeout
	sign_in.start()
	var flow: RefCounted = sign_in.flow
	await _frames(5)
	_check(screen._config.source == "none", "teardown: the config fetch is in flight")
	_check(screen.search_view().state == "loading", "teardown: the search is in flight")
	_check(screen.preview.is_fetching(), "teardown: the preview fetch is in flight")
	_check(updater.updater.busy, "teardown: the update download is in flight")
	var started := Time.get_ticks_msec()
	EditorInterface.set_plugin_enabled("soundza", false)
	var took := Time.get_ticks_msec() - started
	_check(took < 1500, "teardown: turning it off doesn't wait for the requests (%d ms)" % took)
	await _frames(5)
	_check(_find_screen() == null, "teardown: the Sounds tab is removed")
	_check(get_tree().root.find_child("SoundzaClient", true, false) == null, "teardown: the API client is removed")
	var polls: int = flow.polls
	# Long enough for every delayed answer to come back to the freed nodes.
	await get_tree().create_timer(4.0).timeout
	_check(flow.state == "cancelled" and flow.polls == polls, "teardown: the sign-in stops quietly (%s, %d more polls)" % [flow.state, flow.polls - polls])

	print("editor check: enable again after the teardown")
	EditorInterface.set_plugin_enabled("soundza", true)
	screen = await _wait_for_screen()
	_check(screen != null, "teardown: the Sounds tab comes back")
	if screen == null:
		return
	_check(await _wait_for_config(screen), "teardown: config loads after re-enabling")
	await screen.search("coin")
	_check(screen.search_view().state == "results" and screen.search_view().rows().size() > 0, "teardown: a search works after re-enabling")
	EditorInterface.set_plugin_enabled("soundza", false)
	await _frames(5)
	_check(_find_screen() == null, "teardown: the Sounds tab is removed again")
	# The editor saves the enabled plugins list a moment later; quitting before
	# that leaves soundza enabled in project.godot for the updater check.
	await get_tree().create_timer(2.0).timeout


## Search and preview inside the editor, with the editor's theme.
func _check_search(screen: Control) -> void:
	var view: Control = screen.search_view()
	# With the dock on (G10b), the tab puts back the search it had last time.
	_check(view.state == "welcome" or not view.query_text().is_empty(), "the search starts on the welcome state, or on the search it had last time (%s)" % view.state)
	await screen.search("coin")
	_check(view.state == "results" and view.rows().size() > 0, "a search shows results")
	var row: Control = view.rows()[0]
	row.play_button().pressed.emit()
	var deadline := Time.get_ticks_msec() + 5000
	while row.state() == "loading" and Time.get_ticks_msec() < deadline:
		await _frames(1)
	_check(row.state() == "playing", "a preview plays in the editor")
	screen.preview.stop()
	_check(row.state() == "stopped", "and stops")


## Sign-in inside the editor (G5): a guest limit opens the panel, sign-in
## finishes against the mock, the account line follows, and Sign out works.
func _check_sign_in(screen: Control) -> void:
	var sign_in: Node = _find_sign_in()
	_check(sign_in != null, "sign-in is added")
	if sign_in == null:
		return
	var opened := []
	sign_in.open_url = func(url: String) -> void: opened.append(url)
	sign_in.flow_wait = func(_seconds: float) -> void: await get_tree().process_frame
	var account: Node = screen.find_child("SoundzaAccount", true, false)
	_check(account != null and account.shown() == "Sign in free: 500 sounds a week", "the account line offers a free account to a guest (%s)" % (account.shown() if account != null else "none"))
	_check(account != null and screen.get_child(screen.get_child_count() - 1).find_child("SoundzaAccount", true, false) == account, "at the foot of the tab")
	await screen._config._client.request_json(HTTPClient.METHOD_GET, "/errors/guest_limit")
	await _until(func() -> bool: return sign_in.panel.visible)
	_check(sign_in.panel.visible and sign_in.panel.step == "sign_up" and sign_in.panel.heading_text().contains("Sign up free to keep adding"), "a guest limit opens the sign-up pop-up")
	sign_in.panel.get_ok_button().pressed.emit()
	await _until(func() -> bool: return sign_in.is_signed_in())
	_check(sign_in.is_signed_in() and not sign_in.panel.visible, "sign-in finishes and the panel closes")
	_check(opened.size() == 1 and String(opened[0]).contains("/activate?code="), "the browser was sent to /activate with the code")
	_check(account != null and account.shown() == "Signed in · Account ↗", "the account line says signed in (%s)" % (account.shown() if account != null else "none"))
	await _until(func() -> bool: return screen.search_view().state == "results")
	_check(screen.search_view().state == "results", "the search runs again, signed in")
	sign_in.sign_out()
	_check(not sign_in.is_signed_in() and account.shown().begins_with("Sign in free: "), "Sign out goes back to guest")
	# A key typed into Editor Settings closes the pop-up too.
	await screen._config._client.request_json(HTTPClient.METHOD_GET, "/errors/guest_limit")
	await _until(func() -> bool: return sign_in.panel.visible)
	EditorInterface.get_editor_settings().set_setting("soundza/api_key", "sk_typed")
	await _until(func() -> bool: return not sign_in.panel.visible)
	_check(not sign_in.panel.visible, "a typed key closes the pop-up")
	await _until(func() -> bool: return screen.search_view().state == "results")
	sign_in.sign_out()


func _sign_in_shots(screen: Control, prefix: String) -> void:
	var sign_in: Node = _find_sign_in()
	sign_in.open_url = func(_url: String) -> void: pass
	EditorInterface.set_main_screen_editor("Sounds")
	await screen.search("coin")
	await screen._config._client.request_json(HTTPClient.METHOD_GET, "/errors/guest_limit")
	await _until(func() -> bool: return sign_in.panel.visible)
	sign_in.retry_after_sign_in(func() -> void: pass, "Coin Pickup goes on CoinSound")
	await _frames(30)
	await _shoot(prefix + "-limit.png")
	await _shoot_window(sign_in.panel, prefix + "-panel-limit.png")
	sign_in.panel.get_ok_button().pressed.emit()
	await _until(func() -> bool: return sign_in.panel.step == "waiting")
	await _frames(30)
	await _shoot_window(sign_in.panel, prefix + "-panel-code.png")
	sign_in.cancel()
	EditorInterface.get_editor_settings().set_setting("soundza/api_key", "sk_screenshot")
	EditorInterface.get_editor_settings().set_setting("soundza/key_name", "Godot plugin on Studio Mac")
	var account: Node = screen.find_child("SoundzaAccount", true, false)
	account.refresh()
	await screen.search("coin")
	await _frames(30)
	await _shoot(prefix + "-signed-in.png")
	var button: MenuButton = account.find_child("Account", false, false)
	button.show_popup()
	await _frames(30)
	await _shoot(prefix + "-menu.png")
	button.get_popup().hide()
	sign_in.sign_out()


func _shoot(path: String) -> void:
	var image := EditorInterface.get_base_control().get_viewport().get_texture().get_image()
	print("editor check: screenshot %s (%s)" % [path, error_string(image.save_png(path))])


## The panel on its own: the editor may show it as a separate OS window,
## which the editor's own viewport doesn't include.
func _shoot_window(window: Window, path: String) -> void:
	var image := window.get_texture().get_image()
	print("editor check: screenshot %s (%s)" % [path, error_string(image.save_png(path))])


func _until(condition: Callable, timeout_ms := 10_000) -> void:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while not condition.call() and Time.get_ticks_msec() < deadline:
		await _frames(1)


func _find_sign_in() -> Node:
	return EditorInterface.get_base_control().find_child("SoundzaSignIn", false, false)
## Project › Tools › Add audio buses in the real editor, with its toast and
## undo step. The test project starts with no bus layout file, like a fresh
## project.
func _check_audio_buses() -> void:
	var AudioBuses: GDScript = load("res://addons/soundza/runtime/audio_buses.gd")
	var path: String = AudioBuses.layout_path()
	var history := get_undo_redo().get_history_undo_redo(EditorUndoRedoManager.GLOBAL_HISTORY)
	_check(EditorInterface.get_base_control().get_tree().root.find_child("SoundzaAudioBuses", true, false) != null, "buses: the Tools menu entry's node is added")
	_check(AudioServer.bus_count == 1 and not FileAccess.file_exists(path), "buses: fresh project has only Master and no %s" % path)

	var Notify: GDScript = load("res://addons/soundza/editor/notify.gd")
	_check(not AudioBuses.is_set_up(), "buses: a fresh project isn't set up")
	AudioBuses.run_from_editor()
	await _frames(2)
	if Notify.toasts_available():
		_check(Notify.last.get("kind") == "toast" and Notify.last.get("message") == "Added the SFX, UI, Music and Ambience buses and a limiter on Master.", "buses: says so in a toast (got %s)" % [Notify.last])
	_check(_bus_names() == ["Master", "SFX", "UI", "Music", "Ambience"], "buses: added (got %s)" % [_bus_names()])
	_check(AudioServer.get_bus_effect_count(0) == 1 and AudioServer.get_bus_effect(0, 0) is AudioEffectHardLimiter, "buses: a limiter on Master")
	_check(FileAccess.file_exists(path) and _saved_bus_count(path) == 5, "buses: saved to %s" % path)
	_check(AudioBuses.is_set_up(), "buses: set up now")

	var version := history.get_version()
	FileAccess.open(path, FileAccess.WRITE).store_string(FileAccess.get_file_as_string(path) + "\n; marker\n")
	AudioBuses.run_from_editor()
	_check(history.get_version() == version and _bus_names().size() == 5, "buses: a second run adds no undo step and no buses")
	_check(FileAccess.get_file_as_string(path).ends_with("; marker\n"), "buses: a second run leaves the file alone")

	history.undo()
	await _frames(2)
	_check(_bus_names() == ["Master"] and AudioServer.get_bus_effect_count(0) == 0, "buses: undo removes the buses and the limiter")
	_check(_saved_bus_count(path) == 1, "buses: undo saves the old layout")
	_check(not AudioBuses.is_set_up(), "buses: not set up again after undo")
	history.redo()
	await _frames(2)
	_check(_bus_names().size() == 5 and _saved_bus_count(path) == 5, "buses: redo adds them back")


func _bus_names() -> Array[String]:
	var names: Array[String] = []
	for i in AudioServer.bus_count:
		names.append(AudioServer.get_bus_name(i))
	return names


## How many buses the layout file at `path` has, read fresh from disk.
func _saved_bus_count(path: String) -> int:
	var layout := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
	var count := 0
	while layout != null and layout.get("bus/%d/name" % count) != null:
		count += 1
	return count


func _wait_for_screen() -> Control:
	for i in 60:
		var screen := _find_screen()
		if screen != null:
			return screen
		await _frames(1)
	return null


func _wait_for_config(screen: Control) -> bool:
	var deadline := Time.get_ticks_msec() + 10_000
	while Time.get_ticks_msec() < deadline:
		if screen._config.source != "none":
			return true
		if not screen._config.last_error.is_empty():
			print("  config fetch failed: %s (%s)" % [screen._config.last_error, OS.get_environment("SOUNDZA_BASE_URL")])
			return false
		await _frames(1)
	return false


func _find_screen() -> Control:
	return EditorInterface.get_editor_main_screen().find_child("SoundzaMainScreen", false, false) as Control


func _screenshot(screen: Control, path: String) -> void:
	EditorInterface.set_main_screen_editor("Sounds")
	await _frames(10)
	var query := OS.get_environment("SOUNDZA_SEARCH")
	if not query.is_empty():
		await screen.search(query)
	await _frames(30)
	if OS.get_environment("SOUNDZA_PLAY") == "1" and not screen.search_view().rows().is_empty():
		# The mock's preview is short: shoot as soon as it plays.
		var row: Control = screen.search_view().rows()[0]
		row.play_button().pressed.emit()
		var deadline := Time.get_ticks_msec() + 5000
		while row.state() == "loading" and Time.get_ticks_msec() < deadline:
			await _frames(1)
		await _frames(2)
	var image := EditorInterface.get_base_control().get_viewport().get_texture().get_image()
	var err := image.save_png(path)
	print("editor check: screenshot %s (%s)" % [path, error_string(err)])


func _frames(count: int) -> void:
	for i in count:
		await get_tree().process_frame


func _check(ok: bool, what: String) -> void:
	print("  %s  %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		_failed += 1
