@tool
class_name RigMeshMerger
extends RefCounted
## Merges multiple skinned MeshInstance3D parts under a Skeleton3D into a single
## ArrayMesh + Skin to drastically reduce draw calls (main pass + shadow passes)
## while preserving vertex attributes, bone weights, skin bindings, materials, and LODs.
##
## Parts that share the same effective Material and vertex format are combined into
## a single surface. Parts with different materials become separate surfaces on the
## same output ArrayMesh, so a 10-part character with 2 materials drops from 10
## MeshInstance3D nodes / 10 draw calls down to 1 MeshInstance3D / 2 draw calls.

const DEFAULT_MERGED_NODE_NAME := "MergedBody"
const DEFAULT_LOD_EDGE_MERGE_RATIO := 1.05

## Vertex format flags preserved on merged surfaces (all other bits are internal engine flags).
const KEPT_FORMAT_FLAGS := (
	Mesh.ARRAY_FLAG_USE_2D_VERTICES
	| Mesh.ARRAY_FLAG_USE_DYNAMIC_UPDATE
	| Mesh.ARRAY_FLAG_USE_8_BONE_WEIGHTS
	| Mesh.ARRAY_FLAG_COMPRESS_ATTRIBUTES
)

const MATERIAL_COMPARE_PROPERTIES := [
	"albedo_color",
	"shading_mode",
	"diffuse_mode",
	"specular_mode",
	"metallic",
	"roughness",
	"cull_mode",
	"transparency",
	"vertex_color_use_as_albedo",
	"texture_filter",
]


## Returns every Skeleton3D node found in `root` (depth-first, including `root` itself).
static func find_skeletons(root: Node) -> Array[Skeleton3D]:
	var result: Array[Skeleton3D] = []
	if root == null:
		return result
	if root is Skeleton3D:
		result.append(root as Skeleton3D)
	for child in root.get_children():
		result.append_array(find_skeletons(child))
	return result


## Resolves the target Skeleton3D from `options.get("skeleton_path", NodePath())`,
## falling back to the first Skeleton3D found in `root`.
static func resolve_skeleton(root: Node, options: Dictionary = {}) -> Skeleton3D:
	if root == null:
		return null
	var skeleton_path := NodePath(str(options.get("skeleton_path", "")))
	if not skeleton_path.is_empty():
		if str(skeleton_path) == ".":
			return root as Skeleton3D
		return root.get_node_or_null(skeleton_path) as Skeleton3D
	var skeletons := find_skeletons(root)
	return skeletons[0] if not skeletons.is_empty() else null


## Returns the relative NodePath from `root` to `node` (works even when outside SceneTree).
static func get_relative_node_path(root: Node, node: Node) -> NodePath:
	if root == null or node == null:
		return NodePath()
	if root == node:
		return NodePath(".")
	var segments: Array[String] = []
	var current: Node = node
	while current != null and current != root:
		segments.push_front(String(current.name))
		current = current.get_parent()
	if current != root:
		return NodePath()
	return NodePath("/".join(segments))


## Returns direct MeshInstance3D children of `skeleton`, excluding `merged_node_name`
## and any names in `exclude`.
static func find_candidate_parts(skeleton: Skeleton3D, options: Dictionary = {}) -> Array[MeshInstance3D]:
	var parts: Array[MeshInstance3D] = []
	if skeleton == null:
		return parts
	var merged_name := String(options.get("merged_node_name", DEFAULT_MERGED_NODE_NAME))
	var exclude_set := _to_string_set(options.get("exclude", []))
	var skip_hidden := bool(options.get("skip_hidden", false))
	for child in skeleton.get_children():
		var part := child as MeshInstance3D
		if part == null:
			continue
		var part_name := String(part.name)
		if part_name == merged_name or exclude_set.has(part_name):
			continue
		if skip_hidden and not part.visible:
			continue
		parts.append(part)
	return parts


