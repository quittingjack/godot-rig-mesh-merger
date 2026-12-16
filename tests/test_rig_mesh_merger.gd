extends Node
## Automated verification suite for RigMeshMerger.
##
## Run headless:
##   godot --headless --path . res://tests/run_tests.tscn --quit-after 600

const DEMO_RIG_PATH := "res://demo/rigged_dummy.tscn"
const DEMO_MERGED_SCENE_PATH := "res://demo/rigged_dummy_merged.tscn"
const DEMO_MESH_PATH := "res://demo/merged/rigged_dummy_mesh.res"
const DEMO_SKIN_PATH := "res://demo/merged/rigged_dummy_skin.res"
const DEMO_CONFIG_PATH := "res://demo/rig_merge_config.json"

var _passed := 0
var _failed := 0


func _ready() -> void:
	print("=== RigMeshMerger Test Suite ===")
	_test_inspect_rig()
	_test_merge_multi_material_and_vertex_weights()
	_test_exclude_and_single_surface_collapse()
	_test_unify_distinct_skins_and_bone_remapping()
	_test_animation_skinning_deformation_equivalence()
	_test_bake_save_and_verify_sync()
	_test_demo_prebaked_scene_in_sync()
	_test_apply_and_unmerge_roundtrip()
	_test_validation_and_override_materials()
	_test_json_config_and_cli_builder()

	print("=== RESULT: %d passed, %d failed ===" % [_passed, _failed])
	get_tree().quit(0 if _failed == 0 else 1)


func _check(condition: bool, label: String) -> void:
	if condition:
		_passed += 1
		print("  [PASS] %s" % label)
	else:
		_failed += 1
		push_error("  [FAIL] %s" % label)


func _test_inspect_rig() -> void:
	print("-- 1. Rig Inspection --")
	var root := (load(DEMO_RIG_PATH) as PackedScene).instantiate()
	var skeletons := RigMeshMerger.find_skeletons(root)
	_check(skeletons.size() == 1, "find_skeletons locates 1 Skeleton3D")

	var info := RigMeshMerger.inspect_rig(root)
	_check(bool(info.get("ok", false)), "inspect_rig succeeds")
	_check(int(info.get("bone_count", 0)) == 9, "Skeleton has 9 bones")
	_check(int(info.get("before_mesh_nodes", 0)) == 11, "Detects all 11 skinned parts")
	_check(int(info.get("before_surfaces", 0)) == 11, "Reports 11 source surfaces")
	_check(int(info.get("predicted_surfaces", 0)) == 3, "Predicts 3 merged material surfaces")
	_check(int(info.get("total_vertices", 0)) > 0 and int(info.get("total_triangles", 0)) > 0, "Counts non-zero vertices & triangles")
	root.free()


func _test_merge_multi_material_and_vertex_weights() -> void:
	print("-- 2. Multi-Material Merge & Bone Weight Integrity --")
	var root := (load(DEMO_RIG_PATH) as PackedScene).instantiate()
	var skel := RigMeshMerger.resolve_skeleton(root)
	var src_parts := RigMeshMerger.find_candidate_parts(skel)
	var expected_verts := 0
	var expected_tris := 0
	for p in src_parts:
		var m := p.mesh as ArrayMesh
		expected_verts += m.surface_get_array_len(0)
		expected_tris += m.surface_get_array_index_len(0) / 3

	var res := RigMeshMerger.merge_rig(root)
	_check(bool(res.get("ok", false)), "merge_rig succeeds: %s" % res.get("message", ""))
	var merged_mesh: ArrayMesh = res["mesh"]
	var merged_skin: Skin = res["skin"]
	var stats: Dictionary = res["stats"]

	_check(merged_mesh != null and merged_mesh.get_surface_count() == 3, "Merged ArrayMesh reduces 11 surfaces -> 3 surfaces")
	_check(int(stats["before_mesh_nodes"]) == 11 and int(stats["after_mesh_nodes"]) == 1, "Stats show 11 -> 1 mesh node")
	_check(int(stats["total_vertices"]) == expected_verts, "Exact vertex count preserved (%d)" % expected_verts)
	_check(int(stats["total_triangles"]) == expected_tris, "Exact triangle count preserved (%d)" % expected_tris)
	_check(merged_skin != null and merged_skin.get_bind_count() == 9, "Merged Skin retains all 9 bone binds")
	_check(
		RigMeshMerger.skin_fingerprint(merged_skin) == RigMeshMerger.skin_fingerprint(src_parts[0].skin),
		"Merged Skin fingerprint matches source Skin"
	)

	var all_weights_valid := true
	var all_bones_in_range := true
	var bind_count := merged_skin.get_bind_count()
	for s in merged_mesh.get_surface_count():
		var arrays := merged_mesh.surface_get_arrays(s)
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var bones: PackedInt32Array = arrays[Mesh.ARRAY_BONES]
		var weights: PackedFloat32Array = arrays[Mesh.ARRAY_WEIGHTS]
		var bpv := 8 if (merged_mesh.surface_get_format(s) & Mesh.ARRAY_FLAG_USE_8_BONE_WEIGHTS) != 0 else 4
		if bones.size() != verts.size() * bpv or weights.size() != verts.size() * bpv:
			all_weights_valid = false
			break
		for v in verts.size():
			var wsum := 0.0
			for k in bpv:
				var bidx := bones[v * bpv + k]
				var w := weights[v * bpv + k]
				if bidx < 0 or bidx >= bind_count:
					all_bones_in_range = false
				wsum += w
			if absf(wsum - 1.0) > 0.005:
				all_weights_valid = false
		_check(merged_mesh.surface_get_material(s) != null, "Surface %d preserves non-null Material" % s)

	_check(all_bones_in_range, "Every merged vertex bone index is within [0, %d)" % bind_count)
	_check(all_weights_valid, "Every merged vertex has valid normalized bone weights summing to 1.0")
	root.free()


