extends RefCounted
# A project may make every warning an error, and that would count for this script too.
@warning_ignore_start("untyped_declaration", "inferred_declaration", "unsafe_property_access", "unsafe_method_access")
@warning_ignore_start("unsafe_cast", "unsafe_call_argument", "return_value_discarded", "missing_await", "integer_division")
@warning_ignore_start("narrowing_conversion", "unused_parameter", "unused_signal", "unused_variable", "standalone_ternary")
@warning_ignore_start("shadowed_variable", "shadowed_variable_base_class", "shadowed_global_identifier")
@warning_ignore_start("int_as_enum_without_cast", "int_as_enum_without_match", "incompatible_ternary")
@warning_ignore_start("redundant_await", "unused_private_class_variable", "confusable_local_declaration", "confusable_local_usage")
# Zero-code visual debug overlays for `gdblood play overlay <list|off>`.
# All injected overlay nodes live inside `_GdBloodPlayOverlay` so `look`, `changed`, `tree`,
# `handles`, `turn`, and `audit` ignore them automatically while `shot` captures them when enabled.

const BUILTIN_OVERLAYS := ["wireframe", "overdraw", "collisions", "bounds", "ui-boxes", "clearance"]
const OVERLAY_2D_NAME := "DebugOverlays2D"
const OVERLAY_3D_NAME := "DebugOverlays3D"
const MAX_WIREFRAME_TRIS := 15000

var play: SceneTree
var _active_builtin: Array[String] = []
var _active_custom: Array[String] = []
var _custom_providers: Dictionary = {}  # overlay_name -> Array[Node]
var _saved_debug_draw: int = -1
var _canvas_2d: Control = null
var _root_3d: Node3D = null
var _refreshing := false


class Overlay2DCanvas extends Control:
	var ui_boxes: Array[Dictionary] = []
	var bounds_polys: Array[PackedVector2Array] = []
	var collision_polys: Array[PackedVector2Array] = []
	var collision_lines: Array[Array] = []

	func _draw() -> void:
		_paint_into(get_canvas_item())

	func render_now() -> void:
		var ci := get_canvas_item()
		RenderingServer.canvas_item_clear(ci)
		_paint_into(ci)

	func _paint_into(ci: RID) -> void:
		var font: Font = ThemeDB.fallback_font
		var font_size := 11
		var ascent := font.get_ascent(font_size)
		var vp_size := get_viewport_rect().size
		if vp_size.x <= 0.0 or vp_size.y <= 0.0:
			vp_size = size

		var bounds_col := PackedColorArray([Color(1.0, 0.78, 0.15, 0.95)])
		for poly in bounds_polys:
			if poly.size() >= 2:
				RenderingServer.canvas_item_add_polyline(ci, poly, bounds_col, 2.0)

		var col_col := PackedColorArray([Color(0.15, 0.95, 0.55, 0.95)])
		for poly in collision_polys:
			if poly.size() >= 2:
				RenderingServer.canvas_item_add_polyline(ci, poly, col_col, 2.0)

		var line_col := Color(0.15, 0.95, 0.55, 0.95)
		for seg in collision_lines:
			if seg.size() == 2:
				RenderingServer.canvas_item_add_line(ci, seg[0], seg[1], line_col, 2.0)

		for box in ui_boxes:
			var rect: Rect2 = box["rect"]
			var col: Color = box["color"]
			var label: String = box["label"]
			var t := 2.0
			RenderingServer.canvas_item_add_rect(ci, Rect2(rect.position.x, rect.position.y, rect.size.x, minf(t, rect.size.y)), col)
			RenderingServer.canvas_item_add_rect(ci, Rect2(rect.position.x, maxf(rect.position.y, rect.end.y - t), rect.size.x, minf(t, rect.size.y)), col)
			RenderingServer.canvas_item_add_rect(ci, Rect2(rect.position.x, rect.position.y, minf(t, rect.size.x), rect.size.y), col)
			RenderingServer.canvas_item_add_rect(ci, Rect2(maxf(rect.position.x, rect.end.x - t), rect.position.y, minf(t, rect.size.x), rect.size.y), col)
			if not label.is_empty():
				var text_sz := font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size)
				var bx := clampf(rect.position.x, 2.0, maxf(2.0, vp_size.x - text_sz.x - 8.0))
				var by := clampf(rect.position.y, 2.0, maxf(2.0, vp_size.y - text_sz.y - 4.0))
				var bg := Rect2(bx, by, text_sz.x + 6.0, text_sz.y + 2.0)
				RenderingServer.canvas_item_add_rect(ci, bg, Color(0.05, 0.07, 0.10, 0.85))
				font.draw_string(ci, Vector2(bx + 3.0, by + ascent + 1.0), label, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size, col)


