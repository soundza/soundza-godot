extends RefCounted
## Dock shapes and chrome (G10b), run from tests/run.gd with its helpers and
## the mock API: the column, strip and full shapes at given sizes, the
## Sounds · Music · Ambience · Make with AI tabs, the keyboard, remembered state, the ⋯
## menus and the update or notice line. The editor side (where the dock goes,
## the selection, the updater) is in tests/dock_check.

const Config := preload("res://addons/soundza/config.gd")
const Preview := preload("res://addons/soundza/ui/preview.gd")
const RowActions := preload("res://addons/soundza/ui/results/row_actions.gd")
const ResultRow := preload("res://addons/soundza/ui/results/result_row.gd")
const SearchView := preload("res://addons/soundza/ui/results/search_view.gd")
const DockPanel := preload("res://addons/soundza/dock/dock_panel.gd")
const MakePanel := preload("res://addons/soundza/dock/make_panel.gd")
const Dock := preload("res://addons/soundza/dock/dock.gd")
const PrimaryButton := preload("res://addons/soundza/ui/primary_button.gd")
const Generator := preload("res://addons/soundza/generate/generator.gd")

## The runner (tests/run.gd): _check, _section, _settings, _client, ...
## Untyped, so its own functions can be called.
var t


func _init(runner) -> void:
	t = runner


func run() -> void:
	_test_shape_rule()
	await _test_examples()
	await _test_shapes()
	await _test_tabs()
	await _test_music_and_ambience()
	await _test_generation_off()
	await _test_keyboard()
	await _test_remembered_state()
	await _test_menus()
	await _test_update_line()


## {"panel", "client", "preview", "actions", "settings", "config"} on `scenario`.
func _dock(scenario: String, size: Vector2, signed_in := false) -> Dictionary:
	var settings = t._settings("%s/%s/v1" % [t._mock, scenario])
	if signed_in:
		settings.set_api_key("sk_live_docktests0123456789")
	var client = t._client(settings)
	var config := Config.new(client, settings, t.TEST_DIR.path_join("dock_%s.json" % scenario), "1.0.0")
	var preview := Preview.new(client)
	t.root.add_child(preview)
	var actions := RowActions.new()
	var pressed := []
	actions.add("add", "Add", func(sound: Dictionary, _button: Button) -> void: pressed.append(["add", sound.id]), {"order": 10})
	var panel := DockPanel.new(config, client, preview, actions, settings)
	var generator := Generator.new(client)
	client.add_child(generator)
	panel.make_panel().set_generator(generator)
	panel.size = size
	t.root.add_child(panel)
	await config.refresh(true)
	await _frames(3)
	panel._fit_layout()
	# A Control outside a container grows to its minimum and never shrinks
	# back by itself (a dock's container would size it): set it again.
	panel.size = size
	panel._fit_layout()
	await _frames(2)
	return {"panel": panel, "client": client, "preview": preview, "actions": actions, "pressed": pressed, "settings": settings, "config": config}


func _free(dock: Dictionary) -> void:
	dock.preview.stop()
	dock.panel.queue_free()
	dock.preview.queue_free()
	dock.client.queue_free()
	await _frames(1)


func _dump(node: Node, depth: int) -> void:
	if node is Control and node.is_visible_in_tree():
		print("%s%s %s %s" % ["  ".repeat(depth), node.name, node.get_global_rect(), node.get_combined_minimum_size()])
		if depth < 9:
			for child in node.get_children():
				_dump(child, depth + 1)


func _frames(count: int) -> void:
	for i in count:
		await t.process_frame


func _search(view: SearchView, text: String, sent := false) -> void:
	if sent:
		view.submit(text)
	else:
		view.search(text)
	await t._wait_until(func() -> bool: return view.state != "loading" and view.state != "welcome")
	await _frames(3)


func _test_shape_rule() -> void:
	t._section("dock: the shape follows the panel's size")
	var cases := [
		[300, 400, DockPanel.FULL, DockPanel.COLUMN, "a 300 px side dock: column"],
		[250, 400, DockPanel.FULL, DockPanel.COLUMN, "250 px: column"],
		[420, 400, DockPanel.COLUMN, DockPanel.COLUMN, "420 px, coming from column: still column (no flicker)"],
		[420, 400, DockPanel.FULL, DockPanel.FULL, "420 px, coming from full: still full"],
		[500, 700, DockPanel.COLUMN, DockPanel.FULL, "500 x 700: full"],
		[1200, 220, DockPanel.FULL, DockPanel.STRIP, "a 1200 x 220 bottom panel: strip"],
		[900, 300, DockPanel.COLUMN, DockPanel.STRIP, "900 x 300: strip"],
		[690, 220, DockPanel.STRIP, DockPanel.STRIP, "690 px, coming from strip: still strip"],
		[690, 220, DockPanel.FULL, DockPanel.FULL, "690 px, coming from full: full"],
		[900, 330, DockPanel.STRIP, DockPanel.STRIP, "330 px tall, coming from strip: still strip"],
		[900, 350, DockPanel.STRIP, DockPanel.FULL, "350 px tall: full"],
		[1400, 900, DockPanel.FULL, DockPanel.FULL, "a big floating window: full"],
	]
	for case: Array in cases:
		var got := DockPanel.shape_for(case[0], case[1], case[2])
		t._check(got == case[3], "%s (%s)" % [case[4], got])
	t._check(DockPanel.shape_for(600, 400, DockPanel.FULL, 2.0) == DockPanel.COLUMN, "at 200% editor scale, 600 px is a column")


