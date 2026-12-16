@tool
extends VBoxContainer
## Interactive Editor Dock for inspecting Skeleton3D character rigs, selecting
## parts to include/exclude, previewing before/after draw-call savings, and
## running merge, sync-verify, restore, or CLI command export in one click.

const MODE_RESOURCES_ONLY := 0
const MODE_APPLY_IN_PLACE := 1
const MODE_SAVE_COPY := 2

var _scene_edit: LineEdit
var _skeleton_option: OptionButton
var _parts_box: VBoxContainer
var _parts_summary_label: Label
var _out_dir_edit: LineEdit
var _merged_node_edit: LineEdit
var _output_mode_option: OptionButton
var _optimize_skeleton_check: CheckBox

var _stats_nodes_label: Label
var _stats_surfaces_label: Label
var _stats_geom_label: Label
var _stats_groups_label: Label
var _status_label: Label

var _merge_btn: Button
var _verify_btn: Button
var _restore_btn: Button
var _copy_cli_btn: Button

var _scene_dialog: EditorFileDialog
var _dir_dialog: EditorFileDialog

var _skeleton_paths: Array[NodePath] = []
var _part_checks: Dictionary = {} # part_name -> CheckBox
var _last_inspection: Dictionary = {}


func _ready() -> void:
	custom_minimum_size = Vector2(280, 0)
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	_build_ui()


func focus_from_menu() -> void:
	if _scene_edit != null and _scene_edit.text.strip_edges().is_empty():
		_on_use_active_scene()


func on_editor_scene_changed(_scene_root: Node) -> void:
	# Keep the user's explicit selection intact; only auto-fill if empty.
	if _scene_edit != null and _scene_edit.text.strip_edges().is_empty():
		var edited := _get_edited_scene_root()
		if edited != null and not edited.scene_file_path.is_empty():
			var skeletons := RigMeshMerger.find_skeletons(edited)
			if not skeletons.is_empty():
				_set_target_scene(edited.scene_file_path)