func has_active() -> bool:
	return not _active_builtin.is_empty() or not _active_custom.is_empty()


func cmd_overlay(rest: String) -> void:
	var trimmed := rest.strip_edges()
	if trimmed.is_empty() or trimmed == "status" or trimmed == "list":
		var active := _all_active()
		play.reply.value = {
			"active": active,
			"builtin": _active_builtin.duplicate(),
			"custom": _active_custom.duplicate(),
			"available": BUILTIN_OVERLAYS.duplicate(),
		}
		if active.is_empty():
			play.reply.text = "overlays: off (available: %s)" % ", ".join(BUILTIN_OVERLAYS)
		else:
			play.reply.text = "overlays active: %s" % ", ".join(active)
		return

	var requested := _parse_overlay_names(trimmed)
	if requested.is_empty():
		play.reply.error = "write it as: overlay <list|off> (e.g. overlay ui-boxes,bounds or overlay off)"
		return

	if requested.size() == 1 and requested[0] in ["off", "none", "clear"]:
		var prev := _all_active()
		var had_custom := not _active_custom.is_empty()
		cleanup()
		if had_custom:
			await play.frames(1)
		play.reply.value = {"active": [], "disabled": prev}
		play.reply.text = "overlays off" if prev.is_empty() else "overlays off (cleared: %s)" % ", ".join(prev)
		return

	for name in requested:
		if name in ["off", "none", "clear"]:
			play.reply.error = "`overlay off` cannot be combined with other overlays"
			return

	var new_builtin: Array[String] = []
	var new_custom: Array[String] = []
	for name in requested:
		if name in BUILTIN_OVERLAYS:
			if not (name in new_builtin):
				new_builtin.append(name)
		else:
			if not (name in new_custom):
				new_custom.append(name)

	# Validate custom overlays before tearing down current state so failed requests fail cleanly.
	var providers := _find_overlay_providers()
	var activated_custom: Dictionary = {}
	for cname in new_custom:
		var matched_nodes: Array[Node] = []
		for provider in providers:
			if not is_instance_valid(provider):
				continue
			var res: Variant = provider.call("gdblood_overlay", cname, true)
			if res is bool and res:
				matched_nodes.append(provider)
		if matched_nodes.is_empty():
			# Roll back any custom overlays already enabled during this call.
			for rolled_name in activated_custom:
				for p in activated_custom[rolled_name]:
					if is_instance_valid(p):
						p.call("gdblood_overlay", rolled_name, false)
			var hint := ""
			if providers.is_empty():
				hint = " No node in group `gdblood_overlay_provider` (or current scene) implements `gdblood_overlay(name, enabled)`."
			else:
				hint = " Checked %d provider(s), none returned true for `%s`." % [providers.size(), cname]
			play.reply.error = "unknown overlay `%s` (built-in: %s).%s" % [cname, ", ".join(BUILTIN_OVERLAYS), hint]
			return
		activated_custom[cname] = matched_nodes

	# Disable previously active custom overlays not in the new set.
	var custom_changed := not activated_custom.is_empty()
	for old_custom in _active_custom:
		if not (old_custom in new_custom):
			custom_changed = true
			for p in _custom_providers.get(old_custom, []):
				if is_instance_valid(p):
					p.call("gdblood_overlay", old_custom, false)
			_custom_providers.erase(old_custom)

	for cname in activated_custom:
		_custom_providers[cname] = activated_custom[cname]
	_active_custom = new_custom
	_active_builtin = new_builtin

	var stats := _apply_builtin_overlays()
	if custom_changed:
		await play.frames(1)
	var active := _all_active()
	var out := {
		"active": active,
		"builtin": _active_builtin.duplicate(),
		"custom": _active_custom.duplicate(),
		"stats": stats,
	}
	play.reply.value = out
	play.reply.text = "overlays active: %s" % ", ".join(active)


func refresh_if_active() -> void:
	if _refreshing or _active_builtin.is_empty():
		return
	_refreshing = true
	_apply_builtin_overlays()
	_refreshing = false