func _test_examples() -> void:
	t._section("dock: example searches from the open scene")
	var root := Node2D.new()
	root.name = "Level1"
	var player := Node2D.new()
	player.name = "Player"
	root.add_child(player)
	var jump := AudioStreamPlayer2D.new()
	jump.name = "JumpSound"
	player.add_child(jump)
	var door := Node2D.new()
	door.name = "Door"
	root.add_child(door)
	var unnamed := AudioStreamPlayer2D.new()
	unnamed.name = "AudioStreamPlayer2D"
	door.add_child(unnamed)
	var shape := CollisionShape2D.new()
	shape.name = "CollisionShape2D"
	root.add_child(shape)
	var coin := Area2D.new()
	coin.name = "Coin"
	root.add_child(coin)
	var got := Dock.scene_examples(root)
	t._check(got == ["jump", "door", "coin"], "players first (JumpSound, a player under Door), then named nodes; no class names or places (%s)" % [got])
	t._check(Dock.scene_examples(null).is_empty(), "no scene: none")
	root.free()

	var dock := await _dock("guest", Vector2(280, 500))
	var view: SearchView = dock.panel.search_view()
	t._check(view.examples() == SearchView.EXAMPLE_SEARCHES, "with no guesses, the fixed examples (%s)" % [view.examples()])
	view.set_examples(["jump"])
	await _frames(1)
	t._check(view.examples() == ["jump", "coin pickup", "forest ambience"], "a guess first, then the fixed ones, three in all (%s)" % [view.examples()])
	await _free(dock)


func _test_shapes() -> void:
	t._section("dock: column, strip and full")
	var dock := await _dock("guest", Vector2(250, 400))
	var panel: DockPanel = dock.panel
	var view: SearchView = panel.search_view()
	t._check(panel.shape() == DockPanel.COLUMN and view.shape() == ResultRow.COLUMN, "250 x 400: column")
	t._check(panel.get_combined_minimum_size().x <= 250.0 and panel.size.x == 250.0, "before searching, it fits in 250 px too (needs %d)" % panel.get_combined_minimum_size().x)
	if panel.size.x > 250.0:
		_dump(panel, 0)
	await _search(view, "coin")
	t._check(view.rows().size() > 6, "results arrive (%d)" % view.rows().size())
	t._check(view.filters_collapsed() and view.filters_button().visible and not view.filter_bar().get_parent().visible, "below 260 px the filters go behind one Filters button")
	view.filters_button().button_pressed = true
	await _frames(2)
	t._check(view.filter_bar().get_parent().visible, "which shows them")
	view.filters_button().button_pressed = false
	var widest := panel.get_combined_minimum_size().x
	for row: ResultRow in view.rows():
		widest = maxf(widest, row.get_combined_minimum_size().x)
	t._check(widest <= 250.0, "nothing needs more than 250 px, so nothing is clipped (needs %d)" % widest)
	var first: ResultRow = view.rows()[0]
	var second: ResultRow = view.rows()[1]
	t._check(first.is_selected() and first.primary_button().visible and first.more_button().visible and first.is_meta_visible(), "the first row is selected: its meta line, main button (%s) and ⋯" % first.primary_button().text)
	t._check(not second.primary_button().visible and not second.more_button().visible and second.is_meta_visible() and second.meta_text().begins_with(ResultRow.format_duration(second.sound.get("duration")) + " · ") and second.duration_text().is_empty(),
		"other rows: the title, then one meta line with the type and length (%s)" % second.meta_text())
	var ai_rows := view.rows().filter(func(row: ResultRow) -> bool: return not row.is_selected() and not row.badge_text().is_empty())
	t._check(not ai_rows.is_empty() and ai_rows[0].is_meta_visible() and ai_rows[0].meta_text().ends_with(" · %s" % ai_rows[0].badge_text()), "an unselected AI row says AI last on its line (%s)" % (ai_rows[0].meta_text() if not ai_rows.is_empty() else "no AI row"))
	t._check(view.rows().all(func(row: ResultRow) -> bool: return row.meta_text().ends_with("AI")), "every row says AI, Some AI or Not AI")
	t._check(not view.find_child("SearchButton", true, false).visible, "no Search button: searches run as you type")
	t._check(PrimaryButton.is_primary(first.primary_button()), "the main button is the accent button")
	if first.has_theme_font("bold", "EditorFonts"):
		t._check(first._title.has_theme_font_override("font") and not second._title.has_theme_font_override("font"), "only the selected row's title is bold")
	t._check(panel.tab_button(DockPanel.SOUNDS).text == "Sounds" and view.make_row().visible and view.make_row().find_child("Text", true, false).text == "Make \"coin\" with AI", "tabs show no count (%s); a Make \"coin\" with AI row ends the list" % panel.tab_button(DockPanel.SOUNDS).tooltip_text)

	panel.size = Vector2(300, 400)
	await _frames(3)
	t._check(panel.shape() == DockPanel.COLUMN and not view.filters_collapsed() and view.filter_bar().get_parent().visible, "300 px: the filters wrap under the search box")
	panel.size = Vector2(400, 400)
	await _frames(3)
	t._check(panel.shape() == DockPanel.COLUMN and panel.tab_button(DockPanel.SOUNDS).text == "Sounds" and panel.tab_button(DockPanel.MAKE).text == "Make with AI", "400 px, still a column: the same tab names, no count (%s)" % panel.tab_button(DockPanel.SOUNDS).text)

	panel.size = Vector2(1000, 220)
	await _frames(4)
	t._check(panel.shape() == DockPanel.STRIP and view.shape() == ResultRow.STRIP, "1000 x 220: strip")
	var side: Control = view.find_child("Side", true, false)
	var results: ScrollContainer = view.find_child("Results", true, false)
	t._check(side.get_global_rect().end.x <= results.get_global_rect().position.x and side.find_child("Query", true, false) != null, "search and filters in a column on the left, results on the right")
	var fully := 0
	var box := results.get_global_rect()
	for row: ResultRow in view.rows():
		var rect := row.get_global_rect()
		if rect.position.y >= box.position.y - 0.5 and rect.end.y <= box.end.y + 0.5:
			fully += 1
	t._check(fully >= 6, "at 220 px tall, %d rows show in full (6 wanted)" % fully)
	if fully < 6:
		_dump(view.rows()[1], 0)
	t._check(view.rows()[1].is_meta_visible() and view.rows()[0].primary_button().visible and not view.rows()[1].primary_button().visible, "one line each, with the meta on it; the main button on the selected row")
	var starts := {}
	for row: ResultRow in view.rows().slice(1, 7):
		starts[roundi(row._meta.global_position.x)] = true
	t._check(starts.size() == 1, "the meta starts at the same x on every row without its main button showing, AI badge or not (%s)" % [starts.keys()])
	t._check(panel.get_combined_minimum_size().x < DockPanel.STRIP_KEEP_WIDER, "the strip needs less width than it keeps (needs %d)" % panel.get_combined_minimum_size().x)
	view.rows()[1]._set_hovered(true)
	t._check(view.rows()[1].primary_button().visible, "and on the hovered one")
	view.rows()[1]._set_hovered(false)

	panel.size = Vector2(900, 700)
	await _frames(3)
	t._check(panel.shape() == DockPanel.FULL and view.rows()[1].action_buttons().size() == 1 and not view.rows()[1].primary_button().visible, "900 x 700: full, one main button in the row and the rest in ⋯ (%s, %d buttons, primary %s)" % [panel.shape(), view.rows()[1].action_buttons().size(), view.rows()[1].primary_button().visible])
	t._check(not view.find_child("SearchButton", true, false).visible, "and no Search button there either: it searches as you type")
	t._check(panel.get_combined_minimum_size().x < DockPanel.COMPACT_BELOW, "full, with results, the dock still can be made narrow enough to turn back into a column (min %d)" % panel.get_combined_minimum_size().x)
	await _free(dock)


