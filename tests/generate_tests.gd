extends RefCounted
## Generate tests, run from tests/run.gd with its helpers and the mock API
## (mock_generate.py has the generation routes and the words that pick errors).

const Settings := preload("res://addons/soundza/settings.gd")
const Client := preload("res://addons/soundza/api/client.gd")
const Config := preload("res://addons/soundza/config.gd")
const MainScreen := preload("res://addons/soundza/ui/main_screen.gd")
const SignIn := preload("res://addons/soundza/ui/sign_in/sign_in.gd")
const Importer := preload("res://addons/soundza/import/importer.gd")
const Records := preload("res://addons/soundza/import/records.gd")
const Takes := preload("res://addons/soundza/generate/takes.gd")
const Words := preload("res://addons/soundza/ui/words.gd")
const Generator := preload("res://addons/soundza/generate/generator.gd")
const DockPanel := preload("res://addons/soundza/dock/dock_panel.gd")
const PrimaryButton := preload("res://addons/soundza/ui/primary_button.gd")
const MakePanel := preload("res://addons/soundza/dock/make_panel.gd")
const ResultRow := preload("res://addons/soundza/ui/results/result_row.gd")
const Generate := preload("res://addons/soundza/generate/generate.gd")

const MOCK_KEY := "sk_live_mocksignin0123456789"
## Where imports go: a folder of the throwaway project copy.
const AUDIO := "res://soundza_generate_audio"

## The runner (tests/run.gd): _check, _section, _settings, _client, _screen, ...
var t


func _init(runner) -> void:
	t = runner


func run() -> void:
	# The license file and .soundza.json go in AUDIO here, not the project root.
	Records.home_override = AUDIO
	_test_takes()
	_test_error_text()
	await _test_sound_guest()
	await _test_sound_signed_in()
	await _test_music()
	await _test_errors()
	await _test_polling()
	await _test_cancel()
	await _test_variations()
	await _test_make_options()
	await _test_make_runs()
	await _test_wiring()
	await _test_feature_switches()
	await _test_guest_limit_sign_in()
	await _test_import_takes()
	Records.home_override = ""


func _test_takes() -> void:
	t._section("generate: takes as result rows")
	var job := {"id": "gen1", "status": "succeeded", "prompt": "laser zap", "takes": [
		{"id": "t1", "url": "https://soundza.com/g/t1", "preview_url": "https://soundza.com/g/t1?format=mp3", "duration_seconds": 1.0},
		{"id": "t2", "url": "https://soundza.com/g/t2", "preview_url": "https://soundza.com/g/t2?format=mp3", "duration_seconds": 1.0},
		{"id": "broken"},
	]}
	var sounds := Takes.takes_of(job, "Laser zap")
	t._check(sounds.size() == 2, "takes without a link are skipped")
	var take: Dictionary = sounds[0]
	t._check(take.title == "Laser zap 1" and sounds[1].title == "Laser zap 2", "several takes are numbered")
	t._check(take.ai_content == "ai" and take.type == "sound_effect" and take.duration == 1.0, "a take is an AI sound effect with its length")
	t._check(take.preview_files[0].link == "https://soundza.com/g/t1?format=mp3", "its preview is the take's MP3")
	t._check(take.generated.files == {"t1": {"url": "https://soundza.com/g/t1"}} and take.generated.take_id == "t1", "its file link is under generated.files")
	var one := Takes.takes_of({"id": "g", "prompt": "x", "takes": [job.takes[0]]}, "Coin")
	t._check(one[0].title == "Coin", "a single take keeps the plain title")
	var entry := Records.license_entry(take, "sfx/laser_zap_1.wav")
	t._check(entry == "\n- sfx/laser_zap_1.wav — \"laser zap\" — AI-generated with soundza.com [AI-generated]", "its license line says AI-generated, with no expiring link (%s)" % entry.c_escape())

	var loop := Takes.music_sound({"id": "m1", "prompt": "calm piano", "loop": {"url": "https://soundza.com/g/a", "ogg_url": "https://soundza.com/g/a?format=ogg", "preview_url": "https://soundza.com/g/a?format=mp3", "duration_s": 32.0, "bpm": 90, "seamless": true}}, "Calm piano")
	t._check(loop.type == "music" and loop.loop == {"seamless": true} and loop.duration == 32.0 and loop.bpm == 90, "a Stable loop is seamless music")
	t._check(loop.generated.files.m1 == {"url": "https://soundza.com/g/a", "ogg_url": "https://soundza.com/g/a?format=ogg"}, "with its WAV and OGG links")
	var track := Takes.music_sound({"id": "m2", "prompt": "epic", "track": {"url": "https://soundza.com/g/b", "duration_s": 120.0}}, "Epic")
	t._check(track.loop == {"seamless": false}, "a full track doesn't loop")
	t._check(Takes.music_sound({"id": "m3", "status": "succeeded"}, "x").is_empty(), "a job with no file makes no row")

	var source := {"id": "snd1", "title": "Footstep", "type": "sound_effect", "url": "https://soundza.com/sound/footstep"}
	var set := Takes.variation_set(source, sounds)
	t._check(set.id == "snd1" and set.variations.items == [{"id": "t1", "kind": "ai"}, {"id": "t2", "kind": "ai"}], "a variation set is the original plus each take, marked AI")
	t._check(set.generated.files.has("t1") and not set.generated.files.has("snd1"), "the original downloads as a catalog sound")
	t._check(not source.has("generated"), "the source row isn't changed")


