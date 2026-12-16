extends Node3D
## Interactive side-by-side showcase comparing an unmerged 11-part rigged character
## against its RigMeshMerger output (1 MeshInstance3D, 3 material surfaces, -73% draw calls)
## while both animate in lockstep on identical Skeleton3D hierarchies.

@onready var original_rig: Node3D = $Stage/OriginalPedestal/OriginalRig
@onready var merged_rig: Node3D = $Stage/MergedPedestal/MergedRig
@onready var original_pedestal: Node3D = $Stage/OriginalPedestal
@onready var merged_pedestal: Node3D = $Stage/MergedPedestal
@onready var original_label_3d: Label3D = $Stage/OriginalPedestal/OriginalLabel3D
@onready var merged_label_3d: Label3D = $Stage/MergedPedestal/MergedLabel3D
@onready var camera: Camera3D = $Camera3D

var _view_mode: String = "both" # "both" | "original" | "merged"
var _paused: bool = false
var _slow_mo: bool = false
var _screenshot_path: String = ""
var _screenshot_anim_time: float = -1.0
var _screenshot_frames_left: int = -1

var _btn_both: Button
var _btn_orig: Button
var _btn_merged: Button
var _btn_pause: Button
var _btn_slow: Button

var _orig_stats_label: Label
var _merged_stats_label: Label
var _live_stats_label: Label


func _ready() -> void:
	_parse_user_args()
	_sync_animations(0.45 if _screenshot_anim_time < 0.0 else _screenshot_anim_time)
	_build_hud()
	_refresh_rig_cards()
	_apply_view_mode("both")

	if not _screenshot_path.is_empty():
		_paused = true
		_set_anim_speed(0.0)
		_sync_animations(_screenshot_anim_time if _screenshot_anim_time >= 0.0 else 0.45)
		_screenshot_frames_left = 8


func _process(_delta: float) -> void:
	_update_live_frame_stats()
	if _screenshot_frames_left > 0:
		_screenshot_frames_left -= 1
		if _screenshot_frames_left == 0:
			_capture_screenshot_and_quit()


func _parse_user_args() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--screenshot="):
			_screenshot_path = arg.trim_prefix("--screenshot=")
		elif arg.begins_with("--anim-time="):
			_screenshot_anim_time = float(arg.trim_prefix("--anim-time="))


func _sync_animations(seek_sec: float) -> void:
	for rig in [original_rig, merged_rig]:
		var ap := rig.get_node_or_null("AnimationPlayer") as AnimationPlayer
		if ap != null and ap.has_animation("wave_and_march"):
			ap.play("wave_and_march")
			ap.seek(seek_sec, true)


func _set_anim_speed(speed: float) -> void:
	for rig in [original_rig, merged_rig]:
		var ap := rig.get_node_or_null("AnimationPlayer") as AnimationPlayer
		if ap != null:
			ap.speed_scale = speed


func _apply_view_mode(mode: String) -> void:
	_view_mode = mode
	var show_orig := (mode == "both" or mode == "original")
	var show_merged := (mode == "both" or mode == "merged")
	original_pedestal.visible = show_orig
	merged_pedestal.visible = show_merged

	if _btn_both != null:
		_btn_both.button_pressed = (mode == "both")
		_btn_orig.button_pressed = (mode == "original")
		_btn_merged.button_pressed = (mode == "merged")


func _count_active_rig_stats(rig: Node) -> Dictionary:
	var skel := RigMeshMerger.resolve_skeleton(rig)
	if skel == null:
		return {"nodes": 0, "surfaces": 0, "verts": 0, "tris": 0, "callback": "Unknown", "bones": 0}
	var active_nodes := 0
	var active_surfaces := 0
	var total_verts := 0
	var total_tris := 0
	for child in skel.get_children():
		var mi := child as MeshInstance3D
		if mi == null or not mi.visible or mi.mesh == null:
			continue
		active_nodes += 1
		var arr_mesh := mi.mesh as ArrayMesh
		if arr_mesh == null:
			continue
		for s in arr_mesh.get_surface_count():
			active_surfaces += 1
			var v: int = arr_mesh.surface_get_array_len(s)
			var idx: int = arr_mesh.surface_get_array_index_len(s)
			total_verts += v
			total_tris += (idx if idx > 0 else v) / 3
	var cb_mode := "Manual (zero idle ticks)" if skel.modifier_callback_mode_process == Skeleton3D.MODIFIER_CALLBACK_MODE_PROCESS_MANUAL else "Idle (default)"
	return {
		"nodes": active_nodes,
		"surfaces": active_surfaces,
		"verts": total_verts,
		"tris": total_tris,
		"bones": skel.get_bone_count(),
		"callback": cb_mode,
	}