func cleanup() -> void:
	# Restore viewport debug draw mode.
	if _saved_debug_draw >= 0 and play != null and play.root != null and is_instance_valid(play.root):
		play.root.debug_draw = _saved_debug_draw
	_saved_debug_draw = -1

	# Disable any active custom overlays on their providers.
	for cname in _active_custom:
		for p in _custom_providers.get(cname, []):
			if is_instance_valid(p):
				p.call("gdblood_overlay", cname, false)
	_active_custom.clear()
	_custom_providers.clear()
	_active_builtin.clear()

	_free_overlay_nodes()
	if play != null and play.dvr != null:
		play.dvr.maybe_free_overlay_layer()


func _all_active() -> Array[String]:
	var out: Array[String] = []
	out.append_array(_active_builtin)
	out.append_array(_active_custom)
	return out


func _parse_overlay_names(text: String) -> Array[String]:
	var out: Array[String] = []
	for chunk in text.split(",", false):
		for tok in chunk.strip_edges().split(" ", false):
			var clean := tok.strip_edges().to_lower()
			if clean.begins_with("\"") and clean.ends_with("\"") and clean.length() >= 2:
				clean = clean.substr(1, clean.length() - 2)
			elif clean.begins_with("'") and clean.ends_with("'") and clean.length() >= 2:
				clean = clean.substr(1, clean.length() - 2)
			if not clean.is_empty():
				out.append(clean)
	return out


func _find_overlay_providers() -> Array[Node]:
	var out: Array[Node] = []
	var seen := {}
	for node in play.get_nodes_in_group("gdblood_overlay_provider"):
		if node is Node and is_instance_valid(node) and node.has_method("gdblood_overlay"):
			seen[node.get_instance_id()] = true
			out.append(node)
	if play.current_scene != null and is_instance_valid(play.current_scene):
		var id := play.current_scene.get_instance_id()
		if not seen.has(id) and play.current_scene.has_method("gdblood_overlay"):
			out.append(play.current_scene)
	return out


func _free_overlay_nodes() -> void:
	if _canvas_2d != null and is_instance_valid(_canvas_2d):
		if _canvas_2d.get_parent():
			_canvas_2d.get_parent().remove_child(_canvas_2d)
		_canvas_2d.free()
	_canvas_2d = null
	if _root_3d != null and is_instance_valid(_root_3d):
		if _root_3d.get_parent():
			_root_3d.get_parent().remove_child(_root_3d)
		_root_3d.free()
	_root_3d = null


func _ensure_containers(need_2d: bool) -> void:
	if _root_3d != null and is_instance_valid(_root_3d):
		if _root_3d.get_parent():
			_root_3d.get_parent().remove_child(_root_3d)
		_root_3d.free()
	_root_3d = null
	if not need_2d:
		if _canvas_2d != null and is_instance_valid(_canvas_2d):
			if _canvas_2d.get_parent():
				_canvas_2d.get_parent().remove_child(_canvas_2d)
			_canvas_2d.free()
		_canvas_2d = null
		return
	play.dvr.ensure_overlay_layer()
	if _canvas_2d == null or not is_instance_valid(_canvas_2d):
		_canvas_2d = Overlay2DCanvas.new()
		_canvas_2d.name = OVERLAY_2D_NAME
		_canvas_2d.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_canvas_2d.set_anchors_preset(Control.PRESET_FULL_RECT)
		_canvas_2d.position = Vector2.ZERO
		_canvas_2d.size = play.root.get_visible_rect().size
		play.dvr.overlay_layer.add_child(_canvas_2d)
	else:
		_canvas_2d.position = Vector2.ZERO
		_canvas_2d.size = play.root.get_visible_rect().size


func _ensure_root_3d() -> Node3D:
	play.dvr.ensure_overlay_layer()
	if _root_3d == null or not is_instance_valid(_root_3d):
		_root_3d = Node3D.new()
		_root_3d.name = OVERLAY_3D_NAME
		play.dvr.overlay_layer.add_child(_root_3d)
	return _root_3d


