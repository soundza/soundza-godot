@tool
extends RefCounted
## The plugin's own words for what the API says (docs/godot-plugin-ux.md,
## Words). The API's `error.message` is written for agents and other clients:
## it can hold raw seconds and URLs, so it is never shown to people. Every
## failure the person sees goes through `line()`, which maps the error code
## (and a guest_limit's `limit`, format C1) to one of the lines below.
##
## The details (code, HTTP status, the server's message) go to the Output
## panel only in debug mode: the editor started with --verbose, or
## SOUNDZA_DEBUG=1 in the environment. See `log_details()`.
##
## Also here: what a free account gets, for the footer and the sign-up pop-up.
## The numbers come from the config's `account` (the limits the API enforces),
## set by config.gd through `set_account()`; today's numbers are the fallback
## until a config arrives, or when it has none.

## What a free account gets a week, when the config doesn't say.
const ACCOUNT_FALLBACK := {"sounds_week": 500, "ai_sounds_week": 250, "music_loops_week": 15}

## The footer as a guest: one of these, then "Sign in" (plan §3.3). Short
## enough to fit whole in a 250 px dock.
## One link: what an account gets, and the way to get it.
const FOOTER_SOUNDS := "Sign in free: %d sounds a week"
const FOOTER_MAKE := "Sign in free: %d AI sounds a week"
const FOOTER_MUSIC := "Sign in free: %d music loops a week"

## The sign-up pop-up (plan §3.3), shown when a guest reaches what a guest gets.
const SIGN_UP_TITLE := "Sign up free to keep adding sounds"
const SIGN_UP_MAKE_TITLE := "Sign up free to keep making sounds"
const SIGN_UP_BODY := "A free account gets you %d sounds a week and %d AI sounds, for any game, commercial too."
## The same with making with AI switched off on the server: no AI in it.
const SIGN_UP_BODY_NO_AI := "A free account gets you %d sounds a week, for any game, commercial too."
const SIGN_UP_HAVE_ACCOUNT := "Already have an account?"
## After "<what>": "Jump Soft goes on JumpSound as soon as you're in."
const SIGN_UP_RESUME := "%s as soon as you're in."

const SOMETHING_WRONG := "Something went wrong. Try again."
const OFFLINE := "Can't reach soundza. Check your connection."
const SIGN_IN_NEEDED := "Sign in with a free account to keep going."

## The config's `account` block, or {} for the fallback.
static var _account := {}


## Takes the config's `account` block ({} or anything else: the fallback).
static func set_account(account: Variant) -> void:
	_account = account if account is Dictionary else {}


## The config's `guest_limits` block, for "You've used your 3 free sounds".
static var _guest_limits := {}


static func set_guest_limits(limits: Variant) -> void:
	_guest_limits = limits if limits is Dictionary else {}


## What a free account gets a week: "sounds_week", "ai_sounds_week" or
## "music_loops_week". A missing or odd value uses the fallback.
static func account_number(key: String) -> int:
	var value: Variant = _account.get(key)
	if (value is int or value is float) and value >= 0:
		return int(value)
	return int(ACCOUNT_FALLBACK[key])


## The sign-up pop-up's body, with today's numbers.
static func sign_up_body() -> String:
	if not making:
		return SIGN_UP_BODY_NO_AI % account_number("sounds_week")
	return SIGN_UP_BODY % [account_number("sounds_week"), account_number("ai_sounds_week")]


## Whether making sounds or music with AI is on (config.gd sets it from the
## features). Off until a config says so, so no AI copy shows without one.
static var making := false


static func set_making(on: bool) -> void:
	making = on


