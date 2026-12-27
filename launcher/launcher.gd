extends Control
## The launcher's screens, after boot/boot.gd made sure this is the newest one:
##   1. the Discord check: once connected it's remembered (the same user://discord.cfg the game reads, docs/DISCORD.md)
##   2. a name, only if this PC never had one and Discord didn't bring one
##   3. WAR on the left, WAR (STRIPPED) on the right, a version under each, a settings wheel in the middle. That's all of it.
## It starts the game with the match already chosen, waits minimized while you play, and comes back when you leave: the game's
## own main menu is never shown (hook.txt). See docs/LAUNCHER.md.
##
## Options (after "--"): --connect=ADDRESS or --play goes straight into War (the first launcher and old games use them),
## --shot=FILE saves a picture of --screen=menu|versions|settings|discord|name and quits, --versions=URL and --live=URL (tests),
## --discord-url=URL, --press-connect, --data=DIR, --auto=war|stripped[:VERSION] plays that by itself (tests), --game-args=... goes to the game,
## --presence sets the Discord status without a window too (tests).

const Store := preload("res://store.gd")
const Presence := preload("res://presence.gd")
const SETTINGS := "user://settings.cfg"
const DISCORD_CFG := "user://discord.cfg"
const DISCORD := "https://war.coobyp.com/discord"
const LATER := 12 * 3600       # after NOT NOW, like the game
const PORT := 27016            # bot matches: 27015 is the War server's, and it may run on this PC
const VOID := Color("0b0a12")
const PANEL := Color("13101e")
const BONE := Color("e8e2d0")
const CYAN := Color("2fe6d6")
const PINK := Color("ff3d81")
const GREEN := Color("4caf50")
const LILAC := Color("b8a9c9")
const AMBER := Color("f2b134")
const DIM := Color("7d7490")
const QUIPS := ["\"Step one, verify files.\"  - Jerry, tech support", "\"Ain't no refunds at Richie's.\"  - Jerry, founder",
	"\"I'm the landlord of the lights.\"  - Jerry", "\"Type chicken.\"  - Jerry", "\"I didn't touch nothing.\"  - Jerry, touching it",
	"\"Nobody forfeits on a Tuesday.\"  - house rule", "\"Don't focus on no girls, bro. Stay gaming.\"  - Jerry",
	"\"i dont THINK, i KNOW\"  - Evan, before asking how to crouch", "\"It was an experiment.\"  - Paul, on fire",
	"\"One, two, three... wait a minute.\"  - Coco, counting kills", "EGG-001 is still open. Evan is still a suspect.",
	"\"It's not an excuse, it's an explanation.\"  - Sandman", "\"There's nothing I can do.\"  - Penguin, every round"]

var big: Font = load("res://VT323-Regular.ttf")
var small: Font = load("res://ShareTechMono-Regular.ttf")
var store: Node
var presence: Node             # your Discord status
var _opts := {}
var _versions := {"war": [], "stripped": []}
var _server_here := -1        # 1 = this is the PC the servers run on; -1 = not looked yet
var _live := {}                # manifest.json: what the War server runs
var _runtime := {}
var _picked := {"war": 0, "stripped": 0}   # which entry of _versions each side plays, 0 = the newest
var _busy := false             # downloading or playing
var _closed := false
var _tex: ShaderMaterial
var _title: ShaderMaterial
var _seam := 0.5
var _over := ""                # the side the mouse or the focus is on
var _menu: Control
var _doors := {}               # "war" -> {button, name, line, version}
var _status: Label
var _bar: Control
var _bar_f := 0.0
var _bar_text := ""
var _gear: Control
var _panel: Control            # the open panel: versions, settings, discord, name
var _quip_t := 6.0
var _code := ""


func _ready() -> void:
	for a in OS.get_cmdline_user_args():
		var kv := a.trim_prefix("--").split("=", true, 1)
		_opts[kv[0]] = kv[1] if kv.size() > 1 else "1"
	DisplayServer.window_set_title("CoobyStrike")
	Engine.max_fps = 60
	store = Store.new()
	if _opts.has("data"):
		store.root = str(_opts["data"]).replace("\\", "/").trim_suffix("/")
	add_child(store)
	store.progress.connect(func(got: int, total: int) -> void:
		_bar_f = clampf(float(got) / total, 0.0, 1.0)
		_bar_text = "%d%%   %d / %d MB" % [int(_bar_f * 100), got / 1048576, total / 1048576])
	presence = Presence.new()
	if not _opts.has("shot") and (DisplayServer.get_name() != "headless" or _opts.has("presence")):
		add_child(presence)
	presence.say("Picking a match")
	theme = _theme()
	_build()
	_run.call_deferred()


func _run() -> void:
	_menu.hide()
	_say("reading the list of versions")
	var got: Array = [{}, {}, {}]
	var waiting := [3]
	for job: Array in [[0, func() -> Dictionary: return await store.versions(_opts.get("versions", Store.VERSIONS))],
			[1, func() -> Dictionary: return await store.get_json(_opts.get("live", Store.LIVE))],
			[2, func() -> Dictionary: return await store.get_json(_opts.get("released", Store.RELEASED))]]:
		(func() -> void:
			got[job[0]] = await (job[1] as Callable).call()
			waiting[0] -= 1).call()
	while waiting[0] > 0:
		await get_tree().process_frame
	_versions = got[0]
	_live = got[1] if not got[1].is_empty() else got[2]
	_runtime = got[2].get("runtime", {})
	_add_live()
	if _opts.has("shot"):
		await _shot()
		return
	if not _opts.has("auto"):
		await _discord_check()
		if _name() == "":
			await _ask_name()
	_show_menu()
	if _opts.has("auto"):
		var want: PackedStringArray = str(_opts["auto"]).split(":")
		for i in _versions[want[0]].size():
			if want.size() > 1 and _versions[want[0]][i]["v"] == want[1]:
				_picked[want[0]] = i
		_play(want[0])
	elif _opts.has("connect") or _opts.has("play"):
		_play("war")


