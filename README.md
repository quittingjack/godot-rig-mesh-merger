# Godot Rig Mesh Merger

**Cut character draw calls by 70–90% in Godot 4 without breaking `Skeleton3D` animations.**

`godot-rig-mesh-merger` is a standalone Godot 4.7+ Editor plugin, reusable GDScript API (`RigMeshMerger`), and headless CLI batch tool that combines multiple skinned `MeshInstance3D` parts under a `Skeleton3D` into a single `ArrayMesh` + `Skin` resource.

![Side-by-side comparison of an original 11-mesh rigged character vs a merged 1-mesh rig](docs/demo_comparison.png)

---

## Why This Tool Exists (Plain-English Overview)

Modular 3D character packs (such as glTF/FBX knights, workers, or customizable avatars) usually export every body part—helmet, torso, shoulders, forearms, legs, boots, accessories—as a **separate `MeshInstance3D`** under the same `Skeleton3D`.

That looks clean in your scene tree, but it is expensive at runtime:
- A character with **11 skinned parts** submits **11 draw calls** in the main camera pass **plus 11 draw calls per directional shadow cascade** (up to **44–55 draw calls for one character!**).
- Multiply that by 100 NPCs or units on screen and character rendering quickly dominates your frame budget.
- On top of that, every active `Skeleton3D` ticks a modifier callback every frame by default even when you have no `SkeletonModifier3D` nodes attached.

### What Rig Mesh Merger Does
1. **Merges geometry by material & vertex format:** All skinned parts sharing the same material are combined into **one surface** on a single `ArrayMesh`. Parts with different materials become separate surfaces on that same `ArrayMesh`.
   - *Demo result:* **11 `MeshInstance3D` nodes / 11 surfaces → 1 `MeshInstance3D` (`MergedBody`) / 3 surfaces (-73% draw calls per pass)**, or **10 → 2 surfaces (-80%)** when excluding `Cape`.
   - If all your parts share a single texture atlas material, **N parts collapse down to 1 single draw call**.
2. **Preserves full skeletal animation:** Vertex positions, normals, tangents, UVs, vertex colors, smooth multi-bone `ARRAY_BONES` / `ARRAY_WEIGHTS`, `Skin` bind poses (including automatic unification + bone remapping if parts use distinct `Skin` resources), and mesh **LOD levels** are preserved verbatim.
3. **Keeps your workflow non-destructive:** Original parts stay in the `.tscn` (hidden with `visible = false` and `skeleton = NodePath("")` so they consume zero GPU or skinning CPU), while `MergedBody` renders with `skeleton = NodePath("..")`. You can re-merge after updating a `.glb` or click **Restore Source Parts** at any time.
4. **Preserves Resource UIDs & supports CI sync checks:** Re-baking keeps existing `.res` UIDs intact so scene references never break, and `--verify` catches stale merged meshes in CI if someone edits a source model without re-merging.

---

## 60-Second Quick Start

### Option A — Run the Live Side-by-Side Demo (Fastest)
1. Open `project.godot` in **Godot 4.7+** (GL Compatibility renderer).
2. Press **F5** (Play) to launch `res://demo/demo_scene.tscn`.
3. Watch both animated characters wave and march in lockstep:
   - **Left:** `demo/rigged_dummy.tscn` — **11 `MeshInstance3D` nodes / 11 surfaces**.
   - **Right:** `demo/rigged_dummy_merged.tscn` — **1 `MeshInstance3D` (`MergedBody`) / 3 surfaces (-73%)**.
4. Click **Original Only** vs **Merged Only** in the top HUD bar to watch the live **Frame Draw Calls (incl. shadows)** counter drop in real time! You can also toggle **Pause** and **Slow-Mo** to inspect smooth joint deformation.

### Option B — Try the Editor Plugin UI
1. In the Godot Editor, open `res://demo/rigged_dummy.tscn`.
2. Open the **Rig Mesh Merger** dock on the right panel (or click **Project → Tools → Rig Mesh Merger...**).
3. Click **Use Active Scene** — the dock lists the `CharacterSkeleton` (9 bones) and all 11 skinned parts.
4. Try unchecking **Cape** in the checklist and watch **4. Before / After Impact** update live (`10 -> 1` nodes, `10 -> 2` surfaces, `-80%`).
5. Pick **Save Copy (`<name>_merged.tscn`)** in **Scene Update** and click **Merge Rig Meshes**!

### Option C — Run One CLI Command (Headless / AI Agent)
Run the included batch config against the demo rig from your terminal (PowerShell or bash):