func _apply_builtin_overlays() -> Dictionary:
	var want_wireframe := "wireframe" in _active_builtin
	var want_overdraw := "overdraw" in _active_builtin
	var want_collisions := "collisions" in _active_builtin
	var want_bounds := "bounds" in _active_builtin
	var want_ui_boxes := "ui-boxes" in _active_builtin
	var want_clearance := "clearance" in _active_builtin

	# Viewport debug draw mode (wireframe / overdraw).
	if want_wireframe or want_overdraw:
		if _saved_debug_draw < 0:
			_saved_debug_draw = play.root.debug_draw
		play.root.debug_draw = Viewport.DEBUG_DRAW_OVERDRAW if want_overdraw else Viewport.DEBUG_DRAW_WIREFRAME
	elif _saved_debug_draw >= 0:
		play.root.debug_draw = _saved_debug_draw
		_saved_debug_draw = -1

	var need_2d := want_ui_boxes or want_bounds or want_collisions
	_ensure_containers(need_2d)

	var stats := {
		"debug_draw": "overdraw" if want_overdraw else ("wireframe" if want_wireframe else "disabled"),
		"ui_boxes": 0,
		"bounds_3d": 0,
		"bounds_2d": 0,
		"collisions_3d": 0,
		"collisions_2d": 0,
		"clearance_paths": 0,
		"clearance_hits": 0,
	}

	if _canvas_2d != null and is_instance_valid(_canvas_2d):
		_canvas_2d.ui_boxes.clear()
		_canvas_2d.bounds_polys.clear()
		_canvas_2d.collision_polys.clear()
		_canvas_2d.collision_lines.clear()

	if want_wireframe:
		_build_wireframe_overlay()
	if want_ui_boxes:
		stats["ui_boxes"] = _collect_ui_boxes(_canvas_2d.ui_boxes)
	if want_bounds:
		var b_stats := _build_bounds_overlay()
		stats["bounds_3d"] = b_stats["3d"]
		stats["bounds_2d"] = b_stats["2d"]
	if want_collisions:
		var c_stats := _build_collisions_overlay()
		stats["collisions_3d"] = c_stats["3d"]
		stats["collisions_2d"] = c_stats["2d"]
	if want_clearance:
		var cl_stats := _build_clearance_overlay()
		stats["clearance_paths"] = cl_stats["paths"]
		stats["clearance_hits"] = cl_stats["hits"]

	if _canvas_2d != null and is_instance_valid(_canvas_2d):
		_canvas_2d.render_now()
	if _canvas_2d == null and _root_3d == null:
		play.dvr.maybe_free_overlay_layer()
	return stats


func _build_wireframe_overlay() -> void:
	# `Viewport.DEBUG_DRAW_WIREFRAME` is already set on `play.root` (native in Forward+/Mobile
	# when debug wireframes are enabled). Also render runtime triangle-edge lines for visible
	# 3D meshes so `overlay wireframe` works out-of-the-box in Compatibility/Xvfb sessions too.
	var segs: Array[Vector3] = []
	var tris := 0
	var queue: Array[Node] = [play.root]
	while not queue.is_empty() and tris < MAX_WIREFRAME_TRIS:
		var node: Node = queue.pop_back()
		if node == null or node.name == "_GdBloodPlayOverlay":
			continue
		if node is MeshInstance3D and (node as MeshInstance3D).is_visible_in_tree():
			var mi := node as MeshInstance3D
			var mesh: Mesh = mi.mesh
			if mesh != null:
				var xf := mi.global_transform
				for s in range(mesh.get_surface_count()):
					if tris >= MAX_WIREFRAME_TRIS:
						break
					if mesh is ArrayMesh and (mesh as ArrayMesh).surface_get_primitive_type(s) != Mesh.PRIMITIVE_TRIANGLES:
						continue
					var arrays := mesh.surface_get_arrays(s)
					if arrays.is_empty() or not (arrays[Mesh.ARRAY_VERTEX] is PackedVector3Array):
						continue
					var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
					var idx_var: Variant = arrays[Mesh.ARRAY_INDEX]
					if idx_var is PackedInt32Array and (idx_var as PackedInt32Array).size() >= 3:
						var indices: PackedInt32Array = idx_var
						var i := 0
						while i + 2 < indices.size() and tris < MAX_WIREFRAME_TRIS:
							var a := xf * verts[indices[i]]
							var b := xf * verts[indices[i + 1]]
							var c := xf * verts[indices[i + 2]]
							segs.append_array([a, b, b, c, c, a])
							tris += 1
							i += 3
					else:
						var i := 0
						while i + 2 < verts.size() and tris < MAX_WIREFRAME_TRIS:
							var a := xf * verts[i]
							var b := xf * verts[i + 1]
							var c := xf * verts[i + 2]
							segs.append_array([a, b, b, c, c, a])
							tris += 1
							i += 3
		for ch in node.get_children():
			queue.append(ch)
	_add_line_mesh_3d(segs, Color(0.80, 0.96, 1.0, 0.90), "Wireframe3D")