## The War server may be on a version the list doesn't have yet (or the list didn't load): put it on top.
func _add_live() -> void:
	var v := str(_live.get("version", ""))
	if not Store.good_name(v):
		return
	var kinds := ["war", "stripped"] if _live.has("join_stripped") else ["war"]
	for kind: String in kinds:
		_put_live(kind, v)


func _put_live(kind: String, v: String) -> void:
	for i in _versions[kind].size():
		if _versions[kind][i]["v"] == v:
			if i > 0:
				_versions[kind].push_front(_versions[kind].pop_at(i))
			return
	_versions[kind].push_front({"v": v, "date": "", "size": _live.get("size", 0), "sha256": _live.get("sha256", ""),
		"notes": Array(str(_live.get("notes", "")).split("\n", false)).map(func(l: String) -> String: return l.trim_prefix("- ")),
		"urls": [str(_live["pack"]) if "://" in str(_live["pack"]) else Store.SITE + str(_live["pack"]),
			"https://github.com/coobyp/coobystrike/releases/download/v%s/game-%s.pck" % [v, v]]})


func _is_live(kind: String, e: Dictionary) -> bool:
	return e["v"] == str(_live.get("version", "")) and _join(kind) != ""


## Where that match is, "" if there is none: WAR (STRIPPED) has a server of its own next to War's on 9100
## (tools/war-host.sh writes both). 9100 itself can't get out and back in through the router, so there
## war.coobyp.com is this PC (its hosts file) and the match is right here.
func _join(kind: String) -> String:
	if kind == "war":
		return str(_live.get("join", ""))
	if _server_here < 0:
		_server_here = int(IP.resolve_hostname("war.coobyp.com", IP.TYPE_IPV4) == "127.0.0.1")
	if _server_here == 1 and _live.has("join_stripped_here"):
		return str(_live["join_stripped_here"])
	return str(_live.get("join_stripped", ""))


# ---------------------------------------------------------------- playing

func _play(kind: String) -> void:
	if _busy or _versions[kind].is_empty():
		if not _busy:
			_say("no versions of that here. check your internet and open me again")
		return
	_busy = true
	_refresh_doors()
	var again := false
	if _picked[kind] == 0:   # the server may have moved on since this window opened
		var now: Dictionary = await store.get_json(_opts.get("live", Store.LIVE), 5.0)
		if not now.is_empty():
			_live = now
			_add_live()
	var e: Dictionary = _versions[kind][_picked[kind]]
	var online := _is_live(kind, e)
	_say("getting the game engine, only this once")
	var exe: String = await store.runtime(_runtime)
	var pck := ""
	if exe != "":
		if not store.has_pack(kind, e):
			_say("downloading %s %s" % [_title_of(kind).to_lower(), e["v"]])
		pck = await store.pack(e, kind, _opts.get("versions", Store.VERSIONS))
		if pck == "" and online:   # a new version went up while we were at it: its files replace the old ones
			_live = await store.get_json(_opts.get("live", Store.LIVE))
			_add_live()
			if _versions[kind][0]["v"] != e["v"]:
				e = _versions[kind][0]
				online = _is_live(kind, e)
				_say("a newer one just came out. downloading %s" % e["v"])
				pck = await store.pack(e, kind, _opts.get("versions", Store.VERSIONS))
	_bar_text = ""
	if pck == "":
		_stop("couldn't get %s: %s" % [e["v"], store.error])
		if _opts.has("auto"):
			get_tree().quit(1)
		return
	store.touch(pck)
	store.prune([pck], 6)
	_say("starting %s" % e["v"])
	var args := _engine_args()
	args.append("--")
	if online:
		args.append("--connect=" + _join(kind))
	else:
		args.append_array(["--host", "--mode=war", "--bots-always", "--bind=127.0.0.1", "--port=%d" % _free_port()])
	if kind == "stripped":
		args.append("--stripped")
	args.append("--name=" + (_name() if _name() != "" else "player"))
	if _opts.has("game-args"):
		args.append_array(str(_opts["game-args"]).split(" ", false))
	var pid: int = await store.start(exe, pck, args)
	if pid == 0:
		_stop(store.error)
		return
	print("[launcher] playing ", kind, " ", e["v"], " online=", online, " pid ", pid)
	presence.say("%s %s" % [_title_of(kind), e["v"]], "In the shared match" if online else "Against bots", Time.get_unix_time_from_system())
	var began := Time.get_ticks_msec()
	await get_tree().create_timer(1.5).timeout
	_say("%s is running. i'll be here when you're done" % e["v"])
	_sleep(true)
	while OS.is_process_running(pid):
		await get_tree().create_timer(0.5).timeout
	presence.say("Picking a match")
	var said: Variant = store.said()
	print("[launcher] back after ", (Time.get_ticks_msec() - began) / 1000, " s, said: ", said)
	if _opts.has("auto"):
		get_tree().quit(0 if said != null or Time.get_ticks_msec() - began > 8000 else 1)
		return
	if said != null and online and str(said) != "":   # thrown out, not left: did the server get a new version?
		var before := str(e["v"])
		_live = await store.get_json(_opts.get("live", Store.LIVE))
		for i in 30:   # it restarts a moment before the new files are up
			if not str(said).begins_with("Version mismatch") or str(_live.get("version", before)) != before:
				break
			_say("the server just updated. waiting for the new version")
			await get_tree().create_timer(3.0).timeout
			_live = await store.get_json(_opts.get("live", Store.LIVE))
		_add_live()
		again = str(_live.get("version", before)) != before
	if again:
		_busy = false
		_play(kind)
		return
	_sleep(false)
	if said == null and Time.get_ticks_msec() - began < 8000:
		_stop("%s closed right away. try it again, or pick another version" % e["v"])
	else:
		_stop(str(said) if said != null else "")


