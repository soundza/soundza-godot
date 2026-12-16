@tool
extends RefCounted
## Opening links in the browser. OS.shell_open would also run a file:// path
## or a custom scheme, so every link that isn't a constant in the plugin (the
## server's links, a sound's page, a link read from the project) goes through
## open().

## Only https links go to the browser (plus http on this machine, for local
## servers).
static func is_safe_url(url: String) -> bool:
	var sep := url.find("://")
	if sep <= 0:
		return false
	var scheme := url.left(sep).to_lower()
	var rest := url.substr(sep + 3)
	var end := rest.length()
	for c in ["/", "?", "#"]:
		var at := rest.find(c)
		if at != -1 and at < end:
			end = at
	var authority := rest.left(end)
	# No userinfo ("soundza.com@evil.com") and nothing odd in the host part.
	for bad in ["@", "\\", " ", "\t"]:
		if authority.contains(bad):
			return false
	var host := authority
	if authority.begins_with("["):
		var close := authority.find("]")
		if close == -1:
			return false
		host = authority.left(close + 1)
	elif authority.contains(":"):
		host = authority.left(authority.find(":"))
	var port := authority.substr(host.length())
	if not port.is_empty() and not (port.begins_with(":") and port.substr(1).is_valid_int()):
		return false
	if host.is_empty():
		return false
	if scheme == "https":
		return true
	return scheme == "http" and host.to_lower() in ["localhost", "127.0.0.1", "[::1]"]


## Opens `url` in the browser when is_safe_url() allows it. Returns whether it
## did.
static func open(url: String) -> bool:
	if not is_safe_url(url):
		print_verbose("soundza: not opening a link that isn't https: %s" % url)
		return false
	OS.shell_open(url)
	return true
