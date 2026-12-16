extends Node
## Headless CLI batch runner for RigMeshMerger.
##
## Usage:
##   godot --headless --path . res://addons/rig_mesh_merger/cli/rig_mesh_merge_runner.tscn --quit-after 600 -- [OPTIONS]
##
## Run with --help to print all supported options.

const USAGE_TEXT := """
Rig Mesh Merger CLI Runner

USAGE:
  godot --headless --path . res://addons/rig_mesh_merger/cli/rig_mesh_merge_runner.tscn --quit-after 600 -- [OPTIONS]

SINGLE-SCENE OPTIONS:
  --scene=<res://path/to/rig.tscn>   Target rigged character scene to merge
  --out-dir=<res://path/to/merged>   Output folder for <name>_mesh.res & <name>_skin.res (default: <scene_dir>/merged)
  --name=<rig_name>                  Output filename stem (default: scene basename)
  --skeleton=<NodePath>              Explicit Skeleton3D path (auto-detected if omitted)
  --exclude=<PartA,PartB>            Comma-separated MeshInstance3D part names to skip
  --merged-node=<NodeName>           Name of the merged MeshInstance3D node (default: MergedBody)
  --apply-scene                      Update --scene in-place (hide source parts & attach MergedBody)
  --out-scene=<res://path/out.tscn>  Save a merged copy of the scene without modifying the original
  --no-optimize-skeleton             Keep Skeleton3D modifier_callback_mode_process unchanged

BATCH CONFIG OPTIONS:
  --config=<res://path/config.json>  Process all rigs declared in a JSON manifest
  --only=<rig_name>                  Filter --config to a single rig name

VERIFICATION & HELP:
  --verify                           Verify saved _mesh.res & _skin.res match source scene(s) (exit 1 if stale)
  --help, -h                         Print this usage message and exit 0
"""


func _ready() -> void:
	var code := _run(OS.get_cmdline_user_args())
	get_tree().quit(code)


func _run(user_args: PackedStringArray) -> int:
	var opts := {
		"help": false,
		"verify": false,
		"config": "",
		"only": "",
		"scene": "",
		"out_dir": "",
		"name": "",
		"skeleton": "",
		"exclude": [] as Array[String],
		"merged_node": RigMeshMerger.DEFAULT_MERGED_NODE_NAME,
		"apply_scene": false,
		"out_scene": "",
		"optimize_skeleton": true,
	}

	for arg in user_args:
		if arg == "--help" or arg == "-h":
			opts["help"] = true
		elif arg == "--verify":
			opts["verify"] = true
		elif arg == "--apply-scene":
			opts["apply_scene"] = true
		elif arg == "--no-optimize-skeleton":
			opts["optimize_skeleton"] = false
		elif arg.begins_with("--config="):
			opts["config"] = arg.trim_prefix("--config=")
		elif arg.begins_with("--only="):
			opts["only"] = arg.trim_prefix("--only=")
		elif arg.begins_with("--scene="):
			opts["scene"] = arg.trim_prefix("--scene=")
		elif arg.begins_with("--out-dir="):
			opts["out_dir"] = arg.trim_prefix("--out-dir=")
		elif arg.begins_with("--name="):
			opts["name"] = arg.trim_prefix("--name=")
		elif arg.begins_with("--skeleton="):
			opts["skeleton"] = arg.trim_prefix("--skeleton=")
		elif arg.begins_with("--exclude="):
			var raw := arg.trim_prefix("--exclude=")
			var exc: Array[String] = []
			for part_name in raw.split(",", false):
				var trimmed := part_name.strip_edges()
				if not trimmed.is_empty():
					exc.append(trimmed)
			opts["exclude"] = exc
		elif arg.begins_with("--merged-node="):
			opts["merged_node"] = arg.trim_prefix("--merged-node=")
		elif arg.begins_with("--out-scene="):
			opts["out_scene"] = arg.trim_prefix("--out-scene=")
		else:
			push_error("RigMeshMerger CLI: Unknown argument '%s'. Pass --help for usage." % arg)
			return 1

	if bool(opts["help"]):
		print(USAGE_TEXT.strip_edges())
		return 0

	var config_path := String(opts["config"]).strip_edges()
	var scene_path := String(opts["scene"]).strip_edges()
	if config_path.is_empty() and scene_path.is_empty():
		print(USAGE_TEXT.strip_edges())
		push_error("RigMeshMerger CLI: Provide either --scene=<path> or --config=<path>.")
		return 1

	if not config_path.is_empty():
		return _run_config_mode(config_path, String(opts["only"]), bool(opts["verify"]))
	return _run_single_scene_mode(opts)