func _test_tabs() -> void:
	t._section("dock: Sounds · Music · Make with AI")
	var dock := await _dock("guest", Vector2(280, 400))
	var panel: DockPanel = dock.panel
	t._check(panel.current_tab() == DockPanel.SOUNDS and panel.tab_button(DockPanel.MAKE).visible, "three tabs; Sounds first")
	panel.show_tab(DockPanel.MUSIC)
	await _frames(1)
	t._check(panel.music_view().is_visible_in_tree() and not panel.search_view().is_visible_in_tree(), "Music shows its own search")
	var music: SearchView = panel.music_view()
	t._check(music._query.placeholder_text == "Search music" and not "coin pickup" in music.examples() and "boss battle" in music.examples(),
		"with a music placeholder and music examples (%s)" % [music.examples()])
	t._check((music.find_child("Heading", true, false) as Label).text == "Find music for your game.", "and a welcome about music")
	var type_menu: Control = music.filter_bar().menu_for("type")
	t._check(type_menu != null and not type_menu.visible, "with no Type filter: it always searches music")
	await _search(music, "forest")
	var last: Dictionary = await t._last()
	t._check(last.get("search", {}).get("type") == "music", "and sends type=music (%s)" % last.get("search", {}))
	t._check(panel.context() == "sounds", "the footer's context is sounds while searching")

	# Make with AI starts from the search (G6): from Music, as a loop.
	panel.show_tab(DockPanel.MAKE)
	t._check(panel.make_panel().prompt_text() == "forest" and panel.make_panel().kind == MakePanel.LOOP, "the Make with AI tab fills its prompt from the search, as a loop from Music (%s, %s)" % [panel.make_panel().prompt_text(), panel.make_panel().kind])
	panel.show_tab(DockPanel.MUSIC)
	await _search(music, "rain")
	panel.show_tab(DockPanel.MAKE)
	t._check(panel.make_panel().prompt_text() == "forest", "but never replaces what's there")
	panel.make_panel()._prompt.text = ""
	panel.make_panel().set_kind(MakePanel.SOUND)

	panel.show_tab(DockPanel.SOUNDS)
	await _search(panel.search_view(), "nothing")
	await _frames(2)
	t._check(panel.current_tab() == DockPanel.SOUNDS and panel.search_view().state == "empty", "typing, a filter, an example or More like this that finds nothing stays on Sounds")
	await _search(panel.search_view(), "nothing", true)
	await _frames(2)
	var make: MakePanel = panel.make_panel()
	t._check(panel.current_tab() == DockPanel.MAKE and make.prompt_text() == "nothing" and make.note_text() == MakePanel.NOTHING_MATCHED, "no results opens Make with AI with the words filled in, and says why")
	t._check(make.kind == MakePanel.SOUND and make.make_button().text == "Make 3 takes" and make.kind_buttons()[MakePanel.SOUND].button_pressed, "on Sound effect: Make 3 takes")
	t._check(panel.context() == "make", "the footer's context is make")
	var kinds: Array = make.kind_buttons().keys().filter(func(key: String) -> bool: return make.kind_buttons()[key].visible)
	t._check(kinds == [MakePanel.SOUND, MakePanel.LOOP, MakePanel.TRACK], "Sound effect · Loop · Full track (%s)" % [kinds])
	make.set_kind(MakePanel.TRACK)
	t._check(make.make_button().text == "Sign in to make it" and panel.context() == "music", "a guest on Full track is asked to sign in first (%s)" % make.make_button().text)
	var asked := []
	make.needs_sign_in.connect(func(_retry: Callable, what: String, _id: String, _message: String) -> void: asked.append(what))
	await make.run()
	t._check(asked == ["We start making \"nothing\""] and make.state == "idle", "and pressing it asks for sign-in without sending anything (%s)" % [asked])
	make.set_kind(MakePanel.LOOP)
	t._check(make.make_button().text == "Make the loop", "Loop: Make the loop")

	make.set_kind(MakePanel.SOUND)
	make.open("laser zap")
	t._check(PrimaryButton.is_primary(make.make_button()), "Make 3 takes is the accent button")
	t._check(make.find_child("Hint", true, false).text == MakePanel.make_hint(), "a hint under the prompt: %s" % MakePanel.make_hint())
	make._on_prompt_input(_event(KEY_ENTER))
	await _frames(1)
	t._check(make.state == "idle" and make.prompt_text() == "laser zap", "a plain Enter in the prompt does nothing")
	make._on_prompt_input(_event(KEY_ENTER, true))
	await _frames(1)
	t._check(make.state == "working", "Ctrl+Enter makes it")
	await t._wait_until(func() -> bool: return make.state != "working", 10000)
	t._check(make.state == "done" and make.rows().size() == 3, "making a sound effect shows its takes as rows (%d, %s)" % [make.rows().size(), make.error_text()])
	if not make.rows().is_empty():
		var take: ResultRow = make.rows()[0]
		t._check(take.is_selected() and take.primary_button().visible and take.primary_action() == "add" and take.badge_text() == "AI", "the first take is selected with its main button, marked AI")

	# A sent search that finds nothing doesn't replace a prompt already written.
	make.open("my own words")
	panel.show_tab(DockPanel.SOUNDS)
	await _search(panel.search_view(), "nothing", true)
	await _frames(2)
	t._check(panel.current_tab() == DockPanel.MAKE and make.prompt_text() == "my own words", "a no-results jump keeps a prompt that's already there (%s)" % make.prompt_text())
	make.open("")
	make._prompt.text = ""

	# The make row under results.
	panel.show_tab(DockPanel.SOUNDS)
	await _search(panel.search_view(), "door")
	panel.search_view().make_row().pressed.emit()
	await _frames(1)
	t._check(panel.current_tab() == DockPanel.MAKE and make.prompt_text() == "door" and make.note_text().is_empty(), "the Make \"door\" with AI row opens Make with AI with the words")
	await _free(dock)


