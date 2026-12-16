extends Node
## Deterministic generator for the demo rigged character (`res://demo/rigged_dummy.tscn`).
## Creates 3 PBR materials, a 9-bone Skeleton3D + Skin, 11 separate skinned ArrayMesh
## parts with smooth joint weight blending, and a looping "wave_and_march" AnimationPlayer.
##
## Run headless to regenerate demo assets:
##   godot --headless --path . res://demo/generate_demo_rig.tscn --quit-after 600

const MATERIALS_DIR := "res://demo/materials"
const ASSETS_DIR := "res://demo/assets"
const RIG_SCENE_PATH := "res://demo/rigged_dummy.tscn"


func _ready() -> void:
	var ok := _generate_all()
	print("DEMO RIG GENERATOR: %s" % ("OK" if ok else "FAILED"))
	get_tree().quit(0 if ok else 1)


func _generate_all() -> bool:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(MATERIALS_DIR))
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(ASSETS_DIR))

	# 1. Create and save 3 distinct PBR materials.
	var mat_armor := _make_material("armor_primary", Color(0.20, 0.50, 0.72), 0.35, 0.36)
	var mat_gold := _make_material("accent_gold", Color(0.94, 0.72, 0.22), 0.55, 0.30)
	var mat_cape := _make_material("cape_crimson", Color(0.78, 0.20, 0.24), 0.0, 0.76, BaseMaterial3D.CULL_DISABLED)

	var armor_path := MATERIALS_DIR.path_join("armor_primary.tres")
	var gold_path := MATERIALS_DIR.path_join("accent_gold.tres")
	var cape_path := MATERIALS_DIR.path_join("cape_crimson.tres")
	if ResourceSaver.save(mat_armor, armor_path) != OK:
		return false
	if ResourceSaver.save(mat_gold, gold_path) != OK:
		return false
	if ResourceSaver.save(mat_cape, cape_path) != OK:
		return false

	mat_armor = load(armor_path)
	mat_gold = load(gold_path)
	mat_cape = load(cape_path)

	# 2. Build the rigged scene hierarchy.
	var root := Node3D.new()
	root.name = "RiggedDummy"

	var skeleton := Skeleton3D.new()
	skeleton.name = "CharacterSkeleton"
	root.add_child(skeleton)
	skeleton.owner = root

	# Bone definitions: [name, parent_idx, local_rest_origin]
	# Character faces -Z (Godot standard forward): -X is character's left, +X is right.
	var bone_defs := [
		["Hips", -1, Vector3(0.0, 0.88, 0.0)],
		["Spine", 0, Vector3(0.0, 0.24, 0.0)],
		["Head", 1, Vector3(0.0, 0.44, 0.0)],
		["LeftUpperArm", 1, Vector3(-0.33, 0.28, 0.0)],
		["LeftForearm", 3, Vector3(0.0, -0.32, 0.0)],
		["RightUpperArm", 1, Vector3(0.33, 0.28, 0.0)],
		["RightForearm", 5, Vector3(0.0, -0.32, 0.0)],
		["LeftLeg", 0, Vector3(-0.15, -0.06, 0.0)],
		["RightLeg", 0, Vector3(0.15, -0.06, 0.0)],
	]

	for def in bone_defs:
		var idx := skeleton.add_bone(String(def[0]))
		skeleton.set_bone_parent(idx, int(def[1]))
		skeleton.set_bone_rest(idx, Transform3D(Basis.IDENTITY, def[2] as Vector3))
	skeleton.reset_bone_poses()

	# Build shared Skin with inverse global rest bind poses for all 9 bones.
	var skin := Skin.new()
	for i in skeleton.get_bone_count():
		var rest_global := skeleton.get_bone_global_rest(i)
		skin.add_named_bind(skeleton.get_bone_name(i), rest_global.affine_inverse())

	var skin_path := ASSETS_DIR.path_join("rigged_dummy_skin.res")
	if ResourceSaver.save(skin, skin_path) != OK:
		root.free()
		return false
	skin = load(skin_path)

	# 3. Build 11 separate skinned MeshInstance3D parts across 3 materials.
	var part_specs := [
		# 6 primary armor parts -> will merge into Surface 0
		{
			"name": "Torso",
			"material": mat_armor,
			"mesh": _build_tapered_prism(
				Vector3(0.0, 0.84, 0.0), Vector3(0.0, 1.48, 0.0),
				Vector2(0.22, 0.14), Vector2(0.28, 0.17), 6, _w_torso
			),
		},
		{
			"name": "Helmet",
			"material": mat_armor,
			"mesh": _build_tapered_prism(
				Vector3(0.0, 1.52, 0.0), Vector3(0.0, 1.92, 0.0),
				Vector2(0.16, 0.17), Vector2(0.14, 0.15), 4, _w_head
			),
		},
		{
			"name": "LeftShoulder",
			"material": mat_armor,
			"mesh": _build_tapered_prism(
				Vector3(-0.33, 1.08, 0.0), Vector3(-0.33, 1.46, 0.0),
				Vector2(0.09, 0.09), Vector2(0.125, 0.115), 4, _w_left_shoulder
			),
		},
		{
			"name": "RightShoulder",
			"material": mat_armor,
			"mesh": _build_tapered_prism(
				Vector3(0.33, 1.08, 0.0), Vector3(0.33, 1.46, 0.0),
				Vector2(0.09, 0.09), Vector2(0.125, 0.115), 4, _w_right_shoulder
			),
		},
		{
			"name": "LeftBoot",
			"material": mat_armor,
			"mesh": _build_leg_and_boot(-0.15, 7, 0),
		},
		{
			"name": "RightBoot",
			"material": mat_armor,
			"mesh": _build_leg_and_boot(0.15, 8, 0),
		},
		# 4 gold accent parts -> will merge into Surface 1
		{
			"name": "VisorCrest",
			"material": mat_gold,
			"mesh": _build_visor_and_crest(),
		},
		{
			"name": "ChestEmblem",
			"material": mat_gold,
			"mesh": _build_chest_emblem_and_belt(),
		},
		{
			"name": "LeftForearm",
			"material": mat_gold,
			"mesh": _build_tapered_prism(
				Vector3(-0.33, 0.74, 0.0), Vector3(-0.33, 1.12, 0.0),
				Vector2(0.078, 0.078), Vector2(0.095, 0.095), 4, _w_left_forearm
			),
		},
		{
			"name": "RightForearm",
			"material": mat_gold,
			"mesh": _build_tapered_prism(
				Vector3(0.33, 0.74, 0.0), Vector3(0.33, 1.12, 0.0),
				Vector2(0.078, 0.078), Vector2(0.095, 0.095), 4, _w_right_forearm
			),
		},
		# 1 crimson cloth accessory -> Surface 2 (or skippable via --exclude=Cape)
		{
			"name": "Cape",
			"material": mat_cape,
			"mesh": _build_cape_panel(),
		},
	]

	for spec in part_specs:
		var part_name := String(spec["name"])
		var mesh: ArrayMesh = spec["mesh"]
		var mat: Material = spec["material"]
		mesh.surface_set_material(0, mat)
		mesh.surface_set_name(0, part_name.to_lower())

		var mesh_path := ASSETS_DIR.path_join("%s.res" % part_name.to_snake_case())
		if ResourceSaver.save(mesh, mesh_path) != OK:
			root.free()
			return false
		var loaded_mesh := load(mesh_path) as ArrayMesh

		var mi := MeshInstance3D.new()
		mi.name = part_name
		mi.mesh = loaded_mesh
		mi.skin = skin
		mi.skeleton = NodePath("..")
		skeleton.add_child(mi)
		mi.owner = root

	# 4. Build looping "wave_and_march" AnimationPlayer to showcase skeletal skinning.
	var anim_player := AnimationPlayer.new()
	anim_player.name = "AnimationPlayer"
	root.add_child(anim_player)
	anim_player.owner = root

	var anim_lib := AnimationLibrary.new()
	anim_lib.add_animation("wave_and_march", _build_wave_and_march_animation())
	anim_player.add_animation_library("", anim_lib)
	anim_player.autoplay = "wave_and_march"

	var packed := PackedScene.new()
	if packed.pack(root) != OK:
		root.free()
		return false
	var save_err := ResourceSaver.save(packed, RIG_SCENE_PATH)
	root.free()
	return save_err == OK