func _stop(why: String) -> void:
	_busy = false
	_bar_text = ""
	_say(why)
	if why != "":
		_quip_t = 20.0
	_refresh_doors()


## While you play, the launcher sits in the taskbar and draws next to nothing.
func _sleep(on: bool) -> void:
	if DisplayServer.get_name() == "headless":
		return
	Engine.max_fps = 3 if on else 60
	RenderingServer.render_loop_enabled = not on
	DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_MINIMIZED if on else DisplayServer.WINDOW_MODE_WINDOWED)
	if not on:
		DisplayServer.window_move_to_foreground()


func _engine_args() -> PackedStringArray:
	return PackedStringArray(["--headless"]) if DisplayServer.get_name() == "headless" else PackedStringArray()


func _free_port() -> int:
	for port in range(PORT, PORT + 40):
		var probe := PacketPeerUDP.new()
		if probe.bind(port, "127.0.0.1") == OK:
			probe.close()
			return port
	return PORT


# ---------------------------------------------------------------- Discord and your name

func _discord_check() -> void:
	_say("discord")
	var url: String = _opts.get("discord-url", DISCORD)
	var token := str(_cfg(DISCORD_CFG, "discord", "token", ""))
	if token != "":
		var r := await _post(url + "/ticket", {"token": token, "server": ""}, 5.0)
		if r.get("http", 0) != 401:   # no answer is fine too: the game asks again itself
			_say("discord ... %s" % (("hi " + _discord_name()) if _discord_name() != "" else "connected"))
			return
		_save(DISCORD_CFG, "discord", {"token": "", "name": ""})
	var s := await _post(url + "/status", {}, 5.0)
	if not s.get("ready", false) or Time.get_unix_time_from_system() < float(_cfg(DISCORD_CFG, "discord", "later", 0.0)):
		return
	await _ask_discord(url)


func _ask_discord(url: String) -> void:
	var box := _open("discord", Vector2(760, 0))
	_head(box, "WHO'S PLAYING?")
	var text := _text(box, "Connect Discord and your Jerry tokens follow you to any PC.\nOnce, then never again here. It only shares your Discord name and ID.")
	var done := [false]
	var go := _wide(box, "CONNECT DISCORD", func() -> void: _connect_discord(url, text, done))
	_wide(box, "NOT NOW", func() -> void:
		_save(DISCORD_CFG, "discord", {"later": Time.get_unix_time_from_system() + LATER})
		done[0] = true)
	go.grab_focus.call_deferred()
	if _opts.has("press-connect"):   # tests
		go.pressed.emit()
	while not done[0]:
		await get_tree().process_frame
	_code = ""
	_close()


## Opens the sign-in page and waits for it. Pressing the button again opens a fresh one.
func _connect_discord(url: String, text: Label, done: Array) -> void:
	var code := Crypto.new().generate_random_bytes(16).hex_encode()
	_code = code
	text.text = "Finish in the browser page that just opened.\nIt should show this code:  %s" % code.left(4).to_upper()
	print("[launcher] sign-in page %s/link?c=%s" % [url, code])
	if DisplayServer.get_name() != "headless":
		OS.shell_open("%s/link?c=%s" % [url, code])
	var until := Time.get_ticks_msec() + 15 * 60 * 1000
	while _code == code and Time.get_ticks_msec() < until:
		await get_tree().create_timer(2.0).timeout
		if _code != code:
			return
		var r := await _post(url + "/poll", {"code": code}, 10.0)
		if r.has("token") and _code == code:
			var who := str(r.get("name", ""))
			_save(DISCORD_CFG, "discord", {"token": str(r["token"]), "name": who})
			if _name() == "" and _clean(who) != "":
				_save(SETTINGS, "player", {"name": _clean(who)})
			text.text = "Connected as %s." % who
			print("[launcher] connected as ", who)
			DisplayServer.window_move_to_foreground()
			await get_tree().create_timer(1.0).timeout
			done[0] = true
			return


func _ask_name() -> void:
	var box := _open("name", Vector2(620, 0))
	_head(box, "WHAT DO WE CALL YOU?")
	var edit := LineEdit.new()
	edit.max_length = 24
	edit.alignment = HORIZONTAL_ALIGNMENT_CENTER
	edit.add_theme_font_override("font", big)
	edit.add_theme_font_size_override("font_size", 36)
	box.add_child(edit)
	var done := [false]
	var ok := func(_t := "") -> void:
		if _clean(edit.text) != "":
			_save(SETTINGS, "player", {"name": _clean(edit.text)})
			done[0] = true
	edit.text_submitted.connect(ok)
	_wide(box, "THAT'S ME", ok)
	edit.grab_focus.call_deferred()
	while not done[0]:
		await get_tree().process_frame
	_close()