```powershell
godot --headless --path . res://addons/rig_mesh_merger/cli/rig_mesh_merge_runner.tscn --quit-after 600 -- --config=res://demo/rig_merge_config.json
```

Verify the saved `.res` files are in sync with the source scene:

```powershell
godot --headless --path . res://addons/rig_mesh_merger/cli/rig_mesh_merge_runner.tscn --quit-after 600 -- --config=res://demo/rig_merge_config.json --verify
```

*(Replace `godot` with your Godot 4.7 binary path, e.g., `D:\Godot_v4.7.2-stable_win64_console.exe` on Windows for console output.)*

---

## Editor UI Walkthrough

Once enabled (**Project → Project Settings → Plugins → Rig Mesh Merger**), the **Rig Mesh Merger** dock appears in the right dock area (and under **Project → Tools → Rig Mesh Merger...**).

| Section | Control | What It Does |
| :--- | :--- | :--- |
| **1. Target Rig Scene** | Scene path + **Browse...** | Choose any `.tscn` or `.scn` containing a `Skeleton3D`. |
| | **Use Active Scene** | Targets the scene currently open in the 3D Editor. |
| | **Inspect Rig** | Scans the scene for `Skeleton3D` nodes and eligible skinned `MeshInstance3D` children without modifying anything. |
| **2. Skeleton & Skinned Parts** | **Skeleton:** dropdown | Select which `Skeleton3D` to merge if a scene contains more than one. |
| | Part checklist + **All** / **None** | Every direct `MeshInstance3D` child under the skeleton is listed with its triangle count and material name. Uncheck optional parts (e.g., toggleable capes, weapons, or helmets) to exclude them from the merged body. |
| **3. Output & Options** | **Output Dir:** + **Browse...** | Where `<name>_mesh.res` and `<name>_skin.res` are saved (defaults to `<scene_dir>/merged`). |
| | **Merged Node:** | Name of the combined `MeshInstance3D` node added under `Skeleton3D` (default: `MergedBody`). |
| | **Scene Update:** | Choose **Apply to Scene In-Place** (updates the live editor scene or file on disk), **Save Copy (`<name>_merged.tscn`)** (non-destructive copy), or **Save .res Resources Only**. |
| | **Set Skeleton modifier callback to Manual (if unused)** | Sets `modifier_callback_mode_process = MANUAL` when the skeleton has no `SkeletonModifier3D` children, avoiding per-frame idle ticks while keeping animations and skinning fully active. |
| **4. Before / After Impact** | Live stats card | Displays before/after MeshInstance3D count, surface/draw-call reduction %, total vertices/triangles/bone binds, and per-surface material breakdown. |
| **Actions** | **Merge Rig Meshes** | Merges checked parts, writes `_mesh.res` & `_skin.res` (preserving existing UIDs), and applies the chosen Scene Update mode. |
| | **Verify Sync** | Re-merges in memory and checks fingerprints against the saved `.res` files to confirm nothing is stale. |
| | **Restore Source Parts** | Re-shows and rebinds all source parts (`visible = true`, `skeleton = NodePath("..")`) and hides `MergedBody`. |
| | **Copy CLI Command** | Copies the exact headless CLI command matching your current UI settings to the clipboard—handy for CI scripts or AI agents. |

---

## CLI & AI-Agent Automation

The headless runner lives at `res://addons/rig_mesh_merger/cli/rig_mesh_merge_runner.tscn`. Always pass `--quit-after 600` as a safety fuse when invoking Godot from scripts or AI agents.

### Print CLI Help
```powershell
godot --headless --path . res://addons/rig_mesh_merger/cli/rig_mesh_merge_runner.tscn --quit-after 600 -- --help
```

### Merge a Single Character Scene
```powershell
godot --headless --path . res://addons/rig_mesh_merger/cli/rig_mesh_merge_runner.tscn --quit-after 600 -- `
  --scene=res://demo/rigged_dummy.tscn `
  --out-dir=res://demo/merged `
  --exclude=Cape `
  --out-scene=res://demo/rigged_dummy_merged.tscn
```

### Batch-Merge Multiple Characters with a JSON Config
Create a manifest like `res://demo/rig_merge_config.json`:

```json
{
  "output_dir": "res://demo/merged",
  "merged_node_name": "MergedBody",
  "optimize_skeleton_callback": true,
  "rigs": [
    {
      "name": "rigged_dummy",
      "scene": "res://demo/rigged_dummy.tscn",
      "output_scene": "res://demo/rigged_dummy_merged.tscn",
      "exclude": []
    }
  ]
}
```