func _run_config_mode(config_path: String, only_name: String, verify_only: bool) -> int:
	var loaded := RigMeshMerger.load_config(config_path)
	if not bool(loaded.get("ok", false)):
		push_error("RIG MERGE ERROR: %s" % loaded.get("message", ""))
		return 1

	var batch := RigMeshMerger.run_batch(loaded["config"], only_name, verify_only)
	var mode_tag := "RIG VERIFY" if verify_only else "RIG MERGE"
	for entry in batch.get("results", []):
		var tag := "OK" if bool(entry.get("ok", false)) else "FAIL"
		var rname := String(entry.get("rig_name", "?"))
		print("[%s] %s %s: %s" % [tag, mode_tag, rname, entry.get("message", "")])
		if not verify_only and bool(entry.get("ok", false)):
			print("  mesh: %s" % entry.get("mesh_path", ""))
			print("  skin: %s" % entry.get("skin_path", ""))
			var saved_scene := String(entry.get("saved_scene_path", ""))
			if not saved_scene.is_empty():
				print("  scene: %s" % saved_scene)

	print("%s DONE: %s" % [mode_tag, batch.get("message", "")])
	return 0 if bool(batch.get("ok", false)) else 1


func _run_single_scene_mode(opts: Dictionary) -> int:
	var scene_path := String(opts["scene"]).strip_edges()
	var rig_name := String(opts["name"]).strip_edges()
	if rig_name.is_empty():
		rig_name = scene_path.get_file().get_basename()
	var out_dir := String(opts["out_dir"]).strip_edges()
	if out_dir.is_empty():
		out_dir = scene_path.get_base_dir().path_join("merged")

	var merge_opts := {
		"name": rig_name,
		"output_dir": out_dir,
		"skeleton_path": NodePath(String(opts["skeleton"])),
		"exclude": opts["exclude"],
		"merged_node_name": String(opts["merged_node"]),
		"apply_scene": bool(opts["apply_scene"]),
		"output_scene_path": String(opts["out_scene"]),
		"optimize_skeleton_callback": bool(opts["optimize_skeleton"]),
	}

	if bool(opts["verify"]):
		var mesh_path := RigMeshMerger.default_mesh_path(out_dir, rig_name)
		var skin_path := RigMeshMerger.default_skin_path(out_dir, rig_name)
		var verify_res := RigMeshMerger.verify_sync(scene_path, mesh_path, skin_path, merge_opts)
		var tag := "OK" if bool(verify_res.get("ok", false)) else "FAIL"
		print("[%s] RIG VERIFY %s: %s" % [tag, rig_name, verify_res.get("message", "")])
		return 0 if bool(verify_res.get("ok", false)) else 1

	var res := RigMeshMerger.bake_scene(scene_path, merge_opts)
	var tag := "OK" if bool(res.get("ok", false)) else "FAIL"
	print("[%s] RIG MERGE %s: %s" % [tag, rig_name, res.get("message", "")])
	if bool(res.get("ok", false)):
		print("  mesh: %s" % res.get("mesh_path", ""))
		print("  skin: %s" % res.get("skin_path", ""))
		var saved_scene := String(res.get("saved_scene_path", ""))
		if not saved_scene.is_empty():
			print("  scene: %s" % saved_scene)
		return 0
	return 1