func _test_error_text() -> void:
	t._section("generate: plain messages")
	t._check(Takes.retry_after({"error": {"retry_after": 7}}) == 7 and Takes.retry_after({"error": {"details": {"retry_after": 3600}}}) == 3600 and Takes.retry_after(null) == 0, "retry_after from either place")
	t._check(Words.sign_up_title({"error": {"code": "guest_limit"}, "limit": "imports_per_install"}) == "Sign up free to keep adding sounds", "a guest limit is just the offer, no used count (%s)" % Words.sign_up_title({"limit": "imports_per_install"}))
	t._check(Words.sign_up_title({"limit": "makes_per_install"}) == "Sign up free to keep making sounds", "and for making")
	t._check(Words.sign_up_title({"error": {"code": "missing_key"}}) == "Adding sounds needs a free account", "guests off: says an account is needed")
	t._check(Words.short_account_line({"limit": "imports_per_address_per_day"}) == "Sign up free to keep adding sounds.", "the view's line for an adding limit")
	t._check(Words.short_account_line({"limit": "makes_per_install"}) == "Sign up free to keep making sounds.", "the view's line for a making limit")
	t._check(Words.short_account_line({"error": {"code": "missing_key"}}) == "Adding sounds needs a free account.", "the view's line with guests off")
	var weekly := {"error": {"code": "rate_limited", "limit": "account_downloads_per_week", "retry_after": 86400 * 3}}
	t._check(Words.line("rate_limited", weekly, "import") == "You've reached this week's limit for adding sounds. You can add more in 3 days. Your usage is at soundza.com/developers/keys.",
		"a weekly limit on adding sounds says it's the week's, and when (%s)" % Words.line("rate_limited", weekly, "import"))
	t._check(Words.line("rate_limited", {"error": {"limit": "downloads_per_minute", "retry_after": 30}}, "import") == "Too many sounds added at once. Try again in a minute.", "a short one still says at once")
	t._check(Words.when_text(30) == "in a minute" and Words.when_text(600) == "in 10 minutes" and Words.when_text(3600 * 5) == "in 5 hours" and Words.when_text(86400) == "tomorrow" and Words.when_text(86400 * 3) == "in 3 days", "waits read as people say them")
	t._check(Takes.error_text("rate_limited", "", {"error": {"details": {"retry_after": 7200}}}, "sound") == "You've reached your AI limit for now. You can make more in 2 hours.", "rate_limited says when")
	t._check(Takes.error_text("generation_unavailable", "Sound generation is switched off.", null, "music").begins_with("Making music with AI is off"), "switched off names what, in our words")
	t._check(Takes.error_text("guest_limit", "Server words.", {"limit": "makes_per_install"}, "sound").contains("Sign up free to keep making"), "a guest limit never shows the server's words")
	t._check(Takes.error_text("generator_busy", "Try again in 15 seconds.", null, "sound") == "The AI is busy. Try again in a minute.", "no raw seconds")
	t._check(Takes.error_text("something_new", "x", null, "sound").begins_with("Something went wrong"), "anything else is a plain catch-all")


func _test_sound_guest() -> void:
	t._section("generate: a sound as a guest")
	var setup := _generator("guest")
	var generator: Generator = setup.generator
	var result: Dictionary = await generator.generate_sound("laser zap", 1.0, 3)
	t._check(result.ok and result.sounds.size() == 3, "three takes come back")
	var last: Dictionary = await t._last()
	var body: Dictionary = last.get("sound_body", {})
	t._check(body == {"prompt": "laser zap", "duration_seconds": 1.0, "takes": 3.0, "wait": false, "for": "godot"}, "POST /generations gets the API's fields (%s)" % body)
	t._check(last.get("sound_headers", {}).get("x-soundza-client", "").begins_with("godot-plugin/") and not last.get("sound_headers", {}).has("authorization"), "with the plugin header and no key")
	t._check(setup.waits == [2.0], "it polled once, after poll_after_seconds (%s)" % [setup.waits])
	t._check(result.sounds[0].title == "Laser zap 1" and result.sounds[0].ai_content == "ai", "takes are AI rows")
	_free(setup)


func _test_sound_signed_in() -> void:
	t._section("generate: a sound signed in")
	var setup := _generator("current", MOCK_KEY)
	var result: Dictionary = await setup.generator.generate_sound("wooden door creak", 3.0, 1)
	t._check(result.ok and result.sounds.size() == 1 and result.sounds[0].title == "Wooden door creak", "one take")
	var last: Dictionary = await t._last()
	t._check(last.get("sound_headers", {}).get("authorization") == "Bearer " + MOCK_KEY, "with the key")
	var keyless := _generator("current")
	var refused: Dictionary = await keyless.generator.generate_sound("x", 1.0, 1)
	t._check(not refused.ok and refused.error_code == "missing_key", "without a key and without guest access it's refused")
	_free(setup)
	_free(keyless)


func _test_music() -> void:
	t._section("generate: music")
	var setup := _generator("guest")
	var result: Dictionary = await setup.generator.generate_music("calm piano for a menu", "stable", "main menu", "")
	t._check(result.ok and result.sounds.size() == 1, "a Stable loop as a guest")
	var last: Dictionary = await t._last()
	t._check(last.get("music_body") == {"description": "calm piano for a menu", "model": "stable", "looping": true, "scene": "main menu"}, "POST /music asks for a loop, scene set and mood left out (%s)" % last.get("music_body"))
	var music: Dictionary = result.sounds[0]
	t._check(music.loop == {"seamless": true} and music.type == "music" and music.generated.files.values()[0].has("ogg_url"), "it's a seamless loop with an OGG link")
	t._check(setup.waits == [3.0], "polled after the music's poll_after_seconds (%s)" % [setup.waits])
	var lyria: Dictionary = await setup.generator.generate_music("epic boss", "lyria")
	t._check(not lyria.ok and lyria.error_code == "key_required", "a guest can't make a full track")
	_free(setup)

	var signed := _generator("current", MOCK_KEY)
	var track: Dictionary = await signed.generator.generate_music("epic boss", "lyria")
	t._check(track.ok and track.sounds[0].loop == {"seamless": false}, "signed in, a full track, which doesn't loop")
	last = await t._last()
	t._check(last.get("music_body", {}).get("looping") == false, "and asks for no loop")
	_free(signed)