# ---------------------------------------------------------------------------
# UI-boxes overlay
# ---------------------------------------------------------------------------

func _collect_ui_boxes(out: Array[Dictionary]) -> int:
	var queue: Array[Node] = [play.root]
	while not queue.is_empty():
		var node: Node = queue.pop_back()
		if node == null or node.name == "_GdBloodPlayOverlay":
			continue
		if node is CanvasLayer and not (node as CanvasLayer).visible:
			continue
		if node is Window and node != play.root and not (node as Window).visible:
			continue
		if node is CanvasItem and not (node as CanvasItem).visible:
			continue
		if node is Control and not (node is ScrollBar):
			var ctrl := node as Control
			if ctrl.size.x > 0.0 and ctrl.size.y > 0.0 and ctrl.is_visible_in_tree():
				var rect: Rect2 = ctrl.get_global_transform_with_canvas() * Rect2(Vector2.ZERO, ctrl.size)
				if rect.size.x >= 2.0 and rect.size.y >= 2.0:
					var col := Color(0.25, 0.80, 1.0, 0.85)
					if ctrl is BaseButton or ctrl is LineEdit or ctrl is TextEdit or ctrl is Range or ctrl is ItemList or ctrl is TabBar:
						col = Color(0.20, 0.95, 0.45, 0.95)
					elif ctrl is Label or ctrl is RichTextLabel:
						col = Color(0.95, 0.45, 0.95, 0.95)
					var handle_str: String = str(play.handle_of(ctrl))
					var lbl := ("%s %s" % [handle_str, str(ctrl.name)]) if not handle_str.is_empty() else str(ctrl.name)
					out.append({"rect": rect, "color": col, "label": lbl})
		var children := node.get_children()
		for i in range(children.size() - 1, -1, -1):
			queue.append(children[i])
	return out.size()


# ---------------------------------------------------------------------------
# Bounds overlay (3D AABBs + 2D bounding rects)
# ---------------------------------------------------------------------------

func _make_line_material(color: Color, no_depth: bool = true) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = color
	mat.no_depth_test = no_depth
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	if color.a < 0.99:
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	return mat


func _add_aabb_lines(segs: Array[Vector3], box: AABB) -> void:
	var p := box.position
	var e := box.end
	var c000 := Vector3(p.x, p.y, p.z)
	var c100 := Vector3(e.x, p.y, p.z)
	var c010 := Vector3(p.x, e.y, p.z)
	var c110 := Vector3(e.x, e.y, p.z)
	var c001 := Vector3(p.x, p.y, e.z)
	var c101 := Vector3(e.x, p.y, e.z)
	var c011 := Vector3(p.x, e.y, e.z)
	var c111 := Vector3(e.x, e.y, e.z)
	var pairs := [
		c000, c100, c100, c110, c110, c010, c010, c000,
		c001, c101, c101, c111, c111, c011, c011, c001,
		c000, c001, c100, c101, c110, c111, c010, c011,
	]
	segs.append_array(pairs)


func _transform_aabb(xf: Transform3D, box: AABB) -> AABB:
	var p0 := xf * box.get_endpoint(0)
	var out := AABB(p0, Vector3.ZERO)
	for i in range(1, 8):
		out = out.expand(xf * box.get_endpoint(i))
	return out


func _aabb_finite(box: AABB) -> bool:
	var p := box.position
	var s := box.size
	return not (is_nan(p.x) or is_inf(p.x) or is_nan(p.y) or is_inf(p.y) or is_nan(p.z) or is_inf(p.z)
		or is_nan(s.x) or is_inf(s.x) or is_nan(s.y) or is_inf(s.y) or is_nan(s.z) or is_inf(s.z))