## Inspects a rigged scene root and returns detailed part metadata plus predicted
## before/after node, surface, vertex, and triangle counts without modifying the scene.
static func inspect_rig(root: Node, options: Dictionary = {}) -> Dictionary:
	var skeleton := resolve_skeleton(root, options)
	if skeleton == null:
		return {
			"ok": false,
			"message": "No Skeleton3D found in scene.",
			"skeleton_path": NodePath(),
			"bone_count": 0,
			"parts": [],
			"warnings": PackedStringArray(["No Skeleton3D node exists in this scene."]),
		}

	var merged_name := String(options.get("merged_node_name", DEFAULT_MERGED_NODE_NAME))
	var exclude_set := _to_string_set(options.get("exclude", []))
	var skip_hidden := bool(options.get("skip_hidden", false))

	var parts_info: Array[Dictionary] = []
	var warnings := PackedStringArray()
	var group_keys := {}
	var eligible_count := 0
	var before_surfaces := 0
	var total_vertices := 0
	var total_triangles := 0

	var merged_node := skeleton.get_node_or_null(NodePath(merged_name)) as MeshInstance3D

	for child in skeleton.get_children():
		var part := child as MeshInstance3D
		if part == null:
			continue
		var part_name := String(part.name)
		if part_name == merged_name:
			continue

		var is_excluded := exclude_set.has(part_name)
		var validation := _validate_part(part)
		var eligible := bool(validation["ok"]) and not is_excluded and not (skip_hidden and not part.visible)
		var reason := ""
		if is_excluded:
			reason = "Excluded"
		elif skip_hidden and not part.visible:
			reason = "Hidden (skipped)"
		elif not bool(validation["ok"]):
			reason = String(validation["message"])

		var mat_names := PackedStringArray()
		var part_verts := 0
		var part_tris := 0
		var surface_count := 0
		var mesh := part.mesh as ArrayMesh
		if mesh != null:
			surface_count = mesh.get_surface_count()
			for s in surface_count:
				var s_verts := mesh.surface_get_array_len(s)
				var s_idx := mesh.surface_get_array_index_len(s)
				part_verts += s_verts
				part_tris += (s_idx if s_idx > 0 else s_verts) / 3
				var eff_mat := _effective_material(part, mesh, s)
				mat_names.append(_material_display_name(eff_mat))
				if eligible:
					var fmt := mesh.surface_get_format(s) & KEPT_FORMAT_FLAGS
					var attr_sig := _surface_attribute_signature(mesh, s)
					var gkey := "%s|%d|%s" % [_material_key(eff_mat), fmt, attr_sig]
					group_keys[gkey] = true

		if eligible:
			eligible_count += 1
			before_surfaces += surface_count
			total_vertices += part_verts
			total_triangles += part_tris
		elif not is_excluded and not bool(validation["ok"]):
			warnings.append("%s: %s" % [part_name, reason])

		parts_info.append({
			"name": part_name,
			"node_path": get_relative_node_path(root, part),
			"visible": part.visible,
			"bound_to_skeleton": not part.skeleton.is_empty(),
			"has_skin": part.skin != null,
			"surface_count": surface_count,
			"vertex_count": part_verts,
			"triangle_count": part_tris,
			"material_names": mat_names,
			"excluded": is_excluded,
			"eligible": eligible,
			"ineligible_reason": reason,
		})

	var predicted_surfaces := group_keys.size()
	return {
		"ok": true,
		"message": "Inspected %d skinned part(s) under %s." % [eligible_count, String(skeleton.name)],
		"skeleton_path": get_relative_node_path(root, skeleton),
		"skeleton_name": String(skeleton.name),
		"bone_count": skeleton.get_bone_count(),
		"modifier_callback_mode": skeleton.modifier_callback_mode_process,
		"has_modifiers": not skeleton.find_children("*", "SkeletonModifier3D", true, false).is_empty(),
		"has_merged_node": merged_node != null,
		"merged_node_visible": merged_node != null and merged_node.visible,
		"merged_node_name": merged_name,
		"parts": parts_info,
		"before_mesh_nodes": eligible_count,
		"after_mesh_nodes": 1 if eligible_count > 0 else 0,
		"before_surfaces": before_surfaces,
		"predicted_surfaces": predicted_surfaces,
		"total_vertices": total_vertices,
		"total_triangles": total_triangles,
		"warnings": warnings,
	}