func _refresh_rig_cards() -> void:
	var orig := _count_active_rig_stats(original_rig)
	var mrg := _count_active_rig_stats(merged_rig)
	var reduction_pct := (
		(float(orig["surfaces"] - mrg["surfaces"]) / float(orig["surfaces"])) * 100.0
		if int(orig["surfaces"]) > 0 else 0.0
	)

	original_label_3d.text = "ORIGINAL MULTI-MESH RIG\n%d MeshInstance3D  |  %d Surfaces" % [
		orig["nodes"], orig["surfaces"]
	]
	merged_label_3d.text = "MERGED SINGLE-MESH RIG\n%d MeshInstance3D  |  %d Surfaces (-%.0f%%)" % [
		mrg["nodes"], mrg["surfaces"], reduction_pct
	]

	if _orig_stats_label != null:
		_orig_stats_label.text = (
			"Active Mesh Nodes: %d\n"
			+ "Surfaces / Draw Calls (per pass): %d\n"
			+ "Geometry: %d verts / %d tris (%d bones)\n"
			+ "Skeleton Callback: %s"
		) % [orig["nodes"], orig["surfaces"], orig["verts"], orig["tris"], orig["bones"], orig["callback"]]

	if _merged_stats_label != null:
		_merged_stats_label.text = (
			"Active Mesh Nodes: %d (MergedBody)\n"
			+ "Surfaces / Draw Calls (per pass): %d (-%.0f%%)\n"
			+ "Geometry: %d verts / %d tris (%d bones)\n"
			+ "Skeleton Callback: %s"
		) % [mrg["nodes"], mrg["surfaces"], reduction_pct, mrg["verts"], mrg["tris"], mrg["bones"], mrg["callback"]]


func _update_live_frame_stats() -> void:
	if _live_stats_label == null:
		return
	var draw_calls := int(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME))
	var primitives := int(Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME))
	var view_label := "Side-by-Side"
	if _view_mode == "original":
		view_label = "Original Rig Only"
	elif _view_mode == "merged":
		view_label = "Merged Rig Only"
	_live_stats_label.text = (
		"View: %s\n"
		+ "Frame Draw Calls (incl. shadows): %d\n"
		+ "Frame Primitives: %d\n"
		+ "Tip: Toggle Original Only vs Merged Only!"
	) % [view_label, draw_calls, primitives]