func _add_line_mesh_3d(segs: Array[Vector3], color: Color, mesh_name: String) -> void:
	if segs.size() < 2:
		return
	var r3 := _ensure_root_3d()
	var im := ImmediateMesh.new()
	var mat := _make_line_material(color, true)
	im.surface_begin(Mesh.PRIMITIVE_LINES, mat)
	for pt in segs:
		im.surface_add_vertex(pt)
	im.surface_end()
	var mi := MeshInstance3D.new()
	mi.name = mesh_name
	mi.mesh = im
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	r3.add_child(mi)


func _rect_poly_2d(xf: Transform2D, rect: Rect2) -> PackedVector2Array:
	var p := rect.position
	var e := rect.end
	return PackedVector2Array([
		xf * Vector2(p.x, p.y),
		xf * Vector2(e.x, p.y),
		xf * Vector2(e.x, e.y),
		xf * Vector2(p.x, e.y),
		xf * Vector2(p.x, p.y),
	])


func _build_bounds_overlay() -> Dictionary:
	var segs_3d: Array[Vector3] = []
	var count_3d := 0
	var count_2d := 0
	var queue: Array[Node] = [play.root]
	while not queue.is_empty():
		var node: Node = queue.pop_back()
		if node == null or node.name == "_GdBloodPlayOverlay":
			continue
		if node is VisualInstance3D and (node as VisualInstance3D).is_visible_in_tree():
			var vi := node as VisualInstance3D
			var local_box := vi.get_aabb()
			if _aabb_finite(local_box) and local_box.size.length_squared() > 1e-8:
				var world_box := _transform_aabb(vi.global_transform, local_box)
				if _aabb_finite(world_box):
					_add_aabb_lines(segs_3d, world_box)
					count_3d += 1
		elif node is Node2D and (node as Node2D).is_visible_in_tree() and _canvas_2d != null:
			var n2 := node as Node2D
			var r := _node2d_local_rect(n2)
			if r.has_area():
				_canvas_2d.bounds_polys.append(_rect_poly_2d(n2.get_global_transform_with_canvas(), r))
				count_2d += 1
		for ch in node.get_children():
			queue.append(ch)
	_add_line_mesh_3d(segs_3d, Color(1.0, 0.78, 0.15, 0.95), "Bounds3D")
	return {"3d": count_3d, "2d": count_2d}


func _node2d_local_rect(node: Node2D) -> Rect2:
	if node.has_method("get_rect"):
		var r: Variant = node.call("get_rect")
		if r is Rect2 and r.has_area():
			return r
	if node is Polygon2D:
		return _points_rect_2d((node as Polygon2D).polygon)
	if node is Line2D:
		return _points_rect_2d((node as Line2D).points)
	return Rect2()


func _points_rect_2d(pts: PackedVector2Array) -> Rect2:
	if pts.is_empty():
		return Rect2()
	var r := Rect2(pts[0], Vector2.ZERO)
	for i in range(1, pts.size()):
		r = r.expand(pts[i])
	return r


# ---------------------------------------------------------------------------
# Collisions overlay (CollisionShape3D + CollisionShape2D / CollisionPolygon2D)
# ---------------------------------------------------------------------------

func _build_collisions_overlay() -> Dictionary:
	var count_3d := 0
	var count_2d := 0
	var mat_3d := _make_line_material(Color(0.15, 0.95, 0.55, 0.95), true)
	var fallback_segs: Array[Vector3] = []
	var queue: Array[Node] = [play.root]
	while not queue.is_empty():
		var node: Node = queue.pop_back()
		if node == null or node.name == "_GdBloodPlayOverlay":
			continue
		if node is CollisionShape3D:
			var cs := node as CollisionShape3D
			if not cs.disabled and cs.shape != null and cs.is_visible_in_tree():
				var dbg_mesh: Mesh = cs.shape.get_debug_mesh()
				if dbg_mesh != null:
					var r3 := _ensure_root_3d()
					var mi := MeshInstance3D.new()
					mi.mesh = dbg_mesh
					mi.material_override = mat_3d
					mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
					r3.add_child(mi)
					mi.global_transform = cs.global_transform
					count_3d += 1
				else:
					var box := _transform_aabb(cs.global_transform, AABB(Vector3(-0.5, -0.5, -0.5), Vector3.ONE))
					_add_aabb_lines(fallback_segs, box)
					count_3d += 1
		elif node is CollisionShape2D and _canvas_2d != null:
			var cs2 := node as CollisionShape2D
			if not cs2.disabled and cs2.shape != null and cs2.is_visible_in_tree():
				if _append_collision_shape_2d(cs2):
					count_2d += 1
		elif node is CollisionPolygon2D and _canvas_2d != null:
			var cp2 := node as CollisionPolygon2D
			if not cp2.disabled and cp2.polygon.size() >= 2 and cp2.is_visible_in_tree():
				var xf := cp2.get_global_transform_with_canvas()
				var poly := PackedVector2Array()
				for pt in cp2.polygon:
					poly.append(xf * pt)
				poly.append(xf * cp2.polygon[0])
				_canvas_2d.collision_polys.append(poly)
				count_2d += 1
		for ch in node.get_children():
			queue.append(ch)
	_add_line_mesh_3d(fallback_segs, Color(0.15, 0.95, 0.55, 0.95), "Collisions3DFallback")
	return {"3d": count_3d, "2d": count_2d}