static func _clean(t: String) -> String:
	return RegEx.create_from_string("[\"\\\\%\\p{C}]").sub(t, "", true).strip_edges().left(24)


func _name() -> String:
	return _clean(str(_cfg(SETTINGS, "player", "name", "")))


func _discord_name() -> String:
	return str(_cfg(DISCORD_CFG, "discord", "name", ""))


func _post(url: String, data: Dictionary, seconds: float) -> Dictionary:
	var h := HTTPRequest.new()
	h.timeout = seconds
	h.body_size_limit = 4096
	add_child(h)
	var out := {}
	if h.request(url, ["Content-Type: application/json"], HTTPClient.METHOD_POST, JSON.stringify(data)) == OK:
		var r: Array = await h.request_completed
		var j := JSON.new()
		if r[0] == HTTPRequest.RESULT_SUCCESS and j.parse((r[3] as PackedByteArray).get_string_from_utf8()) == OK and j.data is Dictionary:
			out = j.data
		out["http"] = r[1]
	h.queue_free()
	return out


static func _cfg(path: String, section: String, key: String, fallback: Variant) -> Variant:
	var c := ConfigFile.new()
	c.load(path)
	return c.get_value(section, key, fallback)


static func _save(path: String, section: String, values: Dictionary) -> void:
	var c := ConfigFile.new()
	c.load(path)
	for k: String in values:
		c.set_value(section, k, values[k])
	c.save(path)


# ---------------------------------------------------------------- the main screen

func _build() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	var bg := ColorRect.new()
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_tex = ShaderMaterial.new()
	_tex.shader = load("res://screen.gdshader")
	_tex.set_shader_parameter("war", load("res://war.jpg"))
	_tex.set_shader_parameter("bare", load("res://stripped.jpg"))
	_tex.set_shader_parameter("shade", 0.55)
	bg.material = _tex
	add_child(bg)

	var word := SubViewport.new()   # the title as a texture, for the shader to break
	word.size = Vector2i(1000, 176)
	word.transparent_bg = true
	word.render_target_update_mode = SubViewport.UPDATE_ONCE
	add_child(word)
	var l := Label.new()
	l.text = "COOBYSTRIKE"
	l.size = Vector2(1000, 176)
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	l.add_theme_font_override("font", big)
	l.add_theme_font_size_override("font_size", 176)
	word.add_child(l)
	var t := ColorRect.new()
	t.position = Vector2(140, 14)
	t.size = Vector2(1000, 176)
	t.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_title = ShaderMaterial.new()
	_title.shader = load("res://title.gdshader")
	_title.set_shader_parameter("word", word.get_texture())
	t.material = _title
	add_child(t)

	_menu = Control.new()
	_menu.set_anchors_preset(Control.PRESET_FULL_RECT)
	_menu.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_menu)
	_door("war", 70)
	_door("stripped", 730)

	_gear = Control.new()
	_gear.position = Vector2(604, 552)
	_gear.size = Vector2(72, 72)
	_gear.focus_mode = Control.FOCUS_ALL
	_gear.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	_gear.draw.connect(_draw_gear)
	_gear.mouse_entered.connect(_gear.grab_focus)
	_gear.mouse_exited.connect(_gear.release_focus)
	_gear.gui_input.connect(func(ev: InputEvent) -> void:
		if (ev is InputEventMouseButton and ev.pressed and ev.button_index == MOUSE_BUTTON_LEFT) or ev.is_action_pressed("ui_accept"):
			_gear.accept_event()
			_settings())
	_menu.add_child(_gear)

	_status = Label.new()
	_status.position = Vector2(60, 676)
	_status.size = Vector2(1160, 28)
	_status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_status.add_theme_font_size_override("font_size", 18)
	_status.add_theme_color_override("font_color", LILAC)
	add_child(_status)
	_bar = Control.new()
	_bar.position = Vector2(290, 588)
	_bar.size = Vector2(700, 66)
	_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_bar.draw.connect(_draw_bar)
	add_child(_bar)


func _title_of(kind: String) -> String:
	return "WAR" if kind == "war" else "WAR (STRIPPED)"