func _test_music_and_ambience() -> void:
	t._section("dock: Music is finished music, Ambience, loop previews and seeking")
	var dock := await _dock("guest", Vector2(280, 500))
	var panel: DockPanel = dock.panel
	var preview: Preview = dock.preview
	t._check(panel.views() == [panel.search_view(), panel.music_view(), panel.ambience_view()], "three search views: Sounds, Music, Ambience")
	panel.show_tab(DockPanel.MUSIC)
	await _frames(1)
	var music: SearchView = panel.music_view()
	var labels := music.mode_buttons().map(func(button: Button) -> String: return button.text)
	t._check(labels == ["All", "Loops", "Tracks"] and music.mode() == 0 and music.mode_buttons()[0].is_visible_in_tree() and music.mode_buttons()[0].button_pressed, "Music has an All · Loops · Tracks switch, on All (%s)" % [labels])
	t._check(panel.search_view().mode_buttons().is_empty() and panel.ambience_view().mode_buttons().is_empty(), "Sounds and Ambience have none")
	await _search(music, "boss")
	var sent: Dictionary = (await t._last()).get("search", {})
	t._check(sent.get("type") == "music" and sent.get("parts") == "full_mix" and sent.get("form") == "track,excerpt,loop", "All is finished music: full mixes that are tracks, excerpts or loops (%s)" % sent)
	t._check(sent.get("good_for") == "menu,background_bed,title_or_logo,intro", "game jobs rank higher, and filter nothing (%s)" % sent.get("good_for"))
	t._check(not music.rows().is_empty() and music.rows().all(func(row: ResultRow) -> bool: return row.sound.get("parts") == "full_mix"), "the results are full mixes (%d rows)" % music.rows().size())
	music.set_mode(1)
	await t._wait_until(func() -> bool: return music.state != "loading")
	sent = (await t._last()).get("search", {})
	t._check(sent.get("form") == "loop" and sent.get("parts") == "full_mix" and music.mode_buttons()[1].button_pressed, "Loops searches again for loops only (%s)" % sent)
	music.mode_buttons()[2].pressed.emit()
	await t._wait_until(func() -> bool: return music.state != "loading")
	sent = (await t._last()).get("search", {})
	t._check(sent.get("form") == "track,excerpt" and music.mode() == 2, "Tracks: tracks and excerpts (%s)" % sent)
	t._check(music.save_state().get("mode") == 2, "the switch is remembered with the search")
	music.set_mode(0)
	await t._wait_until(func() -> bool: return music.state != "loading")
	await music.restore_state({"q": "boss", "mode": 1})
	t._check(music.mode() == 1 and music.mode_buttons()[1].button_pressed, "and comes back")
	music.set_mode(0, false)
	await _search(music, "boss")

	# A seamless loop's preview repeats; the playing row has a progress line to seek with.
	var looped: ResultRow = music.rows()[0]
	t._check(looped.progress_line() != null and not looped.progress_line().visible, "every row has a progress line, hidden until it plays")
	looped.play_button().pressed.emit()
	await t._wait_until(func() -> bool: return preview.state_of(looped.sound.id) == "playing")
	await _frames(2)
	var stream: Variant = preview.player().stream
	t._check(looped.sound.get("loop_seamless") == true and preview.is_looping() and stream is AudioStreamMP3 and stream.loop, "a seamless loop plays on repeat")
	t._check(not (preview._cache[looped.sound.id] as AudioStreamMP3).loop, "the cached preview still plays once")
	var line: Control = looped.progress_line()
	t._check(line.visible and preview.can_seek() and line.get_global_rect().size.x >= looped.get_global_rect().size.x * 0.8, "the playing row shows its progress line, about the row's width (%d of %d px)" % [line.get_global_rect().size.x, looped.get_global_rect().size.x])
	t._check(music.rows().slice(1).all(func(row: ResultRow) -> bool: return not row.progress_line().visible), "only on the playing row")
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.pressed = true
	click.position = Vector2(line.size.x * 0.9, line.size.y / 2.0)
	line._gui_input(click)
	t._check(preview.last_seek > 0.0 and absf(preview.last_seek - preview.length() * 0.9) < 0.06, "clicking 90%% of the way along seeks there (%.2f of %.2f s)" % [preview.last_seek, preview.length()])
	t._check(preview.state_of(looped.sound.id) == "playing", "and it keeps playing")
	looped.play_button().pressed.emit()
	await _frames(2)
	t._check(not line.visible, "stopped, the line goes")
	t._check("hear_loop" not in music._extra_items(looped.sound).map(func(item: Array) -> String: return item[1]), "no Hear the loop in ⋯")
	await _search(panel.search_view(), "coin")
	var effect: ResultRow = panel.search_view().rows().filter(func(row: ResultRow) -> bool: return row.sound.get("loop_seamless") != true)[0]
	effect.play_button().pressed.emit()
	await t._wait_until(func() -> bool: return preview.state_of(effect.sound.id) == "playing")
	t._check(not preview.is_looping(), "other sounds play once")
	preview.stop()

	# Ambience.
	panel.show_tab(DockPanel.AMBIENCE)
	await _frames(1)
	var ambience: SearchView = panel.ambience_view()
	t._check(panel.current_view() == ambience and ambience.is_visible_in_tree() and not music.is_visible_in_tree(), "Ambience shows its own search")
	t._check(ambience._query.placeholder_text == "Search ambience" and ambience.examples() == ["forest", "rain on window", "dungeon"], "with an ambience placeholder and examples (%s)" % [ambience.examples()])
	t._check((ambience.find_child("Heading", true, false) as Label).text == "Find ambience for your game.", "and a welcome about ambience")
	t._check(not ambience.filter_bar().menu_for("type").visible, "no Type filter there")
	await _search(ambience, "forest")
	sent = (await t._last()).get("search", {})
	t._check(sent.get("type") == "ambience" and not sent.has("form"), "it sends type=ambience (%s)" % sent)
	var bed: ResultRow = ambience.rows()[0]
	t._check(bed.sound.get("type") == "ambience" and bed.meta_text().contains("Loop") and not bed.meta_text().contains("Ambience"), "rows say Loop, not the type the tab already says (%s)" % bed.meta_text())
	panel.show_tab(DockPanel.MAKE)
	t._check(panel.make_panel().kind == MakePanel.SOUND and panel.make_panel().prompt_text() == "forest", "Make with AI from Ambience starts from the search, as a sound (%s)" % panel.make_panel().kind)
	panel.make_panel()._prompt.text = ""

	# The tab names: Make with AI gets shorter only where it doesn't fit
	# (the editor's own fonts are checked in tests/dock_check).
	panel.size = Vector2(250, 500)
	await _frames(4)
	var tab_texts := {}
	for tab: String in [DockPanel.SOUNDS, DockPanel.MUSIC, DockPanel.AMBIENCE, DockPanel.MAKE]:
		tab_texts[tab] = panel.tab_button(tab).text
	var room: float = panel._tab_spacer.get_parent().size.x
	t._check(tab_texts.values().slice(0, 3) == ["Sounds", "Music", "Ambience"] and tab_texts[DockPanel.MAKE] in [DockPanel.MAKE_SHORT, DockPanel.MAKE_SHORTEST], "250 px: Sounds · Music · Ambience · Generate or AI (%s)" % [tab_texts.values()])
	var longer := tab_texts.duplicate()
	longer[DockPanel.MAKE] = "Make with AI" if tab_texts[DockPanel.MAKE] == DockPanel.MAKE_SHORT else DockPanel.MAKE_SHORT
	t._check(panel._tabs_width(longer) > room, "only because the longer name doesn't fit (%d px in %d px)" % [panel._tabs_width(longer), room])
	t._check(panel.tab_button(DockPanel.MAKE).tooltip_text == "Make sounds and music with AI", "its tooltip says what it is")
	t._check(panel.get_combined_minimum_size().x <= 250.0, "the dock still fits 250 px (needs %d)" % panel.get_combined_minimum_size().x)
	panel.size = Vector2(900, 700)
	await _frames(4)
	t._check(panel.tab_button(DockPanel.MAKE).text == "Make with AI", "wide: Make with AI (%s)" % panel.tab_button(DockPanel.MAKE).text)
	await _free(dock)

	# Selecting a node: the tab it asks for.
	var root := Node.new()
	var cases := [
		[root, DockPanel.MUSIC, "the scene root"],
		[_named(Node.new(), "Music"), DockPanel.MUSIC, "a node named Music"],
		[_named(AudioStreamPlayer.new(), "BgMusic"), DockPanel.MUSIC, "a player named BgMusic"],
		[_named(AudioStreamPlayer.new(), "LevelTheme"), DockPanel.MUSIC, "a player named LevelTheme"],
		[_named(Node.new(), "Ambience"), DockPanel.AMBIENCE, "a node named Ambience"],
		[_named(AudioStreamPlayer2D.new(), "Wind"), DockPanel.AMBIENCE, "a player named Wind"],
		[_named(AudioStreamPlayer.new(), "Bg"), DockPanel.AMBIENCE, "a player named Bg"],
		[_named(AudioStreamPlayer3D.new(), "RainLoop"), DockPanel.AMBIENCE, "a player named RainLoop"],
		[_named(Node.new(), "Wind"), "", "a node (not a player) named Wind"],
		[_named(AudioStreamPlayer.new(), "AmbushSound"), "", "a player named AmbushSound"],
		[_named(AudioStreamPlayer.new(), "JumpSound"), "", "a player named JumpSound"],
	]
	for each: Array in cases:
		var got := Dock.tab_for_node(each[0], root)
		t._check(got == each[1], "%s opens %s (%s)" % [each[2], each[1] if each[1] != "" else "nothing new", got])
		if each[0] != root:
			each[0].free()
	root.free()


