extends Node
## Downloads: which versions there are, the game engine, and any version's pack. Everything is checked against its sha256 and
## kept in <root>/packs. Then start() puts one version in <root>/game, always the same path (the Windows firewall remembers
## the exe's path), and runs it.

signal progress(got: int, total: int)

const SITE := "https://war.coobyp.com/launcher/"
const LIVE := SITE + "manifest.json"          # the version the War server runs right now, and its address
const VERSIONS := SITE + "versions.json"      # every version (tools/launcher/versions.py)
const RELEASED := "https://github.com/coobyp/coobystrike/releases/latest/download/manifest.json"   # has the engine
const VERSIONS_BACKUP := "https://github.com/coobyp/coobystrike/releases/download/versions/versions.json"
const RETURN := "user://launcher_return.cfg"  # hook.txt writes it

var root := "user:/"
var error := ""
var _http: HTTPRequest
var _busy := 0   # size of what's downloading


func _ready() -> void:
	_http = HTTPRequest.new()
	_http.use_threads = true
	_http.download_chunk_size = 262144
	add_child(_http)
	DirAccess.make_dir_recursive_absolute(root + "/packs")
	DirAccess.make_dir_recursive_absolute(root + "/game")


func _process(_dt: float) -> void:
	if _busy > 0:
		progress.emit(_http.get_downloaded_bytes(), _busy)


func get_json(url: String, seconds := 10.0) -> Dictionary:
	var h := HTTPRequest.new()
	h.timeout = seconds
	add_child(h)
	var out := {}
	if h.request("%s?t=%d" % [url, int(Time.get_unix_time_from_system())]) == OK:
		var r: Array = await h.request_completed
		var j := JSON.new()
		if r[0] == HTTPRequest.RESULT_SUCCESS and r[1] == 200 and j.parse((r[3] as PackedByteArray).get_string_from_utf8()) == OK \
				and j.data is Dictionary:
			out = j.data
		else:
			print("[store] ", url, ": result ", r[0], " http ", r[1])
	h.queue_free()
	return out


## The list, from the site, else GitHub, else the last one we saw. Names never come from it unchecked: they go into file paths.
func versions(url := VERSIONS) -> Dictionary:
	var kept := root + "/packs/versions.json"
	var v := await get_json(url)
	if v.is_empty() and url == VERSIONS:
		v = await get_json(VERSIONS_BACKUP)
	if v.get("war") is Array and v.get("stripped") is Array:
		var f := FileAccess.open(kept, FileAccess.WRITE)
		if f:
			f.store_string(JSON.stringify(v))
	else:
		var j := JSON.new()
		v = j.data if j.parse(FileAccess.get_file_as_string(kept)) == OK and j.data is Dictionary else {}
	for kind in ["war", "stripped"]:
		v[kind] = (v.get(kind, []) as Array).filter(func(e: Variant) -> bool: return e is Dictionary and good_name(str(e.get("v", ""))))
	return v


static func good_name(v: String) -> bool:
	var re := RegEx.create_from_string("^\\d+\\.\\d+\\.\\d+([PS]\\w*)*$")
	return re.search(v) != null and v.length() < 24


func path_of(kind: String, e: Dictionary) -> String:
	return "%s/packs/%s-%s.pck" % [root, kind, e["v"]]


func has_pack(kind: String, e: Dictionary) -> bool:
	var p := path_of(kind, e)
	return FileAccess.file_exists(p) and FileAccess.get_size(p) == int(e.get("size", 0)) \
		and FileAccess.get_file_as_string(p + ".sha") == str(e.get("sha256", ""))


## Downloads a version if it isn't here yet. Returns its path, "" when that failed (error says why).
func pack(e: Dictionary, kind: String, base := VERSIONS) -> String:
	var p := path_of(kind, e)
	if not good_name(str(e.get("v", ""))):
		error = "that version has no name"
		return ""
	if has_pack(kind, e):
		return p
	for u: Variant in e.get("urls", []):
		if await _fetch(_full(str(u), base), e, p):
			return p
	return ""


## The game's exe without a game in it. One per Godot version. `info` can be {}: then whichever one is here.
func runtime(info: Dictionary) -> String:
	if info.is_empty():
		for f in DirAccess.get_files_at(root + "/packs"):
			if f.begins_with("CoobyStrike-") and f.ends_with(".exe"):
				return root + "/packs/" + f
		error = "can't reach the download"
		return ""
	var p := "%s/packs/CoobyStrike-%s.exe" % [root, str(info.get("engine", "x")).validate_filename()]
	if FileAccess.file_exists(p) and FileAccess.get_size(p) == int(info.get("size", 0)):
		return p
	return p if await _fetch(str(info.get("url", "")), info, p) else ""


func _full(url: String, base: String) -> String:
	return url if url.begins_with("https://") or url.begins_with("http://") else base.get_base_dir() + "/" + url