func _build_ui() -> void:
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	add_child(scroll)

	var body := VBoxContainer.new()
	body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 8)
	scroll.add_child(body)

	# Header
	var title := Label.new()
	title.text = "Rig Mesh Merger"
	title.add_theme_font_size_override("font_size", 16)
	body.add_child(title)

	var subtitle := Label.new()
	subtitle.text = "Combine multi-part skinned meshes under a Skeleton3D into one ArrayMesh to cut draw calls."
	subtitle.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	subtitle.modulate = Color(0.78, 0.82, 0.88)
	body.add_child(subtitle)

	body.add_child(HSeparator.new())

	# 1. Target Scene
	body.add_child(_section_label("1. Target Rig Scene"))

	var scene_row := HBoxContainer.new()
	scene_row.add_theme_constant_override("separation", 4)
	body.add_child(scene_row)

	_scene_edit = LineEdit.new()
	_scene_edit.placeholder_text = "res://demo/rigged_dummy.tscn"
	_scene_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scene_edit.text_submitted.connect(func(_t: String) -> void: _inspect_current())
	scene_row.add_child(_scene_edit)

	var browse_scene_btn := Button.new()
	browse_scene_btn.text = "Browse..."
	browse_scene_btn.tooltip_text = "Pick a rigged .tscn or .scn file."
	browse_scene_btn.pressed.connect(_on_browse_scene)
	scene_row.add_child(browse_scene_btn)

	var scene_actions := HBoxContainer.new()
	scene_actions.add_theme_constant_override("separation", 6)
	body.add_child(scene_actions)

	var use_active_btn := Button.new()
	use_active_btn.text = "Use Active Scene"
	use_active_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	use_active_btn.tooltip_text = "Inspect the scene currently open in the 3D Editor."
	use_active_btn.pressed.connect(_on_use_active_scene)
	scene_actions.add_child(use_active_btn)

	var inspect_btn := Button.new()
	inspect_btn.text = "Inspect Rig"
	inspect_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	inspect_btn.tooltip_text = "Scan the target scene for Skeleton3D and skinned MeshInstance3D parts."
	inspect_btn.pressed.connect(_inspect_current)
	scene_actions.add_child(inspect_btn)

	body.add_child(HSeparator.new())

	# 2. Skeleton & Parts
	body.add_child(_section_label("2. Skeleton & Skinned Parts"))

	var skel_row := HBoxContainer.new()
	skel_row.add_theme_constant_override("separation", 6)
	body.add_child(skel_row)

	var skel_lbl := Label.new()
	skel_lbl.text = "Skeleton:"
	skel_row.add_child(skel_lbl)

	_skeleton_option = OptionButton.new()
	_skeleton_option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_skeleton_option.item_selected.connect(func(_idx: int) -> void: _inspect_selected_skeleton())
	skel_row.add_child(_skeleton_option)

	var parts_header := HBoxContainer.new()
	parts_header.add_theme_constant_override("separation", 4)
	body.add_child(parts_header)

	_parts_summary_label = Label.new()
	_parts_summary_label.text = "Parts to merge (uncheck to exclude):"
	_parts_summary_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parts_header.add_child(_parts_summary_label)

	var all_btn := Button.new()
	all_btn.text = "All"
	all_btn.pressed.connect(func() -> void: _set_all_parts_checked(true))
	parts_header.add_child(all_btn)

	var none_btn := Button.new()
	none_btn.text = "None"
	none_btn.pressed.connect(func() -> void: _set_all_parts_checked(false))
	parts_header.add_child(none_btn)

	var parts_panel := PanelContainer.new()
	parts_panel.custom_minimum_size = Vector2(0, 140)
	body.add_child(parts_panel)

	var parts_scroll := ScrollContainer.new()
	parts_scroll.custom_minimum_size = Vector2(0, 132)
	parts_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parts_panel.add_child(parts_scroll)

	_parts_box = VBoxContainer.new()
	_parts_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parts_scroll.add_child(_parts_box)

	var empty_hint := Label.new()
	empty_hint.text = "Click 'Use Active Scene' or pick a rigged .tscn to inspect its parts."
	empty_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	empty_hint.modulate = Color(0.65, 0.7, 0.76)
	_parts_box.add_child(empty_hint)

	body.add_child(HSeparator.new())

	# 3. Output & Scene Options
	body.add_child(_section_label("3. Output & Options"))

	var out_row := HBoxContainer.new()
	out_row.add_theme_constant_override("separation", 4)
	body.add_child(out_row)

	var out_lbl := Label.new()
	out_lbl.text = "Output Dir:"
	out_row.add_child(out_lbl)

	_out_dir_edit = LineEdit.new()
	_out_dir_edit.placeholder_text = "res://demo/merged"
	_out_dir_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	out_row.add_child(_out_dir_edit)

	var browse_dir_btn := Button.new()
	browse_dir_btn.text = "Browse..."
	browse_dir_btn.pressed.connect(_on_browse_dir)
	out_row.add_child(browse_dir_btn)

	var node_row := HBoxContainer.new()
	node_row.add_theme_constant_override("separation", 6)
	body.add_child(node_row)

	var node_lbl := Label.new()
	node_lbl.text = "Merged Node:"
	node_row.add_child(node_lbl)

	_merged_node_edit = LineEdit.new()
	_merged_node_edit.text = RigMeshMerger.DEFAULT_MERGED_NODE_NAME
	_merged_node_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	node_row.add_child(_merged_node_edit)

	var mode_row := HBoxContainer.new()
	mode_row.add_theme_constant_override("separation", 6)
	body.add_child(mode_row)

	var mode_lbl := Label.new()
	mode_lbl.text = "Scene Update:"
	mode_row.add_child(mode_lbl)

	_output_mode_option = OptionButton.new()
	_output_mode_option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_output_mode_option.add_item("Apply to Scene In-Place", MODE_APPLY_IN_PLACE)
	_output_mode_option.add_item("Save Copy (<name>_merged.tscn)", MODE_SAVE_COPY)
	_output_mode_option.add_item("Save .res Resources Only", MODE_RESOURCES_ONLY)
	_output_mode_option.select(0)
	mode_row.add_child(_output_mode_option)

	_optimize_skeleton_check = CheckBox.new()
	_optimize_skeleton_check.text = "Set Skeleton modifier callback to Manual (if unused)"
	_optimize_skeleton_check.button_pressed = true
	_optimize_skeleton_check.tooltip_text = (
		"Avoids per-frame SkeletonModifier3D idle ticks when the skeleton has no SkeletonModifier3D children. "
		+ "Animations and skinning continue to work normally."
	)
	body.add_child(_optimize_skeleton_check)

	body.add_child(HSeparator.new())

	# 4. Before / After Stats
	body.add_child(_section_label("4. Before / After Impact"))

	var stats_panel := PanelContainer.new()
	body.add_child(stats_panel)

	var stats_box := VBoxContainer.new()
	stats_box.add_theme_constant_override("separation", 4)
	stats_panel.add_child(stats_box)

	_stats_nodes_label = Label.new()
	_stats_nodes_label.text = "Mesh Nodes: —"
	stats_box.add_child(_stats_nodes_label)

	_stats_surfaces_label = Label.new()
	_stats_surfaces_label.text = "Surfaces / Draw Calls (per pass): —"
	stats_box.add_child(_stats_surfaces_label)

	_stats_geom_label = Label.new()
	_stats_geom_label.text = "Geometry: —"
	stats_box.add_child(_stats_geom_label)

	_stats_groups_label = Label.new()
	_stats_groups_label.text = ""
	_stats_groups_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_stats_groups_label.modulate = Color(0.75, 0.85, 0.95)
	stats_box.add_child(_stats_groups_label)

	# 5. Action Buttons
	_merge_btn = Button.new()
	_merge_btn.text = "Merge Rig Meshes"
	_merge_btn.custom_minimum_size = Vector2(0, 34)
	_merge_btn.disabled = true
	_merge_btn.pressed.connect(_on_merge_pressed)
	body.add_child(_merge_btn)

	var secondary_row := HBoxContainer.new()
	secondary_row.add_theme_constant_override("separation", 6)
	body.add_child(secondary_row)

	_verify_btn = Button.new()
	_verify_btn.text = "Verify Sync"
	_verify_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_verify_btn.disabled = true
	_verify_btn.tooltip_text = "Confirm saved _mesh.res and _skin.res still match the current rig scene."
	_verify_btn.pressed.connect(_on_verify_pressed)
	secondary_row.add_child(_verify_btn)

	_restore_btn = Button.new()
	_restore_btn.text = "Restore Source Parts"
	_restore_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_restore_btn.disabled = true
	_restore_btn.tooltip_text = "Re-enable visibility and skeleton binding on original parts and hide MergedBody."
	_restore_btn.pressed.connect(_on_restore_pressed)
	secondary_row.add_child(_restore_btn)

	_copy_cli_btn = Button.new()
	_copy_cli_btn.text = "Copy CLI Command"
	_copy_cli_btn.disabled = true
	_copy_cli_btn.tooltip_text = "Copy the headless CLI command matching these settings for CI or AI agents."
	_copy_cli_btn.pressed.connect(_on_copy_cli_pressed)
	body.add_child(_copy_cli_btn)

	# Status output
	_status_label = Label.new()
	_status_label.text = "Ready."
	_status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status_label.modulate = Color(0.8, 0.85, 0.9)
	body.add_child(_status_label)