func _build_hud() -> void:
	var canvas := CanvasLayer.new()
	canvas.name = "DemoHUD"
	add_child(canvas)

	var root_margin := MarginContainer.new()
	root_margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root_margin.add_theme_constant_override("margin_left", 18)
	root_margin.add_theme_constant_override("margin_right", 18)
	root_margin.add_theme_constant_override("margin_top", 14)
	root_margin.add_theme_constant_override("margin_bottom", 14)
	root_margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	canvas.add_child(root_margin)

	var outer := VBoxContainer.new()
	outer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	outer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	outer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root_margin.add_child(outer)

	# Top bar
	var top_panel := _make_card_panel(Color(0.08, 0.11, 0.16, 0.86), Color(0.24, 0.34, 0.46, 0.8))
	outer.add_child(top_panel)

	var top_row := HBoxContainer.new()
	top_row.add_theme_constant_override("separation", 12)
	top_panel.add_child(top_row)

	var title_box := VBoxContainer.new()
	title_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top_row.add_child(title_box)

	var title := Label.new()
	title.text = "Rig Mesh Merger — Side-by-Side Live Demo"
	title.add_theme_font_size_override("font_size", 18)
	title.modulate = Color(0.95, 0.98, 1.0)
	title_box.add_child(title)

	var sub := Label.new()
	sub.text = "Identical Skeleton3D deformation & materials — 11 MeshInstance3D nodes merged into 1."
	sub.add_theme_font_size_override("font_size", 12)
	sub.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	sub.modulate = Color(0.74, 0.82, 0.90)
	title_box.add_child(sub)

	var controls_row := HBoxContainer.new()
	controls_row.add_theme_constant_override("separation", 6)
	controls_row.alignment = BoxContainer.ALIGNMENT_END
	top_row.add_child(controls_row)

	_btn_both = _make_toggle_btn("Side-by-Side", true, func() -> void: _apply_view_mode("both"))
	_btn_orig = _make_toggle_btn("Original Only", false, func() -> void: _apply_view_mode("original"))
	_btn_merged = _make_toggle_btn("Merged Only", false, func() -> void: _apply_view_mode("merged"))
	controls_row.add_child(_btn_both)
	controls_row.add_child(_btn_orig)
	controls_row.add_child(_btn_merged)

	controls_row.add_child(VSeparator.new())

	_btn_pause = Button.new()
	_btn_pause.text = "Pause"
	_btn_pause.pressed.connect(_on_toggle_pause)
	controls_row.add_child(_btn_pause)

	_btn_slow = Button.new()
	_btn_slow.text = "Slow-Mo"
	_btn_slow.toggle_mode = true
	_btn_slow.toggled.connect(_on_toggle_slow_mo)
	controls_row.add_child(_btn_slow)

	# Spacer pushing cards to bottom
	var spacer := Control.new()
	spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	outer.add_child(spacer)

	# Bottom metrics row
	var cards_row := HBoxContainer.new()
	cards_row.add_theme_constant_override("separation", 14)
	outer.add_child(cards_row)

	var orig_card := _make_stat_card("LEFT — ORIGINAL MULTI-MESH RIG", Color(0.98, 0.72, 0.34))
	cards_row.add_child(orig_card["panel"])
	_orig_stats_label = orig_card["body"]

	var merged_card := _make_stat_card("RIGHT — MERGED SINGLE-MESH RIG", Color(0.35, 0.92, 0.65))
	cards_row.add_child(merged_card["panel"])
	_merged_stats_label = merged_card["body"]

	var live_card := _make_stat_card("LIVE GPU RENDER STATS", Color(0.45, 0.80, 1.0))
	cards_row.add_child(live_card["panel"])
	_live_stats_label = live_card["body"]


func _make_card_panel(bg: Color, border: Color) -> PanelContainer:
	var panel := PanelContainer.new()
	var style := StyleBoxFlat.new()
	style.bg_color = bg
	style.border_color = border
	style.set_border_width_all(1)
	style.set_corner_radius_all(8)
	style.content_margin_left = 14
	style.content_margin_right = 14
	style.content_margin_top = 10
	style.content_margin_bottom = 10
	panel.add_theme_stylebox_override("panel", style)
	return panel


func _make_stat_card(heading_text: String, accent: Color) -> Dictionary:
	var panel := _make_card_panel(Color(0.08, 0.11, 0.16, 0.86), accent * Color(1, 1, 1, 0.6))
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 4)
	panel.add_child(box)

	var heading := Label.new()
	heading.text = heading_text
	heading.add_theme_font_size_override("font_size", 13)
	heading.modulate = accent
	box.add_child(heading)

	var body := Label.new()
	body.add_theme_font_size_override("font_size", 13)
	body.modulate = Color(0.90, 0.94, 0.98)
	box.add_child(body)

	return {"panel": panel, "body": body}


func _make_toggle_btn(label: String, pressed: bool, cb: Callable) -> Button:
	var btn := Button.new()
	btn.text = label
	btn.toggle_mode = true
	btn.button_pressed = pressed
	btn.pressed.connect(cb)
	return btn


func _on_toggle_pause() -> void:
	_paused = not _paused
	_btn_pause.text = "Play" if _paused else "Pause"
	_set_anim_speed(0.0 if _paused else (0.35 if _slow_mo else 1.0))


func _on_toggle_slow_mo(pressed: bool) -> void:
	_slow_mo = pressed
	if not _paused:
		_set_anim_speed(0.35 if _slow_mo else 1.0)


func _capture_screenshot_and_quit() -> void:
	var img := get_viewport().get_texture().get_image()
	var abs_path := _screenshot_path
	if abs_path.begins_with("res://") or abs_path.begins_with("user://"):
		abs_path = ProjectSettings.globalize_path(abs_path)
	DirAccess.make_dir_recursive_absolute(abs_path.get_base_dir())
	var err := img.save_png(abs_path)
	print("DEMO SCREENSHOT %s: %s" % ["OK" if err == OK else "FAIL(%d)" % err, abs_path])
	get_tree().quit(0 if err == OK else 1)