func _test_exclude_and_single_surface_collapse() -> void:
	print("-- 3. Exclude Filter & Single-Surface Collapse --")
	var root := (load(DEMO_RIG_PATH) as PackedScene).instantiate()

	var no_cape := RigMeshMerger.merge_rig(root, {"exclude": ["Cape"]})
	_check(bool(no_cape["ok"]), "Merge excluding Cape succeeds")
	_check((no_cape["parts"] as PackedStringArray).size() == 10, "Merged 10 parts when Cape is excluded")
	_check((no_cape["mesh"] as ArrayMesh).get_surface_count() == 2, "Excluding Cape reduces surfaces from 10 -> 2")

	var armor_only := RigMeshMerger.merge_rig(root, {
		"exclude": ["VisorCrest", "ChestEmblem", "LeftForearm", "RightForearm", "Cape"]
	})
	_check(bool(armor_only["ok"]), "Merge of 6 shared-material armor parts succeeds")
	_check((armor_only["mesh"] as ArrayMesh).get_surface_count() == 1, "6 shared-material parts collapse into 1 single surface")
	root.free()


func _test_unify_distinct_skins_and_bone_remapping() -> void:
	print("-- 4. Distinct Skin Unification & Bone Index Remapping --")
	var root := Node3D.new()
	var skel := Skeleton3D.new()
	skel.name = "Skel"
	root.add_child(skel)

	for bname in ["Root", "Spine", "ArmL", "ArmR"]:
		var idx := skel.add_bone(bname)
		if idx > 0:
			skel.set_bone_parent(idx, 0)
		skel.set_bone_rest(idx, Transform3D(Basis.IDENTITY, Vector3(0, float(idx) * 0.5, 0)))

	var mat := StandardMaterial3D.new()
	mat.resource_name = "shared_mat"

	# Skin A binds [Root(0), Spine(1)]
	var skin_a := Skin.new()
	skin_a.add_named_bind("Root", skel.get_bone_global_rest(0).affine_inverse())
	skin_a.add_named_bind("Spine", skel.get_bone_global_rest(1).affine_inverse())

	# Skin B binds [ArmR(0), Root(1), ArmL(2)] — different subset AND ordering!
	var skin_b := Skin.new()
	skin_b.add_named_bind("ArmR", skel.get_bone_global_rest(3).affine_inverse())
	skin_b.add_named_bind("Root", skel.get_bone_global_rest(0).affine_inverse())
	skin_b.add_named_bind("ArmL", skel.get_bone_global_rest(2).affine_inverse())

	var mi_a := MeshInstance3D.new()
	mi_a.name = "PartA"
	mi_a.mesh = _make_single_tri_mesh(Vector3(0, 0.5, 0), 1, mat) # Spine in SkinA
	mi_a.skin = skin_a
	skel.add_child(mi_a)

	var mi_b := MeshInstance3D.new()
	mi_b.name = "PartB"
	mi_b.mesh = _make_single_tri_mesh(Vector3(0, 1.5, 0), 0, mat) # ArmR (idx 0) in SkinB
	mi_b.skin = skin_b
	skel.add_child(mi_b)

	var res := RigMeshMerger.merge_rig(root)
	_check(bool(res["ok"]), "Merging parts with distinct Skin resources succeeds")
	var unified_skin: Skin = res["skin"]
	_check(bool(res["stats"]["unified_skin_remapped"]), "Unified skin remapping flag is true")
	_check(unified_skin.get_bind_count() == 4, "Unified Skin contains all 4 unique bone binds")

	var mesh: ArrayMesh = res["mesh"]
	_check(mesh.get_surface_count() == 1, "Shared-material parts with distinct skins merge into 1 surface")
	var bones: PackedInt32Array = mesh.surface_get_arrays(0)[Mesh.ARRAY_BONES]
	# Vertex 0 belongs to PartA (Spine); Vertex 3 belongs to PartB (ArmR).
	var part_a_bone_name := String(unified_skin.get_bind_name(bones[0]))
	var part_b_bone_name := String(unified_skin.get_bind_name(bones[3 * 4]))
	_check(part_a_bone_name == "Spine", "PartA vertex still maps to 'Spine' after unification (got '%s')" % part_a_bone_name)
	_check(part_b_bone_name == "ArmR", "PartB vertex remapped cleanly to 'ArmR' after unification (got '%s')" % part_b_bone_name)
	root.free()