## Merges all eligible skinned MeshInstance3D children under the resolved Skeleton3D
## into a single ArrayMesh + Skin.
##
## Returns:
## {
##   "ok": bool,
##   "message": String,
##   "mesh": ArrayMesh,
##   "skin": Skin,
##   "parts": PackedStringArray,
##   "skipped_parts": Array[Dictionary],
##   "skeleton_path": NodePath,
##   "stats": Dictionary,
## }
static func merge_rig(root: Node, options: Dictionary = {}) -> Dictionary:
	var skeleton := resolve_skeleton(root, options)
	if skeleton == null:
		return {"ok": false, "message": "No Skeleton3D found in scene."}

	var candidates := find_candidate_parts(skeleton, options)
	if candidates.is_empty():
		return {"ok": false, "message": "No candidate MeshInstance3D parts found under Skeleton3D '%s'." % skeleton.name}

	var strict_validation := bool(options.get("strict", true))
	var lod_ratio := float(options.get("lod_edge_merge_ratio", DEFAULT_LOD_EDGE_MERGE_RATIO))
	var eligible_parts: Array[MeshInstance3D] = []
	var skipped_parts: Array[Dictionary] = []

	for part in candidates:
		var check := _validate_part(part)
		if not bool(check["ok"]):
			if strict_validation:
				return {"ok": false, "message": "%s: %s" % [part.name, check["message"]]}
			skipped_parts.append({"name": String(part.name), "reason": String(check["message"])})
			continue
		eligible_parts.append(part)

	if eligible_parts.is_empty():
		return {"ok": false, "message": "No mergeable skinned ArrayMesh parts found under Skeleton3D '%s'." % skeleton.name}

	# Build unified Skin (fast path if all parts share the exact same Skin or identical binds).
	var skin_plan := _unify_skins(eligible_parts)
	if not bool(skin_plan["ok"]):
		return {"ok": false, "message": String(skin_plan["message"])}
	var unified_skin: Skin = skin_plan["skin"]
	var part_remaps: Array = skin_plan["remaps"] # Array of PackedInt32Array (empty = identity)

	# Group surfaces across all parts by (material_key, format_flags, attribute_signature).
	var group_order: Array[String] = []
	var groups: Dictionary = {} # key -> Dictionary bucket
	var before_surfaces := 0
	var part_names := PackedStringArray()

	for part_idx in eligible_parts.size():
		var part := eligible_parts[part_idx]
		var mesh := part.mesh as ArrayMesh
		var remap: PackedInt32Array = part_remaps[part_idx]
		part_names.append(String(part.name))

		for s in mesh.get_surface_count():
			before_surfaces += 1
			var eff_mat := _effective_material(part, mesh, s)
			var raw_format := mesh.surface_get_format(s)
			var kept_format := raw_format & KEPT_FORMAT_FLAGS
			var attr_sig := _surface_attribute_signature(mesh, s)
			var key := "%s|%d|%s" % [_material_key(eff_mat), kept_format, attr_sig]

			if not groups.has(key):
				group_order.append(key)
				var init_arrays := []
				init_arrays.resize(Mesh.ARRAY_MAX)
				groups[key] = {
					"material": eff_mat,
					"material_name": _material_display_name(eff_mat),
					"format": kept_format,
					"arrays": init_arrays,
					"indices": PackedInt32Array(),
					"vertex_base": 0,
					"part_lods": [] as Array[Dictionary],
					"part_names": PackedStringArray(),
				}

			var bucket: Dictionary = groups[key]
			var part_arrays := mesh.surface_get_arrays(s)
			var vertices: PackedVector3Array = part_arrays[Mesh.ARRAY_VERTEX]
			if vertices == null or vertices.is_empty():
				continue

			# Remap bone indices when unifying multiple distinct Skin resources.
			if not remap.is_empty() and part_arrays[Mesh.ARRAY_BONES] != null:
				part_arrays = part_arrays.duplicate()
				part_arrays[Mesh.ARRAY_BONES] = _remap_bones(part_arrays[Mesh.ARRAY_BONES], remap)

			var target_arrays: Array = bucket["arrays"]
			for attr_idx in Mesh.ARRAY_MAX:
				if attr_idx == Mesh.ARRAY_INDEX or part_arrays[attr_idx] == null:
					continue
				if target_arrays[attr_idx] == null:
					target_arrays[attr_idx] = part_arrays[attr_idx].duplicate()
				else:
					target_arrays[attr_idx].append_array(part_arrays[attr_idx])

			var vertex_base := int(bucket["vertex_base"])
			var src_indices: PackedInt32Array
			if part_arrays[Mesh.ARRAY_INDEX] != null:
				src_indices = part_arrays[Mesh.ARRAY_INDEX] as PackedInt32Array
			else:
				src_indices = _sequential_indices(vertices.size())

			var offset_indices := _offset(src_indices, vertex_base)
			var merged_indices: PackedInt32Array = bucket["indices"]
			merged_indices.append_array(offset_indices)
			bucket["indices"] = merged_indices

			var lods: Array = []
			var raw_surface := RenderingServer.mesh_get_surface(mesh.get_rid(), s)
			if raw_surface is Dictionary:
				for lod in raw_surface.get("lods", []):
					var lod_indices := _decode_indices(lod["index_data"], vertices.size())
					lods.append([float(lod["edge_length"]), _offset(lod_indices, vertex_base)])
			(bucket["part_lods"] as Array[Dictionary]).append({
				"indices": offset_indices,
				"lods": lods,
			})
			bucket["vertex_base"] = vertex_base + vertices.size()
			var b_names: PackedStringArray = bucket["part_names"]
			if not b_names.has(String(part.name)):
				b_names.append(String(part.name))
				bucket["part_names"] = b_names

	var merged := ArrayMesh.new()
	var total_vertices := 0
	var total_indices := 0
	var total_lods := 0
	var surface_groups: Array[Dictionary] = []

	for surface_index in group_order.size():
		var bucket: Dictionary = groups[group_order[surface_index]]
		var arrays: Array = bucket["arrays"]
		var indices: PackedInt32Array = bucket["indices"]
		if arrays[Mesh.ARRAY_VERTEX] == null or indices.is_empty():
			continue
		arrays[Mesh.ARRAY_INDEX] = indices
		var merged_lods := _merged_lods(bucket["part_lods"], lod_ratio)
		merged.add_surface_from_arrays(
			Mesh.PRIMITIVE_TRIANGLES,
			arrays,
			[],
			merged_lods,
			int(bucket["format"])
		)
		var mat: Material = bucket["material"]
		if mat != null:
			merged.surface_set_material(surface_index, mat)
		var mat_name := String(bucket["material_name"])
		merged.surface_set_name(surface_index, mat_name if not mat_name.is_empty() else "surface_%d" % surface_index)

		var s_verts := merged.surface_get_array_len(surface_index)
		var s_idx := merged.surface_get_array_index_len(surface_index)
		total_vertices += s_verts
		total_indices += s_idx
		total_lods += merged_lods.size()
		surface_groups.append({
			"surface_index": surface_index,
			"material_name": mat_name,
			"parts": bucket["part_names"],
			"vertices": s_verts,
			"triangles": s_idx / 3,
			"lods": merged_lods.size(),
		})

	if merged.get_surface_count() == 0:
		return {"ok": false, "message": "Merged mesh ended up with zero surfaces."}

	var after_surfaces := merged.get_surface_count()
	var surface_reduction := before_surfaces - after_surfaces
	var surface_reduction_pct := (
		(float(surface_reduction) / float(before_surfaces)) * 100.0
		if before_surfaces > 0 else 0.0
	)
	var node_reduction_pct := (
		(float(eligible_parts.size() - 1) / float(eligible_parts.size())) * 100.0
		if eligible_parts.size() > 0 else 0.0
	)

	var stats := {
		"before_mesh_nodes": eligible_parts.size(),
		"after_mesh_nodes": 1,
		"node_reduction_pct": node_reduction_pct,
		"before_surfaces": before_surfaces,
		"after_surfaces": after_surfaces,
		"before_draw_calls_est": before_surfaces,
		"after_draw_calls_est": after_surfaces,
		"surface_reduction": surface_reduction,
		"surface_reduction_pct": surface_reduction_pct,
		"total_vertices": total_vertices,
		"total_indices": total_indices,
		"total_triangles": total_indices / 3,
		"lod_count": total_lods,
		"bone_binds": unified_skin.get_bind_count(),
		"unified_skin_remapped": bool(skin_plan["remapped"]),
		"surface_groups": surface_groups,
	}

	var summary := "Merged %d parts (%d surfaces -> %d surface(s), -%.0f%% draw calls, %d verts, %d tris)." % [
		eligible_parts.size(),
		before_surfaces,
		after_surfaces,
		surface_reduction_pct,
		total_vertices,
		total_indices / 3,
	]
	return {
		"ok": true,
		"message": summary,
		"mesh": merged,
		"skin": unified_skin,
		"parts": part_names,
		"skipped_parts": skipped_parts,
		"skeleton_path": get_relative_node_path(root, skeleton),
		"stats": stats,
	}