func _test_errors() -> void:
	t._section("generate: errors and limits")
	var setup := _generator("current", MOCK_KEY)
	var cases := [
		["busy", "generator_busy", "The AI is busy. Try again in a minute."],
		["switched off", "generation_unavailable", "Making sounds with AI is off right now. You can still search."],
		["too many", "rate_limited", "You've reached your AI limit for now. You can make more in an hour."],
		["no clean", "generation_failed", "That didn't work. Try again, or reword the prompt."],
		["vanish", "not_found", "That generation is gone. Start a new one."],
	]
	for case: Array in cases:
		var result: Dictionary = await setup.generator.generate_sound(case[0], 1.0, 1)
		t._check(not result.ok and result.error_code == case[1] and result.error == case[2], "\"%s\": %s, \"%s\"" % [case[0], result.error_code, result.error])
		t._check(not setup.generator.is_busy(), "and it's no longer busy")

	# "Already generating" names a job this plugin didn't start (the server's
	# check is account-wide): it isn't taken as this press's takes.
	var running: Dictionary = await setup.generator.generate_sound("in progress", 1.0, 1)
	t._check(not running.ok and running.error_code == "other_running" and running.error == "Something else is still being made. Try again when it's done.", "another job already running isn't picked up (%s)" % running.get("error_code"))
	var music_running: Dictionary = await setup.generator.generate_music("in progress", "stable")
	t._check(music_running.error_code == "other_running", "nor for music, whose refusal names no job")
	_free(setup)

	await _test_resume()

	var guest := _generator("guest")
	var limits := []
	guest.client.guest_limit.connect(func(response: Client.Response) -> void: limits.append(response))
	var limited: Dictionary = await guest.generator.generate_sound("guest limit", 1.0, 1)
	t._check(not limited.ok and limited.error_code == "guest_limit" and limited.error.contains("Sign up free to keep making"), "a guest at the limit gets our words, not the server's (%s)" % limited.error)
	t._check(limits.size() == 1 and limited.response.data.get("limit") == "makes_per_install", "and the client's guest_limit signal, for sign-in")
	var music: Dictionary = await guest.generator.generate_music("guest limit", "stable")
	t._check(music.error_code == "guest_limit" and music.response.data.get("limit") == "makes_per_install", "a loop shares the one free make")
	_free(guest)

	var offline := _generator("", "", "http://127.0.0.1:9/v1")
	var down: Dictionary = await offline.generator.generate_sound("x", 1.0, 1)
	t._check(down.error_code == "offline" and down.error == "Can't reach soundza. Check your connection.", "offline (%s)" % down.error)
	_free(offline)


## A job left running (Cancel) is picked up by the next press of its kind,
## with the key it started with, instead of paying for another.
func _test_resume() -> void:
	t._section("generate: a cancelled job is picked up, not paid for twice")
	var setup := _generator("guest")
	var generator: Generator = setup.generator
	var settings: Settings = setup.client._settings
	var cancel_once := func(_seconds: float) -> void:
		generator.cancel()
		await t.process_frame
	var normal := func(_seconds: float) -> void: await t.process_frame

	generator.wait = cancel_once
	var first: Dictionary = await generator.generate_sound("slow first laser", 1.0, 1)
	t._check(first.error_code == "cancelled", "a sound job is cancelled while it runs")
	generator.wait = normal
	var posts: int = await t._hits("/guest/v1/generations")
	# Signed in since, as a guest who hit a limit would be: still the guest's job.
	settings.set_api_key(MOCK_KEY)
	var again: Dictionary = await generator.generate_sound("something else", 1.0, 1)
	t._check(again.ok and again.picked_up and again.sounds[0].title == "Slow first laser", "the next press shows the cancelled job's takes (%s)" % again.get("error_code"))
	t._check(await t._hits("/guest/v1/generations") == posts, "without starting a new one")
	var fresh: Dictionary = await generator.generate_sound("door creak", 1.0, 1)
	t._check(fresh.ok and not fresh.picked_up and await t._hits("/guest/v1/generations") == posts + 1, "once seen, the next press starts a new job")
	settings.set_api_key("")

	generator.wait = cancel_once
	await generator.generate_music("slow rain loop", "stable")
	generator.wait = normal
	var music_posts: int = await t._hits("/guest/v1/music")
	var loop: Dictionary = await generator.generate_music("other tune", "stable")
	t._check(loop.ok and loop.picked_up and await t._hits("/guest/v1/music") == music_posts, "music too, though its refusal names no job")
	_free(setup)

	# A cancelled sound isn't taken as variations: another kind starts its own.
	var keyed := _generator("current", MOCK_KEY)
	keyed.generator.wait = func(_seconds: float) -> void:
		keyed.generator.cancel()
		await t.process_frame
	await keyed.generator.generate_sound("slow step", 1.0, 1)
	keyed.generator.wait = func(_seconds: float) -> void: await t.process_frame
	var source := {"id": "snd_step", "title": "Footstep", "type": "sound_effect"}
	var varied: Dictionary = await keyed.generator.make_variations(source)
	t._check(varied.ok and not varied.get("picked_up", false) and varied.sounds[0].generated.kind == "variation" and varied.set.variations.items.size() == Generator.VARIATION_TAKES, "variations after a cancelled sound make their own set")
	_free(keyed)