func _fetch(url: String, what: Dictionary, to: String) -> bool:
	var part := to + ".part"
	DirAccess.remove_absolute(part)
	_http.download_file = part
	_busy = int(what.get("size", 0))
	var r: Array = [_http.request(url), 0]
	if r[0] == OK:
		r = await finished(_http)
	_http.download_file = ""
	_busy = 0
	if r[0] != HTTPRequest.RESULT_SUCCESS or r[1] != 200:
		error = "no room on this PC" if r[0] == HTTPRequest.RESULT_DOWNLOAD_FILE_WRITE_ERROR else "the download broke off"
		print("[store] ", url, ": result ", r[0], " http ", r[1])
		DirAccess.remove_absolute(part)
		return false
	var want := str(what.get("sha256", "")).to_lower()
	if await _sha256(part) != want:
		error = "the download came out damaged"
		print("[store] wrong sha256: ", url)
		DirAccess.remove_absolute(part)
		return false
	DirAccess.remove_absolute(to)
	if DirAccess.rename_absolute(part, to) != OK:
		error = "windows won't let me save it"
		return false
	var f := FileAccess.open(to + ".sha", FileAccess.WRITE)
	if f:
		f.store_string(want)
	return true


## [result, HTTP status] once the download ends. One that gets nothing for 30 seconds has broken off: it used to
## sit there for ever.
static func finished(http: HTTPRequest) -> Array:
	var r := []
	var done := func(result: int, status: int, _headers: PackedStringArray, _body: PackedByteArray) -> void: r.append_array([result, status])
	http.request_completed.connect(done, CONNECT_ONE_SHOT)
	var got := -1
	var since := Time.get_ticks_msec()
	while r.is_empty():
		await http.get_tree().process_frame
		if http.get_downloaded_bytes() != got:
			got = http.get_downloaded_bytes()
			since = Time.get_ticks_msec()
		elif Time.get_ticks_msec() - since > 30000 and r.is_empty():
			http.request_completed.disconnect(done)
			http.cancel_request()
			return [HTTPRequest.RESULT_TIMEOUT, 0]
	return r


func _sha256(path: String) -> String:
	var t := Thread.new()
	t.start(func() -> String: return FileAccess.get_sha256(path))
	while t.is_alive():
		await get_tree().process_frame
	return t.wait_to_finish()


## Puts a version in place and starts it. Returns its process id, 0 when that failed.
func start(exe: String, pck: String, args: PackedStringArray) -> int:
	var dir := root + "/game"
	if not await _place(exe, dir + "/CoobyStrike.exe") or not await _place(pck, dir + "/CoobyStrike.pck"):
		error = "is CoobyStrike still open? close it and try again"
		return 0
	# Godot reads override.cfg next to an exe. That adds the hook to any version without touching it.
	var hook := dir + "/launcher_hook.gd"
	var f := FileAccess.open(hook, FileAccess.WRITE)
	f.store_string(FileAccess.get_file_as_string("res://hook.txt"))
	f.close()
	f = FileAccess.open(dir + "/override.cfg", FileAccess.WRITE)
	f.store_string("[autoload]\n\nLauncherHook=\"*%s\"\n" % (hook if root == "user:/" else ProjectSettings.globalize_path(hook)))
	f.close()
	DirAccess.remove_absolute(RETURN)
	if OS.get_name() != "Windows":
		FileAccess.set_unix_permissions(dir + "/CoobyStrike.exe", 0x1ED)
	var pid := OS.create_process(ProjectSettings.globalize_path(dir + "/CoobyStrike.exe"), args)
	if pid <= 0:
		error = "windows wouldn't start it"
	return maxi(pid, 0)


## What the game wanted to say when it came back here, or null if it was just closed.
func said() -> Variant:
	var cfg := ConfigFile.new()
	if cfg.load(RETURN) != OK:
		return null
	DirAccess.remove_absolute(RETURN)
	return str(cfg.get_value("return", "said", ""))


## Copies src to dst unless it's there already. Tries for a while: the last game may still be closing.
func _place(src: String, dst: String) -> bool:
	var mark := src.get_file() + " " + FileAccess.get_file_as_string(src + ".sha")
	if FileAccess.file_exists(dst) and FileAccess.get_size(dst) == FileAccess.get_size(src) and FileAccess.get_file_as_string(dst + ".from") == mark:
		return true
	for i in 20:
		if DirAccess.copy_absolute(src, dst) == OK and FileAccess.get_size(dst) == FileAccess.get_size(src):
			var f := FileAccess.open(dst + ".from", FileAccess.WRITE)
			f.store_string(mark)
			return true
		await get_tree().create_timer(0.5).timeout
	return false


## Keeps the `count` packs used last, plus the ones named in `keep`. Every one can be downloaded again.
func prune(keep: Array, count: int) -> void:
	var files := []
	for f in DirAccess.get_files_at(root + "/packs"):
		var p := root + "/packs/" + f
		if f.ends_with(".part") or (f.begins_with("game-") and f.ends_with(".pck")):   # game-*: the first launcher's downloads
			DirAccess.remove_absolute(p)
		elif f.ends_with(".pck") and not p in keep:
			files.append([FileAccess.get_modified_time(p + ".sha"), p])
	files.sort()
	files.reverse()
	for i in range(count, files.size()):
		DirAccess.remove_absolute(files[i][1])
		DirAccess.remove_absolute(files[i][1] + ".sha")


func touch(path: String) -> void:   # used just now, so prune() keeps it longest
	var sha := FileAccess.get_file_as_string(path + ".sha")
	var f := FileAccess.open(path + ".sha", FileAccess.WRITE)
	if f:
		f.store_string(sha)


func megabytes() -> int:
	var n := 0
	for f in DirAccess.get_files_at(root + "/packs"):
		if f.ends_with(".pck"):
			n += FileAccess.get_size(root + "/packs/" + f)
	return int(n / 1048576.0)