## Applies a merge result onto `root` in-place:
## - Creates or updates `<MergedBody>` under the Skeleton3D
## - Sets `merged_node.skeleton = NodePath("..")` so skinning deforms properly
## - Copies render settings (cast_shadow, layers, gi_mode, lod_bias) from the first part
## - Hides merged source parts and clears their `skeleton` NodePath so they stop skinning
## - Optionally sets `skeleton.modifier_callback_mode_process = MANUAL` when no SkeletonModifier3D exists
static func apply_to_scene_root(root: Node, merged: Dictionary, options: Dictionary = {}) -> Dictionary:
	if root == null:
		return {"ok": false, "message": "Scene root is null."}
	if not bool(merged.get("ok", false)):
		return {"ok": false, "message": String(merged.get("message", "Invalid merge result."))}

	var merged_opts := options.duplicate()
	if not merged_opts.has("skeleton_path") and merged.has("skeleton_path"):
		merged_opts["skeleton_path"] = merged["skeleton_path"]
	var skeleton := resolve_skeleton(root, merged_opts)
	if skeleton == null:
		return {"ok": false, "message": "Target Skeleton3D could not be resolved."}

	var merged_name := String(options.get("merged_node_name", DEFAULT_MERGED_NODE_NAME))
	var merged_mesh: ArrayMesh = options.get("mesh_override", merged["mesh"])
	var merged_skin: Skin = options.get("skin_override", merged["skin"])
	var merged_part_names := _to_string_set(merged.get("parts", []))
	var owner_node: Node = options.get("owner", root)

	var merged_node := skeleton.get_node_or_null(NodePath(merged_name)) as MeshInstance3D
	if merged_node == null:
		merged_node = MeshInstance3D.new()
		merged_node.name = merged_name
		skeleton.add_child(merged_node)
		if owner_node != null:
			merged_node.owner = owner_node

	merged_node.mesh = merged_mesh
	merged_node.skin = merged_skin
	merged_node.skeleton = NodePath("..")
	merged_node.visible = true
	merged_node.transform = Transform3D.IDENTITY

	var copied_settings := false
	for child in skeleton.get_children():
		var part := child as MeshInstance3D
		if part == null or part == merged_node:
			continue
		if not merged_part_names.has(String(part.name)):
			continue
		if not copied_settings:
			merged_node.cast_shadow = part.cast_shadow
			merged_node.layers = part.layers
			merged_node.gi_mode = part.gi_mode
			merged_node.lod_bias = part.lod_bias
			copied_settings = true
		part.visible = false
		part.skeleton = NodePath("")

	# Optionally optimize Skeleton3D modifier callback when no SkeletonModifier3D is used.
	var optimize_skeleton := bool(options.get("optimize_skeleton_callback", true))
	var optimized_callback := false
	if optimize_skeleton and skeleton.find_children("*", "SkeletonModifier3D", true, false).is_empty():
		skeleton.modifier_callback_mode_process = Skeleton3D.MODIFIER_CALLBACK_MODE_PROCESS_MANUAL
		optimized_callback = true

	return {
		"ok": true,
		"message": "Applied '%s' under '%s' (hidden %d source part(s))." % [
			merged_name, String(skeleton.name), merged_part_names.size()
		],
		"merged_node": merged_node,
		"optimized_skeleton_callback": optimized_callback,
	}


## Reverts a merged scene back to its original multi-mesh state: restores visibility
## and `skeleton = NodePath("..")` on source parts and hides (or removes) `MergedBody`.
static func unmerge_scene_root(root: Node, options: Dictionary = {}) -> Dictionary:
	var skeleton := resolve_skeleton(root, options)
	if skeleton == null:
		return {"ok": false, "message": "No Skeleton3D found in scene."}

	var merged_name := String(options.get("merged_node_name", DEFAULT_MERGED_NODE_NAME))
	var exclude_set := _to_string_set(options.get("exclude", []))
	var remove_merged_node := bool(options.get("remove_merged_node", false))
	var restored := 0

	var merged_node := skeleton.get_node_or_null(NodePath(merged_name)) as MeshInstance3D
	if merged_node != null:
		if remove_merged_node:
			skeleton.remove_child(merged_node)
			merged_node.free()
		else:
			merged_node.visible = false
			merged_node.skeleton = NodePath("")

	for child in skeleton.get_children():
		var part := child as MeshInstance3D
		if part == null or String(part.name) == merged_name or exclude_set.has(String(part.name)):
			continue
		if part.skin != null:
			part.visible = true
			part.skeleton = NodePath("..")
			restored += 1

	return {
		"ok": true,
		"message": "Restored %d source part(s) under '%s'." % [restored, String(skeleton.name)],
		"restored_parts": restored,
	}


## Computes the default mesh resource output path `<output_dir>/<rig_name>_mesh.res`.
static func default_mesh_path(output_dir: String, rig_name: String) -> String:
	return output_dir.path_join("%s_mesh.res" % rig_name)


## Computes the default skin resource output path `<output_dir>/<rig_name>_skin.res`.
static func default_skin_path(output_dir: String, rig_name: String) -> String:
	return output_dir.path_join("%s_skin.res" % rig_name)