func _w_torso(p: Vector3) -> Array:
	var t := clampf((p.y - 0.88) / 0.34, 0.0, 1.0)
	return [[0, 1.0 - t], [1, t]]


func _w_head(_p: Vector3) -> Array:
	return [[2, 1.0]]


func _w_left_shoulder(p: Vector3) -> Array:
	var shoulder_blend := clampf((p.y - 1.38) / 0.14, 0.0, 0.15)
	return [[3, 1.0 - shoulder_blend], [1, shoulder_blend]]


func _w_right_shoulder(p: Vector3) -> Array:
	var shoulder_blend := clampf((p.y - 1.38) / 0.14, 0.0, 0.15)
	return [[5, 1.0 - shoulder_blend], [1, shoulder_blend]]


func _w_left_forearm(p: Vector3) -> Array:
	var elbow := clampf((p.y - 1.02) / 0.12, 0.0, 0.5)
	return [[4, 1.0 - elbow], [3, elbow]]


func _w_right_forearm(p: Vector3) -> Array:
	var elbow := clampf((p.y - 1.02) / 0.12, 0.0, 0.5)
	return [[6, 1.0 - elbow], [5, elbow]]


func _make_material(
	mat_name: String,
	albedo: Color,
	metallic: float,
	roughness: float,
	cull_mode: BaseMaterial3D.CullMode = BaseMaterial3D.CULL_BACK
) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.resource_name = mat_name
	mat.albedo_color = albedo
	mat.metallic = metallic
	mat.roughness = roughness
	mat.cull_mode = cull_mode
	return mat