## The line for a failure. `code` is Response.error_code (or a plugin code such
## as "timed_out"); `data` the error body, for a guest_limit's `limit` and a
## rate limit's `retry_after`; `context` where it happened: "search", "import",
## "sound", "music", "variations", "sign_in" or "".
static func line(code: String, data: Variant = null, context := "") -> String:
	var wait := retry_after(data)
	match code:
		"offline":
			return OFFLINE
		"guest_limit":
			return sign_up_title(data)
		"key_required":
			if context == "music":
				return "Full tracks need a free account. Sign in and it will start."
			return "That needs a free account. Sign in and it will carry on."
		"missing_key", "invalid_key", "revoked_key":
			return SIGN_IN_NEEDED
		"rate_limited":
			match context:
				"search":
					return "Too many searches at once. Try again %s." % when_text(wait if wait > 0 else 60)
				"sound", "music", "variations":
					if wait > 0:
						return "You've reached your AI limit for now. You can make more %s." % when_text(wait)
					return "You've reached your AI limit for now. Try again later."
				"sign_in":
					return "Too many sign-in requests from this network. Try again in a few minutes."
				"import":
					if limit_name(data).ends_with("_per_week"):
						# A weekly limit isn't "at once": say it's the week's, when it
						# frees up, and where the usage is.
						return "You've reached this week's limit for adding sounds. You can add more %s. Your usage is at soundza.com/developers/keys." % when_text(wait if wait > 0 else 86400)
					if limit_name(data).ends_with("_per_hour"):
						return "You've added a lot of sounds this hour. You can add more %s." % when_text(wait if wait > 0 else 3600)
					return "Too many sounds added at once. Try again %s." % when_text(wait if wait > 0 else 60)
			return "Too many requests at once. Try again %s." % when_text(wait if wait > 0 else 60)
		"poll_limited":
			return "Too many checks from this computer. Try again in a minute."
		"generator_busy":
			return "The AI is busy. Try again %s." % when_text(wait if wait > 0 else 15)
		"generation_unavailable":
			return "Making %s with AI is off right now. You can still search." % ("music" if context == "music" else "sounds")
		"other_running", "generation_in_progress":
			return "Something else is still being made. Try again when it's done."
		"generation_failed":
			return "That didn't work. Try again, or reword the prompt."
		"vary_unavailable", "vary_off":
			return "Variations aren't available right now. You can still search and make sounds."
		"vary_too_long":
			return "That sound is too long to vary. Variations are for one-shots up to 10 seconds."
		"vary_ambience":
			return "Variations are for one-shots like footsteps and hits, not ambiences."
		"vary_unsupported":
			return "That sound can't be varied. Try another sound."
		"vary_gone":
			return "That sound isn't on soundza anymore."
		"vary_expired":
			return "That take has expired. Make a new one, then vary it."
		"vary_invalid":
			return "soundza couldn't read that request. Update the plugin, then try again."
		"timed_out":
			return "This is taking too long. Try again in a few minutes."
		"not_found":
			if context in ["sound", "music", "variations"]:
				return "That generation is gone. Start a new one."
			return "That sound isn't on soundza anymore."
		"write_failed":
			return "Couldn't save the file. Check that the audio folder isn't read-only."
		"preview_unavailable":
			return "The preview isn't available."
		"expired_token", "invalid_grant":
			return "The code expired. Press Try again to get a new one."
		"access_denied":
			if _mentions_key_cap(data):
				return "This account has too many keys. Remove one at soundza.com/developers/keys, then try again."
			return "Sign-in was denied in the browser. Press Try again."
	return SOMETHING_WRONG


## `line()` for a Client.Response, with the details logged (debug mode only).
static func for_response(response: Object, context := "") -> String:
	log_details(response, context)
	return line(String(response.get("error_code")), response.get("data"), context)


## The pop-up's heading for a guest_limit body (format C1): making with AI,
## or adding sounds.
static func sign_up_title(data: Variant) -> String:
	var used := used_text(data)
	if not used.is_empty():
		return "%s. %s" % [used, "Sign up free to keep making." if is_make_limit(data) else "Sign up free to keep adding."]
	if data is Dictionary and data.get("error") is Dictionary and String(data.error.get("code", "")) in ["missing_key", "key_required"]:
		return "Adding sounds needs a free account"
	return SIGN_UP_MAKE_TITLE if is_make_limit(data) else SIGN_UP_TITLE


## The view's line when an add needs an account: what happened, in a few
## words ("You've used your 3 free sounds."). The pop-up carries the offer.
static func short_account_line(data: Variant) -> String:
	var used := used_text(data)
	if not used.is_empty():
		return used + "."
	if data is Dictionary and data.get("error") is Dictionary and String(data.error.get("code", "")) in ["missing_key", "key_required"]:
		return "Adding sounds needs a free account."
	return SIGN_IN_NEEDED