## Loads `scene_path`, merges its rig, saves `<rig_name>_mesh.res` and `<rig_name>_skin.res`
## (preserving existing resource UIDs), and optionally saves an updated scene (`apply_scene`
## or `output_scene_path`).
static func bake_scene(scene_path: String, options: Dictionary = {}) -> Dictionary:
	var packed := ResourceLoader.load(scene_path, "", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
	if packed == null:
		return {"ok": false, "message": "Failed to load PackedScene: %s" % scene_path}

	var root := packed.instantiate()
	var merged := merge_rig(root, options)
	if not bool(merged.get("ok", false)):
		root.free()
		return merged

	var rig_name := String(options.get("name", "")).strip_edges()
	if rig_name.is_empty():
		rig_name = scene_path.get_file().get_basename()
	var output_dir := String(options.get("output_dir", "")).strip_edges()
	if output_dir.is_empty():
		output_dir = scene_path.get_base_dir().path_join("merged")

	var mesh_out_path := String(options.get("mesh_path", default_mesh_path(output_dir, rig_name)))
	var skin_out_path := String(options.get("skin_path", default_skin_path(output_dir, rig_name)))

	var dir_err := DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(mesh_out_path.get_base_dir()))
	if dir_err != OK and dir_err != ERR_ALREADY_EXISTS:
		root.free()
		return {"ok": false, "message": "Failed to create output directory '%s' (err=%d)." % [mesh_out_path.get_base_dir(), dir_err]}
	dir_err = DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(skin_out_path.get_base_dir()))
	if dir_err != OK and dir_err != ERR_ALREADY_EXISTS:
		root.free()
		return {"ok": false, "message": "Failed to create output directory '%s' (err=%d)." % [skin_out_path.get_base_dir(), dir_err]}

	# Duplicate embedded/internal materials so they survive cleanly outside source .glb/.tscn files.
	# External .tres/.material resources keep their shared reference unless duplicate_external_materials=true.
	var mesh: ArrayMesh = merged["mesh"]
	var dup_external := bool(options.get("duplicate_external_materials", false))
	for s in mesh.get_surface_count():
		var mat := mesh.surface_get_material(s)
		if mat == null:
			continue
		var is_external := not mat.resource_path.is_empty() and not mat.resource_path.contains("::")
		if dup_external or not is_external:
			mesh.surface_set_material(s, mat.duplicate())

	var skin_to_save: Skin = (merged["skin"] as Skin).duplicate()
	var save_err := _save_preserving_uid(mesh, mesh_out_path)
	if save_err == OK:
		save_err = _save_preserving_uid(skin_to_save, skin_out_path)
	if save_err != OK:
		root.free()
		return {"ok": false, "message": "Failed to save merged mesh/skin resources (err=%d)." % save_err}

	var saved_scene_path := ""
	var output_scene_path := String(options.get("output_scene_path", "")).strip_edges()
	var apply_in_place := bool(options.get("apply_scene", false))
	if not output_scene_path.is_empty() or apply_in_place:
		var target_scene_path := output_scene_path if not output_scene_path.is_empty() else scene_path
		var loaded_mesh := ResourceLoader.load(mesh_out_path, "", ResourceLoader.CACHE_MODE_REPLACE) as ArrayMesh
		var loaded_skin := ResourceLoader.load(skin_out_path, "", ResourceLoader.CACHE_MODE_REPLACE) as Skin
		var apply_opts := options.duplicate()
		apply_opts["mesh_override"] = loaded_mesh if loaded_mesh != null else mesh
		apply_opts["skin_override"] = loaded_skin if loaded_skin != null else skin_to_save
		apply_opts["owner"] = root
		var apply_res := apply_to_scene_root(root, merged, apply_opts)
		if not bool(apply_res.get("ok", false)):
			root.free()
			return apply_res

		var out_scene_dir := target_scene_path.get_base_dir()
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(out_scene_dir))
		var out_packed := PackedScene.new()
		var pack_err := out_packed.pack(root)
		if pack_err != OK:
			root.free()
			return {"ok": false, "message": "Failed to pack updated scene (err=%d)." % pack_err}
		var scene_save_err := _save_preserving_uid(out_packed, target_scene_path)
		if scene_save_err != OK:
			root.free()
			return {"ok": false, "message": "Failed to save scene '%s' (err=%d)." % [target_scene_path, scene_save_err]}
		saved_scene_path = target_scene_path

	root.free()

	return {
		"ok": true,
		"message": merged["message"],
		"rig_name": rig_name,
		"scene_path": scene_path,
		"mesh_path": mesh_out_path,
		"skin_path": skin_out_path,
		"saved_scene_path": saved_scene_path,
		"parts": merged["parts"],
		"stats": merged["stats"],
	}