func _test_animation_skinning_deformation_equivalence() -> void:
	print("-- 5. Animation Deformation Equivalence (CPU Linear Blend Skinning) --")
	var orig := (load(DEMO_RIG_PATH) as PackedScene).instantiate()
	var mrg := (load(DEMO_MERGED_SCENE_PATH) as PackedScene).instantiate()
	add_child(orig)
	add_child(mrg)

	var orig_ap := orig.get_node("AnimationPlayer") as AnimationPlayer
	var mrg_ap := mrg.get_node("AnimationPlayer") as AnimationPlayer
	var orig_skel := RigMeshMerger.resolve_skeleton(orig)
	var mrg_skel := RigMeshMerger.resolve_skeleton(mrg)
	var merged_node := mrg_skel.get_node(RigMeshMerger.DEFAULT_MERGED_NODE_NAME) as MeshInstance3D

	_check(merged_node != null and merged_node.skeleton == NodePath(".."), "MergedBody is bound to parent Skeleton3D via NodePath('..')")

	var rest_cloud := _eval_skinned_vertices(orig_skel, false)
	var max_err_all := 0.0
	var max_motion := 0.0

	for t in [0.0, 0.45, 1.25]:
		orig_ap.play("wave_and_march")
		orig_ap.seek(t, true)
		mrg_ap.play("wave_and_march")
		mrg_ap.seek(t, true)
		orig_skel.force_update_all_bone_transforms()
		mrg_skel.force_update_all_bone_transforms()

		var orig_pts := _eval_skinned_vertices(orig_skel, false)
		var mrg_pts := _eval_skinned_vertices(mrg_skel, true)
		if orig_pts.size() != mrg_pts.size():
			max_err_all = 999.0
			continue
		for i in orig_pts.size():
			max_err_all = maxf(max_err_all, orig_pts[i].distance_to(mrg_pts[i]))
			max_motion = maxf(max_motion, orig_pts[i].distance_to(rest_cloud[i]))

	_check(max_motion > 0.25, "Animation visibly deforms rigged vertices (max displacement=%.3fm)" % max_motion)
	_check(max_err_all < 0.0005, "Original vs Merged deformed vertices match identically across timestamps (max_err=%.6fm)" % max_err_all)

	remove_child(orig)
	remove_child(mrg)
	orig.free()
	mrg.free()


func _test_bake_save_and_verify_sync() -> void:
	print("-- 6. Bake, Save & Sync Verification --")
	var tmp_dir := "user://rig_merger_test_out"
	var res := RigMeshMerger.bake_scene(DEMO_RIG_PATH, {
		"name": "tmp_dummy",
		"output_dir": tmp_dir,
		"output_scene_path": tmp_dir.path_join("tmp_dummy_merged.tscn"),
	})
	_check(bool(res.get("ok", false)), "bake_scene writes mesh, skin, and merged scene to temp dir")

	var mesh_path := String(res.get("mesh_path", ""))
	var skin_path := String(res.get("skin_path", ""))
	var scene_path := String(res.get("saved_scene_path", ""))
	_check(FileAccess.file_exists(mesh_path), "Baked _mesh.res exists on disk")
	_check(FileAccess.file_exists(skin_path), "Baked _skin.res exists on disk")
	_check(FileAccess.file_exists(scene_path), "Baked _merged.tscn exists on disk")

	var sync_res := RigMeshMerger.verify_sync(DEMO_RIG_PATH, mesh_path, skin_path)
	_check(bool(sync_res.get("ok", false)), "verify_sync passes against freshly baked files")

	# Clean up temp files
	for path in [mesh_path, skin_path, scene_path]:
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(tmp_dir))