func _test_generation_off() -> void:
	t._section("dock: generation off (the launch default), and switched on later")
	var Words = load("res://addons/soundza/ui/words.gd")
	var dock := await _dock("nogenerate", Vector2(250, 500))
	var panel: DockPanel = dock.panel
	var config: Config = dock.config
	t._check(not config.feature("generate_sound") and not config.feature("generate_music") and not config.feature("vary"), "the config has all three off")
	var shown := [DockPanel.SOUNDS, DockPanel.MUSIC, DockPanel.AMBIENCE, DockPanel.MAKE].filter(func(tab: String) -> bool: return panel.tab_button(tab).visible)
	t._check(shown == [DockPanel.SOUNDS, DockPanel.MUSIC, DockPanel.AMBIENCE], "the tabs are Sounds · Music · Ambience (%s)" % [shown])
	var cut := shown.filter(func(tab: String) -> bool:
		var button: Button = panel.tab_button(tab)
		return button.size.x + 0.5 < panel._tab_width(button, button.text))
	t._check(cut.is_empty() and panel.get_combined_minimum_size().x <= 250.0, "whole at 250 px (%s cut, needs %d)" % [cut, panel.get_combined_minimum_size().x])
	for size: Vector2 in [Vector2(1000, 220), Vector2(900, 700)]:
		panel.size = size
		await _frames(3)
		t._check(not panel.tab_button(DockPanel.MAKE).visible, "no Make with AI tab in the %s shape" % panel.shape())
	panel.size = Vector2(250, 500)
	await _frames(3)
	panel.show_tab(DockPanel.MAKE)
	panel.open_make("laser", MakePanel.SOUND)
	t._check(panel.current_tab() == DockPanel.SOUNDS, "nothing can open it")
	await _search(panel.search_view(), "coin")
	t._check(not panel.search_view().make_row().visible, "no Make \"coin\" with AI row under the results")
	await _search(panel.search_view(), "nothing", true)
	await _frames(2)
	t._check(panel.current_tab() == DockPanel.SOUNDS and not panel.search_view().generate_button().visible, "nothing found stays on Sounds, with no Generate it")
	t._check(not Words.sign_up_body().contains("AI"), "the sign-up pop-up doesn't mention AI (%s)" % Words.sign_up_body())

	# Switched on later: a refreshed config adds it, with no restart.
	var on: Dictionary = config.data.duplicate(true)
	on.features = {"generate_sound": true, "generate_music": true, "vary": true, "guest": false}
	config._apply(on, "network")
	await _frames(3)
	t._check(panel.tab_button(DockPanel.MAKE).visible and panel.tab_button(DockPanel.MAKE).text in ["Make with AI", DockPanel.MAKE_SHORT, DockPanel.MAKE_SHORTEST], "a config with generation on adds the tab at once (%s; %d px in %d px)" % [panel.tab_button(DockPanel.MAKE).text, panel._tabs_width(panel._tab_texts()), panel._tab_spacer.get_parent().size.x])
	t._check(Words.sign_up_body().contains("AI sounds"), "and the sign-up pop-up mentions AI again")
	panel.show_tab(DockPanel.MAKE)
	var off: Dictionary = config.data.duplicate(true)
	off.features = {"generate_sound": false, "generate_music": false, "vary": false, "guest": false}
	config._apply(off, "network")
	await _frames(3)
	t._check(not panel.tab_button(DockPanel.MAKE).visible and panel.current_tab() == DockPanel.SOUNDS, "switched off while showing, the tab goes and Sounds shows")

	# Only variations on: the tab is there only while they're open.
	var vary_only: Dictionary = config.data.duplicate(true)
	vary_only.features = {"generate_sound": false, "generate_music": false, "vary": true, "guest": false}
	config._apply(vary_only, "network")
	await _frames(3)
	t._check(not panel.tab_button(DockPanel.MAKE).visible, "only variations on: no tab until Make variations")
	panel.open_variations({"id": "s1", "title": "Footstep", "type": "sound_effect"})
	await _frames(2)
	t._check(panel.current_tab() == DockPanel.MAKE and panel.tab_button(DockPanel.MAKE).visible and panel.make_panel().kind == MakePanel.VARY, "Make variations opens it on the variations form")
	panel.make_panel().close_variations()
	await _frames(2)
	t._check(not panel.tab_button(DockPanel.MAKE).visible and panel.current_tab() == DockPanel.SOUNDS, "closing them takes the tab away again")
	await _free(dock)

	# Fails closed: offline with nothing cached, generation stays hidden.
	var settings = t._settings("http://127.0.0.1:9/v1")
	var client = t._client(settings)
	var state: String = t.TEST_DIR.path_join("dock_offline_%d.json" % Time.get_ticks_usec())
	var offline := Config.new(client, settings, state, "1.0.0")
	var preview := Preview.new(client)
	t.root.add_child(preview)
	var lone := DockPanel.new(offline, client, preview, RowActions.new(), settings)
	lone.size = Vector2(250, 500)
	t.root.add_child(lone)
	await offline.refresh(true)
	await _frames(3)
	t._check(offline.source == "none" and offline.features().is_empty(), "offline with no cached config: no features (%s)" % offline.source)
	t._check(not lone.tab_button(DockPanel.MAKE).visible and not lone.make_tab_available(), "and no Make with AI tab")
	t._check(not Words.sign_up_body().contains("AI"), "and no AI in the sign-up pop-up")
	lone.queue_free()
	preview.queue_free()
	client.queue_free()
	await _frames(1)