func _door(kind: String, x: float) -> void:
	var box := Control.new()
	box.position = Vector2(x, 252)
	box.size = Vector2(480, 230)
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_menu.add_child(box)
	var b := Button.new()   # the whole word is the button
	b.flat = true
	b.size = Vector2(480, 150)
	b.text = "WAR" if kind == "war" else "WAR\nSTRIPPED"
	b.add_theme_font_override("font", big)
	b.add_theme_font_size_override("font_size", 150 if kind == "war" else 84)
	b.add_theme_constant_override("line_spacing", -22)
	b.add_theme_constant_override("outline_size", 14)
	b.add_theme_color_override("font_outline_color", Color(VOID, 0.85))
	for s in ["normal", "hover", "pressed", "focus", "hover_pressed", "disabled"]:
		b.add_theme_stylebox_override(s, StyleBoxEmpty.new())
	b.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	b.pressed.connect(func() -> void: _play(kind))
	b.mouse_entered.connect(func() -> void: b.grab_focus())
	b.focus_entered.connect(func() -> void: _lean(kind))
	b.mouse_exited.connect(func() -> void: b.release_focus())
	b.focus_exited.connect(func() -> void:
		if _over == kind:
			_lean(""))
	box.add_child(b)
	var line := Label.new()
	line.position = Vector2(0, 150)
	line.size = Vector2(480, 26)
	line.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	line.add_theme_font_size_override("font_size", 19)
	line.add_theme_constant_override("outline_size", 8)
	line.add_theme_color_override("font_outline_color", Color(VOID, 0.9))
	box.add_child(line)
	var v := Button.new()
	v.position = Vector2(110, 186)
	v.size = Vector2(260, 42)
	v.add_theme_font_override("font", big)
	v.add_theme_font_size_override("font_size", 27)
	v.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	v.tooltip_text = "Pick a version"
	v.pressed.connect(func() -> void: _pick(kind))
	v.mouse_entered.connect(func() -> void: _lean(kind))
	v.focus_entered.connect(func() -> void: _lean(kind))
	v.mouse_exited.connect(func() -> void: _lean(""))
	box.add_child(v)
	_doors[kind] = {"button": b, "line": line, "version": v}


func _refresh_doors() -> void:
	for kind: String in _doors:
		var d: Dictionary = _doors[kind]
		var list: Array = _versions[kind]
		for b: Button in [d["button"], d["version"]]:
			b.disabled = _busy or list.is_empty()
		if list.is_empty():
			d["version"].text = "NO VERSIONS"
			d["line"].text = ""
			continue
		var e: Dictionary = list[_picked[kind]]
		d["version"].text = "v%s   %s" % [e["v"], "CHANGE" if _picked[kind] > 0 else "NEWEST"]
		d["line"].text = "live: everybody's in this one" if _is_live(kind, e) else "just you and the bots"
		d["line"].add_theme_color_override("font_color", BONE if _is_live(kind, e) else LILAC)
		d["button"].add_theme_color_override("font_color", BONE)
		d["button"].add_theme_color_override("font_hover_color", Color.WHITE)
		d["button"].add_theme_color_override("font_focus_color", Color.WHITE)
		d["button"].add_theme_color_override("font_disabled_color", Color(BONE, 0.45))
	_gear.visible = not _busy


func _show_menu() -> void:
	_menu.show()
	_refresh_doors()
	_say("")
	_quip_t = 0.0
	create_tween().tween_method(func(f: float) -> void: _tex.set_shader_parameter("shade", f), 0.55, 0.0, 0.5)
	create_tween().tween_method(_jolt, 1.0, 0.0, 0.6)
	if not Input.get_connected_joypads().is_empty():
		_doors["war"]["button"].grab_focus.call_deferred()


func _jolt(f: float) -> void:
	_tex.set_shader_parameter("jolt", f)
	_title.set_shader_parameter("jolt", f)


func _lean(kind: String) -> void:
	if kind != "" and kind != _over:
		create_tween().tween_method(_jolt, 0.35, 0.0, 0.25)
	_over = kind


func _process(dt: float) -> void:
	var to := {"war": 0.62, "stripped": 0.38}.get(_over, 0.5) as float
	var k := 1.0 - exp(-dt * 7.0)
	_seam = lerpf(_seam, to, k)
	_tex.set_shader_parameter("seam", _seam)
	for side: Array in [["lit_war", "war"], ["lit_bare", "stripped"]]:
		var now: float = _tex.get_shader_parameter(side[0]) if _tex.get_shader_parameter(side[0]) != null else 0.5
		_tex.set_shader_parameter(side[0], lerpf(now, 1.0 if _over == side[1] else (0.25 if _over != "" else 0.62), k))
	_gear.queue_redraw()
	_bar.queue_redraw()
	if _menu.visible and not _busy:
		_quip_t -= dt
		if _quip_t <= 0.0:
			_quip_t = 9.0
			_status.text = QUIPS.pick_random()


func _say(line: String) -> void:
	if line != "":
		print("[launcher] ", line)
	_status.text = line


func _draw_bar() -> void:
	if _bar_text == "":
		return
	var cells := 40
	var w := _bar.size.x / cells
	for i in cells:
		var on := float(i) / cells < _bar_f
		_bar.draw_rect(Rect2(i * w + 1, 0, w - 3, 24), Color(PINK.lerp(CYAN, float(i) / cells), 1.0) if on else Color(LILAC, 0.16))
	_bar.draw_string(big, Vector2(0, 54), _bar_text, HORIZONTAL_ALIGNMENT_CENTER, _bar.size.x, 28, BONE)


