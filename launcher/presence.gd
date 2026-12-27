extends Node
## Tells the Discord app on this PC what you're playing, so your status says CoobyStrike with its icon. Lives in the launcher
## because it's open the whole time and then every version of the game shows up, old ones too. See docs/LAUNCHER.md.
## It talks to Discord over the named pipe Discord opens for games. No sign-in and nothing secret: only the public ID of
## the CoobyStrike app. Discord takes the status down by itself when the launcher closes. No Discord: it quietly looks again.

const APP := "1586529117111582903"
## discord/icon.png in this folder, from the public copy of the launcher (tools/launcher/to-public.sh). Discord wants a URL.
const ICON := "https://raw.githubusercontent.com/coobyp/coobystrike/main/launcher/discord/icon.png"
## Godot looks for pipes in \\.\pipe\LOCAL\ and Discord's isn't in there, hence the way back up.
const PIPE := "pipe://..\\discord-ipc-0"
const AGAIN := 15.0   # seconds between looking for Discord, and between checks that it's still there
enum { HANDSHAKE, FRAME, CLOSE, PING, PONG }

var _pipe: FileAccess
var _ready_to_show := false   # Discord answered the handshake
var _want := {}
var _sent := {}


func _ready() -> void:
	if OS.get_name() != "Windows":
		return
	var look := Timer.new()
	look.wait_time = 1.0
	look.timeout.connect(_listen)
	add_child(look)
	look.start()
	var knock := Timer.new()
	knock.wait_time = AGAIN
	knock.timeout.connect(_knock)
	add_child(knock)
	knock.start()
	_knock()


## What your status says under CoobyStrike. since = when it began (unix seconds), Discord counts up from there.
func say(details: String, state := "", since := 0.0) -> void:
	_want = {"details": details, "assets": {"large_image": ICON, "large_text": "CoobyStrike"}}
	if state != "":
		_want["state"] = state
	if since > 0.0:
		_want["timestamps"] = {"start": int(since * 1000)}
	_show()


func _knock() -> void:
	if _pipe:
		_send(PING, {})
		return
	_pipe = FileAccess.open(PIPE, FileAccess.READ_WRITE)
	# without Discord, Godot makes a pipe of that name itself. Nobody is on the other end, so this fails and it's closed again
	_send(HANDSHAKE, {"v": 1, "client_id": APP})


func _show() -> void:
	if not _ready_to_show or _want.is_empty() or _want == _sent:
		return
	_sent = _want
	_send(FRAME, {"cmd": "SET_ACTIVITY", "nonce": str(Time.get_ticks_usec()), "args": {"pid": OS.get_process_id(), "activity": _want}})


func _send(op: int, data: Dictionary) -> void:
	if _pipe == null:
		return
	var body := JSON.stringify(data).to_utf8_buffer()
	var out := PackedByteArray()
	out.resize(8)
	out.encode_u32(0, op)
	out.encode_u32(4, body.size())
	out.append_array(body)
	if not _pipe.store_buffer(out):
		_drop()


func _drop() -> void:
	_pipe = null
	_ready_to_show = false
	_sent = {}


func _listen() -> void:
	while _pipe and _pipe.get_length() >= 8:   # a read waits for data, so only what's there
		var head := _pipe.get_buffer(8)
		var text := _pipe.get_buffer(head.decode_u32(4)).get_string_from_utf8()
		match head.decode_u32(0):
			CLOSE:
				print("[launcher] Discord hung up: ", text)
				_drop()
			PING:
				_send(PONG, {})
			FRAME:
				var got: Variant = JSON.parse_string(text)
				if not got is Dictionary:
					continue
				if got.get("evt") == "READY":
					_ready_to_show = true
					_show()
				elif got.get("evt") == "ERROR":
					print("[launcher] Discord said no: ", got.get("data"))
				elif got.get("cmd") == "SET_ACTIVITY" and got.get("data") is Dictionary:
					print("[launcher] on Discord: ", got["data"].get("name"), " | ", got["data"].get("details"), " | ",
						got["data"].get("state", ""), " | ", got["data"].get("assets"))