func _test_polling() -> void:
	t._section("generate: polling follows the server")
	var setup := _generator("guest")
	var statuses := []
	setup.generator.progress.connect(func(_kind: String, status: String) -> void: statuses.append(status))
	var slow: Dictionary = await setup.generator.generate_sound("slow whoosh", 1.0, 1)
	t._check(slow.ok and setup.waits == [2.0, 2.0, 2.0], "a slow job is polled until done (%s)" % [setup.waits])
	t._check(statuses == ["starting", "queued", "running", "running"], "progress goes starting, queued, running (%s)" % [statuses])
	setup.waits.clear()
	var limited: Dictionary = await setup.generator.generate_sound("poll limit", 1.0, 1)
	t._check(limited.ok and setup.waits == [2.0, 7.0], "a 429 on a poll waits its retry_after and carries on (%s)" % [setup.waits])
	# Signing in mid-job: the job stays the guest's, so it's polled without the key.
	var settings: Settings = setup.client._settings
	setup.generator.wait = func(_seconds: float) -> void:
		settings.set_api_key(MOCK_KEY)
		await t.process_frame
	var switched: Dictionary = await setup.generator.generate_sound("slow sign in", 1.0, 1)
	t._check(switched.ok, "signing in while it runs doesn't lose the job (%s)" % switched.error_code)
	settings.set_api_key("")
	_free(setup)


func _test_cancel() -> void:
	t._section("generate: cancel stops polling")
	var setup := _generator("guest")
	var generator: Generator = setup.generator
	var polls_before: int = (await t._last()).get("polls_seen", []).size()
	generator.wait = func(_seconds: float) -> void:
		generator.cancel()
		await t.process_frame
	var result: Dictionary = await generator.generate_music("slow rain ambience", "stable")
	t._check(not result.ok and result.error_code == "cancelled" and result.error.is_empty(), "the call returns cancelled, with nothing to show")
	var polls_after: int = (await t._last()).get("polls_seen", []).size()
	t._check(polls_after == polls_before, "and no poll was sent after it")
	t._check(not generator.is_busy(), "it isn't busy any more")
	_free(setup)


func _test_variations() -> void:
	t._section("generate: variations (signed in)")
	var setup := _generator("current", MOCK_KEY)
	var source := {"id": "snd_step", "title": "Footstep", "type": "sound_effect", "url": "https://soundza.com/sound/footstep"}
	var result: Dictionary = await setup.generator.make_variations(source)
	t._check(result.ok and result.sounds.size() == Generator.VARIATION_TAKES, "six variation takes by default (%d)" % result.sounds.size())
	var last: Dictionary = await t._last()
	t._check(last.get("variation_body") == {"takes": 6.0, "wait": false, "spread": "natural", "sound_id": "snd_step"}, "POST /variations names the catalog sound, 6 takes, Natural (%s)" % last.get("variation_body"))
	t._check(result.sounds[0].title == "Footstep variation 1" and result.sounds[0].generated.kind == "variation", "the takes are numbered variations")
	t._check(result.set.variations.items.size() == 6 and result.set.id == "snd_step", "and a set of the original plus six")
	var few: Dictionary = await setup.generator.make_variations(source, 4, "bold")
	last = await t._last()
	t._check(few.ok and few.sounds.size() == 4 and last.get("variation_body", {}).get("takes") == 4.0 and last.get("variation_body", {}).get("spread") == "bold", "4 takes, Bold: the body says so (%s)" % last.get("variation_body"))
	var of_take: Dictionary = await setup.generator.make_variations(result.sounds[0])
	last = await t._last()
	t._check(of_take.ok and last.get("variation_body", {}).get("take_id") == result.sounds[0].id, "a take's variations are asked for by take_id")
	_free(setup)

	var off := _generator("novary", MOCK_KEY)
	t._check(not off.generator.vary_off, "Make variations shows until the server says otherwise")
	var refused: Dictionary = await off.generator.make_variations(source)
	t._check(not refused.ok and refused.error_code == "vary_off" and refused.error == "Variations aren't available right now. You can still search and make sounds.", "with variations off the API has no route, and Make with AI says so (%s)" % refused.error)
	t._check(off.generator.vary_off, "and the generator remembers it, so Make variations hides")
	_free(off)

	# Every refusal before a job gets its own words, never the generic line.
	var refusals := _generator("current", MOCK_KEY)
	var expected := {
		"vary-other-account": ["vary_unsupported", "That sound can't be varied. Try another sound."],
		"vary-too-long": ["vary_too_long", "That sound is too long to vary. Variations are for one-shots up to 10 seconds."],
		"vary-ambience": ["vary_ambience", "Variations are for one-shots like footsteps and hits, not ambiences."],
		"vary-gone": ["vary_gone", "That sound isn't on soundza anymore."],
		"vary-expired": ["vary_expired", "That take has expired. Make a new one, then vary it."],
	}
	for id: String in expected:
		var got: Dictionary = await refusals.generator.make_variations({"id": id, "title": "X", "type": "sound_effect"})
		t._check(not got.ok and got.error_code == expected[id][0] and got.error == expected[id][1] and got.error != Words.SOMETHING_WRONG, "%s: %s (%s)" % [id, expected[id][1], got.error])
	t._check(not refusals.generator.vary_off, "a refused sound doesn't hide Make variations")
	t._check(Generator.vary_refusal("invalid_request", "Unrecognized key") == "vary_invalid" and Words.line("vary_invalid") != Words.SOMETHING_WRONG, "a body the server can't read says to update the plugin")
	_free(refusals)


func _test_make_options() -> void:
	t._section("Make with AI in the Sounds tab: options come from the config")
	var screen: MainScreen = await t._screen("guest")
	var setup := _wired(screen)
	var make: MakePanel = screen.panel().make_panel()
	var lengths := []
	for i in make._duration.item_count:
		lengths.append(make._duration.get_item_text(i))
	t._check(lengths == ["1 s", "3 s", "5 s", "10 s"], "lengths from generate.sound.durations (%s)" % [lengths])
	t._check(make.takes_count() == 3, "takes: the config's max_takes")
	t._check(make.kind_buttons()[MakePanel.TRACK].tooltip_text.contains("Needs a free account"), "a guest sees full tracks marked for sign-in")
	screen._config._client._settings.set_api_key(MOCK_KEY)
	t._check(not make.kind_buttons()[MakePanel.TRACK].tooltip_text.contains("Needs a free account"), "signed in, it isn't")
	screen._config._client._settings.set_api_key("")
	t._check(make.variation_options() == [["4 takes", "6 takes", "8 takes"], ["Subtle", "Natural", "Bold"]], "variations offer 4, 6 or 8 takes and Subtle, Natural or Bold (%s)" % [make.variation_options()])
	t._check(make._vary_takes.get_selected_metadata() == 6 and make._vary_spread.get_selected_metadata() == "natural", "6 takes and Natural by default")
	t._check(make.find_child("AiNote", true, false) == null, "no sentence about AI under the takes: their AI tag says it")
	await _unwire(setup, screen)