Run the whole batch (or one entry with `--only=<name>`):

```powershell
godot --headless --path . res://addons/rig_mesh_merger/cli/rig_mesh_merge_runner.tscn --quit-after 600 -- --config=res://demo/rig_merge_config.json
godot --headless --path . res://addons/rig_mesh_merger/cli/rig_mesh_merge_runner.tscn --quit-after 600 -- --config=res://demo/rig_merge_config.json --only=rigged_dummy
```

### CI Sync Gate (`--verify`)
Returns exit code `0` if every baked `_mesh.res` and `_skin.res` matches a fresh merge of its source scene, or exit code `1` if any rig is stale:

```powershell
godot --headless --path . res://addons/rig_mesh_merger/cli/rig_mesh_merge_runner.tscn --quit-after 600 -- --config=res://demo/rig_merge_config.json --verify
```

### All Supported CLI Flags

| Flag | Description |
| :--- | :--- |
| `--scene=<res://...tscn>` | Single rigged character scene to merge. |
| `--out-dir=<res://...>` | Output folder for `<name>_mesh.res` & `<name>_skin.res` (default: `<scene_dir>/merged`). |
| `--name=<rig_name>` | Output filename stem (default: scene basename). |
| `--skeleton=<NodePath>` | Explicit `Skeleton3D` path relative to scene root (auto-detected if omitted). |
| `--exclude=<PartA,PartB>` | Comma-separated `MeshInstance3D` part names to skip. |
| `--merged-node=<NodeName>` | Name of the merged node created under `Skeleton3D` (default: `MergedBody`). |
| `--apply-scene` | Update `--scene` in-place (hides source parts and attaches `MergedBody`). |
| `--out-scene=<res://...tscn>` | Write a merged copy to a new `.tscn` without touching the original scene. |
| `--no-optimize-skeleton` | Leave `Skeleton3D.modifier_callback_mode_process` unchanged. |
| `--config=<res://...json>` | Batch-process all rigs listed in a JSON config file. |
| `--only=<rig_name>` | Filter `--config` to one named entry. |
| `--verify` | Verify saved `.res` files match source scene(s) without overwriting files. |
| `--help`, `-h` | Print CLI usage help and exit `0`. |

---

## Using in Your Own Godot 4 Project

### Installation
1. Copy `addons/rig_mesh_merger/` into your project's `addons/` folder.
2. Open **Project → Project Settings → Plugins** and enable **Rig Mesh Merger**.

### Preparing Your Own glTF / FBX Characters
1. Create an inherited `.tscn` from your imported `.glb` / `.fbx` (or author a scene with a `Skeleton3D` and skinned `MeshInstance3D` children).
2. Open the scene and click **Use Active Scene** in the **Rig Mesh Merger** dock.
3. Uncheck any parts you plan to toggle dynamically at runtime (such as swappable weapons, cloaks, or hats) so they stay separate.
4. Click **Merge Rig Meshes** (with **Apply to Scene In-Place** or **Save Copy**).
5. **Save your scene (`Ctrl+S`)** if you applied in-place to an open scene.

### Using the GDScript API Directly (`RigMeshMerger`)
```gdscript
# 1. Inspect a rig scene
var root := (load("res://demo/rigged_dummy.tscn") as PackedScene).instantiate()
var info := RigMeshMerger.inspect_rig(root)
print("Surfaces before: %d -> predicted after: %d" % [info["before_surfaces"], info["predicted_surfaces"]])

# 2. Merge in memory
var merged := RigMeshMerger.merge_rig(root, {"exclude": ["Cape"]})
if merged["ok"]:
    RigMeshMerger.apply_to_scene_root(root, merged)
root.free()

# 3. Or bake to disk (.res mesh + skin + optional scene)
var baked := RigMeshMerger.bake_scene("res://demo/rigged_dummy.tscn", {
    "output_dir": "res://demo/merged",
    "output_scene_path": "res://demo/rigged_dummy_merged.tscn",
})
```

---

## Running the Automated Test Suite

The test suite (`res://tests/run_tests.tscn`) verifies rig inspection, multi-material surface grouping, exclude filtering, single-surface collapse, distinct `Skin` unification + bone-index remapping, exact CPU linear-blend-skinning deformation equivalence across animation timestamps, baking & sync verification, apply/unmerge round-trips, validation errors, and JSON config parsing:

```powershell
godot --headless --path . res://tests/run_tests.tscn --quit-after 600
```