## A settings wheel with one of Jerry's eyes in it. It watches the mouse.
func _draw_gear() -> void:
	var hot := _gear.has_focus()
	var c := _gear.size / 2.0
	var turn := Time.get_ticks_msec() / 1000.0 * (0.9 if hot else 0.12)
	var pts := PackedVector2Array()
	var teeth := 9
	for i in teeth:
		for p: Array in [[0.00, 25.0], [0.16, 25.5], [0.26, 33.0], [0.50, 34.0], [0.74, 33.0], [0.84, 25.5]]:
			pts.append(c + Vector2.from_angle(turn + (i + p[0]) * TAU / teeth) * p[1])
	_gear.draw_colored_polygon(pts, CYAN if hot else BONE)
	pts.append(pts[0])
	_gear.draw_polyline(pts, VOID, 2.0, true)
	_gear.draw_circle(c, 18.0, VOID, true, -1.0, true)
	_gear.draw_circle(c, 16.0, Color("f4efe2"), true, -1.0, true)
	var look := (_gear.get_local_mouse_position() - c)
	look = look.limit_length(260.0) / 260.0 * 7.0
	for i in 14:
		_gear.draw_line(c + look + Vector2.from_angle(i * TAU / 14) * 4.0, c + look + Vector2.from_angle(i * TAU / 14 + 0.25) * 8.6, Color("d62814"), 2.2, true)
	_gear.draw_circle(c + look, 4.8, VOID, true, -1.0, true)
	_gear.draw_circle(c + look + Vector2(-1.6, -1.8), 1.5, Color.WHITE, true, -1.0, true)
	if hot:
		_gear.draw_string_outline(big, Vector2(-64, 96), "SETTINGS", HORIZONTAL_ALIGNMENT_CENTER, 200, 28, 8, VOID)
		_gear.draw_string(big, Vector2(-64, 96), "SETTINGS", HORIZONTAL_ALIGNMENT_CENTER, 200, 28, CYAN)


# ---------------------------------------------------------------- panels

func _open(what: String, sz: Vector2) -> VBoxContainer:
	_close()
	_panel = Control.new()
	_panel.name = what
	_panel.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(_panel)
	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	center.offset_top = 176
	center.offset_bottom = -44
	_panel.add_child(center)
	var frame := PanelContainer.new()
	frame.custom_minimum_size = sz
	center.add_child(frame)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 14)
	frame.add_child(box)
	_menu.hide()
	_tex.set_shader_parameter("shade", 0.7)
	return box


func _close() -> void:
	if _panel:
		_panel.queue_free()
		_panel = null


func _back() -> void:
	_close()
	_show_menu()


func _unhandled_input(ev: InputEvent) -> void:
	if ev.is_action_pressed("ui_cancel") and _panel and str(_panel.name) in ["versions", "settings"]:
		_back()


func _head(box: Container, text: String) -> void:
	var l := Label.new()
	l.text = text
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	l.add_theme_font_override("font", big)
	l.add_theme_font_size_override("font_size", 46)
	box.add_child(l)