func _test_make_runs() -> void:
	t._section("Make with AI in the Sounds tab: takes show as AI result rows")
	var screen: MainScreen = await t._screen("guest")
	var setup := _wired(screen)
	var panel: DockPanel = screen.panel()
	var make: MakePanel = panel.make_panel()
	t._check(make._generator == setup.generate.generator, "the tab's Make with AI runs on the shared generator")
	setup.generate.open("magic sparkle chime")
	t._check(panel.current_tab() == DockPanel.MAKE and make.visible and not screen.search_view().is_visible_in_tree(), "it opens on the Make with AI tab, like the dock's")
	t._check(make.kind == MakePanel.SOUND and make.prompt_text() == "magic sparkle chime", "with the prompt filled in")
	t._check(make.empty_hint_visible(), "before the first Make, the takes' side says \"%s\"" % MakePanel.TAKES_HINT)
	var posts_before: int = await t._hits("/guest/v1/generations")
	make.make_button().pressed.emit()
	make.make_button().pressed.emit()
	make.run()
	t._check(make.state == "working" and make.status_text().begins_with("Making 3 takes"), "a progress line while it runs (%s)" % make.status_text())
	t._check(make._cancel.is_visible_in_tree() and make.make_button().disabled, "with Cancel, and Make off")
	await t._wait_until(func() -> bool: return make.state != "working")
	var rows: Array = make.rows()
	t._check(make.state == "done" and rows.size() == 3, "three rows")
	t._check(await t._hits("/guest/v1/generations") == posts_before + 1, "three presses while it runs send one request")
	t._check(rows[0].badge_text() == "AI" and rows[0].has_preview(), "each with the AI badge and a preview")
	t._check(rows[0].shape() == ResultRow.FULL, "in the tab's room, the takes are full rows")
	t._check(not make.empty_hint_visible(), "the hint goes once takes are there")
	t._check(not rows[0]._badge.visible and rows[0]._meta.text.ends_with("AI"), "a take's AI label is quiet text at the end of its meta, not a chip (%s)" % rows[0]._meta.text)
	var jump := {"title": "Jump 1", "duration": 0.7, "ai_content": "ai", "type": "sound_effect", "generated": {"kind": "sound", "take": 1}}
	t._check(ResultRow.meta_line(jump) == "0.7 s  ·  AI" and ResultRow.column_meta_line(jump) == "0.7 s · AI", "\"Jump 1\" isn't followed by \"Take 1\" (%s | %s)" % [ResultRow.meta_line(jump), ResultRow.column_meta_line(jump)])
	jump.title = "Jump"
	t._check(ResultRow.column_meta_line(jump) == "0.7 s · Take 1 · AI", "a title without the number keeps Take 1")
	var widths: Array = rows.map(func(r: ResultRow) -> float: return r.action_buttons().filter(func(b: Button) -> bool: return b.visible)[0].size.x)
	t._check(widths.all(func(w: float) -> bool: return is_equal_approx(w, widths[0])), "every row's main button has one width (%s)" % [widths])
	var actions: Array = rows[0].action_buttons().map(func(b: Button) -> String: return b.text)
	t._check("Add" in actions, "Add from row_actions, like a search result (%s)" % [actions])
	t._check(not setup.generate.can_vary(rows[0].sound), "no variations for a guest")
	t._check(screen.search_view().guest_text() == "", "nothing counts down")

	make.set_kind(MakePanel.TRACK)
	make._prompt.text = "tense chase"
	var asked := []
	make.needs_sign_in.connect(func(retry: Callable, what: String, id: String, message: String) -> void: asked.append([what, id, message]))
	var before: int = await t._hits("/guest/v1/music")
	await make.run()
	t._check(asked.size() == 1 and asked[0][1] == "make:track:tense chase", "a guest's full track asks for sign-in first, with a stable id (%s)" % [asked])
	t._check(await t._hits("/guest/v1/music") == before, "without calling the API")

	make.set_kind(MakePanel.LOOP)
	await make.run()
	t._check(make.state == "done" and make.rows().size() == 1 and make.rows()[0].badge_text() == "AI", "a Stable loop comes back as one AI row")

	make.make_button().pressed.emit()
	await t.process_frame
	make._on_progress("music", "running")
	t._check(make.status_text().begins_with("Making your loop"), "a loop says it takes about a minute (%s)" % make.status_text())
	make._cancel.pressed.emit()
	t._check(make.state == "idle" and not setup.generate.generator.is_busy(), "Cancel stops it")
	await t._wait_for_ms(50)
	t._check(make.rows().is_empty(), "and shows no rows")
	t._check(make.error_text() == MakePanel.CANCELLED_TEXT, "and says it still counts (%s)" % make.error_text())

	# Another tab mid-job: it keeps going, and the takes are there on return.
	var generator: Generator = setup.generate.generator
	var gate := {"open": false}
	generator.wait = func(_seconds: float) -> void:
		while not gate.open:
			await t.process_frame
	make.set_kind(MakePanel.SOUND)
	make.open("background hum")
	make.make_button().pressed.emit()
	panel.show_tab(DockPanel.SOUNDS)
	t._check(screen.search_view().is_visible_in_tree() and generator.is_busy(), "going to Sounds leaves the job running")
	gate.open = true
	await t._wait_until(func() -> bool: return make.state != "working")
	panel.show_tab(DockPanel.MAKE)
	t._check(make.state == "done" and not make.rows().is_empty(), "and its takes are on Make with AI when you come back")
	generator.wait = func(_seconds: float) -> void: await t.process_frame
	# A refusal while polling doesn't offer sign-in: only a refused start can be run again.
	var polled := []
	var on_ask := func(_retry: Callable, _what: String, _id: String, _message: String) -> void: polled.append(true)
	make.needs_sign_in.connect(on_ask)
	make._finish({"ok": false, "sounds": [], "error": "x", "error_code": "guest_limit", "stage": "poll"}, Callable(), "", "")
	t._check(polled.is_empty(), "a guest_limit on a poll doesn't ask for sign-in")
	make.needs_sign_in.disconnect(on_ask)

	# The plugin turned off mid-poll: nothing more is sent.
	make.open("slow teardown")
	var generate: Generate = setup.generate
	generate.generator.wait = func(_seconds: float) -> void:
		if generate.is_inside_tree():
			t.root.remove_child(generate)
		await t.process_frame
	var polls_before: int = (await t._last()).get("polls_seen", []).size()
	# Not awaited: it goes with the plugin, so its run never returns.
	make.run()
	await t._wait_for_ms(200)
	t._check((await t._last()).get("polls_seen", []).size() == polls_before and not generate.generator.is_busy(), "turning the plugin off mid-job stops polling")
	generate.generator.cancel()
	await _unwire(setup, screen)

	# Guest access off and signed out: sign-in first, no request.
	screen = await t._screen("current")
	setup = _wired(screen)
	make = screen.panel().make_panel()
	asked.clear()
	make.needs_sign_in.connect(func(retry: Callable, what: String, id: String, message: String) -> void: asked.append(message))
	var keyless_before: int = await t._hits("/current/v1/generations")
	setup.generate.open("door slam")
	await make.run()
	make.set_kind(MakePanel.LOOP)
	await make.run()
	t._check(asked == [Takes.SIGN_IN_TEXT, Takes.SIGN_IN_TEXT] and make.error_text() == Takes.SIGN_IN_TEXT, "with guest access off, a signed-out press asks for sign-in (%s)" % [asked])
	t._check(await t._hits("/current/v1/generations") == keyless_before, "without calling the API")
	await _unwire(setup, screen)


