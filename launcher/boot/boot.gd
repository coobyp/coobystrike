extends Control
## First thing the exe runs: makes sure the launcher itself is the newest, then opens it (launcher.tscn).
##
## INFO_URL (made by the public repo's "launcher" workflow) names two things, each checked against its sha256:
##   - the launcher's pack, under 1 MB: everything but this folder. A newer one is downloaded, kept in user://launcher/ and
##     loaded over what the exe came with. That's how nearly every launcher change reaches people, in about a second.
##   - the exe, 100 MB: only when "exe" in version.json went up (this folder, project.godot or Godot itself changed). It is
##     downloaded next to the old one, swapped in and restarted.
## Offline it opens what it has. Nothing in here may use a file outside boot/, or a newer pack couldn't replace that file.
##
## Options (after "--"): --info=URL reads another INFO_URL (tests), --no-self-update skips all this, --update-only is the War
## server's way in (sync.gd): no window, no launcher.

const INFO_URL := "https://github.com/coobyp/coobystrike/releases/download/launcher/launcher.json"
const DIR := "user://launcher"
const VOID := Color("0b0a12")
const BONE := Color("e8e2d0")
const CYAN := Color("2fe6d6")
const PINK := Color("ff3d81")

var _opts := {}
var _http: HTTPRequest
var _log: Label
var _lines: Array[String] = []
var _total := 0   # size of what's downloading, 0 when nothing is


func _ready() -> void:
	for a in OS.get_cmdline_user_args():
		var kv := a.trim_prefix("--").split("=", true, 1)
		_opts[kv[0]] = kv[1] if kv.size() > 1 else "1"
	if _opts.has("update-only"):
		get_tree().change_scene_to_file.call_deferred("res://sync.tscn")
		return
	_build()
	_run.call_deferred()


func _run() -> void:
	DirAccess.make_dir_recursive_absolute(DIR)
	var old := OS.get_executable_path() + ".old"   # left by an exe swap
	if FileAccess.file_exists(old):
		DirAccess.remove_absolute(old)
	var mine: Dictionary = _json(FileAccess.get_file_as_string("res://version.json"))
	var have := int(mine.get("version", 0))
	var pack := ""
	var kept := _json(FileAccess.get_file_as_string(DIR + "/launcher.json"))
	if int(kept.get("version", 0)) > have and int(kept.get("exe", 0)) <= int(mine.get("exe", 0)) \
			and FileAccess.get_sha256(DIR + "/launcher.pck") == str(kept.get("sha256", "-")):
		have = int(kept["version"])
		pack = DIR + "/launcher.pck"
	if not _opts.has("no-self-update"):
		_say("checking for launcher updates")
		var info := await _info()
		var exe: Dictionary = info.get("exe", {})
		var pck: Dictionary = info.get("pck", {})
		if info.is_empty():
			_end("no answer. going with what's here")
		elif int(exe.get("version", 0)) > int(mine.get("exe", 0)) and OS.has_feature("template"):
			_end("new one found")
			if await _swap_exe(exe):
				return
		elif int(info.get("version", 0)) > have:
			_end("version %d found" % int(info["version"]))
			if await _fetch(pck, DIR + "/launcher.pck.new", "downloading the launcher"):
				_say("installing")
				DirAccess.remove_absolute(DIR + "/launcher.pck")
				if DirAccess.rename_absolute(DIR + "/launcher.pck.new", DIR + "/launcher.pck") == OK:
					var f := FileAccess.open(DIR + "/launcher.json", FileAccess.WRITE)
					f.store_string(JSON.stringify({"version": int(info["version"]), "exe": int(exe.get("version", 0)), "sha256": pck["sha256"]}))
					f.close()
					pack = DIR + "/launcher.pck"
					_end("done")
		else:
			_end("up to date")
	if pack != "" and not ProjectSettings.load_resource_pack(pack, true):
		_say("that update won't open. using the old one")
	await get_tree().create_timer(0.35).timeout
	get_tree().change_scene_to_file("res://launcher.tscn")


func _info() -> Dictionary:
	_http.timeout = 8.0
	var url: String = _opts.get("info", INFO_URL)
	if _http.request("%s?t=%d" % [url, int(Time.get_unix_time_from_system())]) != OK:
		return {}
	var r: Array = await _http.request_completed
	return _json((r[3] as PackedByteArray).get_string_from_utf8()) if r[1] == 200 else {}