func _named(node: Node, node_name: String) -> Node:
	node.name = node_name
	return node


func _test_keyboard() -> void:
	t._section("dock: the keyboard, only while a Soundza view has focus")
	var dock := await _dock("guest", Vector2(280, 500))
	var panel: DockPanel = dock.panel
	var view: SearchView = panel.search_view()
	var preview: Preview = dock.preview
	await _search(view, "coin")
	var rows := view.rows()
	view.grab_focus()
	_key(view, KEY_DOWN)
	t._check(view.selected_row() == rows[1], "↓ moves to the next result")
	_key(view, KEY_UP)
	_key(view, KEY_UP)
	t._check(view.selected_row() == rows[0], "↑ moves back, and stops at the first")
	_key(view, KEY_SPACE)
	await _frames(1)
	t._check(preview.current_id() == rows[0].sound.id and preview.state_of(rows[0].sound.id) in ["loading", "playing"], "Space plays it")
	await t._wait_until(func() -> bool: return not preview.is_fetching())
	_key(view, KEY_SPACE)
	t._check(preview.state_of(rows[0].sound.id) == "stopped", "and Space again stops it")
	_key(view, KEY_ENTER)
	t._check(dock.pressed == [["add", rows[0].sound.id]], "Enter runs the main button (Add here) (%s)" % [dock.pressed])
	_key(view, KEY_ENTER, true)
	t._check(dock.pressed.size() == 2 and dock.pressed[1][0] == "add", "Ctrl+Enter just adds")
	var held := _event(KEY_ENTER)
	held.echo = true
	view._handle_key(held, false)
	t._check(dock.pressed.size() == 2, "holding Enter doesn't run it again")
	preview.play(rows[0].sound, view)
	await _frames(1)
	_key(view, KEY_ESCAPE)
	t._check(preview.state_of(rows[0].sound.id) == "stopped" and view.query_text() == "coin", "Esc stops the preview first")
	var query := view.find_child("Query", true, false) as LineEdit
	_key(view, KEY_SLASH)
	await _frames(2)
	t._check(query.has_focus(), "/ goes to the search box")
	t._check(not view._handle_key(_event(KEY_SPACE), true) and not view._handle_key(_event(KEY_ENTER), true), "in the search box, Space and Enter type as usual")
	t._check(view._handle_key(_event(KEY_DOWN), true) and view.has_focus() and view.selected_row() == rows[1], "↓ from the search box moves into the results")
	_key(view, KEY_F, true)
	await _frames(2)
	t._check(query.has_focus(), "Ctrl+F goes to the search box too")
	view.grab_focus()
	_key(view, KEY_ESCAPE)
	await _frames(1)
	t._check(view.query_text().is_empty() and view.state == "welcome" and query.has_focus(), "with nothing playing, Esc clears the search")
	t._check(not view._handle_key(_event(KEY_ESCAPE), false), "with nothing to clear, Esc goes on to the editor")
	var held_esc := _event(KEY_ESCAPE)
	held_esc.echo = true
	t._check(not view._handle_key(held_esc, false), "and so does its key repeat")
	await _search(view, "coin")
	view.grab_focus()
	t._check(view._handle_key(_event(KEY_ESCAPE), false) and view._handle_key(held_esc, false), "a held Esc after one that cleared the search is ours too")

	# Typing in the results: into the search box only with the pointer over the view.
	await _search(view, "co")
	view.grab_focus()
	var w := _event(KEY_W)
	w.unicode = "w".unicode_at(0)
	view.pointer_over_override = false
	t._check(not view._handle_key(w, false) and view.query_text() == "co", "with the pointer elsewhere, W goes on to the editor")
	view.pointer_over_override = true
	var capital := _event(KEY_I)
	capital.shift_pressed = true
	capital.unicode = "I".unicode_at(0)
	t._check(view._handle_key(capital, false) and view.query_text() == "coI" and query.has_focus(), "with the pointer over the view, a typed letter (Shift too) carries on in the search box")
	var typing: Timer = view._type_timer
	t._check(not typing.is_stopped(), "and starts the search as you type")
	view.pointer_over_override = null
	typing.stop()
	var shift_f := _event(KEY_F, true)
	shift_f.shift_pressed = true
	var shift_space := _event(KEY_SPACE)
	shift_space.shift_pressed = true
	var alt_enter := _event(KEY_ENTER)
	alt_enter.alt_pressed = true
	t._check(not view._handle_key(shift_f, false) and not view._handle_key(shift_space, false) and not view._handle_key(alt_enter, false), "keys with other modifiers (Ctrl+Shift+F, Shift+Space, Alt+Enter) go on to the editor")

	# Autoplay as you move: off by default, an option.
	await _search(view, "coin")
	view.grab_focus()
	_key(view, KEY_DOWN)
	t._check(preview.current_id() != view.selected_row().sound.id or preview.state_of(preview.current_id()) == "stopped", "moving doesn't play by default")
	panel.autoplay = true
	_key(view, KEY_DOWN)
	await _frames(1)
	t._check(preview.current_id() == view.selected_row().sound.id, "with Play when selected on, it does")
	panel.autoplay = false
	preview.stop()
	await _free(dock)


