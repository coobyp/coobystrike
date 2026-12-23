extends Node
## --update-only: what tools/server-loop.ps1 on 9100 runs, with no window. Downloads the game engine and the newest released
## pack into DIR/packs, prints "[launcher] PACK <path> <version>" and "[launcher] RUNTIME <path>", and quits (1 if there's none).
## Options: --data=DIR (its own downloads, else user://), --manifest=URL (tests).

const Store := preload("res://store.gd")

func _ready() -> void:
	var opts := {}
	for a in OS.get_cmdline_user_args():
		var kv := a.trim_prefix("--").split("=", true, 1)
		opts[kv[0]] = kv[1] if kv.size() > 1 else "1"
	var store := Store.new()
	store.root = str(opts.get("data", "user://")).replace("\\", "/").trim_suffix("/") if opts.has("data") else "user:/"
	add_child(store)
	var url: String = opts.get("manifest", Store.RELEASED)
	var m := await store.get_json(url)
	var rt: Dictionary = m.get("runtime", {})
	var exe := await store.runtime(rt)
	var pack := await store.pack({"v": str(m.get("version", "")), "size": m.get("size", 0), "sha256": m.get("sha256", ""),
		"urls": [m.get("pack", "")]}, "war", url) if exe != "" else ""
	if pack == "":
		print("[launcher] nothing to run: ", store.error)
		get_tree().quit(1)
		return
	store.prune([], 2)
	print("[launcher] PACK ", ProjectSettings.globalize_path(pack), " ", m["version"])
	print("[launcher] RUNTIME ", ProjectSettings.globalize_path(exe))
	get_tree().quit(0)