func _test_demo_prebaked_scene_in_sync() -> void:
	print("-- 7. Pre-Baked Demo Rig Sync & Scene Hygiene --")
	var sync_res := RigMeshMerger.verify_sync(DEMO_RIG_PATH, DEMO_MESH_PATH, DEMO_SKIN_PATH)
	_check(bool(sync_res.get("ok", false)), "Demo pre-baked mesh & skin match demo/rigged_dummy.tscn")

	var mrg := (load(DEMO_MERGED_SCENE_PATH) as PackedScene).instantiate()
	var skel := RigMeshMerger.resolve_skeleton(mrg)
	var merged_node := skel.get_node_or_null(RigMeshMerger.DEFAULT_MERGED_NODE_NAME) as MeshInstance3D
	_check(
		merged_node != null and merged_node.visible and merged_node.mesh != null and merged_node.skin != null,
		"demo/rigged_dummy_merged.tscn has visible MergedBody with mesh & skin"
	)
	_check(
		skel.modifier_callback_mode_process == Skeleton3D.MODIFIER_CALLBACK_MODE_PROCESS_MANUAL,
		"Merged demo skeleton uses MODIFIER_CALLBACK_MODE_PROCESS_MANUAL"
	)
	var all_sources_hidden_unbound := true
	var src_count := 0
	for child in skel.get_children():
		var mi := child as MeshInstance3D
		if mi == null or mi == merged_node:
			continue
		src_count += 1
		if mi.visible or not mi.skeleton.is_empty():
			all_sources_hidden_unbound = false
	_check(src_count == 11 and all_sources_hidden_unbound, "All 11 source parts are hidden and unbound in merged scene")
	mrg.free()


func _test_apply_and_unmerge_roundtrip() -> void:
	print("-- 8. Apply & Unmerge Round-Trip --")
	var root := (load(DEMO_RIG_PATH) as PackedScene).instantiate()
	var merged := RigMeshMerger.merge_rig(root)
	var applied := RigMeshMerger.apply_to_scene_root(root, merged)
	_check(bool(applied.get("ok", false)), "apply_to_scene_root succeeds")

	var skel := RigMeshMerger.resolve_skeleton(root)
	var merged_node := skel.get_node_or_null(RigMeshMerger.DEFAULT_MERGED_NODE_NAME) as MeshInstance3D
	_check(merged_node != null and merged_node.visible, "MergedBody created and visible")

	var restored := RigMeshMerger.unmerge_scene_root(root)
	_check(bool(restored.get("ok", false)) and int(restored.get("restored_parts", 0)) == 11, "unmerge_scene_root restores all 11 parts")
	_check(not merged_node.visible and merged_node.skeleton.is_empty(), "MergedBody hidden and unbound after unmerge")

	var torso := skel.get_node("Torso") as MeshInstance3D
	_check(torso.visible and torso.skeleton == NodePath(".."), "Source part Torso visible and rebound to Skeleton3D")
	root.free()


func _test_validation_and_override_materials() -> void:
	print("-- 9. Validation Errors & Material Override Support --")
	var empty := Node3D.new()
	var no_skel := RigMeshMerger.merge_rig(empty)
	_check(not bool(no_skel["ok"]) and String(no_skel["message"]).contains("Skeleton3D"), "Rejects scene without Skeleton3D")
	empty.free()

	var root := (load(DEMO_RIG_PATH) as PackedScene).instantiate()
	var skel := RigMeshMerger.resolve_skeleton(root)
	var helmet := skel.get_node("Helmet") as MeshInstance3D
	helmet.position = Vector3(0.5, 0.0, 0.0)
	var bad_xform := RigMeshMerger.merge_rig(root)
	_check(not bool(bad_xform["ok"]) and String(bad_xform["message"]).contains("Non-identity"), "Rejects part with non-identity transform")

	# Reset transform and apply a unique surface override material on Helmet -> 3 surfaces becomes 4!
	helmet.position = Vector3.ZERO
	var override_mat := StandardMaterial3D.new()
	override_mat.resource_name = "custom_helmet_override"
	override_mat.albedo_color = Color(0.1, 0.9, 0.4)
	helmet.set_surface_override_material(0, override_mat)
	var with_override := RigMeshMerger.merge_rig(root)
	_check(bool(with_override["ok"]) and (with_override["mesh"] as ArrayMesh).get_surface_count() == 4, "Respects per-part surface_override_material (3 -> 4 surfaces)")
	root.free()