func _key(view: Control, key: Key, ctrl := false) -> void:
	view._gui_input(_event(key, ctrl))


func _event(key: Key, ctrl := false) -> InputEventKey:
	var event := InputEventKey.new()
	event.keycode = key
	event.pressed = true
	event.ctrl_pressed = ctrl
	event.meta_pressed = ctrl and OS.get_name() == "macOS"
	return event


func _test_remembered_state() -> void:
	t._section("dock: each view remembers its search")
	var dock := await _dock("guest", Vector2(280, 500))
	var view: SearchView = dock.panel.search_view()
	var saved := []
	view.state_saved.connect(func(state: Dictionary) -> void: saved.append(state))
	view.filter_bar().set_block_signals(true)
	view.filter_bar().set_value("mood", "retro")
	view.filter_bar().set_block_signals(false)
	await _search(view, "jump")
	view.grab_focus()
	_key(view, KEY_DOWN)
	_key(view, KEY_DOWN)
	var picked: String = view.selected_row().sound.id
	await t._wait_until(func() -> bool: return not saved.is_empty() and saved[-1].selected == picked, 3000)
	var state: Dictionary = saved[-1] if not saved.is_empty() else {}
	t._check(state.get("q") == "jump" and state.get("filters") == {"mood": "retro"} and state.get("selected") == picked, "query, filters and the selected row are saved (%s)" % state)
	await _free(dock)

	var again := await _dock("guest", Vector2(280, 500))
	var restored: SearchView = again.panel.search_view()
	await restored.restore_state(state)
	await _frames(2)
	t._check(restored.query_text() == "jump" and restored.filter_bar().values() == {"mood": "retro"}, "and come back in a new dock")
	t._check(restored.selected_row() != null and restored.selected_row().sound.id == picked, "with the same row selected")
	await _free(again)