func _text(box: Container, text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	l.add_theme_font_size_override("font_size", 19)
	l.add_theme_color_override("font_color", LILAC)
	box.add_child(l)
	return l


func _wide(box: Container, text: String, action: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(380, 50)
	b.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	b.add_theme_font_override("font", big)
	b.add_theme_font_size_override("font_size", 30)
	b.pressed.connect(func() -> void: action.call())
	box.add_child(b)
	return b


## Every version of one game: the list on the left, what changed in it on the right.
func _pick(kind: String) -> void:
	var box := _open("versions", Vector2(1080, 460))
	var top := HBoxContainer.new()
	box.add_child(top)
	var name_l := Label.new()
	name_l.text = "%s: PICK A VERSION" % _title_of(kind)
	name_l.add_theme_font_override("font", big)
	name_l.add_theme_font_size_override("font_size", 36)
	name_l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top.add_child(name_l)
	var back := Button.new()
	back.text = "  BACK  "
	back.pressed.connect(_back)
	top.add_child(back)
	var cols := HBoxContainer.new()
	cols.add_theme_constant_override("separation", 22)
	cols.size_flags_vertical = Control.SIZE_EXPAND_FILL
	box.add_child(cols)
	var list := ItemList.new()
	list.custom_minimum_size = Vector2(440, 380)
	list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	list.add_theme_font_override("font", big)
	list.add_theme_font_size_override("font_size", 27)
	cols.add_child(list)
	var right := VBoxContainer.new()
	right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right.add_theme_constant_override("separation", 12)
	cols.add_child(right)
	var notes := RichTextLabel.new()
	notes.size_flags_vertical = Control.SIZE_EXPAND_FILL
	notes.bbcode_enabled = false
	right.add_child(notes)
	var play := _wide(right, "PLAY", func() -> void:
		_picked[kind] = list.get_selected_items()[0] if not list.get_selected_items().is_empty() else 0
		_back()
		_play(kind))
	play.custom_minimum_size.x = 560
	var entries: Array = _versions[kind]
	for i in entries.size():
		var e: Dictionary = entries[i]
		list.add_item(" %-10s %-13s %s" % ["v" + str(e["v"]), str(e.get("date", "")).trim_suffix(", 2026"),
			"LIVE" if _is_live(kind, e) else ("NEWEST" if i == 0 else ("on this PC" if store.has_pack(kind, e) else ""))])
		if i == 0:
			list.set_item_custom_fg_color(i, CYAN)
	var show := func(i: int) -> void:
		var e: Dictionary = entries[i]
		_picked[kind] = i
		notes.clear()
		notes.push_font(big, 34)
		notes.push_color(CYAN if i == 0 else PINK)
		notes.add_text("v%s" % e["v"])
		notes.pop()
		notes.pop()
		notes.push_color(LILAC)
		notes.add_text("   %s\n" % ("live: everybody's in this one" if _is_live(kind, e) else "just you and the bots" +
			("" if i == 0 else ". only the newest is online")))
		notes.pop()
		for n: Variant in e.get("notes", []):
			notes.add_text("\n- %s" % str(n))
		notes.scroll_to_line(0)
		play.text = "PLAY v%s%s" % [e["v"], "" if store.has_pack(kind, e) else "   (%d MB download)" % int(float(e.get("size", 0)) / 1048576.0)]
	list.item_selected.connect(show)
	list.item_activated.connect(func(_i: int) -> void: play.pressed.emit())
	if not entries.is_empty():
		list.select(_picked[kind])
		show.call(_picked[kind])
		list.ensure_current_is_visible()
		list.grab_focus.call_deferred()


## What people change before they ever get into a match. It's the game's own settings file, so every version reads it. Keys and
## the rest are in the game: Esc, Settings.
func _settings() -> void:
	var box := _open("settings", Vector2(900, 0))
	var top := HBoxContainer.new()
	box.add_child(top)
	var h := Label.new()
	h.text = "SETTINGS"
	h.add_theme_font_override("font", big)
	h.add_theme_font_size_override("font_size", 40)
	h.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top.add_child(h)
	var back := Button.new()
	back.text = "  BACK  "
	back.pressed.connect(_back)
	top.add_child(back)
	var grid := GridContainer.new()
	grid.columns = 4
	grid.add_theme_constant_override("h_separation", 18)
	grid.add_theme_constant_override("v_separation", 12)
	box.add_child(grid)

	var edit := LineEdit.new()
	edit.text = _name()
	edit.max_length = 24
	edit.text_changed.connect(func(t: String) -> void:
		if _clean(t) != "":
			_save(SETTINGS, "player", {"name": _clean(t)}))
	_row(grid, "Your name", edit)
	_choice(grid, "Screen", "video", "display_mode", ["Window", "Fullscreen (borderless)", "Fullscreen (exclusive)"], [0, 1, 2], 0)
	_slide(grid, "Mouse speed", "controls", "sensitivity", 0.3, 8.0, 0.05, 2.5, "%.2f")
	var sizes := [Vector2i(1280, 720), Vector2i(1366, 768), Vector2i(1600, 900), Vector2i(1920, 1080), Vector2i(2560, 1440), Vector2i(3840, 2160)]
	_choice(grid, "Window size", "video", "resolution", sizes.map(func(r: Vector2i) -> String: return "%d x %d" % [r.x, r.y]), sizes, Vector2i(1280, 720))
	_slide(grid, "Volume", "audio", "volume", 0.0, 1.0, 0.01, 0.8, "%d%%", 100.0)
	_choice(grid, "Graphics", "video", "graphics", ["Low (older PCs)", "High"], [0, 1], 1, func(v: int) -> void:
		_save(SETTINGS, "video", {"crt": 0 if v == 0 else 2, "dream_effects": 0 if v == 0 else 2}))
	_slide(grid, "Field of view", "video", "fov", 65.0, 100.0, 1.0, 82.0, "%d", 1.0, func() -> void:
		_save(SETTINGS, "video", {"fov_moved": true}))
	var caps := [0, 60, 120, 144, 165, 240, 300]
	_choice(grid, "Max frame rate", "video", "fps_cap", caps.map(func(c: int) -> String: return "No limit" if c == 0 else str(c)), caps, 0)

	_text(box, "Keys, crosshair, controller and the rest: press Esc in a match, then Settings.")
	var bottom := HBoxContainer.new()
	bottom.alignment = BoxContainer.ALIGNMENT_CENTER
	bottom.add_theme_constant_override("separation", 14)
	box.add_child(bottom)
	var signed := str(_cfg(DISCORD_CFG, "discord", "token", "")) != ""
	var d := Button.new()
	d.text = "  DISCONNECT DISCORD%s  " % (" (%s)" % _discord_name() if _discord_name() != "" else "") if signed else "  CONNECT DISCORD  "
	d.pressed.connect(func() -> void:
		if signed:
			_save(DISCORD_CFG, "discord", {"token": "", "name": ""})
			_settings()
			return
		var url: String = _opts.get("discord-url", DISCORD)
		if (await _post(url + "/status", {}, 5.0)).get("ready", false):
			await _ask_discord(url)
			_settings()
		else:
			d.text = "  DISCORD ISN'T SWITCHED ON YET  ")
	bottom.add_child(d)
	var clear := Button.new()
	clear.text = "  DELETE DOWNLOADED VERSIONS (%d MB)  " % store.megabytes()
	clear.disabled = store.megabytes() == 0
	clear.pressed.connect(func() -> void:
		store.prune([], 0)
		clear.text = "  GONE. THEY DOWNLOAD AGAIN WHEN YOU PLAY THEM  "
		clear.disabled = true)
	bottom.add_child(clear)
	back.grab_focus.call_deferred()


func _row(grid: Container, label: String, c: Control) -> void:
	var l := Label.new()
	l.text = label
	l.add_theme_font_size_override("font_size", 18)
	l.custom_minimum_size = Vector2(140, 40)
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	grid.add_child(l)
	c.custom_minimum_size = Vector2(265, 40)
	grid.add_child(c)


func _choice(grid: Container, label: String, section: String, key: String, names: Array, values: Array, fallback: Variant, also := Callable()) -> void:
	var o := OptionButton.new()
	for n: String in names:
		o.add_item(n)
	o.selected = maxi(0, values.find(_cfg(SETTINGS, section, key, fallback)))
	o.item_selected.connect(func(i: int) -> void:
		_save(SETTINGS, section, {key: values[i]})
		if also.is_valid():
			also.call(values[i]))
	_row(grid, label, o)


func _slide(grid: Container, label: String, section: String, key: String, lo: float, hi: float, step: float, fallback: float, fmt: String,
		times := 1.0, also := Callable()) -> void:
	var h := HBoxContainer.new()
	var s := HSlider.new()
	s.min_value = lo
	s.max_value = hi
	s.step = step
	s.value = float(_cfg(SETTINGS, section, key, fallback))
	s.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	s.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var n := Label.new()
	n.custom_minimum_size = Vector2(56, 0)
	n.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	n.text = fmt % (s.value * times)
	s.value_changed.connect(func(v: float) -> void:
		n.text = fmt % (v * times)
		_save(SETTINGS, section, {key: v})
		if also.is_valid():
			also.call())
	h.add_child(s)
	h.add_child(n)
	_row(grid, label, h)


# ---------------------------------------------------------------- look

func _theme() -> Theme:
	var t := Theme.new()
	t.default_font = small
	t.default_font_size = 18
	var box := func(fill: Color, line: Color, w := 1, pad := 10.0) -> StyleBoxFlat:
		var s := StyleBoxFlat.new()
		s.bg_color = fill
		s.border_color = line
		s.set_border_width_all(w)
		s.set_content_margin_all(pad)
		return s
	for type in ["Button", "OptionButton"]:
		t.set_stylebox("normal", type, box.call(Color(PANEL, 0.88), Color(LILAC, 0.35), 1, 6.0))
		t.set_stylebox("hover", type, box.call(Color(PINK, 0.30), PINK, 1, 6.0))
		t.set_stylebox("pressed", type, box.call(PINK, PINK, 1, 6.0))
		t.set_stylebox("disabled", type, box.call(Color(PANEL, 0.5), Color(DIM, 0.4), 1, 6.0))
		var f: StyleBoxFlat = box.call(Color(0, 0, 0, 0), CYAN, 2, 6.0)
		f.draw_center = false
		t.set_stylebox("focus", type, f)
		t.set_color("font_color", type, BONE)
		t.set_color("font_hover_color", type, Color.WHITE)
		t.set_color("font_focus_color", type, Color.WHITE)
		t.set_color("font_pressed_color", type, VOID)
		t.set_color("font_disabled_color", type, DIM)
	t.set_color("font_color", "Label", BONE)
	t.set_stylebox("panel", "PanelContainer", box.call(Color(VOID, 0.93), Color(PINK, 0.65), 2, 22.0))
	t.set_stylebox("panel", "ItemList", box.call(Color(PANEL, 0.9), Color(LILAC, 0.25), 1, 8.0))
	t.set_stylebox("focus", "ItemList", StyleBoxEmpty.new())
	t.set_stylebox("selected", "ItemList", box.call(Color(PINK, 0.45), PINK, 1, 4.0))
	t.set_stylebox("selected_focus", "ItemList", box.call(Color(PINK, 0.55), PINK, 1, 4.0))
	t.set_stylebox("hovered", "ItemList", box.call(Color(LILAC, 0.14), Color(0, 0, 0, 0), 0, 4.0))
	t.set_color("font_color", "ItemList", BONE)
	t.set_color("font_selected_color", "ItemList", Color.WHITE)
	t.set_constant("v_separation", "ItemList", 5)
	t.set_color("default_color", "RichTextLabel", BONE)
	t.set_font_size("normal_font_size", "RichTextLabel", 18)
	t.set_constant("line_separation", "RichTextLabel", 4)
	t.set_stylebox("normal", "LineEdit", box.call(PANEL, Color(CYAN, 0.5), 1, 8.0))
	t.set_stylebox("focus", "LineEdit", box.call(PANEL, CYAN, 2, 8.0))
	t.set_color("font_color", "LineEdit", BONE)
	t.set_stylebox("slider", "HSlider", box.call(Color(LILAC, 0.25), Color(0, 0, 0, 0), 0, 3.0))
	t.set_stylebox("grabber_area", "HSlider", box.call(CYAN, CYAN, 0, 3.0))
	t.set_stylebox("grabber_area_highlight", "HSlider", box.call(PINK, PINK, 0, 3.0))
	t.set_stylebox("panel", "PopupMenu", box.call(PANEL, CYAN, 1, 8.0))
	t.set_stylebox("hover", "PopupMenu", box.call(Color(PINK, 0.5), PINK, 0, 4.0))
	t.set_stylebox("panel", "TooltipPanel", box.call(PANEL, CYAN, 1, 6.0))
	return t


## --shot=FILE --screen=...: a picture of one screen, for looking at it without a person there.
func _shot() -> void:
	match str(_opts.get("screen", "menu")):
		"versions": _pick(_opts.get("side", "war"))
		"settings": _settings()
		"discord": _ask_discord("http://127.0.0.1:1")
		"name": _ask_name()
		"busy":
			_show_menu()
			_busy = true
			_refresh_doors()
			_bar_f = 0.63
			_bar_text = "63%   106 / 169 MB"
			_say("downloading war 0.2.14")
		_:
			_show_menu()
			if _opts.has("side"):
				if _opts["side"] == "gear":
					_gear.grab_focus()
				else:
					_doors[_opts["side"]]["button"].grab_focus()
	await get_tree().create_timer(float(_opts.get("after", "2.0"))).timeout
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png(_opts["shot"])
	get_tree().quit()