func _append_collision_shape_2d(cs: CollisionShape2D) -> bool:
	var xf := cs.get_global_transform_with_canvas()
	var s: Shape2D = cs.shape
	if s is RectangleShape2D:
		var sz := (s as RectangleShape2D).size
		_canvas_2d.collision_polys.append(_rect_poly_2d(xf, Rect2(-sz * 0.5, sz)))
		return true
	if s is CircleShape2D:
		var r := (s as CircleShape2D).radius
		var poly := PackedVector2Array()
		var steps := 24
		for i in range(steps + 1):
			var a := TAU * float(i) / float(steps)
			poly.append(xf * Vector2(cos(a) * r, sin(a) * r))
		_canvas_2d.collision_polys.append(poly)
		return true
	if s is CapsuleShape2D:
		var cap := s as CapsuleShape2D
		var r := cap.radius
		var half_mid := maxf(0.0, cap.height * 0.5 - r)
		var poly := PackedVector2Array()
		var half_steps := 12
		for i in range(half_steps + 1):
			var a := PI + PI * float(i) / float(half_steps)
			poly.append(xf * Vector2(cos(a) * r, -half_mid + sin(a) * r))
		for i in range(half_steps + 1):
			var a := PI * float(i) / float(half_steps)
			poly.append(xf * Vector2(cos(a) * r, half_mid + sin(a) * r))
		poly.append(poly[0])
		_canvas_2d.collision_polys.append(poly)
		return true
	if s is SegmentShape2D:
		var seg := s as SegmentShape2D
		_canvas_2d.collision_lines.append([xf * seg.a, xf * seg.b])
		return true
	if s is ConvexPolygonShape2D:
		var pts := (s as ConvexPolygonShape2D).points
		if pts.size() >= 2:
			var poly := PackedVector2Array()
			for pt in pts:
				poly.append(xf * pt)
			poly.append(xf * pts[0])
			_canvas_2d.collision_polys.append(poly)
			return true
	if s is ConcavePolygonShape2D:
		var segs := (s as ConcavePolygonShape2D).segments
		var idx := 0
		while idx + 1 < segs.size():
			_canvas_2d.collision_lines.append([xf * segs[idx], xf * segs[idx + 1]])
			idx += 2
		return segs.size() >= 2
	var box := s.get_rect()
	if box.has_area():
		_canvas_2d.collision_polys.append(_rect_poly_2d(xf, box))
		return true
	return false


# ---------------------------------------------------------------------------
# Clearance overlay (consumes Track 2 `audit.collect_clearance_debug()` when present,
# or inspects `gdblood_clearance_path` group / `gdblood_clearance_paths` meta directly)
# ---------------------------------------------------------------------------

