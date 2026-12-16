@tool
extends EditorPlugin
## Godot EditorPlugin registering the Rig Mesh Merger dock and Project -> Tools menu entry.

const DockScript := preload("res://addons/rig_mesh_merger/ui/rig_mesh_merger_dock.gd")
const TOOL_MENU_LABEL := "Rig Mesh Merger..."

var _dock: Control


func _enter_tree() -> void:
	_dock = DockScript.new()
	_dock.name = "Rig Mesh Merger"
	add_control_to_dock(DOCK_SLOT_RIGHT_UL, _dock)
	add_tool_menu_item(TOOL_MENU_LABEL, _on_tool_menu_pressed)
	if not scene_changed.is_connected(_on_scene_changed):
		scene_changed.connect(_on_scene_changed)


func _exit_tree() -> void:
	if scene_changed.is_connected(_on_scene_changed):
		scene_changed.disconnect(_on_scene_changed)
	remove_tool_menu_item(TOOL_MENU_LABEL)
	if is_instance_valid(_dock):
		remove_control_from_docks(_dock)
		_dock.queue_free()
	_dock = null


func _on_tool_menu_pressed() -> void:
	if not is_instance_valid(_dock):
		return
	var parent := _dock.get_parent()
	if parent is TabContainer:
		var tabs := parent as TabContainer
		var idx := tabs.get_tab_idx_from_control(_dock)
		if idx >= 0:
			tabs.current_tab = idx
	if _dock.has_method("focus_from_menu"):
		_dock.call("focus_from_menu")


func _on_scene_changed(scene_root: Node) -> void:
	if is_instance_valid(_dock) and _dock.has_method("on_editor_scene_changed"):
		_dock.call("on_editor_scene_changed", scene_root)