func _section_label(text: String) -> Label:
	var lbl := Label.new()
	lbl.text = text
	lbl.add_theme_font_size_override("font_size", 13)
	lbl.modulate = Color(0.62, 0.84, 1.0)
	return lbl


func _get_edited_scene_root() -> Node:
	if Engine.is_editor_hint():
		return EditorInterface.get_edited_scene_root()
	return null


func _set_status(msg: String, kind: String = "info") -> void:
	if _status_label == null:
		return
	_status_label.text = msg
	match kind:
		"ok":
			_status_label.modulate = Color(0.45, 0.92, 0.58)
		"warn":
			_status_label.modulate = Color(0.98, 0.82, 0.36)
		"error":
			_status_label.modulate = Color(0.98, 0.45, 0.45)
		_:
			_status_label.modulate = Color(0.82, 0.86, 0.92)


func _set_target_scene(path: String) -> void:
	_scene_edit.text = path
	if _out_dir_edit.text.strip_edges().is_empty() and not path.is_empty():
		_out_dir_edit.text = path.get_base_dir().path_join("merged")
	_inspect_current()


func _on_use_active_scene() -> void:
	var edited := _get_edited_scene_root()
	if edited == null or edited.scene_file_path.is_empty():
		_set_status("Open and save a rigged character scene first, or click Browse...", "warn")
		return
	_out_dir_edit.text = edited.scene_file_path.get_base_dir().path_join("merged")
	_set_target_scene(edited.scene_file_path)