func _build_clearance_overlay() -> Dictionary:
	var paths: Array[Dictionary] = []
	var hits: Array[Vector3] = []

	if play.audit != null and play.audit.has_method("collect_clearance_debug"):
		var raw: Variant = play.audit.call("collect_clearance_debug")
		if raw is Dictionary:
			var raw_paths: Variant = raw.get("paths", [])
			if raw_paths is Array:
				for p in raw_paths:
					if p is Dictionary:
						var pts := _coerce_vec3_array(p.get("points", []))
						if pts.size() >= 2:
							paths.append({
								"name": str(p.get("name", "")),
								"points": pts,
								"radius": float(p.get("radius", 0.35)),
								"height": float(p.get("height", 2.0)),
							})
			var raw_hits: Variant = raw.get("hits", [])
			if raw_hits is Array:
				for h in raw_hits:
					var hp: Variant = null
					if h is Vector3:
						hp = h
					elif h is Dictionary:
						hp = _coerce_vec3(h.get("position", h.get("point", null)))
					if hp is Vector3:
						hits.append(hp)
	else:
		_collect_clearance_fallback(paths)

	var path_segs: Array[Vector3] = []
	for p in paths:
		var pts: PackedVector3Array = p["points"]
		var r: float = p["radius"]
		var h: float = p["height"]
		for i in range(pts.size() - 1):
			path_segs.append(pts[i])
			path_segs.append(pts[i + 1])
			path_segs.append(pts[i] + Vector3(0.0, h, 0.0))
			path_segs.append(pts[i + 1] + Vector3(0.0, h, 0.0))
		# Draw height posts & radius ticks at endpoints and every few points.
		var step := maxi(1, pts.size() / 8)
		for i in range(0, pts.size(), step):
			var base := pts[i]
			path_segs.append(base)
			path_segs.append(base + Vector3(0.0, h, 0.0))
			path_segs.append(base + Vector3(-r, 0.05, 0.0))
			path_segs.append(base + Vector3(r, 0.05, 0.0))
			path_segs.append(base + Vector3(0.0, 0.05, -r))
			path_segs.append(base + Vector3(0.0, 0.05, r))

	var hit_segs: Array[Vector3] = []
	for hp in hits:
		var s := 0.35
		hit_segs.append(hp + Vector3(-s, 0.0, 0.0))
		hit_segs.append(hp + Vector3(s, 0.0, 0.0))
		hit_segs.append(hp + Vector3(0.0, -s, 0.0))
		hit_segs.append(hp + Vector3(0.0, s, 0.0))
		hit_segs.append(hp + Vector3(0.0, 0.0, -s))
		hit_segs.append(hp + Vector3(0.0, 0.0, s))

	_add_line_mesh_3d(path_segs, Color(0.10, 0.90, 1.0, 0.95), "ClearancePaths3D")
	_add_line_mesh_3d(hit_segs, Color(1.0, 0.22, 0.22, 1.0), "ClearanceHits3D")
	return {"paths": paths.size(), "hits": hits.size()}


func _collect_clearance_fallback(out_paths: Array[Dictionary]) -> void:
	var seen := {}
	for node in play.get_nodes_in_group("gdblood_clearance_path"):
		if node is Path3D and is_instance_valid(node):
			var p3 := node as Path3D
			seen[p3.get_instance_id()] = true
			if p3.curve != null:
				var baked := p3.curve.get_baked_points()
				if baked.size() >= 2:
					var world_pts := PackedVector3Array()
					for pt in baked:
						world_pts.append(p3.global_transform * pt)
					out_paths.append({
						"name": play.short_path(p3),
						"points": world_pts,
						"radius": float(p3.get_meta("gdblood_clearance_radius", 0.35)),
						"height": float(p3.get_meta("gdblood_clearance_height", 2.0)),
					})
	var queue: Array[Node] = [play.root]
	while not queue.is_empty():
		var node: Node = queue.pop_back()
		if node == null or node.name == "_GdBloodPlayOverlay":
			continue
		if node.has_meta("gdblood_clearance_paths"):
			var meta: Variant = node.get_meta("gdblood_clearance_paths")
			if meta is Array:
				for item in meta:
					if item is Dictionary:
						var pts := _coerce_vec3_array(item.get("points", []))
						if pts.size() >= 2:
							out_paths.append({
								"name": str(item.get("name", play.short_path(node))),
								"points": pts,
								"radius": float(item.get("radius", 0.35)),
								"height": float(item.get("height", 2.0)),
							})
		for ch in node.get_children():
			queue.append(ch)


func _coerce_vec3(v: Variant) -> Variant:
	if v is Vector3:
		return v
	if v is Dictionary and v.has("x") and v.has("y") and v.has("z"):
		return Vector3(float(v["x"]), float(v["y"]), float(v["z"]))
	if v is Array and v.size() == 3:
		return Vector3(float(v[0]), float(v[1]), float(v[2]))
	return null


func _coerce_vec3_array(raw: Variant) -> PackedVector3Array:
	if raw is PackedVector3Array:
		return raw
	var out := PackedVector3Array()
	if raw is Array:
		for item in raw:
			var v: Variant = _coerce_vec3(item)
			if v is Vector3:
				out.append(v)
	return out