func _test_wiring() -> void:
	t._section("generate: ways in, in the Sounds tab")
	var screen: MainScreen = await t._screen("guest")
	var setup := _wired(screen)
	var panel: DockPanel = screen.panel()
	var view := screen.search_view()
	var make: MakePanel = panel.make_panel()
	t._check(panel.tab_button(DockPanel.MAKE).visible and panel.tab_button(DockPanel.MAKE).text == "Make with AI", "the tab has the dock's Make with AI tab")
	t._check(panel.tab_button(DockPanel.SOUNDS).text == "Sounds" and panel.tab_button(DockPanel.MUSIC).text == "Music", "and its Sounds and Music")
	await view.search("nothing")
	t._check(view.state == "empty" and view.generate_button().visible, "no results shows Generate it")
	view.generate_button().pressed.emit()
	t._check(panel.current_tab() == DockPanel.MAKE and make.prompt_text() == "nothing" and make.kind == MakePanel.SOUND, "Generate it opens Make with AI with the search filled in")
	panel.show_tab(DockPanel.SOUNDS)
	make._prompt.text = ""
	view._query.text = "boss theme"
	setup.generate.palette_music()
	t._check(panel.current_tab() == DockPanel.MAKE and make.kind == MakePanel.LOOP and make.prompt_text() == "boss theme", "Generate music (palette) opens a loop with the search text (%s, %s)" % [make.kind, make.prompt_text()])
	panel.show_tab(DockPanel.MUSIC)
	make._prompt.text = ""
	make.set_kind(MakePanel.SOUND)
	await panel.music_view().search("nothing")
	panel.music_view().generate_button().pressed.emit()
	t._check(make.kind == MakePanel.LOOP, "Generate it after a music search opens a loop")
	await _unwire(setup, screen)