func _on_browse_scene() -> void:
	if not Engine.is_editor_hint():
		return
	if _scene_dialog == null:
		_scene_dialog = EditorFileDialog.new()
		_scene_dialog.file_mode = EditorFileDialog.FILE_MODE_OPEN_FILE
		_scene_dialog.access = EditorFileDialog.ACCESS_RESOURCES
		_scene_dialog.add_filter("*.tscn, *.scn ; Godot Scene")
		_scene_dialog.file_selected.connect(func(path: String) -> void:
			_out_dir_edit.text = path.get_base_dir().path_join("merged")
			_set_target_scene(path)
		)
		add_child(_scene_dialog)
	_scene_dialog.popup_centered_ratio(0.6)


func _on_browse_dir() -> void:
	if not Engine.is_editor_hint():
		return
	if _dir_dialog == null:
		_dir_dialog = EditorFileDialog.new()
		_dir_dialog.file_mode = EditorFileDialog.FILE_MODE_OPEN_DIR
		_dir_dialog.access = EditorFileDialog.ACCESS_RESOURCES
		_dir_dialog.dir_selected.connect(func(dir_path: String) -> void:
			_out_dir_edit.text = dir_path
		)
		add_child(_dir_dialog)
	_dir_dialog.popup_centered_ratio(0.6)


