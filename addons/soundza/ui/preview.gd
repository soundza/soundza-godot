@tool
extends Node
## Plays sound previews in the editor, one at a time.
##
## The MP3 at a result's preview_files[0].link is fetched through the API
## client with no headers (format C4) and played from memory with
## AudioStreamMP3 on a player that lives in the editor UI, never in the scene
## being edited. Nothing is written to disk. Only one fetch runs at a time:
## stopping, or playing another, cancels it and frees its HTTP slot. The last
## 50 previews are kept in memory so playing one again is instant.

## `state` is "loading", "playing", "stopped", "unavailable" (the link answered
## with an error) or "error". Sent for the sound that changed; when one preview
## replaces another, the old one gets "stopped".
signal state_changed(sound_id: String, state: String)

const Client := preload("../api/client.gd")

const CACHE_SIZE := 50

var _client: Client
var _player: AudioStreamPlayer
## The sound loading or playing, or "".
var _current := ""
var _state := "stopped"
## Bumped on every play() and stop(), so a slow fetch that's been replaced
## doesn't start playing.
var _token := 0
## The fetch in flight, cancelled by stop() and by the next play().
var _job: Client.FetchJob
## What started the current preview (a search view), or null. The Sounds tab
## only stops previews it started when it's hidden (G10's dock keeps playing).
var _origin: WeakRef
## sound id -> AudioStreamMP3, oldest first.
var _cache := {}
## Where the last seek() went, in seconds (-1 before any): for the tests,
## since a headless editor's playback position doesn't move.
var last_seek := -1.0


func _init(client: Client) -> void:
	_client = client
	name = "SoundzaPreview"
	_player = AudioStreamPlayer.new()
	_player.name = "Player"
	_player.finished.connect(_on_finished)
	add_child(_player)


## The first preview link of a result, or "" when it has none (keyless
## results today, see docs/godot-plugin-workplan.md C1).
static func preview_link(sound: Dictionary) -> String:
	var files: Variant = sound.get("preview_files")
	if files is Array and not files.is_empty() and files[0] is Dictionary and files[0].get("link") is String:
		return files[0].link
	return ""


## A result's id, or "" when it has none (or a non-string one).
static func id_of(sound: Dictionary) -> String:
	var id: Variant = sound.get("id")
	return id if id is String else ""


## Stops whatever is playing and plays `sound`. Returns once it is playing,
## or failed. `origin`: the view that started it (see started_by()).
## A `sound` with "stream" (an AudioStream already in the project, such as
## what a node has now) plays that, with nothing fetched.
func play(sound: Dictionary, origin: Object = null) -> void:
	var id := id_of(sound)
	var link := preview_link(sound)
	var local: Variant = sound.get("stream")
	stop()
	_origin = weakref(origin) if origin != null else null
	if id.is_empty() or (link.is_empty() and not local is AudioStream):
		return
	_token += 1
	var token := _token
	_set_state(id, "loading")

	var stream: AudioStream = _once(local) if local is AudioStream else _cache.get(id)
	if stream == null:
		_job = Client.FetchJob.new()
		var response := await _client.fetch_bytes(link, _job)
		if token != _token:
			return
		_job = null
		if response.error_code == "cancelled":
			# The client closed: the plugin is being turned off.
			_set_state(id, "stopped")
			return
		stream = _to_stream(response.data) if response.ok else null
		if stream == null:
			_set_state(id, "unavailable" if response.ok or response.error_code == "preview_unavailable" else "error")
			return
		_remember(id, stream)

	# A seamless loop plays on repeat until stopped or replaced, so its join
	# can be heard; everything else plays once.
	_player.stream = _looped(stream) if sound.get("loop_seamless") == true and not local is AudioStream else stream
	_player.play()
	_set_state(id, "playing")


## The current preview's position and length in seconds (0 when nothing plays).
func position() -> float:
	return _player.get_playback_position() if _player.playing else 0.0


func length() -> float:
	return _player.stream.get_length() if _player.stream != null and _player.playing else 0.0


## Whether the playing preview can be sought: an MP3, OGG or WAV of known
## length. The rows' progress line hides when it can't.
func can_seek() -> bool:
	var stream := _player.stream
	return _player.playing and (stream is AudioStreamMP3 or stream is AudioStreamOggVorbis or stream is AudioStreamWAV) and stream.get_length() > 0.0


## Jumps the playing preview to `seconds`.
func seek(seconds: float) -> void:
	if can_seek():
		last_seek = clampf(seconds, 0.0, maxf(0.0, length() - 0.05))
		_player.seek(last_seek)


## Whether the preview playing now repeats (a seamless loop).
func is_looping() -> bool:
	var stream := _player.stream
	return _player.playing and stream != null and bool(stream.get("loop"))


## A copy of `stream` that repeats from its start: the cached one stays a
## play-once preview.
static func _looped(stream: AudioStream) -> AudioStream:
	if stream is AudioStreamMP3 or stream is AudioStreamOggVorbis:
		var copy := stream.duplicate()
		copy.set("loop", true)
		copy.set("loop_offset", 0.0)
		return copy
	return stream


func _exit_tree() -> void:
	stop()


func stop() -> void:
	_token += 1
	if _job != null and is_instance_valid(_client):
		_client.cancel(_job)
		_job = null
	_player.stop()
	if not _current.is_empty():
		_set_state(_current, "stopped")


## Plays `sound`, or stops it when it's the one playing or loading.
func toggle(sound: Dictionary, origin: Object = null) -> void:
	if id_of(sound) == _current and _state in ["loading", "playing"]:
		stop()
	else:
		await play(sound, origin)


## The view that started the current preview, or null when none was given
## or it's gone.
func started_by() -> Object:
	return _origin.get_ref() if _origin != null else null


func current_id() -> String:
	return _current


## The state of `sound_id`: "loading", "playing", "unavailable", "error", or "stopped".
func state_of(sound_id: String) -> String:
	return _state if sound_id == _current else "stopped"


## True while a preview is being fetched.
func is_fetching() -> bool:
	return _job != null


func is_playing() -> bool:
	return _player.playing


func player() -> AudioStreamPlayer:
	return _player


## A copy of a project stream that plays once: a looping file on a node
## would otherwise preview forever. The node's own stream is left as it is.
static func _once(stream: AudioStream) -> AudioStream:
	if stream is AudioStreamWAV and (stream as AudioStreamWAV).loop_mode != AudioStreamWAV.LOOP_DISABLED:
		var copy := stream.duplicate() as AudioStreamWAV
		copy.loop_mode = AudioStreamWAV.LOOP_DISABLED
		return copy
	if (stream is AudioStreamOggVorbis or stream is AudioStreamMP3) and bool(stream.get("loop")):
		var copy := stream.duplicate()
		copy.set("loop", false)
		return copy
	return stream


func _to_stream(bytes: Variant) -> AudioStreamMP3:
	if not (bytes is PackedByteArray) or bytes.is_empty():
		return null
	var stream := AudioStreamMP3.new()
	stream.data = bytes
	return stream if stream.get_length() > 0.0 else null


func _remember(id: String, stream: AudioStreamMP3) -> void:
	_cache[id] = stream
	while _cache.size() > CACHE_SIZE:
		_cache.erase(_cache.keys()[0])


func _on_finished() -> void:
	if not _current.is_empty():
		_set_state(_current, "stopped")


func _set_state(id: String, state: String) -> void:
	if id != _current and not _current.is_empty() and _state != "stopped":
		var previous := _current
		_state = "stopped"
		state_changed.emit(previous, "stopped")
	_current = id
	_state = state
	state_changed.emit(id, state)