func _test_feature_switches() -> void:
	t._section("generate: what the config switches off is hidden")
	var screen: MainScreen = await t._screen("nogenerate")
	var setup := _wired(screen)
	t._check(not screen.panel().tab_button(DockPanel.MAKE).visible, "no Make with AI tab when sound and music are both off")
	await screen.search_view().search("nothing")
	t._check(not screen.search_view().generate_button().visible, "no Generate it")
	await _unwire(setup, screen)

	var step := {"id": "s1", "title": "Footstep", "type": "sound_effect"}
	screen = await t._screen("current")
	setup = _wired(screen)
	t._check(not setup.generate.can_vary(step), "variations hidden for a guest or keyless visitor")
	var make: MakePanel = screen.panel().make_panel()
	var asked := []
	make.needs_sign_in.connect(func(_retry: Callable, _what: String, _id: String, message: String) -> void: asked.append(message))
	make.open_variations(step)
	var vary_before: int = await t._hits("/current/v1/variations")
	await make.run()
	t._check(asked == [MakePanel.VARY_SIGN_IN] and await t._hits("/current/v1/variations") == vary_before, "signed out, Make variations asks for sign-in and sends nothing (%s)" % [asked])
	make.close_variations()
	screen._config._client._settings.set_api_key(MOCK_KEY)
	t._check(setup.generate.can_vary(step), "shown when signed in and features.vary is on")
	t._check(not setup.generate.can_vary({"id": "m", "type": "music"}), "not for music")
	t._check(not setup.generate.can_vary({"id": "l", "type": "music", "generated": {"kind": "music"}}), "nor a generated music track")
	t._check(setup.generate.can_vary({"id": "t", "type": "sound_effect", "generated": {"kind": "sound", "take_id": "t"}}), "shown on a generated sound effect")
	t._check(not setup.generate.can_vary({"id": "v", "type": "sound_effect", "generated": {"kind": "variation", "take_id": "v"}}), "not on a variation")
	setup.generate.generator.vary_off = true
	t._check(not setup.generate.can_vary(step), "hidden once the server said variations are off")
	setup.generate.generator.vary_off = false
	await screen.search_view().search("coin")
	var row = screen.search_view().rows().filter(func(r) -> bool: return r.sound.type == "sound_effect")[0]
	# The full shape shows one main button; Make variations is in ⋯.
	row._fill_more()
	var popup: PopupMenu = row.more_button().get_popup()
	var labels: Array = []
	for i in popup.item_count:
		labels.append(popup.get_item_text(i))
	t._check(row.more_button().visible and "Make variations" in labels, "Make variations is in the row's ⋯ menu (%s)" % [labels])
	var posts: int = await t._hits("/current/v1/variations")
	screen.row_actions.press("make_variations", row.sound, row.more_button())
	t._check(screen.panel().current_tab() == DockPanel.MAKE and make.kind == MakePanel.VARY and make.source.id == row.sound.id, "it opens Make with AI on variations, in the same panel")
	t._check(make._source_label.text == String(row.sound.title) and make.source_play_button().visible, "the sound it starts from is at the top, with ▶")
	t._check(make.vary_make_button().text == "Make 6 variations" and make.state == "idle" and await t._hits("/current/v1/variations") == posts, "nothing is made until Make is pressed (%s)" % make.vary_make_button().text)
	t._check(not make._kinds.visible and not make._prompt.visible, "the kind buttons and prompt make way for the choices")
	await make.run_variations(4, "subtle")
	var last: Dictionary = await t._last()
	t._check(last.get("variation_body", {}).get("takes") == 4.0 and last.get("variation_body", {}).get("spread") == "subtle", "4 takes, Subtle (%s)" % last.get("variation_body"))
	t._check(make.state == "done" and make.rows().size() == 4, "the takes show right there (%d %s)" % [make.rows().size(), make.error_text()])
	t._check(make.rows()[0].primary_action() == "" and make.rows()[0].badge_text() == "AI", "each take has its own actions in ⋯ and the AI tag")
	var set_button: Button = make.set_button()
	t._check(set_button != null and set_button.text == "Add set (5 takes)", "the set's own button: the original plus four (%s)" % (set_button.text if set_button else "none"))
	t._check(make.set_sound().get("variations", {}).get("ai") == 4, "made from the set the generator returned")
	t._check(PrimaryButton.is_primary(set_button) and not PrimaryButton.is_primary(make.vary_make_button()), "one accent button: the set's, not Make again")
	var take: ResultRow = make.rows()[0]
	t._check(take.more_button().visible and (take.more_button().get_parent().name == "TitleLine" or take._shape == ResultRow.FULL), "a take's ⋯ shows, on its title line in a column (no extra line)")
	take.set_shape(ResultRow.COLUMN)
	t._check(take.more_button().get_parent().name == "TitleLine" and take.more_button().visible, "in a column, ⋯ is on the title line")
	take.set_shape(ResultRow.FULL)
	t._check(screen.context() == "make", "the footer's context is make")
	make.close_variations()
	t._check(make.kind == MakePanel.SOUND and make.rows().is_empty() and make._prompt.visible, "✕ goes back to the form")
	screen._config._client._settings.set_api_key("")
	await _unwire(setup, screen)

	screen = await t._screen("novary")
	setup = _wired(screen)
	screen._config._client._settings.set_api_key(MOCK_KEY)
	t._check(not setup.generate.can_vary(step), "hidden when features.vary is off, even signed in")
	screen._config._client._settings.set_api_key("")
	await _unwire(setup, screen)


func _test_guest_limit_sign_in() -> void:
	t._section("generate: a guest at the limit carries on after signing in")
	var client_setup := {"outcome": "approve", "pending": 1, "interval": 5}
	var post: Client = t._client(t._settings(t._mock))
	await post.request_json(HTTPClient.METHOD_POST, "/_mock/sign_in", {}, client_setup.merged({"token_delay": 0}))
	post.queue_free()
	var screen: MainScreen = await t._screen("guest")
	var client: Client = screen._config._client
	var settings: Settings = client._settings
	var sign_in := SignIn.new(client, settings)
	sign_in.open_url = func(_url: String) -> void: pass
	sign_in.flow_wait = func(_seconds: float) -> void: await t.process_frame
	t.root.add_child(sign_in)
	var setup := _wired(screen, sign_in)
	var panel: DockPanel = screen.panel()
	var make: MakePanel = panel.make_panel()
	setup.generate.open("guest limit laser")
	await make.run()
	t._check(make.state == "error" and make.error_text().contains("Sign up free to keep making"), "Make with AI says it in our words (%s)" % make.error_text())
	t._check(sign_in.panel.visible and sign_in.panel.step == "sign_up" and sign_in.waiting_count() == 1, "the sign-up pop-up opens with the run waiting")
	t._check(sign_in.panel.heading_text().contains("Sign up free to keep making"), "headed for making (%s)" % sign_in.panel.heading_text())
	t._check(sign_in.panel.resume_text() == "We start making \"guest limit laser\" as soon as you're in.", "and says what will carry on (%s)" % sign_in.panel.resume_text())
	await make.run()
	t._check(sign_in.waiting_count() == 1, "asking again doesn't queue it twice (stable id)")
	make._prompt.text = "guest limit boom"
	await make.run()
	t._check(sign_in.waiting_count() == 1, "a new prompt replaces the waiting run")
	panel.show_tab(DockPanel.SOUNDS)
	var posts: int = await t._hits("/guest/v1/generations")
	sign_in.panel.get_ok_button().pressed.emit()
	await t._wait_until(func() -> bool: return settings.is_signed_in() and make.state != "working")
	await t._wait_for_ms(100)
	var last: Dictionary = await t._last()
	t._check(settings.api_key() == MOCK_KEY and last.get("sound_headers", {}).get("authorization") == "Bearer " + MOCK_KEY, "once signed in, the run starts again with the key")
	t._check(last.get("sound_body", {}).get("prompt") == "guest limit boom", "the latest prompt, not the first")
	t._check(await t._hits("/guest/v1/generations") == posts + 1, "once: a refusal while signed in doesn't retry by itself")
	t._check(panel.current_tab() == DockPanel.MAKE, "on Make with AI, where it was asked for")
	settings.sign_out()
	sign_in.cancel()
	sign_in.queue_free()
	await _unwire(setup, screen)