## Verifies that saved `mesh_path` and `skin_path` match a fresh merge of `scene_path`.
## Useful in CI tests to detect stale baked rigs after editing a character model.
static func verify_sync(
	scene_path: String,
	mesh_path: String,
	skin_path: String,
	options: Dictionary = {}
) -> Dictionary:
	var packed := ResourceLoader.load(scene_path, "", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
	if packed == null:
		return {"ok": false, "message": "Failed to load source scene: %s" % scene_path}

	var root := packed.instantiate()
	var merged := merge_rig(root, options)
	root.free()
	if not bool(merged.get("ok", false)):
		return {"ok": false, "message": "Source rig merge failed: %s" % merged.get("message", "")}

	var saved_mesh := ResourceLoader.load(mesh_path, "", ResourceLoader.CACHE_MODE_IGNORE) as ArrayMesh
	var saved_skin := ResourceLoader.load(skin_path, "", ResourceLoader.CACHE_MODE_IGNORE) as Skin
	if saved_mesh == null:
		return {"ok": false, "message": "Saved merged mesh missing or invalid: %s" % mesh_path}
	if saved_skin == null:
		return {"ok": false, "message": "Saved merged skin missing or invalid: %s" % skin_path}

	var expected_fp := fingerprint(merged["mesh"])
	var actual_fp := fingerprint(saved_mesh)
	if actual_fp != expected_fp:
		return {
			"ok": false,
			"message": "Saved mesh '%s' is out of sync with '%s'. Re-run Rig Mesh Merger." % [mesh_path, scene_path],
			"expected": expected_fp,
			"actual": actual_fp,
		}

	var expected_skin_fp := skin_fingerprint(merged["skin"])
	var actual_skin_fp := skin_fingerprint(saved_skin)
	if actual_skin_fp != expected_skin_fp:
		return {
			"ok": false,
			"message": "Saved skin '%s' is out of sync with '%s'. Re-run Rig Mesh Merger." % [skin_path, scene_path],
		}

	var expected_mesh: ArrayMesh = merged["mesh"]
	for s in expected_mesh.get_surface_count():
		if not materials_equivalent(expected_mesh.surface_get_material(s), saved_mesh.surface_get_material(s)):
			return {
				"ok": false,
				"message": "Material mismatch on surface %d in '%s'. Re-run Rig Mesh Merger." % [s, mesh_path],
			}

	return {
		"ok": true,
		"message": "In sync: %s matches %s (%d surface(s), %d verts)." % [
			mesh_path, scene_path, saved_mesh.get_surface_count(), merged["stats"]["total_vertices"]
		],
		"stats": merged["stats"],
	}


## Loads a JSON batch config file with format:
## {
##   "output_dir": "res://demo/merged",
##   "merged_node_name": "MergedBody",
##   "optimize_skeleton_callback": true,
##   "rigs": [
##     { "name": "dummy", "scene": "res://demo/rigged_dummy.tscn", "exclude": ["Cape"], "output_scene": "..." }
##   ]
## }
static func load_config(config_path: String) -> Dictionary:
	if not FileAccess.file_exists(config_path):
		return {"ok": false, "message": "Config file not found: %s" % config_path}
	var text := FileAccess.get_file_as_string(config_path)
	var parsed: Variant = JSON.parse_string(text)
	if not (parsed is Dictionary):
		return {"ok": false, "message": "Invalid JSON object in config: %s" % config_path}
	var data: Dictionary = parsed
	if not data.has("rigs") or not (data["rigs"] is Array):
		return {"ok": false, "message": "Config '%s' must contain a 'rigs' array." % config_path}
	return {"ok": true, "config": data}


## Runs bake_scene (or verify_sync when `verify_only = true`) across all entries in a config dictionary.
static func run_batch(config: Dictionary, only_name: String = "", verify_only: bool = false) -> Dictionary:
	var defaults := {
		"output_dir": String(config.get("output_dir", "")),
		"merged_node_name": String(config.get("merged_node_name", DEFAULT_MERGED_NODE_NAME)),
		"optimize_skeleton_callback": bool(config.get("optimize_skeleton_callback", true)),
		"apply_scene": bool(config.get("apply_scene", false)),
	}
	var entries: Array = config.get("rigs", [])
	var results: Array[Dictionary] = []
	var failures := 0
	var matched := 0

	for raw_entry in entries:
		if not (raw_entry is Dictionary):
			continue
		var entry: Dictionary = raw_entry
		var scene_path := String(entry.get("scene", "")).strip_edges()
		var rig_name := String(entry.get("name", scene_path.get_file().get_basename())).strip_edges()
		if not only_name.is_empty() and rig_name != only_name:
			continue
		matched += 1

		var opts := defaults.duplicate()
		opts["name"] = rig_name
		if entry.has("output_dir"):
			opts["output_dir"] = String(entry["output_dir"])
		if entry.has("skeleton_path"):
			opts["skeleton_path"] = NodePath(String(entry["skeleton_path"]))
		if entry.has("exclude"):
			opts["exclude"] = entry["exclude"]
		if entry.has("merged_node_name"):
			opts["merged_node_name"] = String(entry["merged_node_name"])
		if entry.has("apply_scene"):
			opts["apply_scene"] = bool(entry["apply_scene"])
		if entry.has("output_scene"):
			opts["output_scene_path"] = String(entry["output_scene"])
		if entry.has("optimize_skeleton_callback"):
			opts["optimize_skeleton_callback"] = bool(entry["optimize_skeleton_callback"])

		var out_dir := String(opts.get("output_dir", ""))
		if out_dir.is_empty():
			out_dir = scene_path.get_base_dir().path_join("merged")
			opts["output_dir"] = out_dir

		var res: Dictionary
		if verify_only:
			var m_path := String(entry.get("mesh_path", default_mesh_path(out_dir, rig_name)))
			var s_path := String(entry.get("skin_path", default_skin_path(out_dir, rig_name)))
			res = verify_sync(scene_path, m_path, s_path, opts)
			res["rig_name"] = rig_name
		else:
			res = bake_scene(scene_path, opts)
			res["rig_name"] = rig_name

		results.append(res)
		if not bool(res.get("ok", false)):
			failures += 1

	if not only_name.is_empty() and matched == 0:
		return {
			"ok": false,
			"message": "No rig named '%s' found in config." % only_name,
			"failures": 1,
			"results": results,
		}

	return {
		"ok": failures == 0,
		"message": "Processed %d rig(s) with %d failure(s)." % [matched, failures],
		"failures": failures,
		"results": results,
	}


## Formats a copy-pasteable headless CLI command reproducing the given options.
static func build_cli_command(scene_path: String, options: Dictionary = {}) -> String:
	var parts: Array[String] = [
		"godot --headless --path . res://addons/rig_mesh_merger/cli/rig_mesh_merge_runner.tscn --quit-after 600 --",
		"--scene=%s" % scene_path,
	]
	var out_dir := String(options.get("output_dir", "")).strip_edges()
	if not out_dir.is_empty():
		parts.append("--out-dir=%s" % out_dir)
	var rig_name := String(options.get("name", "")).strip_edges()
	if not rig_name.is_empty():
		parts.append("--name=%s" % rig_name)
	var skel_path := String(options.get("skeleton_path", "")).strip_edges()
	if not skel_path.is_empty():
		parts.append("--skeleton=%s" % skel_path)
	var exclude: Array = options.get("exclude", [])
	if not exclude.is_empty():
		var exc_str := PackedStringArray()
		for item in exclude:
			exc_str.append(String(item))
		parts.append("--exclude=%s" % ",".join(exc_str))
	var merged_name := String(options.get("merged_node_name", DEFAULT_MERGED_NODE_NAME))
	if merged_name != DEFAULT_MERGED_NODE_NAME and not merged_name.is_empty():
		parts.append("--merged-node=%s" % merged_name)
	var out_scene := String(options.get("output_scene_path", "")).strip_edges()
	if not out_scene.is_empty():
		parts.append("--out-scene=%s" % out_scene)
	elif bool(options.get("apply_scene", false)):
		parts.append("--apply-scene")
	if not bool(options.get("optimize_skeleton_callback", true)):
		parts.append("--no-optimize-skeleton")
	return " ".join(parts)


## Deterministic comparable summary across all surfaces of a merged ArrayMesh:
## vertex count, index count, AABB, format flags, geometry/skin hashes, and LOD entries.
static func fingerprint(mesh: ArrayMesh) -> Dictionary:
	if mesh == null or mesh.get_surface_count() == 0:
		return {}
	var surfaces: Array = []
	for s in mesh.get_surface_count():
		var arrays := mesh.surface_get_arrays(s)
		var verts_str := PackedStringArray()
		for vertex in arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array:
			verts_str.append("%.4f,%.4f,%.4f" % [vertex.x, vertex.y, vertex.z])
		var weights_str := PackedStringArray()
		if arrays[Mesh.ARRAY_WEIGHTS] != null:
			for weight in arrays[Mesh.ARRAY_WEIGHTS]:
				weights_str.append("%.3f" % float(weight))
		var geometry := [
			";".join(verts_str).hash(),
			str(arrays[Mesh.ARRAY_INDEX]).hash(),
			str(arrays[Mesh.ARRAY_BONES]).hash(),
			",".join(weights_str).hash(),
		]
		var lods: Array = []
		var raw := RenderingServer.mesh_get_surface(mesh.get_rid(), s)
		if raw is Dictionary:
			for lod in raw.get("lods", []):
				lods.append(["%.5f" % float(lod["edge_length"]), (lod["index_data"] as PackedByteArray).size()])
		surfaces.append({
			"vertices": mesh.surface_get_array_len(s),
			"indices": mesh.surface_get_array_index_len(s),
			"format": mesh.surface_get_format(s) & KEPT_FORMAT_FLAGS,
			"geometry": geometry,
			"lods": lods,
		})
	var aabb := mesh.get_aabb()
	return {
		"surface_count": mesh.get_surface_count(),
		"aabb": "%.4f,%.4f,%.4f|%.4f,%.4f,%.4f" % [
			aabb.position.x, aabb.position.y, aabb.position.z,
			aabb.size.x, aabb.size.y, aabb.size.z,
		],
		"surfaces": surfaces,
	}


## Deterministic comparable summary of a Skin: bind names, bone indices, and bind poses.
static func skin_fingerprint(skin: Skin) -> Array:
	var result: Array = []
	if skin == null:
		return result
	for index in skin.get_bind_count():
		var pose := skin.get_bind_pose(index)
		result.append([
			String(skin.get_bind_name(index)),
			skin.get_bind_bone(index),
			"%.4f,%.4f,%.4f" % [pose.origin.x, pose.origin.y, pose.origin.z],
			"%.4f,%.4f,%.4f" % [pose.basis.x.x, pose.basis.y.y, pose.basis.z.z],
		])
	return result


## Compares two materials for functional visual equivalence (type, key PBR properties, albedo texture path).
static func materials_equivalent(source: Material, saved: Material) -> bool:
	if source == null or saved == null:
		return source == saved
	if source == saved:
		return true
	if source.get_class() != saved.get_class():
		return false
	var src_base := source as BaseMaterial3D
	var dst_base := saved as BaseMaterial3D
	if src_base == null:
		return true
	for prop in MATERIAL_COMPARE_PROPERTIES:
		if src_base.get(prop) != dst_base.get(prop):
			return false
	var src_tex := src_base.albedo_texture
	var dst_tex := dst_base.albedo_texture
	if src_tex == null or dst_tex == null:
		return src_tex == dst_tex
	return src_tex.resource_path == dst_tex.resource_path


# --- Internal Helpers ---

static func _validate_part(part: MeshInstance3D) -> Dictionary:
	var mesh := part.mesh as ArrayMesh
	if mesh == null:
		return {"ok": false, "message": "Mesh is null or not an ArrayMesh."}
	if mesh.get_surface_count() == 0:
		return {"ok": false, "message": "ArrayMesh has no surfaces."}
	if mesh.get_blend_shape_count() != 0:
		return {"ok": false, "message": "Blend shapes are not supported for rig merging."}
	if not part.transform.is_equal_approx(Transform3D.IDENTITY):
		return {"ok": false, "message": "Non-identity transform relative to Skeleton3D; freeze transform before merging."}
	if part.skin == null:
		return {"ok": false, "message": "Missing Skin resource."}
	for s in mesh.get_surface_count():
		if mesh.surface_get_primitive_type(s) != Mesh.PRIMITIVE_TRIANGLES:
			return {"ok": false, "message": "Surface %d is not PRIMITIVE_TRIANGLES." % s}
		var arrays := mesh.surface_get_arrays(s)
		if arrays[Mesh.ARRAY_BONES] == null or arrays[Mesh.ARRAY_WEIGHTS] == null:
			return {"ok": false, "message": "Surface %d is missing ARRAY_BONES or ARRAY_WEIGHTS." % s}
	return {"ok": true, "message": ""}


static func _unify_skins(parts: Array[MeshInstance3D]) -> Dictionary:
	var first_skin: Skin = parts[0].skin
	var first_fp := skin_fingerprint(first_skin)
	var all_identical := true
	for part in parts:
		if part.skin != first_skin and skin_fingerprint(part.skin) != first_fp:
			all_identical = false
			break

	var remaps: Array = []
	if all_identical:
		for _p in parts:
			remaps.append(PackedInt32Array())
		return {"ok": true, "skin": first_skin, "remaps": remaps, "remapped": false}

	# Merge distinct Skin bind tables into a single unified Skin and record per-part remaps.
	var unified := Skin.new()
	var bind_lookup := {} # key -> unified bind index
	for part in parts:
		var src_skin: Skin = part.skin
		var remap := PackedInt32Array()
		remap.resize(src_skin.get_bind_count())
		for i in src_skin.get_bind_count():
			var bname := String(src_skin.get_bind_name(i))
			var bbone := src_skin.get_bind_bone(i)
			var bpose := src_skin.get_bind_pose(i)
			var bkey := _skin_bind_key(bname, bbone, bpose)
			if not bind_lookup.has(bkey):
				var new_idx := unified.get_bind_count()
				if not bname.is_empty():
					unified.add_named_bind(bname, bpose)
				else:
					unified.add_bind(bbone, bpose)
				bind_lookup[bkey] = new_idx
			remap[i] = int(bind_lookup[bkey])
		remaps.append(remap)

	return {"ok": true, "skin": unified, "remaps": remaps, "remapped": true}


static func _skin_bind_key(bind_name: String, bind_bone: int, pose: Transform3D) -> String:
	return "%s|%d|%.4f,%.4f,%.4f|%.4f,%.4f,%.4f|%.4f,%.4f,%.4f|%.4f,%.4f,%.4f" % [
		bind_name,
		bind_bone,
		pose.origin.x, pose.origin.y, pose.origin.z,
		pose.basis.x.x, pose.basis.x.y, pose.basis.x.z,
		pose.basis.y.x, pose.basis.y.y, pose.basis.y.z,
		pose.basis.z.x, pose.basis.z.y, pose.basis.z.z,
	]


static func _remap_bones(bones_array: Variant, remap: PackedInt32Array) -> Variant:
	if bones_array is PackedInt32Array:
		var out := (bones_array as PackedInt32Array).duplicate()
		for i in out.size():
			var idx := out[i]
			if idx >= 0 and idx < remap.size():
				out[i] = remap[idx]
		return out
	if bones_array is PackedByteArray:
		var out_bytes := (bones_array as PackedByteArray).duplicate()
		for i in out_bytes.size():
			var idx := int(out_bytes[i])
			if idx >= 0 and idx < remap.size():
				out_bytes[i] = remap[idx]
		return out_bytes
	return bones_array


static func _effective_material(part: MeshInstance3D, mesh: ArrayMesh, surface_idx: int) -> Material:
	if part.material_override != null:
		return part.material_override
	var override := part.get_surface_override_material(surface_idx)
	if override != null:
		return override
	return mesh.surface_get_material(surface_idx)


static func _material_key(mat: Material) -> String:
	if mat == null:
		return "null"
	if not mat.resource_path.is_empty() and not mat.resource_path.contains("::"):
		return "path:" + mat.resource_path
	return "id:" + str(mat.get_instance_id())


static func _material_display_name(mat: Material) -> String:
	if mat == null:
		return "default_material"
	if not mat.resource_name.is_empty():
		return mat.resource_name
	if not mat.resource_path.is_empty() and not mat.resource_path.contains("::"):
		return mat.resource_path.get_file().get_basename()
	return mat.get_class()


static func _surface_attribute_signature(mesh: ArrayMesh, surface_idx: int) -> String:
	var arrays := mesh.surface_get_arrays(surface_idx)
	var mask := 0
	for attr_idx in Mesh.ARRAY_MAX:
		if attr_idx == Mesh.ARRAY_INDEX:
			continue
		if arrays[attr_idx] != null:
			mask |= (1 << attr_idx)
	return str(mask)


## Builds unified LOD index buffers across all merged parts for a surface.
## Godot selects the coarsest LOD whose edge length projected onto the screen is
## below the threshold; creating a union of all part edge lengths (grouping nearby
## edge lengths within `lod_ratio`) preserves per-part visual detail at every distance.
static func _merged_lods(part_lods: Array[Dictionary], lod_ratio: float) -> Dictionary:
	var edges: Array[float] = []
	for entry in part_lods:
		for lod in entry["lods"]:
			var edge := float(lod[0])
			if not edges.has(edge):
				edges.append(edge)
	if edges.is_empty():
		return {}
	edges.sort()

	var levels: Array[float] = []
	var group_start := -1.0
	for edge in edges:
		if group_start > 0.0 and edge <= group_start * lod_ratio:
			levels[-1] = edge
		else:
			levels.append(edge)
			group_start = edge

	var result := {}
	for edge in levels:
		var indices := PackedInt32Array()
		for entry in part_lods:
			var chosen: PackedInt32Array = entry["indices"]
			for lod in entry["lods"]:
				if float(lod[0]) > edge:
					break
				chosen = lod[1]
			indices.append_array(chosen)
		result[edge] = indices
	return result


static func _sequential_indices(vertex_count: int) -> PackedInt32Array:
	var result := PackedInt32Array()
	result.resize(vertex_count)
	for i in vertex_count:
		result[i] = i
	return result


static func _offset(indices: PackedInt32Array, base: int) -> PackedInt32Array:
	var result := PackedInt32Array()
	result.resize(indices.size())
	for index in indices.size():
		result[index] = indices[index] + base
	return result


## Godot stores LOD indices as raw bytes: 2 bytes/index when vertex_count <= 65535, else 4 bytes.
static func _decode_indices(data: PackedByteArray, vertex_count: int) -> PackedInt32Array:
	if vertex_count > 65535:
		return data.to_int32_array()
	var result := PackedInt32Array()
	result.resize(data.size() / 2)
	for index in result.size():
		result[index] = data.decode_u16(index * 2)
	return result


## Saves a Resource while preserving any existing .res/.tscn UID so scene references never break.
static func _save_preserving_uid(resource: Resource, path: String) -> int:
	var uid := ResourceUID.INVALID_ID
	if path.begins_with("res://") and ResourceLoader.exists(path):
		uid = ResourceLoader.get_resource_uid(path)
	var error := ResourceSaver.save(resource, path)
	if error == OK and uid != ResourceUID.INVALID_ID:
		ResourceSaver.set_uid(path, uid)
	return error


static func _to_string_set(items: Variant) -> Dictionary:
	var result := {}
	if items is Array or items is PackedStringArray:
		for item in items:
			var text := String(item).strip_edges()
			if not text.is_empty():
				result[text] = true
	return result