## Builds a clean segmented 8-sided tapered prism with outward normals, UVs, and skinning weights.
func _build_tapered_prism(
	bottom_center: Vector3,
	top_center: Vector3,
	bottom_half_extents: Vector2,
	top_half_extents: Vector2,
	rings: int,
	weight_fn: Callable,
	sides: int = 8
) -> ArrayMesh:
	var builder := _SkinnedBuilder.new()
	_append_prism(builder, bottom_center, top_center, bottom_half_extents, top_half_extents, rings, weight_fn, sides)
	return builder.commit()


func _build_leg_and_boot(x_center: float, leg_bone: int, hips_bone: int) -> ArrayMesh:
	var builder := _SkinnedBuilder.new()
	var weight_fn := func(p: Vector3) -> Array:
		var hip_blend := clampf((p.y - 0.68) / 0.16, 0.0, 0.35)
		return [[leg_bone, 1.0 - hip_blend], [hips_bone, hip_blend]]
	# Leg shaft
	_append_prism(
		builder,
		Vector3(x_center, 0.14, 0.0),
		Vector3(x_center, 0.82, 0.0),
		Vector2(0.085, 0.085),
		Vector2(0.095, 0.095),
		5,
		weight_fn,
		8
	)
	# Armored boot foot jutting slightly forward (-Z)
	_append_box(
		builder,
		Vector3(x_center, 0.08, -0.045),
		Vector3(0.095, 0.08, 0.14),
		func(_p: Vector3) -> Array: return [[leg_bone, 1.0]]
	)
	return builder.commit()


func _build_visor_and_crest() -> ArrayMesh:
	var builder := _SkinnedBuilder.new()
	var head_w := func(_p: Vector3) -> Array: return [[2, 1.0]]
	# Front visor band facing -Z
	_append_box(builder, Vector3(0.0, 1.72, -0.155), Vector3(0.135, 0.045, 0.03), head_w)
	# Top helmet crest fin
	_append_box(builder, Vector3(0.0, 1.96, 0.0), Vector3(0.028, 0.07, 0.16), head_w)
	return builder.commit()