func _load_target_root() -> Dictionary:
	var scene_path := _scene_edit.text.strip_edges()
	if scene_path.is_empty():
		return {"ok": false, "message": "Select a target rig scene first."}
	var edited := _get_edited_scene_root()
	if edited != null and edited.scene_file_path == scene_path:
		return {"ok": true, "root": edited, "owned": false, "scene_path": scene_path}
	var packed := ResourceLoader.load(scene_path, "", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
	if packed == null:
		return {"ok": false, "message": "Could not load scene: %s" % scene_path}
	return {"ok": true, "root": packed.instantiate(), "owned": true, "scene_path": scene_path}


func _inspect_current() -> void:
	var loaded := _load_target_root()
	if not bool(loaded["ok"]):
		_clear_inspection(String(loaded["message"]))
		return

	var root: Node = loaded["root"]
	var skeletons := RigMeshMerger.find_skeletons(root)
	_skeleton_option.clear()
	_skeleton_paths.clear()

	if skeletons.is_empty():
		if bool(loaded["owned"]):
			root.free()
		_clear_inspection("No Skeleton3D node found in %s." % loaded["scene_path"])
		return

	for skel in skeletons:
		var rel_path := RigMeshMerger.get_relative_node_path(root, skel)
		_skeleton_paths.append(rel_path)
		_skeleton_option.add_item("%s (%d bones)" % [String(rel_path), skel.get_bone_count()])
	_skeleton_option.select(0)

	if bool(loaded["owned"]):
		root.free()
	_inspect_selected_skeleton()


func _inspect_selected_skeleton(preserve_exclusions: bool = false) -> void:
	var prior_excludes: Array[String] = _collect_excluded_names() if preserve_exclusions else ([] as Array[String])
	var loaded := _load_target_root()
	if not bool(loaded["ok"]):
		_clear_inspection(String(loaded["message"]))
		return

	var root: Node = loaded["root"]
	var opts := {
		"skeleton_path": _selected_skeleton_path(),
		"merged_node_name": _merged_node_name(),
		"exclude": prior_excludes,
	}
	var info := RigMeshMerger.inspect_rig(root, opts)
	if bool(loaded["owned"]):
		root.free()

	if not bool(info.get("ok", false)):
		_clear_inspection(String(info.get("message", "Inspection failed.")))
		return

	_last_inspection = info
	if not preserve_exclusions:
		_rebuild_parts_checklist(info)
	_update_stats_preview(info)
	_set_actions_enabled(true)

	var warnings: PackedStringArray = info.get("warnings", PackedStringArray())
	if not warnings.is_empty():
		_set_status("Inspected with warnings: %s" % "; ".join(warnings), "warn")
	else:
		_set_status(String(info.get("message", "Inspection complete.")), "ok")


func _rebuild_parts_checklist(info: Dictionary) -> void:
	for child in _parts_box.get_children():
		child.queue_free()
	_part_checks.clear()

	var parts: Array = info.get("parts", [])
	if parts.is_empty():
		var empty := Label.new()
		empty.text = "No MeshInstance3D children found under this Skeleton3D."
		empty.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_parts_box.add_child(empty)
		return

	for entry in parts:
		var part_name := String(entry["name"])
		var cb := CheckBox.new()
		var mats: PackedStringArray = entry["material_names"]
		var mat_label := ", ".join(mats) if not mats.is_empty() else "no material"
		var suffix := ""
		if not bool(entry["visible"]):
			suffix += " [hidden]"
		if not bool(entry["eligible"]) and not bool(entry["excluded"]):
			suffix += " [%s]" % entry["ineligible_reason"]
		cb.text = "%s (%d tris | %s)%s" % [part_name, int(entry["triangle_count"]), mat_label, suffix]
		cb.button_pressed = bool(entry["eligible"])
		cb.disabled = not bool(entry["eligible"]) and not bool(entry["excluded"])
		cb.toggled.connect(func(_pressed: bool) -> void: _inspect_selected_skeleton(true))
		_parts_box.add_child(cb)
		_part_checks[part_name] = cb


func _set_all_parts_checked(checked: bool) -> void:
	for part_name in _part_checks:
		var cb: CheckBox = _part_checks[part_name]
		if not cb.disabled:
			cb.set_pressed_no_signal(checked)
	_inspect_selected_skeleton(true)


func _collect_excluded_names() -> Array[String]:
	var excluded: Array[String] = []
	for part_name in _part_checks:
		var cb: CheckBox = _part_checks[part_name]
		if not cb.disabled and not cb.button_pressed:
			excluded.append(String(part_name))
	return excluded


func _update_stats_preview(info: Dictionary, completed_stats: Dictionary = {}) -> void:
	var before_nodes := int(completed_stats.get("before_mesh_nodes", info.get("before_mesh_nodes", 0)))
	var after_nodes := int(completed_stats.get("after_mesh_nodes", info.get("after_mesh_nodes", 0)))
	var before_surf := int(completed_stats.get("before_surfaces", info.get("before_surfaces", 0)))
	var after_surf := int(completed_stats.get("after_surfaces", info.get("predicted_surfaces", 0)))
	var verts := int(completed_stats.get("total_vertices", info.get("total_vertices", 0)))
	var tris := int(completed_stats.get("total_triangles", info.get("total_triangles", 0)))
	var bones := int(completed_stats.get("bone_binds", info.get("bone_count", 0)))

	var node_pct := (float(before_nodes - after_nodes) / float(before_nodes) * 100.0) if before_nodes > 0 else 0.0
	var surf_pct := (float(before_surf - after_surf) / float(before_surf) * 100.0) if before_surf > 0 else 0.0

	_stats_nodes_label.text = "Mesh Nodes: %d -> %d (-%.0f%%)" % [before_nodes, after_nodes, node_pct]
	_stats_surfaces_label.text = "Surfaces / Draw Calls (per pass): %d -> %d (-%.0f%%)" % [
		before_surf, after_surf, surf_pct
	]
	_stats_geom_label.text = "Geometry: %d verts | %d tris | %d bone binds" % [verts, tris, bones]

	if completed_stats.has("surface_groups"):
		var lines := PackedStringArray()
		for grp in completed_stats["surface_groups"]:
			var parts_list: PackedStringArray = grp["parts"]
			lines.append("Surface %d (%s): %d parts, %d tris" % [
				int(grp["surface_index"]), String(grp["material_name"]), parts_list.size(), int(grp["triangles"])
			])
		_stats_groups_label.text = "\n".join(lines)
	else:
		_stats_groups_label.text = "Predicted output: 1 MeshInstance3D with %d material surface(s)." % after_surf


func _clear_inspection(msg: String) -> void:
	_last_inspection = {}
	_stats_nodes_label.text = "Mesh Nodes: —"
	_stats_surfaces_label.text = "Surfaces / Draw Calls (per pass): —"
	_stats_geom_label.text = "Geometry: —"
	_stats_groups_label.text = ""
	_set_actions_enabled(false)
	_set_status(msg, "warn")


func _set_actions_enabled(enabled: bool) -> void:
	_merge_btn.disabled = not enabled
	_verify_btn.disabled = not enabled
	_restore_btn.disabled = not enabled
	_copy_cli_btn.disabled = not enabled


func _selected_skeleton_path() -> NodePath:
	var idx := _skeleton_option.selected
	if idx >= 0 and idx < _skeleton_paths.size():
		return _skeleton_paths[idx]
	return NodePath()


func _merged_node_name() -> String:
	var text := _merged_node_edit.text.strip_edges()
	return text if not text.is_empty() else RigMeshMerger.DEFAULT_MERGED_NODE_NAME


func _current_options() -> Dictionary:
	var scene_path := _scene_edit.text.strip_edges()
	var out_dir := _out_dir_edit.text.strip_edges()
	if out_dir.is_empty() and not scene_path.is_empty():
		out_dir = scene_path.get_base_dir().path_join("merged")
	var mode_id := _output_mode_option.get_selected_id()
	var opts := {
		"skeleton_path": _selected_skeleton_path(),
		"exclude": _collect_excluded_names(),
		"output_dir": out_dir,
		"merged_node_name": _merged_node_name(),
		"optimize_skeleton_callback": _optimize_skeleton_check.button_pressed,
		"apply_scene": mode_id == MODE_APPLY_IN_PLACE,
	}
	if mode_id == MODE_SAVE_COPY and not scene_path.is_empty():
		var base := scene_path.get_file().get_basename()
		opts["output_scene_path"] = scene_path.get_base_dir().path_join("%s_merged.tscn" % base)
	return opts


func _on_merge_pressed() -> void:
	var scene_path := _scene_edit.text.strip_edges()
	if scene_path.is_empty():
		_set_status("Select a target rig scene first.", "error")
		return

	var opts := _current_options()
	var mode_id := _output_mode_option.get_selected_id()
	var edited := _get_edited_scene_root()
	var is_open_in_editor := edited != null and edited.scene_file_path == scene_path

	# If applying in-place to the currently edited scene, save the .res files first
	# without overwriting the .tscn on disk, then mutate the live edited scene tree.
	var bake_opts := opts.duplicate()
	if mode_id == MODE_APPLY_IN_PLACE and is_open_in_editor:
		bake_opts["apply_scene"] = false

	var res := RigMeshMerger.bake_scene(scene_path, bake_opts)
	if not bool(res.get("ok", false)):
		_set_status("Merge failed: %s" % res.get("message", "Unknown error"), "error")
		return

	var status_extra := ""
	if mode_id == MODE_APPLY_IN_PLACE and is_open_in_editor:
		var live_merge := RigMeshMerger.merge_rig(edited, opts)
		if bool(live_merge.get("ok", false)):
			var loaded_mesh := ResourceLoader.load(String(res["mesh_path"]), "", ResourceLoader.CACHE_MODE_REPLACE) as ArrayMesh
			var loaded_skin := ResourceLoader.load(String(res["skin_path"]), "", ResourceLoader.CACHE_MODE_REPLACE) as Skin
			var apply_opts := opts.duplicate()
			apply_opts["mesh_override"] = loaded_mesh
			apply_opts["skin_override"] = loaded_skin
			apply_opts["owner"] = edited
			var apply_res := RigMeshMerger.apply_to_scene_root(edited, live_merge, apply_opts)
			if bool(apply_res.get("ok", false)):
				EditorInterface.mark_scene_as_unsaved()
				status_extra = "\nUpdated live scene (press Ctrl+S to save)."
	elif not String(res.get("saved_scene_path", "")).is_empty():
		status_extra = "\nSaved scene: %s" % res["saved_scene_path"]

	if Engine.is_editor_hint():
		EditorInterface.get_resource_filesystem().scan()

	_update_stats_preview(_last_inspection, res.get("stats", {}))
	_set_status(
		"%s\nMesh: %s\nSkin: %s%s" % [res["message"], res["mesh_path"], res["skin_path"], status_extra],
		"ok"
	)


func _on_verify_pressed() -> void:
	var scene_path := _scene_edit.text.strip_edges()
	var opts := _current_options()
	var rig_name := scene_path.get_file().get_basename()
	var out_dir := String(opts["output_dir"])
	var mesh_path := RigMeshMerger.default_mesh_path(out_dir, rig_name)
	var skin_path := RigMeshMerger.default_skin_path(out_dir, rig_name)

	var res := RigMeshMerger.verify_sync(scene_path, mesh_path, skin_path, opts)
	if bool(res.get("ok", false)):
		_set_status("SYNC OK: %s" % res["message"], "ok")
	else:
		_set_status("OUT OF SYNC: %s" % res["message"], "warn")


func _on_restore_pressed() -> void:
	var scene_path := _scene_edit.text.strip_edges()
	var opts := _current_options()
	var edited := _get_edited_scene_root()
	if edited != null and edited.scene_file_path == scene_path:
		var res := RigMeshMerger.unmerge_scene_root(edited, opts)
		if bool(res.get("ok", false)):
			EditorInterface.mark_scene_as_unsaved()
			_set_status("%s (press Ctrl+S to save)." % res["message"], "ok")
			_inspect_selected_skeleton(true)
		else:
			_set_status(String(res["message"]), "error")
		return

	var packed := ResourceLoader.load(scene_path, "", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
	if packed == null:
		_set_status("Could not load scene: %s" % scene_path, "error")
		return
	var root := packed.instantiate()
	var res := RigMeshMerger.unmerge_scene_root(root, opts)
	if not bool(res.get("ok", false)):
		root.free()
		_set_status(String(res["message"]), "error")
		return
	var out_packed := PackedScene.new()
	out_packed.pack(root)
	var err := RigMeshMerger._save_preserving_uid(out_packed, scene_path)
	root.free()
	if err != OK:
		_set_status("Failed to save restored scene (err=%d)." % err, "error")
		return
	if Engine.is_editor_hint():
		EditorInterface.get_resource_filesystem().scan()
	_set_status("%s Saved to %s." % [res["message"], scene_path], "ok")
	_inspect_selected_skeleton(true)


func _on_copy_cli_pressed() -> void:
	var scene_path := _scene_edit.text.strip_edges()
	var cmd := RigMeshMerger.build_cli_command(scene_path, _current_options())
	DisplayServer.clipboard_set(cmd)
	_set_status("Copied CLI command to clipboard:\n%s" % cmd, "ok")