func _test_import_takes() -> void:
	t._section("generate: takes import like catalog sounds")
	Settings.register_project_settings()
	var old_folder: Variant = ProjectSettings.get_setting("soundza/audio_folder")
	ProjectSettings.set_setting("soundza/audio_folder", AUDIO + "/")
	_remove_tree(AUDIO)
	var screen: MainScreen = await t._screen("current")
	var client: Client = screen._config._client
	var settings: Settings = client._settings
	settings.set_api_key(MOCK_KEY)
	var importer := Importer.new(null, client, settings, screen)
	t.root.add_child(importer)
	var generator := Generator.new(client)
	generator.wait = func(_s: float) -> void: await t.process_frame
	t.root.add_child(generator)

	var sound: Dictionary = await generator.generate_sound("laser zap", 1.0, 1)
	var added: Dictionary = await importer.import_sound(sound.sounds[0])
	t._check(added.ok and added.file == AUDIO + "/sfx/laser_zap.wav" and FileAccess.file_exists(added.file), "a take is saved to sfx/ (%s)" % added.get("file"))
	var last: Dictionary = await t._last()
	var headers: Dictionary = last.get("take_headers", {})
	t._check(not headers.has("authorization") and not headers.has("x-soundza-client") and not headers.has("x-soundza-install"), "its link gets none of our headers")
	var license := FileAccess.get_file_as_string(AUDIO + "/SOUNDZA_LICENSE.txt")
	t._check(license.contains("- sfx/laser_zap.wav — \"laser zap\" — AI-generated with soundza.com [AI-generated]"), "the license file marks it AI-generated")
	var record := Records.read_record(AUDIO)
	var entry: Dictionary = record.sounds[-1]
	t._check(entry.ai == true and entry.get("ai_content") == "ai" and entry.id == sound.sounds[0].id and entry.title == "Laser zap", ".soundza.json says ai: true and ai_content \"ai\" (the credits say made with AI)")

	var music: Dictionary = await generator.generate_music("calm piano", "stable")
	var loop: Dictionary = await importer.import_sound(music.sounds[0])
	t._check(loop.ok and loop.file == AUDIO + "/music/calm_piano.ogg", "a Stable loop comes as OGG into music/ (%s)" % loop.get("file"))
	last = await t._last()
	t._check(last.get("take_files", [])[-1].get("format") == "ogg", "from its ogg_url")
	var import_cfg := ConfigFile.new()
	import_cfg.load(loop.file + ".import")
	t._check(import_cfg.get_value("params", "loop", false) == true, "set to loop")
	t._check(Records.read_record(AUDIO).sounds[-1].ai == true and Records.read_record(AUDIO).sounds[-1].get("ai_content") == "ai", "and recorded as AI, with ai_content")

	# The variation set (randomizer .tres) needs the editor's importers: tests/generate_check.
	t._check(Records.read_record(AUDIO).sounds.size() == 2, "two entries in .soundza.json")

	settings.set_api_key("")
	generator.queue_free()
	importer.queue_free()
	await t._free_screen(screen)
	_remove_tree(AUDIO)
	ProjectSettings.set_setting("soundza/audio_folder", old_folder)


# --- helpers ---------------------------------------------------------------

## A Generator on `scenario` whose waits are recorded and take one frame.
func _generator(scenario: String, key := "", base := "") -> Dictionary:
	var settings: Settings = t._settings(base if not base.is_empty() else "%s/%s/v1" % [t._mock, scenario])
	if not key.is_empty():
		settings.set_api_key(key)
	var client: Client = t._client(settings)
	var generator := Generator.new(client)
	var waits := []
	generator.wait = func(seconds: float) -> void:
		waits.append(seconds)
		await t.process_frame
	t.root.add_child(generator)
	return {"generator": generator, "client": client, "waits": waits}


func _free(setup: Dictionary) -> void:
	setup.generator.queue_free()
	setup.client.queue_free()


## generate.gd on a Sounds tab, as plugin.gd adds it, with fast polls.
func _wired(screen: MainScreen, sign_in: Node = null) -> Dictionary:
	var client: Client = screen._config._client
	var generate := Generate.new(null, client, screen._config, client._settings, screen, sign_in)
	generate.generator.wait = func(_seconds: float) -> void: await t.process_frame
	t.root.add_child(generate)
	# Add and Use on, as plugin.gd adds them before Generate.
	var importer := Importer.new(null, client, client._settings, screen)
	t.root.add_child(importer)
	return {"generate": generate, "importer": importer}


func _unwire(setup: Dictionary, screen: MainScreen) -> void:
	setup.importer.queue_free()
	setup.generate.queue_free()
	await t.process_frame
	await t._free_screen(screen)


func _remove_tree(dir: String) -> void:
	var access := DirAccess.open(dir)
	if access == null:
		return
	access.include_hidden = true
	for sub in access.get_directories():
		_remove_tree(dir.path_join(sub))
	for file in access.get_files():
		DirAccess.remove_absolute(dir.path_join(file))
	DirAccess.remove_absolute(dir)