Expected result: `=== RESULT: 53 passed, 0 failed ===` with exit code `0`.

---

## Project Layout

```text
godot-rig-mesh-merger/
├── addons/rig_mesh_merger/
│   ├── plugin.cfg                    # Godot EditorPlugin manifest
│   ├── plugin.gd                     # Registers dock & Project -> Tools menu item
│   ├── rig_mesh_merger.gd            # Core reusable RigMeshMerger API (class_name)
│   ├── ui/rig_mesh_merger_dock.gd    # Interactive English Editor UI dock
│   └── cli/
│       ├── rig_mesh_merge_runner.tscn
│       └── rig_mesh_merge_runner.gd  # Headless CLI batch & verify runner
├── demo/
│   ├── demo_scene.tscn               # Side-by-side live animated showcase (main_scene)
│   ├── demo_scene.gd                 # View toggles, animation controls & live GPU stats
│   ├── rigged_dummy.tscn             # Original 11-part skinned character (9 bones)
│   ├── rigged_dummy_merged.tscn      # Merged 1-node / 3-surface output generated by CLI
│   ├── rig_merge_config.json         # Example batch manifest
│   ├── generate_demo_rig.tscn/.gd    # Deterministic procedural generator for demo assets
│   ├── assets/                       # Source part ArrayMesh & Skin resources
│   ├── materials/                    # 3 PBR StandardMaterial3D demo materials
│   └── merged/                       # Pre-baked rigged_dummy_mesh.res & _skin.res
├── tests/
│   ├── run_tests.tscn                # Headless automated test entry point
│   └── test_rig_mesh_merger.gd       # 53 assertions covering geometry, skinning & CLI
├── docs/demo_comparison.png          # Visual showcase screenshot
├── icon.svg
├── LICENSE                           # MIT License
└── project.godot                     # Godot 4.7 project with plugin pre-enabled
```

---

## Troubleshooting FAQ

**My merged character stands in a T-pose and doesn't animate!**
- Check the `MergedBody` node's **Skeleton** property in the Inspector: it **must** be set to `..` (`NodePath("..")`) pointing to its parent `Skeleton3D`. Programmatically created `MeshInstance3D` nodes default to an empty skeleton path; `RigMeshMerger.apply_to_scene_root()` sets this automatically, so if you wire up `_mesh.res` and `_skin.res` manually, make sure to assign `skeleton = NodePath("..")` and `skin = <rig>_skin.res`.

**Why did I get `"Non-identity transform relative to Skeleton3D"`?**
- Skinned `MeshInstance3D` parts share the skeleton's coordinate space via their `Skin` inverse bind poses. If a child `MeshInstance3D` has a non-zero position/rotation/scale offset relative to `Skeleton3D`, freeze/apply transforms in Blender (or your DCC tool) before exporting to glTF.

**Why does my merged mesh still have 2 or 3 surfaces instead of 1?**
- In any GPU renderer, one draw call can bind one `Material`. Parts sharing the **same material** (and vertex format) merge into **one surface**; parts with distinct materials become separate surfaces on the single `ArrayMesh`. To get down to 1 single surface, bake your character parts onto a shared texture atlas material in your 3D tool.

**What about LODs generated during glTF import?**
- `RigMeshMerger` reads every surface's LOD index buffers via `RenderingServer.mesh_get_surface()` and builds unified merged LOD levels (grouping nearby edge thresholds within `DEFAULT_LOD_EDGE_MERGE_RATIO = 1.05`). Note that Godot's `--headless` dummy renderer does not populate GPU LOD buffers on some setups; if your `.glb` relies on imported LODs, run the merge from the Editor UI or a windowed Godot session rather than `--headless`.

**I added a `SkeletonModifier3D` (e.g., IK or LookAt) and it stopped running after merging!**
- By default, **Set Skeleton modifier callback to Manual** sets `modifier_callback_mode_process = MANUAL` only when no `SkeletonModifier3D` children exist at merge time. If you add a `SkeletonModifier3D` later, change the skeleton's `Modifier Callback Mode Process` back to **Idle** in the Inspector (or pass `--no-optimize-skeleton` in CLI).

**I updated my `.glb` model — how do I update the merged mesh?**
- Just click **Merge Rig Meshes** again (or re-run the CLI command). Because original source parts remain hidden inside the scene and `RigMeshMerger` preserves existing `.res` UIDs, re-baking cleanly updates `_mesh.res` and `_skin.res` in place without breaking scene references.

---

## License

MIT License — see [LICENSE](LICENSE).