func _test_menus() -> void:
	t._section("dock: the ⋯ menus")
	var dock := await _dock("guest", Vector2(280, 500))
	var panel: DockPanel = dock.panel
	var labels := panel.menu_labels()
	t._check(labels == ["Sounds in this project", "Open in Sounds tab", "Settings", "Usage and account ↗", "Tell us what's missing"], "guest: %s" % [labels])
	panel.signed_in = func() -> bool: return true
	t._check(panel.menu_labels().back() == "Sign out", "signed in, Sign out comes last")
	var actions := []
	panel.menu_action.connect(func(action: String) -> void: actions.append(action))
	panel._on_menu(DockPanel.MENU_CREDITS)
	panel._on_menu(DockPanel.MENU_SIGN_OUT)
	t._check(actions == ["credits", "sign_out"], "Sounds in this project opens the credits; Sign out signs out (%s)" % [actions])
	panel._on_menu(DockPanel.MENU_VOLUME + 2)
	t._check(is_equal_approx(panel.preview_volume, 0.5), "Settings › Preview volume sets it (%s)" % panel.preview_volume)
	panel._on_menu(DockPanel.MENU_AUTOPLAY)
	t._check(panel.autoplay, "Settings › Play when selected turns autoplay on")
	panel.autoplay = false
	panel._on_menu(DockPanel.MENU_MISSING)
	await _frames(1)
	var view: SearchView = panel.search_view()
	t._check(view.state == "empty" and view.missing_text().is_visible_in_tree(), "Tell us what's missing opens the short form")

	await _search(view, "coin")
	var row: ResultRow = view.rows()[0]
	var title := String(row.sound.title)
	var popup: PopupMenu = row.more_button().get_popup()
	row.more_button().about_to_popup.emit()
	var items := []
	for i in popup.item_count:
		if not popup.is_item_separator(i):
			items.append(popup.get_item_text(i))
	t._check(not items.has(row.primary_button().text) and items.has("More like this") and items.has("Open on soundza.com"), "a row's ⋯: the other actions (not the main button's, %s), More like this, Open on soundza.com (%s)" % [row.primary_button().text, items])
	var more_like := items.find("More like this")
	for i in popup.item_count:
		if popup.get_item_text(i) == "More like this":
			popup.id_pressed.emit(popup.get_item_id(i))
	await t._wait_until(func() -> bool: return view.state == "results" and view.query_text() != "coin")
	t._check(more_like != -1 and view.query_text() == SearchView.similar_query(title), "More like this searches its title's words (%s)" % view.query_text())
	await _free(dock)


func _test_update_line() -> void:
	t._section("dock: the update or notice line")
	var dock := await _dock("newer", Vector2(280, 500))
	var panel: DockPanel = dock.panel
	var names: Array = panel.line_buttons().map(func(button: Button) -> String: return String(button.name) if button.text.is_empty() or button.text == "✕" else button.text)
	t._check(panel.line_kind() == "update" and panel.line_text() == "" and names == ["Update to 1.1.0", "Close"], "a newer version: one quiet link, Update to 1.1.0, and ✕ (%s, %s)" % [panel.line_text(), names])
	t._check(panel.has_menu_dot() and panel.search_view().visible, "the ⋯ gets a dot, and search keeps working")
	panel.line_buttons().back().pressed.emit()
	t._check(panel.line_kind() == "notice" and panel.line_text() == "Music generation is free this week." and panel.has_menu_dot(), "✕ hides it; the server's notice takes the line, and the dot stays")
	panel.line_buttons().back().pressed.emit()
	await _frames(1)
	t._check(panel.line_kind() == "", "✕ on the notice dismisses it")
	panel.show_updated("1.1.0", true)
	names = panel.line_buttons().map(func(button: Button) -> String: return button.text)
	t._check(panel.line_text() == "Updated to 1.1.0. Restart to finish." and names == ["Restart now", "Later"], "after an update that changed scripts: Restart now or Later (%s)" % [names])
	t._check(panel.updated_line_seen(), "on screen, the Updated line counts as seen (the updater's dialog stays shut)")
	panel.visible = false
	t._check(not panel.updated_line_seen(), "hidden, it doesn't (the updater falls back to its dialog)")
	panel.drop_updated_line()
	panel.visible = true
	t._check(panel.line_kind() == "", "and drops the line, so it's said once")
	panel.show_updated("1.1.0", true)
	panel.line_buttons()[1].pressed.emit()
	t._check(panel.line_kind() == "" and panel.updated_line_seen(), "Later hides it, and counts as seen")
	panel.show_updated("1.1.0", true)
	var update_button: Button = panel.line_buttons()[0]
	t._check(PrimaryButton.is_primary(update_button), "Restart now is the accent button")
	var before := update_button.get_theme_stylebox("normal")
	PrimaryButton.apply(update_button)
	t._check(update_button.get_theme_stylebox("normal") == before, "styling it again with the same accent rebuilds nothing")
	await _free(dock)

	var strip := await _dock("newer", Vector2(1000, 220))
	panel = strip.panel
	var view: SearchView = panel.search_view()
	await _search(view, "jump")
	await _frames(2)
	var line: Control = panel.find_child("Line", true, false)
	var menu: Control = panel.find_child("DockMenu", true, false)
	t._check(panel.shape() == DockPanel.STRIP and panel.line_kind() == "update" and line.get_parent() == menu.get_parent(), "in the strip, the update line sits in the tab bar")
	t._check(panel.get_combined_minimum_size().y <= 220.0 + 0.5, "and adds no height: the dock still fits 220 px (needs %d)" % panel.get_combined_minimum_size().y)
	var results: ScrollContainer = view.find_child("Results", true, false)
	var box := results.get_global_rect()
	var fully := 0
	for row: ResultRow in view.rows():
		var rect := row.get_global_rect()
		if rect.position.y >= box.position.y - 0.5 and rect.end.y <= box.end.y + 0.5:
			fully += 1
	t._check(fully >= 6, "with the line showing, %d rows still show in full (6 wanted)" % fully)
	panel.size = Vector2(900, 700)
	panel._fit_layout()
	await _frames(3)
	t._check(panel.shape() == DockPanel.FULL and panel.get_combined_minimum_size().x < DockPanel.COMPACT_BELOW, "full needs less than the column's width limit, so the dock can always be dragged into a column (needs %d)" % panel.get_combined_minimum_size().x)
	panel.size = Vector2(280, 500)
	panel._fit_layout()
	panel.size = Vector2(280, 500)
	await _frames(3)
	t._check(panel.shape() == DockPanel.COLUMN and line.get_parent() == panel, "back in a column, the line is above the tabs again (%s, %s)" % [panel.shape(), panel.size])
	await _free(strip)

	var blocked := await _dock("blocked", Vector2(280, 500))
	panel = blocked.panel
	var gate: Control = panel.find_child("Blocked", true, false)
	t._check(gate.visible and not panel.search_view().visible and panel.line_kind() == "", "below min_supported: one message instead of the dock's body")
	t._check(gate.get_node("Update").text == "Update to 2.0.0" and panel.menu_labels()[0] == "Update to 2.0.0", "with Update to 2.0.0, also first in ⋯")
	await _free(blocked)