static func _json(text: String) -> Dictionary:
	var j := JSON.new()
	return j.data if j.parse(text) == OK and j.data is Dictionary else {}


## Windows lets a running exe be renamed: ours becomes .old (deleted on the next start) and the new one takes its place.
func _swap_exe(info: Dictionary) -> bool:
	var exe := OS.get_executable_path()
	if not await _fetch(info, exe + ".new", "downloading the new launcher"):
		return false
	_say("installing")
	DirAccess.remove_absolute(exe + ".old")
	if DirAccess.rename_absolute(exe, exe + ".old") != OK:
		DirAccess.remove_absolute(exe + ".new")
		_end("windows won't let me. carrying on")
		return false
	if DirAccess.rename_absolute(exe + ".new", exe) != OK:
		DirAccess.rename_absolute(exe + ".old", exe)
		return false
	_end("done. back in a second")
	if OS.get_name() != "Windows":
		FileAccess.set_unix_permissions(exe, 0x1ED)
	OS.create_process(exe, PackedStringArray(["--"]) + OS.get_cmdline_user_args())
	get_tree().quit()
	return true


func _fetch(what: Dictionary, to: String, label: String) -> bool:
	_say(label)
	_total = int(what.get("size", 0))
	_http.timeout = 0.0
	_http.download_file = to
	var err := _http.request(str(what.get("url", "")))
	var r: Array = [err, 0]
	if err == OK:
		r = await _finished()
	_http.download_file = ""
	_total = 0
	if r[0] != HTTPRequest.RESULT_SUCCESS or r[1] != 200 or FileAccess.get_sha256(to) != str(what.get("sha256", "")).to_lower():
		print("[boot] download failed: ", what.get("url", ""), " result ", r[0], " http ", r[1])
		DirAccess.remove_absolute(to)
		_end("that didn't work. carrying on without it")
		return false
	_end("100%")
	return true


## [result, HTTP status] once the download ends. One that gets nothing for 30 seconds has broken off: it used to sit
## there for ever. (store.gd has the same: nothing in here may use a file outside boot/.)
func _finished() -> Array:
	var r := []
	var done := func(result: int, status: int, _headers: PackedStringArray, _body: PackedByteArray) -> void: r.append_array([result, status])
	_http.request_completed.connect(done, CONNECT_ONE_SHOT)
	var got := -1
	var since := Time.get_ticks_msec()
	while r.is_empty():
		await get_tree().process_frame
		if _http.get_downloaded_bytes() != got:
			got = _http.get_downloaded_bytes()
			since = Time.get_ticks_msec()
		elif Time.get_ticks_msec() - since > 30000 and r.is_empty():
			_http.request_completed.disconnect(done)
			_http.cancel_request()
			return [HTTPRequest.RESULT_TIMEOUT, 0]
	return r


# ---------------------------------------------------------------- the screen

func _process(_dt: float) -> void:
	if _log == null:
		return
	var tail := ""
	if _total > 0:
		var f := clampf(float(_http.get_downloaded_bytes()) / _total, 0.0, 1.0)
		tail = "  [%s%s]  %d%%" % ["#".repeat(int(f * 24)), "-".repeat(24 - int(f * 24)), int(f * 100)]
	elif Time.get_ticks_msec() % 800 < 400:
		tail = " _"
	_log.text = "\n".join(_lines) + tail


func _say(line: String) -> void:
	print("[boot] ", line)
	_lines.append("> " + line)


func _end(how: String) -> void:
	print("[boot]   ", how)
	_lines[-1] += " ... " + how


func _build() -> void:
	_http = HTTPRequest.new()
	_http.use_threads = true
	_http.download_chunk_size = 262144
	add_child(_http)
	var font: Font = load("res://boot/VT323-Regular.ttf")
	var bg := ColorRect.new()
	bg.color = VOID
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(bg)
	for layer: Array in [[PINK, -3.0], [CYAN, 3.0], [BONE, 0.0]]:
		var t := Label.new()
		t.text = "COOBYSTRIKE"
		t.position = Vector2(70.0 + layer[1], 60)
		t.add_theme_font_override("font", font)
		t.add_theme_font_size_override("font_size", 64)
		t.add_theme_color_override("font_color", layer[0])
		add_child(t)
	_log = Label.new()
	_log.position = Vector2(72, 150)
	_log.add_theme_font_override("font", font)
	_log.add_theme_font_size_override("font_size", 30)
	_log.add_theme_color_override("font_color", BONE)
	add_child(_log)