## What happened, from a guest_limit's `limit` and the config's guest
## limits: "You've used your 3 free sounds". "" when either is unknown.
static func used_text(data: Variant) -> String:
	var limit: Variant = data.get("limit") if data is Dictionary else null
	if not limit is String:
		return ""
	var count: Variant = _guest_limits.get(limit)
	if not (count is int or count is float) or count < 1:
		return ""
	var n := int(count)
	match limit:
		"imports_per_install":
			return "You've used your %d free sound%s" % [n, "" if n == 1 else "s"]
		"makes_per_install":
			return "You've used your free AI sound" if n == 1 else "You've used your %d free AI sounds" % n
		"imports_per_address_per_day":
			return "You've added %d sounds today without an account" % n
		"makes_per_address_per_day":
			return "You've made %d AI sounds today without an account" % n
		"music_per_address_per_day":
			return "You've made today's free music loop" if n == 1 else "You've made %d music loops today" % n
	return ""


## Whether a guest_limit was for making with AI rather than adding sounds.
static func is_make_limit(data: Variant) -> bool:
	var limit: Variant = data.get("limit") if data is Dictionary else null
	return limit is String and (limit.begins_with("makes_") or limit.begins_with("music_"))


## The footer's guest line for where the person is: "sounds", "make" or "music".
static func footer_offer(context: String) -> String:
	match context:
		"make":
			return FOOTER_MAKE % account_number("ai_sounds_week")
		"music":
			return FOOTER_MUSIC % account_number("music_loops_week")
	return FOOTER_SOUNDS % account_number("sounds_week")


## The amber line near a weekly limit, signed in ("40 sounds left this week").
## `policy` is the response's X-RateLimit-Policy.
static func left_this_week(policy: String, remaining: int) -> String:
	var noun := "sound"
	if policy.begins_with("music"):
		noun = "music loop"
	elif policy.begins_with("generations"):
		noun = "AI sound"
	return "%d %s left this week" % [remaining, noun if remaining == 1 else noun + "s"]


## "in a minute", "in 3 hours", "tomorrow": a wait in human words, never raw seconds.
static func when_text(seconds: int) -> String:
	if seconds <= 90:
		return "in a minute"
	if seconds < 3600:
		return "in %d minutes" % roundi(seconds / 60.0)
	if seconds < 5400:
		return "in an hour"
	if seconds < 20 * 3600:
		return "in %d hours" % roundi(seconds / 3600.0)
	if seconds < 48 * 3600:
		return "tomorrow"
	return "in %d days" % roundi(seconds / 86400.0)


## The limit a 429 names ("account_downloads_per_week"), or "".
static func limit_name(data: Variant) -> String:
	if not data is Dictionary:
		return ""
	for source: Variant in [data, data.get("error")]:
		if source is Dictionary and source.get("limit") is String:
			return source.limit
	return ""


## Seconds to wait from an error body: `retry_after` at the top or in `error`
## (or `error.details`), or 0.
static func retry_after(data: Variant) -> int:
	if not data is Dictionary:
		return 0
	for source: Variant in [data, data.get("error"), (data.get("error") as Dictionary).get("details") if data.get("error") is Dictionary else null]:
		if source is Dictionary and (source.get("retry_after") is int or source.get("retry_after") is float):
			return int(source.retry_after)
	return 0


## Whether debug mode is on: details of each failure go to the Output panel.
static func debug() -> bool:
	return OS.is_stdout_verbose() or OS.get_environment("SOUNDZA_DEBUG") == "1"


## Prints a failure's details to the Output panel, in debug mode only.
static func log_details(response: Object, context := "") -> void:
	if response == null or not debug():
		return
	var code := String(response.get("error_code"))
	if code.is_empty() or code == "cancelled":
		return
	print("[soundza] %s failed: %s (HTTP %d) %s" % [context if not context.is_empty() else "request", code, int(response.get("status")), String(response.get("error_message"))])


static func _mentions_key_cap(data: Variant) -> bool:
	var description: Variant = data.get("error_description") if data is Dictionary else null
	return description is String and description.contains("active API keys")


## The blocked screen's line, the same in the dock and the Sounds tab.
static func blocked(installed: String, latest: String) -> String:
	if latest.is_empty():
		return "This version of soundza (%s) is out of date. Update to keep using it." % installed
	return "This version of soundza (%s) is out of date. Update to %s to keep using it." % [installed, latest]