func _build_chest_emblem_and_belt() -> ArrayMesh:
	var builder := _SkinnedBuilder.new()
	# Raised chest plate diamond facing -Z (Spine bone 1)
	_append_box(
		builder,
		Vector3(0.0, 1.24, -0.175),
		Vector3(0.10, 0.10, 0.025),
		func(_p: Vector3) -> Array: return [[1, 1.0]]
	)
	# Waist belt ring (Hips bone 0 + Spine bone 1)
	_append_box(
		builder,
		Vector3(0.0, 0.90, 0.0),
		Vector3(0.245, 0.045, 0.165),
		func(_p: Vector3) -> Array: return [[0, 0.75], [1, 0.25]]
	)
	return builder.commit()


func _build_cape_panel() -> ArrayMesh:
	var builder := _SkinnedBuilder.new()
	var rows := 6
	var cols := 4
	var top_y := 1.44
	var bot_y := 0.32
	var grid: Array = []

	for r in rows + 1:
		var v := float(r) / float(rows)
		var y := lerpf(top_y, bot_y, v)
		var half_w := lerpf(0.22, 0.34, v)
		var z := lerpf(0.18, 0.30, v) + sin(v * PI) * 0.04
		var row_indices: Array[int] = []
		for c in cols + 1:
			var u := float(c) / float(cols)
			var x := lerpf(-half_w, half_w, u)
			var pos := Vector3(x, y, z)
			var spine_w := clampf(1.0 - v * 0.85, 0.15, 1.0)
			var idx := builder.add_vertex(pos, Vector3(0.0, 0.15, 1.0).normalized(), Vector2(u, v), [
				[1, spine_w],
				[0, 1.0 - spine_w],
			])
			row_indices.append(idx)
		grid.append(row_indices)

	for r in rows:
		for c in cols:
			var a: int = grid[r][c]
			var b: int = grid[r][c + 1]
			var d: int = grid[r + 1][c]
			var e: int = grid[r + 1][c + 1]
			builder.add_tri(a, b, e)
			builder.add_tri(a, e, d)

	return builder.commit()


func _append_prism(
	builder: _SkinnedBuilder,
	bottom_center: Vector3,
	top_center: Vector3,
	bottom_ext: Vector2,
	top_ext: Vector2,
	rings: int,
	weight_fn: Callable,
	sides: int
) -> void:
	var ring_verts: Array = []
	for r in rings + 1:
		var v := float(r) / float(rings)
		var center := bottom_center.lerp(top_center, v)
		var ext := bottom_ext.lerp(top_ext, v)
		var indices: Array[int] = []
		for s in sides:
			var ang := (float(s) / float(sides)) * TAU + (PI / float(sides))
			var dir := Vector3(cos(ang), 0.0, sin(ang))
			var pos := center + Vector3(dir.x * ext.x, 0.0, dir.z * ext.y)
			var normal := Vector3(dir.x / maxf(ext.x, 0.001), 0.0, dir.z / maxf(ext.y, 0.001)).normalized()
			var uv := Vector2(float(s) / float(sides), v)
			indices.append(builder.add_vertex(pos, normal, uv, weight_fn.call(pos)))
		ring_verts.append(indices)

	# Side faces (outward CCW winding in Godot right-handed coordinates)
	for r in rings:
		for s in sides:
			var sn := (s + 1) % sides
			var bl: int = ring_verts[r][s]
			var br: int = ring_verts[r][sn]
			var tl: int = ring_verts[r + 1][s]
			var tr: int = ring_verts[r + 1][sn]
			builder.add_tri(bl, tr, br)
			builder.add_tri(bl, tl, tr)

	# Top cap
	var top_center_idx := builder.add_vertex(top_center, Vector3.UP, Vector2(0.5, 0.5), weight_fn.call(top_center))
	var top_ring: Array[int] = []
	for s in sides:
		var ang := (float(s) / float(sides)) * TAU + (PI / float(sides))
		var pos := top_center + Vector3(cos(ang) * top_ext.x, 0.0, sin(ang) * top_ext.y)
		top_ring.append(builder.add_vertex(pos, Vector3.UP, Vector2(0.5 + cos(ang) * 0.5, 0.5 + sin(ang) * 0.5), weight_fn.call(pos)))
	for s in sides:
		var sn := (s + 1) % sides
		builder.add_tri(top_center_idx, top_ring[sn], top_ring[s])

	# Bottom cap
	var bot_center_idx := builder.add_vertex(bottom_center, Vector3.DOWN, Vector2(0.5, 0.5), weight_fn.call(bottom_center))
	var bot_ring: Array[int] = []
	for s in sides:
		var ang := (float(s) / float(sides)) * TAU + (PI / float(sides))
		var pos := bottom_center + Vector3(cos(ang) * bottom_ext.x, 0.0, sin(ang) * bottom_ext.y)
		bot_ring.append(builder.add_vertex(pos, Vector3.DOWN, Vector2(0.5 + cos(ang) * 0.5, 0.5 + sin(ang) * 0.5), weight_fn.call(pos)))
	for s in sides:
		var sn := (s + 1) % sides
		builder.add_tri(bot_center_idx, bot_ring[s], bot_ring[sn])