func _test_json_config_and_cli_builder() -> void:
	print("-- 10. JSON Batch Config & CLI Command Builder --")
	var loaded := RigMeshMerger.load_config(DEMO_CONFIG_PATH)
	_check(bool(loaded.get("ok", false)), "load_config parses demo/rig_merge_config.json")
	var verify_batch := RigMeshMerger.run_batch(loaded["config"], "", true)
	_check(bool(verify_batch.get("ok", false)), "run_batch verify passes on demo config")

	var cmd := RigMeshMerger.build_cli_command(DEMO_RIG_PATH, {
		"output_dir": "res://demo/merged",
		"exclude": ["Cape"],
		"apply_scene": true,
	})
	_check(
		cmd.contains("--scene=" + DEMO_RIG_PATH)
		and cmd.contains("--exclude=Cape")
		and cmd.contains("--apply-scene"),
		"build_cli_command formats accurate flags"
	)


# --- Test Geometry / Skinning Helpers ---

func _make_single_tri_mesh(offset: Vector3, bone_idx: int, mat: Material) -> ArrayMesh:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = PackedVector3Array([
		offset + Vector3(0, 0, 0),
		offset + Vector3(0.2, 0, 0),
		offset + Vector3(0, 0.2, 0),
	])
	arrays[Mesh.ARRAY_NORMAL] = PackedVector3Array([Vector3.FORWARD, Vector3.FORWARD, Vector3.FORWARD])
	arrays[Mesh.ARRAY_BONES] = PackedInt32Array([
		bone_idx, 0, 0, 0,
		bone_idx, 0, 0, 0,
		bone_idx, 0, 0, 0,
	])
	arrays[Mesh.ARRAY_WEIGHTS] = PackedFloat32Array([
		1.0, 0.0, 0.0, 0.0,
		1.0, 0.0, 0.0, 0.0,
		1.0, 0.0, 0.0, 0.0,
	])
	arrays[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2])
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.surface_set_material(0, mat)
	return mesh


## Evaluates linear blend skinning on CPU for all visible MeshInstance3D children under `skel`
## and returns vertices sorted deterministically for order-independent comparison.
func _eval_skinned_vertices(skel: Skeleton3D, only_merged: bool) -> Array[Vector3]:
	var pts: Array[Vector3] = []
	for child in skel.get_children():
		var mi := child as MeshInstance3D
		if mi == null or not mi.visible or mi.skin == null or mi.mesh == null:
			continue
		if only_merged and String(mi.name) != RigMeshMerger.DEFAULT_MERGED_NODE_NAME:
			continue
		var skin := mi.skin
		var mesh := mi.mesh as ArrayMesh
		# Precompute skinning matrix per bind slot: global_bone_pose * bind_pose
		var bind_mats: Array[Transform3D] = []
		bind_mats.resize(skin.get_bind_count())
		for i in skin.get_bind_count():
			var bname := String(skin.get_bind_name(i))
			var bone_idx := skel.find_bone(bname) if not bname.is_empty() else skin.get_bind_bone(i)
			bind_mats[i] = skel.get_bone_global_pose(bone_idx) * skin.get_bind_pose(i)

		for s in mesh.get_surface_count():
			var arrays := mesh.surface_get_arrays(s)
			var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
			var bones: PackedInt32Array = arrays[Mesh.ARRAY_BONES]
			var weights: PackedFloat32Array = arrays[Mesh.ARRAY_WEIGHTS]
			var bpv := 8 if (mesh.surface_get_format(s) & Mesh.ARRAY_FLAG_USE_8_BONE_WEIGHTS) != 0 else 4
			for v in verts.size():
				var src_p := verts[v]
				var out_p := Vector3.ZERO
				for k in bpv:
					var w := weights[v * bpv + k]
					if w > 0.0:
						out_p += (bind_mats[bones[v * bpv + k]] * src_p) * w
				pts.append(out_p)

	pts.sort_custom(func(a: Vector3, b: Vector3) -> bool:
		if not is_equal_approx(a.x, b.x):
			return a.x < b.x
		if not is_equal_approx(a.y, b.y):
			return a.y < b.y
		return a.z < b.z
	)
	return pts