func _append_box(
	builder: _SkinnedBuilder,
	center: Vector3,
	half: Vector3,
	weight_fn: Callable
) -> void:
	var faces := [
		[Vector3.RIGHT, Vector3(1, -1, 1), Vector3(1, -1, -1), Vector3(1, 1, -1), Vector3(1, 1, 1)],
		[Vector3.LEFT, Vector3(-1, -1, -1), Vector3(-1, -1, 1), Vector3(-1, 1, 1), Vector3(-1, 1, -1)],
		[Vector3.UP, Vector3(-1, 1, 1), Vector3(1, 1, 1), Vector3(1, 1, -1), Vector3(-1, 1, -1)],
		[Vector3.DOWN, Vector3(-1, -1, -1), Vector3(1, -1, -1), Vector3(1, -1, 1), Vector3(-1, -1, 1)],
		[Vector3.BACK, Vector3(-1, -1, 1), Vector3(1, -1, 1), Vector3(1, 1, 1), Vector3(-1, 1, 1)],
		[Vector3.FORWARD, Vector3(1, -1, -1), Vector3(-1, -1, -1), Vector3(-1, 1, -1), Vector3(1, 1, -1)],
	]
	for face in faces:
		var n: Vector3 = face[0]
		var pts: Array[int] = []
		var uvs := [Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)]
		for i in 4:
			var corner: Vector3 = face[i + 1]
			var pos := center + Vector3(corner.x * half.x, corner.y * half.y, corner.z * half.z)
			pts.append(builder.add_vertex(pos, n, uvs[i], weight_fn.call(pos)))
		builder.add_tri(pts[0], pts[2], pts[1])
		builder.add_tri(pts[0], pts[3], pts[2])


func _build_wave_and_march_animation() -> Animation:
	var anim := Animation.new()
	anim.length = 2.4
	anim.loop_mode = Animation.LOOP_LINEAR

	# Subtle hip vertical bounce
	_add_pos_track(anim, "CharacterSkeleton:Hips", [
		[0.0, Vector3(0.0, 0.88, 0.0)],
		[0.6, Vector3(0.0, 0.93, 0.0)],
		[1.2, Vector3(0.0, 0.88, 0.0)],
		[1.8, Vector3(0.0, 0.93, 0.0)],
		[2.4, Vector3(0.0, 0.88, 0.0)],
	])

	# Spine gentle sway & twist
	_add_rot_track(anim, "CharacterSkeleton:Spine", [
		[0.0, Vector3(0.0, 0.10, -0.06)],
		[1.2, Vector3(0.05, -0.10, 0.06)],
		[2.4, Vector3(0.0, 0.10, -0.06)],
	])

	# Head friendly tilt & look
	_add_rot_track(anim, "CharacterSkeleton:Head", [
		[0.0, Vector3(-0.04, 0.14, -0.08)],
		[1.2, Vector3(0.06, -0.14, 0.08)],
		[2.4, Vector3(-0.04, 0.14, -0.08)],
	])

	# Right arm raised high waving hello!
	_add_rot_track(anim, "CharacterSkeleton:RightUpperArm", [
		[0.0, Vector3(0.20, 0.0, 2.08)],
		[0.6, Vector3(0.24, 0.0, 2.24)],
		[1.2, Vector3(0.20, 0.0, 2.00)],
		[1.8, Vector3(0.24, 0.0, 2.24)],
		[2.4, Vector3(0.20, 0.0, 2.08)],
	])
	_add_rot_track(anim, "CharacterSkeleton:RightForearm", [
		[0.0, Vector3(0.15, 0.0, -0.45)],
		[0.4, Vector3(0.15, 0.0, 0.45)],
		[0.8, Vector3(0.15, 0.0, -0.45)],
		[1.2, Vector3(0.15, 0.0, 0.45)],
		[1.6, Vector3(0.15, 0.0, -0.45)],
		[2.0, Vector3(0.15, 0.0, 0.45)],
		[2.4, Vector3(0.15, 0.0, -0.45)],
	])

	# Left arm relaxed marching swing
	_add_rot_track(anim, "CharacterSkeleton:LeftUpperArm", [
		[0.0, Vector3(0.45, 0.0, -0.18)],
		[1.2, Vector3(-0.45, 0.0, -0.18)],
		[2.4, Vector3(0.45, 0.0, -0.18)],
	])
	_add_rot_track(anim, "CharacterSkeleton:LeftForearm", [
		[0.0, Vector3(-0.35, 0.0, 0.0)],
		[1.2, Vector3(-0.65, 0.0, 0.0)],
		[2.4, Vector3(-0.35, 0.0, 0.0)],
	])

	# Alternating marching legs
	_add_rot_track(anim, "CharacterSkeleton:LeftLeg", [
		[0.0, Vector3(-0.42, 0.0, 0.0)],
		[1.2, Vector3(0.42, 0.0, 0.0)],
		[2.4, Vector3(-0.42, 0.0, 0.0)],
	])
	_add_rot_track(anim, "CharacterSkeleton:RightLeg", [
		[0.0, Vector3(0.42, 0.0, 0.0)],
		[1.2, Vector3(-0.42, 0.0, 0.0)],
		[2.4, Vector3(0.42, 0.0, 0.0)],
	])

	return anim


func _add_pos_track(anim: Animation, path: String, keys: Array) -> void:
	var track := anim.add_track(Animation.TYPE_POSITION_3D)
	anim.track_set_path(track, NodePath(path))
	for k in keys:
		anim.position_track_insert_key(track, float(k[0]), k[1] as Vector3)


func _add_rot_track(anim: Animation, path: String, keys: Array) -> void:
	var track := anim.add_track(Animation.TYPE_ROTATION_3D)
	anim.track_set_path(track, NodePath(path))
	for k in keys:
		var euler: Vector3 = k[1]
		anim.rotation_track_insert_key(track, float(k[0]), Quaternion.from_euler(euler))


class _SkinnedBuilder:
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var bones := PackedInt32Array()
	var weights := PackedFloat32Array()
	var indices := PackedInt32Array()

	func add_vertex(pos: Vector3, normal: Vector3, uv: Vector2, influences: Array) -> int:
		var idx := vertices.size()
		vertices.append(pos)
		normals.append(normal.normalized())
		uvs.append(uv)

		var b := [0, 0, 0, 0]
		var w := [0.0, 0.0, 0.0, 0.0]
		var total := 0.0
		var count := mini(influences.size(), 4)
		for i in count:
			b[i] = int(influences[i][0])
			w[i] = maxf(float(influences[i][1]), 0.0)
			total += w[i]
		if total <= 0.0001:
			w[0] = 1.0
		else:
			for i in 4:
				w[i] /= total
		for i in 4:
			bones.append(b[i])
			weights.append(w[i])
		return idx

	func add_tri(a: int, b: int, c: int) -> void:
		indices.append(a)
		indices.append(b)
		indices.append(c)

	func commit() -> ArrayMesh:
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = vertices
		arrays[Mesh.ARRAY_NORMAL] = normals
		arrays[Mesh.ARRAY_TEX_UV] = uvs
		arrays[Mesh.ARRAY_BONES] = bones
		arrays[Mesh.ARRAY_WEIGHTS] = weights
		arrays[Mesh.ARRAY_INDEX] = indices
		var mesh := ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		return mesh
