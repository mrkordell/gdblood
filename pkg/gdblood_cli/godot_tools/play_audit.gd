extends RefCounted
# A project may make every warning an error, and that would count for this script too.
@warning_ignore_start("untyped_declaration", "inferred_declaration", "unsafe_property_access", "unsafe_method_access")
@warning_ignore_start("unsafe_cast", "unsafe_call_argument", "return_value_discarded", "missing_await", "integer_division")
@warning_ignore_start("narrowing_conversion", "unused_parameter", "unused_signal", "unused_variable", "standalone_ternary")
@warning_ignore_start("shadowed_variable", "shadowed_variable_base_class", "shadowed_global_identifier")
@warning_ignore_start("int_as_enum_without_cast", "int_as_enum_without_match", "incompatible_ternary")
@warning_ignore_start("redundant_await", "unused_private_class_variable", "confusable_local_declaration", "confusable_local_usage")
# Visual & UI audits, labeled contact-sheet filmstrips, and PNG diffing for `gdblood play`.
# Pure Godot GDScript + Image API — zero external tools (no ImageMagick/ffmpeg/bash).

const DEFAULT_MAX_NODES := 2000
const MAX_INTERACTIVE_CONTROLS := 250
const MAX_ZFIGHT_MESHES := 250
const ZFIGHT_EPS := 0.005
const ZFIGHT_MIN_OVERLAP := 0.02
const ZFIGHT_THIN_LIMIT := 0.02
const MAX_FILMSTRIP_SHOTS := 36
const MAX_TILE_WIDTH := 480
const TILE_PADDING := 8
const TILE_HEADER_H := 22

# Compact 5x7 uppercase/digit bitmap font for filmstrip labels (5 bits per row, MSB = left pixel).
const FONT_5X7 := {
	"0": [0x0E, 0x11, 0x13, 0x15, 0x19, 0x11, 0x0E],
	"1": [0x04, 0x0C, 0x04, 0x04, 0x04, 0x04, 0x0E],
	"2": [0x0E, 0x11, 0x01, 0x02, 0x04, 0x08, 0x1F],
	"3": [0x1F, 0x02, 0x04, 0x02, 0x01, 0x11, 0x0E],
	"4": [0x02, 0x06, 0x0A, 0x12, 0x1F, 0x02, 0x02],
	"5": [0x1F, 0x10, 0x1E, 0x01, 0x01, 0x11, 0x0E],
	"6": [0x06, 0x08, 0x10, 0x1E, 0x11, 0x11, 0x0E],
	"7": [0x1F, 0x01, 0x02, 0x04, 0x08, 0x08, 0x08],
	"8": [0x0E, 0x11, 0x11, 0x0E, 0x11, 0x11, 0x0E],
	"9": [0x0E, 0x11, 0x11, 0x0F, 0x01, 0x02, 0x0C],
	"A": [0x0E, 0x11, 0x11, 0x1F, 0x11, 0x11, 0x11],
	"B": [0x1E, 0x11, 0x11, 0x1E, 0x11, 0x11, 0x1E],
	"C": [0x0E, 0x11, 0x10, 0x10, 0x10, 0x11, 0x0E],
	"D": [0x1C, 0x12, 0x11, 0x11, 0x11, 0x12, 0x1C],
	"E": [0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x1F],
	"F": [0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x10],
	"G": [0x0E, 0x11, 0x10, 0x17, 0x11, 0x11, 0x0F],
	"H": [0x11, 0x11, 0x11, 0x1F, 0x11, 0x11, 0x11],
	"I": [0x0E, 0x04, 0x04, 0x04, 0x04, 0x04, 0x0E],
	"J": [0x07, 0x02, 0x02, 0x02, 0x02, 0x12, 0x0C],
	"K": [0x11, 0x12, 0x14, 0x18, 0x14, 0x12, 0x11],
	"L": [0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x1F],
	"M": [0x11, 0x1B, 0x15, 0x15, 0x11, 0x11, 0x11],
	"N": [0x11, 0x19, 0x15, 0x13, 0x11, 0x11, 0x11],
	"O": [0x0E, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E],
	"P": [0x1E, 0x11, 0x11, 0x1E, 0x10, 0x10, 0x10],
	"Q": [0x0E, 0x11, 0x11, 0x11, 0x15, 0x12, 0x0D],
	"R": [0x1E, 0x11, 0x11, 0x1E, 0x14, 0x12, 0x11],
	"S": [0x0F, 0x10, 0x10, 0x0E, 0x01, 0x01, 0x1E],
	"T": [0x1F, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04],
	"U": [0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E],
	"V": [0x11, 0x11, 0x11, 0x11, 0x11, 0x0A, 0x04],
	"W": [0x11, 0x11, 0x11, 0x15, 0x15, 0x1B, 0x11],
	"X": [0x11, 0x11, 0x0A, 0x04, 0x0A, 0x11, 0x11],
	"Y": [0x11, 0x11, 0x0A, 0x04, 0x04, 0x04, 0x04],
	"Z": [0x1F, 0x01, 0x02, 0x04, 0x08, 0x10, 0x1F],
	"#": [0x0A, 0x0A, 0x1F, 0x0A, 0x1F, 0x0A, 0x0A],
	":": [0x00, 0x04, 0x04, 0x00, 0x04, 0x04, 0x00],
	".": [0x00, 0x00, 0x00, 0x00, 0x00, 0x0C, 0x0C],
	"-": [0x00, 0x00, 0x00, 0x1F, 0x00, 0x00, 0x00],
	"+": [0x00, 0x04, 0x04, 0x1F, 0x04, 0x04, 0x00],
	"/": [0x01, 0x02, 0x02, 0x04, 0x08, 0x08, 0x10],
	"(": [0x02, 0x04, 0x08, 0x08, 0x08, 0x04, 0x02],
	")": [0x08, 0x04, 0x02, 0x02, 0x02, 0x04, 0x08],
	" ": [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
}

var play: SceneTree


# ---------------------------------------------------------------------------
# 1. `gdblood play ui-audit [--json]` & unified `gdblood play audit`
# ---------------------------------------------------------------------------

func audit(rest: String) -> void:
	var run_ui := false
	var run_scene := false
	var run_errors := false
	var max_nodes := DEFAULT_MAX_NODES
	var fail_on := ""
	var ignored_kinds := {}
	var node_parts: PackedStringArray = []
	var tokens := _split_audit_tokens(rest)
	var i := 0
	while i < tokens.size():
		var tok := tokens[i]
		if tok == "--ui":
			run_ui = true
			i += 1
		elif tok == "--scene":
			run_scene = true
			i += 1
		elif tok == "--errors":
			run_errors = true
			i += 1
		elif tok == "--max-nodes":
			if i + 1 >= tokens.size() or not tokens[i + 1].is_valid_int() or int(tokens[i + 1]) < 1:
				play.reply.error = "`audit --max-nodes` needs a positive integer"
				return
			max_nodes = int(tokens[i + 1])
			i += 2
		elif tok == "--fail-on":
			if i + 1 >= tokens.size() or not (tokens[i + 1] in ["error", "warning", "none"]):
				play.reply.error = "`audit --fail-on` expects `error`, `warning`, or `none`"
				return
			fail_on = tokens[i + 1]
			i += 2
		elif tok == "--ignore":
			if i + 1 >= tokens.size() or tokens[i + 1].strip_edges().is_empty():
				play.reply.error = "`audit --ignore` needs a finding kind (e.g. `missing_material`)"
				return
			_add_ignored_kinds(ignored_kinds, tokens[i + 1])
			i += 2
		elif tok.begins_with("--"):
			play.reply.error = "`audit` has no option `%s`" % tok
			return
		else:
			node_parts.append(tok)
			i += 1

	# Inside `.play` runs (`play run`), bare `audit` defaults to `--fail-on error` so a 1-line `audit` acts as a real check.
	if fail_on.is_empty() and play.proofs and play.proofs.is_asked:
		fail_on = "error"

	if not run_ui and not run_scene and not run_errors:
		run_ui = true
		run_scene = true
		run_errors = true

	var top: Node = play.root
	if not node_parts.is_empty():
		var target_path := " ".join(node_parts)
		top = play.find(target_path)
		if top == null:
			return

	var sections: Array[String] = []
	var combined_findings: Array[Dictionary] = []
	var visible_modals: Array[Dictionary] = []
	var result := {}
	var scope_parts: PackedStringArray = []

	if run_ui:
		sections.append("ui")
		var ui_res := _collect_ui_audit(top, ignored_kinds)
		result["ui"] = ui_res
		visible_modals = ui_res["visible_modals"]
		for f in ui_res["findings"]:
			var tagged: Dictionary = f.duplicate()
			tagged["section"] = "ui"
			combined_findings.append(tagged)
		scope_parts.append("%d controls" % int(ui_res["checked_controls"]))

	if run_scene:
		sections.append("scene")
		var scene_res := _collect_scene_audit(top, max_nodes, ignored_kinds)
		result["scene"] = scene_res
		for f in scene_res["findings"]:
			var tagged: Dictionary = f.duplicate()
			tagged["section"] = "scene"
			combined_findings.append(tagged)
		scope_parts.append("%d nodes" % int(scene_res["node_count"]))

	if run_errors:
		sections.append("errors")
		var err_res := _collect_error_audit(ignored_kinds)
		result["errors"] = err_res
		for f in err_res["findings"]:
			combined_findings.append(f)
		scope_parts.append("%d recent error%s" % [int(err_res["count"]), "" if int(err_res["count"]) == 1 else "s"])

	if not visible_modals.is_empty():
		scope_parts.append("%d visible modal%s" % [visible_modals.size(), "" if visible_modals.size() == 1 else "s"])

	var summary := _summarize_findings(combined_findings)
	result["ok"] = combined_findings.is_empty()
	result["sections"] = sections
	result["counts"] = summary
	result["findings"] = combined_findings
	result["visible_modals"] = visible_modals
	if not ignored_kinds.is_empty():
		result["ignored_kinds"] = ignored_kinds.keys()

	var formatted := _format_audit_text("audit", summary, combined_findings, ", ".join(scope_parts))
	play.reply.value = result
	play.reply.text = formatted
	if fail_on == "error" and int(summary["errors"]) > 0:
		play.reply.error = "audit failed (--fail-on error): " + formatted
	elif fail_on == "warning" and int(summary["total"]) > 0:
		play.reply.error = "audit failed (--fail-on warning): " + formatted


func ui_audit(rest: String) -> void:
	var ignored_kinds := {}
	var node_parts: PackedStringArray = []
	var tokens := _split_audit_tokens(rest)
	var i := 0
	while i < tokens.size():
		if tokens[i] == "--ignore":
			if i + 1 >= tokens.size() or tokens[i + 1].strip_edges().is_empty():
				play.reply.error = "`ui-audit --ignore` needs a finding kind"
				return
			_add_ignored_kinds(ignored_kinds, tokens[i + 1])
			i += 2
		elif tokens[i].begins_with("--"):
			play.reply.error = "`ui-audit` has no option `%s`" % tokens[i]
			return
		else:
			node_parts.append(tokens[i])
			i += 1
	var top: Node = play.root
	if not node_parts.is_empty():
		top = play.find(" ".join(node_parts))
		if top == null:
			return
	var result := _collect_ui_audit(top, ignored_kinds)
	var scope := "checked %d visible controls" % int(result["checked_controls"])
	var modals: Array = result["visible_modals"]
	if not modals.is_empty():
		scope += ", %d visible modal%s" % [modals.size(), "" if modals.size() == 1 else "s"]
	play.reply.value = result
	play.reply.text = _format_audit_text("ui-audit", result["counts"], result["findings"], scope)


func _add_ignored_kinds(target: Dictionary, raw: String) -> void:
	for part in raw.split(",", false):
		var k := part.strip_edges()
		if not k.is_empty():
			target[k] = true


func _is_kind_ignored(ignored_kinds: Dictionary, kind: String) -> bool:
	return ignored_kinds.has(kind) or ignored_kinds.has("*") or ignored_kinds.has("all")


func _is_node_ignored(node: Node, kind: String) -> bool:
	var cur: Node = node
	while cur != null:
		if cur.has_meta("gdblood_audit_ignore"):
			var meta: Variant = cur.get_meta("gdblood_audit_ignore")
			if meta is bool:
				if meta:
					return true
			elif meta is String or meta is StringName:
				for part in str(meta).split(",", false):
					var p := part.strip_edges()
					if p == "*" or p == "all" or p == kind:
						return true
			elif meta is Array or meta is PackedStringArray:
				for item in meta:
					var p := str(item).strip_edges()
					if p == "*" or p == "all" or p == kind:
						return true
		if cur == play.root:
			break
		cur = cur.get_parent()
	return false


func _is_active_subviewport(sv: SubViewport) -> bool:
	if sv.render_target_update_mode == SubViewport.UPDATE_DISABLED:
		return false
	if sv.size.x <= 0 or sv.size.y <= 0:
		return false
	var p := sv.get_parent()
	if p is CanvasItem and not (p as CanvasItem).is_visible_in_tree():
		return false
	if p is Node3D and not (p as Node3D).is_visible_in_tree():
		return false
	return true


func _collect_ui_audit(top: Node, ignored_kinds := {}) -> Dictionary:
	var entries: Array[Dictionary] = []
	var visible_modals: Array[Dictionary] = []
	var seen_modals := {}
	_walk_ui_tree(top, false, Rect2(), 1.0, 0, entries, visible_modals, seen_modals)

	var findings: Array[Dictionary] = []
	var interactive: Array[Dictionary] = []
	var stoppers: Array[Dictionary] = []
	var interactive_total := 0
	var checked := 0

	for entry in entries:
		play.watch.beat += 1
		var ctrl: Control = entry["node"]
		if ctrl is ScrollBar:
			continue
		checked += 1
		var path: String = play.short_path(ctrl)
		var vp: Viewport = ctrl.get_viewport()
		var vp_id := vp.get_instance_id() if vp != null else 0
		var cl_id := _canvas_layer_id(ctrl)
		var vp_rect: Rect2 = vp.get_visible_rect() if vp != null else play.root.get_visible_rect()
		var rect: Rect2 = entry["rect"]
		var vis_rect: Rect2 = entry["vis_rect"]
		var has_clip: bool = entry["has_clip"]
		var clip_rect: Rect2 = entry["clip_rect"]
		var is_clipped_out: bool = entry["is_clipped_out"]
		var own_alpha: float = entry["own_alpha"]
		var in_scroll := _has_scroll_ancestor(ctrl)

		if not is_clipped_out and ctrl.mouse_filter == Control.MOUSE_FILTER_STOP and vis_rect.has_area() and not (ctrl is BaseButton or ctrl is LineEdit or ctrl is TextEdit):
			stoppers.append({
				"node": ctrl,
				"vis_rect": vis_rect,
				"viewport_id": vp_id,
				"canvas_layer_id": cl_id,
				"order": int(entry["order"]),
				"abs_z": int(entry["abs_z"]),
			})

		# 1a. Zero-size visible controls (ignore when clipped outside ancestor clip rect, own-faded, or empty text/texture/panel container).
		if ctrl.size.x <= 0.0 or ctrl.size.y <= 0.0:
			var point_clipped := has_clip and (clip_rect.size.x <= 0.0 or clip_rect.size.y <= 0.0 or not clip_rect.has_point(rect.position))
			if not point_clipped and own_alpha > 0.01 and _should_flag_zero_size(ctrl) and not _is_kind_ignored(ignored_kinds, "zero_size") and not _is_node_ignored(ctrl, "zero_size"):
				findings.append({
					"kind": "zero_size",
					"severity": "error",
					"node": path,
					"class": ctrl.get_class(),
					"size": [snappedf(ctrl.size.x, 0.1), snappedf(ctrl.size.y, 0.1)],
					"message": "%s (%s) is visible with zero size (%.0fx%.0f)" % [path, ctrl.get_class(), ctrl.size.x, ctrl.size.y],
				})
		elif not is_clipped_out:
			# 1b. Outside viewport bounds (skip items scrolled inside a ScrollContainer; use clipped visible rect).
			if not in_scroll and not _is_hidden_window_child(ctrl) and not _is_kind_ignored(ignored_kinds, "outside_viewport") and not _is_node_ignored(ctrl, "outside_viewport"):
				var outside := _viewport_overflow(vis_rect, vp_rect)
				if not outside.is_empty():
					findings.append({
						"kind": "outside_viewport",
						"severity": "error" if outside["completely"] else "warning",
						"node": path,
						"class": ctrl.get_class(),
						"rect": _rect_arr(vis_rect),
						"viewport": _rect_arr(vp_rect),
						"completely": outside["completely"],
						"edges": outside["edges"],
						"message": outside["message"] % path,
					})

			# 1c. Text clipped or overflowing Label / Button / RichTextLabel rect.
			if own_alpha > 0.01 and not _is_kind_ignored(ignored_kinds, "text_clipped") and not _is_node_ignored(ctrl, "text_clipped"):
				var clip := _check_text_clipped(ctrl, path)
				if not clip.is_empty():
					findings.append(clip)

			# 1d. Visible TextureRect with null texture and size > 4x4 inside current clip rect.
			if own_alpha > 0.01 and ctrl is TextureRect and (ctrl as TextureRect).texture == null and not _is_kind_ignored(ignored_kinds, "empty_textures") and not _is_node_ignored(ctrl, "empty_textures"):
				if ctrl.size.x > 4.0 and ctrl.size.y > 4.0 and vis_rect.size.x > 4.0 and vis_rect.size.y > 4.0:
					findings.append({
						"kind": "empty_textures",
						"severity": "warning",
						"node": path,
						"class": ctrl.get_class(),
						"size": [snappedf(ctrl.size.x, 0.1), snappedf(ctrl.size.y, 0.1)],
						"rect": _rect_arr(vis_rect),
						"message": "%s (%s) is visible (%.0fx%.0f) with texture == null" % [path, ctrl.get_class(), ctrl.size.x, ctrl.size.y],
					})

			# Collect clickable interactive controls for pairwise overlap detection (capped to bound O(N^2)).
			if _is_clickable_control(ctrl) and not in_scroll and not _is_hidden_window_child(ctrl):
				interactive_total += 1
				if interactive.size() < MAX_INTERACTIVE_CONTROLS:
					interactive.append({
						"node": ctrl,
						"path": path,
						"rect": vis_rect,
						"viewport_id": vp_id,
						"canvas_layer_id": cl_id,
						"order": int(entry["order"]),
						"abs_z": int(entry["abs_z"]),
					})

		# 1e. Broken or invalid focus neighbors (skip clipped-out scrolled items).
		if not is_clipped_out and ctrl.focus_mode != Control.FOCUS_NONE and not _is_kind_ignored(ignored_kinds, "broken_focus_neighbor") and not _is_node_ignored(ctrl, "broken_focus_neighbor"):
			_check_focus_neighbors(ctrl, path, findings)

	# 1f. Overlapping clickable BaseButtons / LineEdits (>2px on both axes AND >=5% of smaller control; skip overlay-covered HUD).
	if not _is_kind_ignored(ignored_kinds, "overlapping_interactive"):
		for i in range(interactive.size()):
			play.watch.beat += 1
			var a: Dictionary = interactive[i]
			var na: Control = a["node"]
			var ra: Rect2 = a["rect"]
			if _is_node_ignored(na, "overlapping_interactive"):
				continue
			for j in range(i + 1, interactive.size()):
				var b: Dictionary = interactive[j]
				if a["viewport_id"] != b["viewport_id"] or a["canvas_layer_id"] != b["canvas_layer_id"]:
					continue
				var nb: Control = b["node"]
				if _is_node_ignored(nb, "overlapping_interactive"):
					continue
				if na.is_ancestor_of(nb) or nb.is_ancestor_of(na):
					continue
				var rb: Rect2 = b["rect"]
				if not ra.intersects(rb):
					continue
				var inter := ra.intersection(rb)
				if inter.size.x <= 2.0 or inter.size.y <= 2.0:
					continue
				var min_area := minf(ra.get_area(), rb.get_area())
				var pct := snappedf((inter.get_area() / min_area) * 100.0, 0.1) if min_area > 0.0 else 100.0
				if pct < 5.0:
					continue
				if _is_overlay_separated(a, b, inter, stoppers):
					continue
				findings.append({
					"kind": "overlapping_interactive",
					"severity": "error",
					"node": a["path"],
					"other": b["path"],
					"rect": _rect_arr(ra),
					"other_rect": _rect_arr(rb),
					"overlap_rect": _rect_arr(inter),
					"overlap_percent": pct,
					"message": "%s overlaps %s by %.0fx%.0f px (%.1f%% of smaller control)" % [a["path"], b["path"], inter.size.x, inter.size.y, pct],
				})

	var summary := _summarize_findings(findings)
	var vp_size := play.root.get_visible_rect().size
	return {
		"ok": findings.is_empty(),
		"checked_controls": checked,
		"interactive_checked": interactive.size(),
		"interactive_capped": interactive_total > MAX_INTERACTIVE_CONTROLS,
		"viewport": [int(vp_size.x), int(vp_size.y)],
		"visible_modals": visible_modals,
		"counts": summary,
		"findings": findings,
	}


func _is_overlay_separated(a: Dictionary, b: Dictionary, inter: Rect2, stoppers: Array[Dictionary]) -> bool:
	var a_in_front: bool = int(a["abs_z"]) > int(b["abs_z"]) or (int(a["abs_z"]) == int(b["abs_z"]) and int(a["order"]) > int(b["order"]))
	var front: Dictionary = a if a_in_front else b
	var back: Dictionary = b if a_in_front else a
	var back_node: Control = back["node"]
	var front_node: Control = front["node"]
	var back_z := int(back["abs_z"])
	var back_order := int(back["order"])
	var front_z := int(front["abs_z"])
	var front_order := int(front["order"])
	var vp_id := int(back["viewport_id"])
	var cl_id := int(back["canvas_layer_id"])
	var need_area := inter.get_area() * 0.9
	for s in stoppers:
		if int(s["viewport_id"]) != vp_id or int(s["canvas_layer_id"]) != cl_id:
			continue
		var sn: Control = s["node"]
		if sn == back_node or sn == front_node or sn.is_ancestor_of(back_node):
			continue
		var sz := int(s["abs_z"])
		var sorder := int(s["order"])
		var after_back: bool = sz > back_z or (sz == back_z and sorder > back_order)
		if not after_back:
			continue
		var before_or_holds_front: bool = sn.is_ancestor_of(front_node) or sz < front_z or (sz == front_z and sorder < front_order)
		if not before_or_holds_front:
			continue
		var sr: Rect2 = s["vis_rect"]
		if sr.intersects(inter) and sr.intersection(inter).get_area() >= need_area:
			return true
	return false


func _walk_ui_tree(node: Node, has_clip: bool, clip_rect: Rect2, eff_alpha: float, eff_z: int, entries: Array[Dictionary], visible_modals: Array[Dictionary], seen_modals: Dictionary) -> void:
	if node == null or node.name == "_GdBloodPlayOverlay":
		return
	if node is Window and node != play.root:
		var win := node as Window
		if not win.visible:
			return
		if win.theme_type_variation != "TooltipPanel" and not seen_modals.has(win.get_instance_id()):
			seen_modals[win.get_instance_id()] = true
			visible_modals.append({
				"node": play.short_path(win),
				"class": win.get_class(),
				"exclusive": bool(win.exclusive),
				"is_popup": win is Popup,
				"rect": _rect_arr(Rect2(Vector2(win.position), Vector2(win.size))),
			})
		for child in win.get_children():
			_walk_ui_tree(child, false, Rect2(), 1.0, 0, entries, visible_modals, seen_modals)
		return
	if node is CanvasLayer:
		if not (node as CanvasLayer).visible:
			return
		for child in node.get_children():
			_walk_ui_tree(child, false, Rect2(), 1.0, 0, entries, visible_modals, seen_modals)
		return
	if node is SubViewport:
		if not _is_active_subviewport(node as SubViewport):
			return
		for child in node.get_children():
			_walk_ui_tree(child, false, Rect2(), 1.0, 0, entries, visible_modals, seen_modals)
		return
	if node is CanvasItem:
		var ci := node as CanvasItem
		if not ci.visible:
			return
		var child_alpha: float = ci.modulate.a if ci.top_level else eff_alpha * ci.modulate.a
		if child_alpha <= 0.01:
			return
		var own_alpha: float = child_alpha * ci.self_modulate.a
		var my_z: int = (eff_z + ci.z_index) if ci.z_as_relative and not ci.top_level else ci.z_index
		var cur_has_clip := false if ci.top_level else has_clip
		var cur_clip := Rect2() if ci.top_level else clip_rect
		var next_has_clip := cur_has_clip
		var next_clip := cur_clip
		if node is Control:
			var ctrl := node as Control
			var rect: Rect2 = ctrl.get_global_transform_with_canvas() * Rect2(Vector2.ZERO, ctrl.size)
			var vis_rect := rect
			var is_clipped_out := false
			if cur_has_clip:
				if cur_clip.size.x <= 0.0 or cur_clip.size.y <= 0.0 or not cur_clip.intersects(rect):
					vis_rect = Rect2()
					is_clipped_out = true
				else:
					vis_rect = cur_clip.intersection(rect)
					if vis_rect.size.x <= 1.0 or vis_rect.size.y <= 1.0:
						is_clipped_out = true
			entries.append({
				"node": ctrl,
				"rect": rect,
				"vis_rect": vis_rect,
				"has_clip": cur_has_clip,
				"clip_rect": cur_clip,
				"is_clipped_out": is_clipped_out,
				"own_alpha": own_alpha,
				"order": entries.size(),
				"abs_z": my_z,
			})
			if ctrl.clip_contents or ctrl is ScrollContainer:
				next_has_clip = true
				if cur_has_clip:
					next_clip = cur_clip.intersection(rect) if (cur_clip.size.x > 0.0 and cur_clip.size.y > 0.0 and cur_clip.intersects(rect)) else Rect2()
				else:
					next_clip = rect
		for child in node.get_children():
			_walk_ui_tree(child, next_has_clip, next_clip, child_alpha, my_z, entries, visible_modals, seen_modals)
		return
	for child in node.get_children():
		_walk_ui_tree(child, has_clip, clip_rect, eff_alpha, eff_z, entries, visible_modals, seen_modals)


func _collect_error_audit(ignored_kinds := {}) -> Dictionary:
	var findings: Array[Dictionary] = []
	var snapshot: Array[Dictionary] = []
	play.lock.lock()
	for e in play.recent_errors:
		snapshot.append(e.duplicate())
	play.lock.unlock()
	for e in snapshot:
		var kind_str := str(e.get("kind", "error"))
		var is_err := kind_str in ["error", "script"]
		var finding_kind := "runtime_error" if is_err else "runtime_warning"
		if _is_kind_ignored(ignored_kinds, finding_kind):
			continue
		findings.append({
			"section": "errors",
			"kind": finding_kind,
			"severity": "error" if is_err else "warning",
			"file": str(e.get("file", "")),
			"line": int(e.get("line", 0)),
			"frame": int(e.get("frame", 0)),
			"count": int(e.get("count", 1)),
			"message": str(e.get("message", "")),
		})
	var summary := _summarize_findings(findings)
	return {
		"ok": findings.is_empty(),
		"count": findings.size(),
		"counts": summary,
		"findings": findings,
	}


func _should_flag_zero_size(ctrl: Control) -> bool:
	# Empty Labels, RichTextLabels, TextureRects without textures, and empty PanelContainers naturally collapse to 0px.
	if ctrl is Label:
		return not (ctrl as Label).text.strip_edges().is_empty()
	if ctrl is RichTextLabel:
		return not (ctrl as RichTextLabel).get_parsed_text().strip_edges().is_empty()
	if ctrl is TextureRect:
		return (ctrl as TextureRect).texture != null
	if ctrl is PanelContainer:
		for ch in ctrl.get_children():
			if ch is Control and ch.visible:
				if ch.size.x > 0.0 and ch.size.y > 0.0:
					return true
				if _should_flag_zero_size(ch):
					return true
		return false
	if ctrl is BaseButton or ctrl is LineEdit or ctrl is TextEdit:
		return true
	if ctrl is ColorRect or ctrl is Panel or ctrl is ProgressBar or ctrl is Slider or ctrl is TabBar or ctrl is ItemList or ctrl is Tree:
		return true
	return false


func _is_clickable_control(ctrl: Control) -> bool:
	if not (ctrl is BaseButton or ctrl is LineEdit or ctrl is TextEdit):
		return false
	if ctrl.mouse_filter == Control.MOUSE_FILTER_IGNORE:
		return false
	return true


func _has_scroll_ancestor(node: Node) -> bool:
	var p := node.get_parent()
	while p != null:
		if p is ScrollContainer:
			return true
		p = p.get_parent()
	return false


func _canvas_layer_id(node: Node) -> int:
	var p := node.get_parent()
	while p != null:
		if p is Viewport:
			return 0
		if p is CanvasLayer:
			return p.get_instance_id()
		p = p.get_parent()
	return 0


func _is_hidden_window_child(node: Node) -> bool:
	var p := node.get_parent()
	while p != null:
		if p is Window and p != play.root and not p.visible:
			return true
		p = p.get_parent()
	return false


func _viewport_overflow(rect: Rect2, vp_rect: Rect2) -> Dictionary:
	var eps := 1.0
	if not vp_rect.intersects(rect):
		return {
			"completely": true,
			"edges": ["outside"],
			"message": "%s is completely outside viewport (rect %.0f,%.0f %.0fx%.0f vs viewport %.0fx%.0f)" % ["%s", rect.position.x, rect.position.y, rect.size.x, rect.size.y, vp_rect.size.x, vp_rect.size.y],
		}
	var edges: Array[String] = []
	var details: Array[String] = []
	if rect.position.x < vp_rect.position.x - eps:
		edges.append("left")
		details.append("left by %.0fpx" % (vp_rect.position.x - rect.position.x))
	if rect.position.y < vp_rect.position.y - eps:
		edges.append("top")
		details.append("top by %.0fpx" % (vp_rect.position.y - rect.position.y))
	if rect.end.x > vp_rect.end.x + eps:
		edges.append("right")
		details.append("right by %.0fpx" % (rect.end.x - vp_rect.end.x))
	if rect.end.y > vp_rect.end.y + eps:
		edges.append("bottom")
		details.append("bottom by %.0fpx" % (rect.end.y - vp_rect.end.y))
	if edges.is_empty():
		return {}
	return {
		"completely": false,
		"edges": edges,
		"message": "%s extends outside viewport (%s)" % ["%s", ", ".join(details)],
	}


func _check_text_clipped(ctrl: Control, path: String) -> Dictionary:
	if ctrl is Label:
		var lbl := ctrl as Label
		var text: String = lbl.atr(lbl.text)
		if text.strip_edges().is_empty():
			return {}
		var ls: LabelSettings = lbl.label_settings
		var font: Font = ls.font if (ls != null and ls.font != null) else lbl.get_theme_font("font")
		var font_size: int = ls.font_size if ls != null else lbl.get_theme_font_size("font_size")
		if font == null:
			return {}
		var clipped := false
		var need := Vector2.ZERO
		var trims_overrun: bool = lbl.text_overrun_behavior != TextServer.OVERRUN_NO_TRIMMING
		if lbl.autowrap_mode == TextServer.AUTOWRAP_OFF:
			need = font.get_multiline_string_size(text, lbl.horizontal_alignment, -1, font_size)
			if trims_overrun:
				if need.y > lbl.size.y + 2.0:
					clipped = true
			elif need.x > lbl.size.x + 2.0 or need.y > lbl.size.y + 2.0:
				clipped = true
		else:
			need = font.get_multiline_string_size(text, lbl.horizontal_alignment, lbl.size.x, font_size)
			if not trims_overrun and (lbl.get_visible_line_count() < lbl.get_line_count() or need.y > lbl.size.y + 2.0):
				clipped = true
		if clipped:
			return {
				"kind": "text_clipped",
				"severity": "warning",
				"node": path,
				"class": "Label",
				"text": text.left(80),
				"size": [snappedf(ctrl.size.x, 0.1), snappedf(ctrl.size.y, 0.1)],
				"needed": [snappedf(need.x, 0.1), snappedf(need.y, 0.1)],
				"message": "%s (Label) text %s needs %.0fx%.0f px but rect is %.0fx%.0f px" % [path, JSON.stringify(text.left(40)), need.x, need.y, ctrl.size.x, ctrl.size.y],
			}
		return {}

	if ctrl is Button:
		var raw_text: String = ctrl.text
		var text: String = raw_text if ctrl is OptionButton else ctrl.atr(raw_text)
		if text.strip_edges().is_empty():
			return {}
		var font: Font = ctrl.get_theme_font("font")
		var font_size: int = ctrl.get_theme_font_size("font_size")
		if font == null:
			return {}
		var style: StyleBox = ctrl.get_theme_stylebox("normal")
		var pad := style.get_minimum_size() if style != null else Vector2.ZERO
		var icon_w := 0.0
		if ctrl.icon != null:
			icon_w = float(ctrl.icon.get_width()) + float(ctrl.get_theme_constant("h_separation"))
		var text_sz := font.get_multiline_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1 if ctrl.autowrap_mode == TextServer.AUTOWRAP_OFF else maxf(1.0, ctrl.size.x - pad.x - icon_w), font_size)
		var need := Vector2(text_sz.x + pad.x + icon_w, text_sz.y + pad.y)
		var trims_overrun: bool = ctrl.text_overrun_behavior != TextServer.OVERRUN_NO_TRIMMING
		var clipped_btn := (need.y > ctrl.size.y + 2.0) if trims_overrun else (need.x > ctrl.size.x + 2.0 or need.y > ctrl.size.y + 2.0)
		if clipped_btn:
			return {
				"kind": "text_clipped",
				"severity": "warning",
				"node": path,
				"class": ctrl.get_class(),
				"text": text.left(80),
				"size": [snappedf(ctrl.size.x, 0.1), snappedf(ctrl.size.y, 0.1)],
				"needed": [snappedf(need.x, 0.1), snappedf(need.y, 0.1)],
				"message": "%s (%s) text %s needs %.0fx%.0f px but rect is %.0fx%.0f px" % [path, ctrl.get_class(), JSON.stringify(text.left(40)), need.x, need.y, ctrl.size.x, ctrl.size.y],
			}
		return {}

	if ctrl is RichTextLabel:
		var parsed: String = ctrl.get_parsed_text()
		if parsed.strip_edges().is_empty() or ctrl.scroll_active:
			return {}
		var content_h: float = float(ctrl.get_content_height())
		var content_w: float = float(ctrl.get_content_width())
		var overflow_h: bool = content_h > ctrl.size.y + 2.0
		var overflow_w: bool = (ctrl as RichTextLabel).autowrap_mode == TextServer.AUTOWRAP_OFF and content_w > ctrl.size.x + 2.0
		if overflow_h or overflow_w:
			return {
				"kind": "text_clipped",
				"severity": "warning",
				"node": path,
				"class": "RichTextLabel",
				"text": parsed.left(80),
				"size": [snappedf(ctrl.size.x, 0.1), snappedf(ctrl.size.y, 0.1)],
				"needed": [snappedf(content_w, 0.1), snappedf(content_h, 0.1)],
				"message": "%s (RichTextLabel) content needs %.0fx%.0f px but rect is %.0fx%.0f px (scroll_active=false)" % [path, content_w, content_h, ctrl.size.x, ctrl.size.y],
			}
	return {}


func _check_focus_neighbors(ctrl: Control, path: String, findings: Array[Dictionary]) -> void:
	var props := [
		["focus_neighbor_left", ctrl.focus_neighbor_left],
		["focus_neighbor_top", ctrl.focus_neighbor_top],
		["focus_neighbor_right", ctrl.focus_neighbor_right],
		["focus_neighbor_bottom", ctrl.focus_neighbor_bottom],
		["focus_next", ctrl.focus_next],
		["focus_previous", ctrl.focus_previous],
	]
	for pair in props:
		var prop_name: String = pair[0]
		var np: NodePath = pair[1]
		if np.is_empty():
			continue
		var target := ctrl.get_node_or_null(np)
		if target == null:
			findings.append({
				"kind": "broken_focus_neighbor",
				"severity": "error",
				"node": path,
				"property": prop_name,
				"target": str(np),
				"message": "%s.%s points to missing node %s" % [path, prop_name, str(np)],
			})
		elif not (target is Control):
			findings.append({
				"kind": "broken_focus_neighbor",
				"severity": "error",
				"node": path,
				"property": prop_name,
				"target": play.short_path(target),
				"message": "%s.%s points to non-Control %s (%s)" % [path, prop_name, play.short_path(target), target.get_class()],
			})
		elif target.focus_mode == Control.FOCUS_NONE:
			findings.append({
				"kind": "broken_focus_neighbor",
				"severity": "warning",
				"node": path,
				"property": prop_name,
				"target": play.short_path(target),
				"message": "%s.%s points to non-focusable Control %s (focus_mode=NONE)" % [path, prop_name, play.short_path(target)],
			})
		elif not target.is_visible_in_tree():
			findings.append({
				"kind": "broken_focus_neighbor",
				"severity": "warning",
				"node": path,
				"property": prop_name,
				"target": play.short_path(target),
				"message": "%s.%s points to hidden Control %s" % [path, prop_name, play.short_path(target)],
			})


# ---------------------------------------------------------------------------
# 2. `gdblood play scene-audit [--json]`
# ---------------------------------------------------------------------------

func scene_audit(rest: String) -> void:
	var max_nodes := DEFAULT_MAX_NODES
	var ignored_kinds := {}
	var top: Node = play.root
	var node_parts: PackedStringArray = []
	var tokens := _split_audit_tokens(rest)
	var i := 0
	while i < tokens.size():
		if tokens[i] == "--max-nodes":
			if i + 1 >= tokens.size() or not tokens[i + 1].is_valid_int() or int(tokens[i + 1]) < 1:
				play.reply.error = "`scene-audit --max-nodes` needs a positive integer"
				return
			max_nodes = int(tokens[i + 1])
			i += 2
		elif tokens[i] == "--ignore":
			if i + 1 >= tokens.size() or tokens[i + 1].strip_edges().is_empty():
				play.reply.error = "`scene-audit --ignore` needs a finding kind"
				return
			_add_ignored_kinds(ignored_kinds, tokens[i + 1])
			i += 2
		elif tokens[i].begins_with("--"):
			play.reply.error = "`scene-audit` has no option `%s`" % tokens[i]
			return
		else:
			node_parts.append(tokens[i])
			i += 1
	if not node_parts.is_empty():
		var target_path := " ".join(node_parts)
		top = play.find(target_path)
		if top == null:
			return
	var result := _collect_scene_audit(top, max_nodes, ignored_kinds)
	play.reply.value = result
	play.reply.text = _format_audit_text(
		"scene-audit",
		result["counts"],
		result["findings"],
		"checked %d nodes (%d Node3D, %d Node2D)" % [int(result["node_count"]), int(result["node3d_count"]), int(result["node2d_count"])],
	)


func _collect_scene_audit(top: Node, max_nodes: int, ignored_kinds := {}) -> Dictionary:
	var findings: Array[Dictionary] = []
	var meshes: Array[Dictionary] = []
	var total_nodes := 0
	var count_3d := 0
	var count_2d := 0
	var class_counts := {}

	var queue: Array[Node] = [top]
	while not queue.is_empty():
		var node: Node = queue.pop_back()
		if node == null or node.name == "_GdBloodPlayOverlay":
			continue
		if node is SubViewport and not _is_active_subviewport(node as SubViewport):
			continue
		total_nodes += 1
		if total_nodes % 128 == 0:
			play.watch.beat += 1
		var cls := node.get_class()
		class_counts[cls] = int(class_counts.get(cls, 0)) + 1

		if node is Node3D:
			count_3d += 1
			var path: String = play.short_path(node)
			var check_xf := not _is_kind_ignored(ignored_kinds, "invalid_transform") and not _is_node_ignored(node, "invalid_transform")
			var xf_bad := _check_transform_3d(node, path, findings) if check_xf else false
			if node is MeshInstance3D and node.is_visible_in_tree():
				if node.mesh == null:
					if not _is_kind_ignored(ignored_kinds, "missing_mesh") and not _is_node_ignored(node, "missing_mesh"):
						findings.append({
							"kind": "missing_mesh",
							"severity": "warning",
							"node": path,
							"message": "%s (MeshInstance3D) is visible with no mesh assigned" % path,
						})
				else:
					if not _is_kind_ignored(ignored_kinds, "missing_material") and not _is_node_ignored(node, "missing_material"):
						_check_mesh_materials(node, path, findings)
					if not xf_bad and meshes.size() < MAX_ZFIGHT_MESHES:
						var local_aabb: AABB = node.get_aabb()
						if _aabb_is_finite(local_aabb):
							var world_aabb := _transform_aabb(node.global_transform, local_aabb)
							if _aabb_is_finite(world_aabb):
								meshes.append({
									"node": node,
									"path": path,
									"aabb": world_aabb,
								})
		elif node is Node2D:
			count_2d += 1
			var path: String = play.short_path(node)
			if not _is_kind_ignored(ignored_kinds, "invalid_transform") and not _is_node_ignored(node, "invalid_transform"):
				_check_transform_2d(node, path, findings)

		var children := node.get_children()
		for ci in range(children.size() - 1, -1, -1):
			queue.append(children[ci])

	# 2c. Coplanar AABB z-fighting candidates.
	if not _is_kind_ignored(ignored_kinds, "z_fighting_candidate"):
		for a_idx in range(meshes.size()):
			play.watch.beat += 1
			var a: Dictionary = meshes[a_idx]
			var na: Node = a["node"]
			if _is_node_ignored(na, "z_fighting_candidate"):
				continue
			var ba: AABB = a["aabb"]
			for b_idx in range(a_idx + 1, meshes.size()):
				var b: Dictionary = meshes[b_idx]
				var nb: Node = b["node"]
				if _is_node_ignored(nb, "z_fighting_candidate"):
					continue
				var bb: AABB = b["aabb"]
				var axis := _zfighting_axis(ba, bb)
				if not axis.is_empty():
					findings.append({
						"kind": "z_fighting_candidate",
						"severity": "warning",
						"node": a["path"],
						"other": b["path"],
						"axis": axis,
						"message": "%s and %s have coplanar overlapping AABBs on %s axis (z-fighting candidate)" % [a["path"], b["path"], axis],
					})

	# 2d. All-black / uniform viewport frame check (skipped in --headless).
	var viewport_status := "skipped_headless"
	if DisplayServer.get_name() != "headless":
		play.draw()
		if play.root.find_children("*", "SubViewport", true, false):
			play.draw()
			play.draw()
		var tex := play.root.get_texture()
		var img: Image = tex.get_image() if tex != null else null
		if img != null and img.get_width() > 0 and img.get_height() > 0:
			var uniform := _check_uniform_image(img)
			viewport_status = uniform["status"]
			if uniform["is_uniform"]:
				var vp_kind := "blank_viewport" if uniform["is_black"] else "uniform_viewport"
				if not _is_kind_ignored(ignored_kinds, vp_kind) and not _is_node_ignored(top, vp_kind):
					findings.append({
						"kind": vp_kind,
						"severity": "error" if uniform["is_black"] else "warning",
						"node": "root",
						"color": uniform["hex"],
						"message": "viewport frame is all black (#%s)" % uniform["hex"] if uniform["is_black"] else "viewport frame is a uniform solid color (#%s)" % uniform["hex"],
					})

	# 2e. Runaway node count check.
	if total_nodes > max_nodes and not _is_kind_ignored(ignored_kinds, "runaway_node_count") and not _is_node_ignored(top, "runaway_node_count"):
		var top_classes := _top_class_counts(class_counts, 3)
		findings.append({
			"kind": "runaway_node_count",
			"severity": "warning",
			"node": play.short_path(top),
			"node_count": total_nodes,
			"max_nodes": max_nodes,
			"top_classes": top_classes,
			"message": "scene tree has %d nodes (threshold %d; top classes: %s)" % [total_nodes, max_nodes, _format_top_classes(top_classes)],
		})

	var summary := _summarize_findings(findings)
	return {
		"ok": findings.is_empty(),
		"node_count": total_nodes,
		"node3d_count": count_3d,
		"node2d_count": count_2d,
		"mesh_count": meshes.size(),
		"max_nodes": max_nodes,
		"viewport_check": viewport_status,
		"counts": summary,
		"findings": findings,
	}


func _is_bad_float(v: float) -> bool:
	return is_nan(v) or is_inf(v)


func _vec3_has_bad(v: Vector3) -> bool:
	return _is_bad_float(v.x) or _is_bad_float(v.y) or _is_bad_float(v.z)


func _vec2_has_bad(v: Vector2) -> bool:
	return _is_bad_float(v.x) or _is_bad_float(v.y)


func _check_transform_3d(node: Node3D, path: String, findings: Array[Dictionary]) -> bool:
	var t := node.transform
	var gt := node.global_transform
	var bad_local := _vec3_has_bad(t.origin) or _vec3_has_bad(t.basis.x) or _vec3_has_bad(t.basis.y) or _vec3_has_bad(t.basis.z) or _vec3_has_bad(node.scale)
	var bad_global := _vec3_has_bad(gt.origin) or _vec3_has_bad(gt.basis.x) or _vec3_has_bad(gt.basis.y) or _vec3_has_bad(gt.basis.z)
	if bad_local or bad_global:
		findings.append({
			"kind": "invalid_transform",
			"severity": "error",
			"node": path,
			"class": node.get_class(),
			"message": "%s (%s) has NaN/Inf in transform or scale" % [path, node.get_class()],
		})
		return true
	if node.is_visible_in_tree():
		var sc := node.scale
		if absf(sc.x) < 1e-6 or absf(sc.y) < 1e-6 or absf(sc.z) < 1e-6:
			findings.append({
				"kind": "invalid_transform",
				"severity": "warning",
				"node": path,
				"class": node.get_class(),
				"scale": [sc.x, sc.y, sc.z],
				"message": "%s (%s) has zero/degenerate scale (%.4f, %.4f, %.4f)" % [path, node.get_class(), sc.x, sc.y, sc.z],
			})
	return false


func _check_transform_2d(node: Node2D, path: String, findings: Array[Dictionary]) -> bool:
	var t := node.transform
	var gt := node.global_transform
	var bad := _vec2_has_bad(t.origin) or _vec2_has_bad(t.x) or _vec2_has_bad(t.y) or _vec2_has_bad(gt.origin) or _vec2_has_bad(gt.x) or _vec2_has_bad(gt.y) or _vec2_has_bad(node.scale) or _is_bad_float(node.rotation)
	if bad:
		findings.append({
			"kind": "invalid_transform",
			"severity": "error",
			"node": path,
			"class": node.get_class(),
			"message": "%s (%s) has NaN/Inf in 2D transform, rotation, or scale" % [path, node.get_class()],
		})
		return true
	if node.is_visible_in_tree():
		var sc := node.scale
		if absf(sc.x) < 1e-6 or absf(sc.y) < 1e-6:
			findings.append({
				"kind": "invalid_transform",
				"severity": "warning",
				"node": path,
				"class": node.get_class(),
				"scale": [sc.x, sc.y],
				"message": "%s (%s) has zero/degenerate 2D scale (%.4f, %.4f)" % [path, node.get_class(), sc.x, sc.y],
			})
	return false


func _check_mesh_materials(node: MeshInstance3D, path: String, findings: Array[Dictionary]) -> void:
	if node.material_override != null:
		return
	var mesh: Mesh = node.mesh
	var surf_count := mesh.get_surface_count()
	if surf_count == 0:
		findings.append({
			"kind": "missing_material",
			"severity": "warning",
			"node": path,
			"surface": 0,
			"message": "%s (MeshInstance3D) mesh has 0 surfaces" % path,
		})
		return
	var prim_mat: Material = mesh.material if mesh is PrimitiveMesh else null
	var missing_surfaces: Array[int] = []
	for s in range(surf_count):
		var override_mat := node.get_surface_override_material(s)
		var surf_mat := mesh.surface_get_material(s)
		if override_mat == null and surf_mat == null and prim_mat == null:
			missing_surfaces.append(s)
	if not missing_surfaces.is_empty():
		findings.append({
			"kind": "missing_material",
			"severity": "warning",
			"node": path,
			"surfaces": missing_surfaces,
			"message": "%s (MeshInstance3D) has no material on surface(s) %s" % [path, str(missing_surfaces)],
		})


func _aabb_is_finite(box: AABB) -> bool:
	return not _vec3_has_bad(box.position) and not _vec3_has_bad(box.size)


func _transform_aabb(xf: Transform3D, box: AABB) -> AABB:
	var p0 := xf * box.get_endpoint(0)
	var out := AABB(p0, Vector3.ZERO)
	for i in range(1, 8):
		out = out.expand(xf * box.get_endpoint(i))
	return out


func _zfighting_axis(a: AABB, b: AABB) -> String:
	if not a.grow(ZFIGHT_EPS).intersects(b):
		return ""
	var axis_names: Array[String] = ["X", "Y", "Z"]
	var a_min: Array[float] = [a.position.x, a.position.y, a.position.z]
	var a_max: Array[float] = [a.end.x, a.end.y, a.end.z]
	var b_min: Array[float] = [b.position.x, b.position.y, b.position.z]
	var b_max: Array[float] = [b.end.x, b.end.y, b.end.z]
	var overlaps: Array[float] = [
		minf(a_max[0], b_max[0]) - maxf(a_min[0], b_min[0]),
		minf(a_max[1], b_max[1]) - maxf(a_min[1], b_min[1]),
		minf(a_max[2], b_max[2]) - maxf(a_min[2], b_min[2]),
	]
	for k in range(3):
		var o1 := (k + 1) % 3
		var o2 := (k + 2) % 3
		if overlaps[o1] <= ZFIGHT_MIN_OVERLAP or overlaps[o2] <= ZFIGHT_MIN_OVERLAP:
			continue
		var thin_a: bool = (a_max[k] - a_min[k]) < ZFIGHT_THIN_LIMIT
		var thin_b: bool = (b_max[k] - b_min[k]) < ZFIGHT_THIN_LIMIT
		if thin_a and thin_b:
			var ca: float = 0.5 * (a_min[k] + a_max[k])
			var cb: float = 0.5 * (b_min[k] + b_max[k])
			if absf(ca - cb) < ZFIGHT_EPS:
				return axis_names[k]
		elif overlaps[k] > 0.001:
			# Suppress enclosing room / container meshes whose floor/wall plane touches an interior prop's AABB.
			if not thin_a and not thin_b:
				var a_encloses_b := a.grow(ZFIGHT_EPS).encloses(b)
				var b_encloses_a := b.grow(ZFIGHT_EPS).encloses(a)
				if (a_encloses_b and a.get_volume() > b.get_volume() * 1.5) or (b_encloses_a and b.get_volume() > a.get_volume() * 1.5):
					continue
			if absf(a_min[k] - b_min[k]) < ZFIGHT_EPS or absf(a_max[k] - b_max[k]) < ZFIGHT_EPS:
				return axis_names[k]
	return ""


func _check_uniform_image(img: Image) -> Dictionary:
	var w := img.get_width()
	var h := img.get_height()
	var cols := mini(w, 32)
	var rows := mini(h, 18)
	var first := img.get_pixel(0, 0)
	var fr := first.r8
	var fg := first.g8
	var fb := first.b8
	var tol := 2
	var all_same := true
	for ry in range(rows):
		var y := int((float(ry) + 0.5) * float(h) / float(rows))
		y = clampi(y, 0, h - 1)
		for rx in range(cols):
			var x := int((float(rx) + 0.5) * float(w) / float(cols))
			x = clampi(x, 0, w - 1)
			var c := img.get_pixel(x, y)
			if absi(c.r8 - fr) > tol or absi(c.g8 - fg) > tol or absi(c.b8 - fb) > tol:
				all_same = false
				break
		if not all_same:
			break
	var hex := "%02x%02x%02x" % [fr, fg, fb]
	var is_black := all_same and fr <= tol and fg <= tol and fb <= tol
	return {
		"is_uniform": all_same,
		"is_black": is_black,
		"hex": hex,
		"status": "all_black" if is_black else ("uniform_color" if all_same else "ok"),
	}


func _top_class_counts(class_counts: Dictionary, limit: int) -> Array[Dictionary]:
	var pairs: Array[Dictionary] = []
	for k in class_counts:
		pairs.append({"class": str(k), "count": int(class_counts[k])})
	pairs.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a["count"] > b["count"])
	return pairs.slice(0, mini(limit, pairs.size()))


func _format_top_classes(top_classes: Array[Dictionary]) -> String:
	var parts: Array[String] = []
	for item in top_classes:
		parts.append("%s=%d" % [item["class"], item["count"]])
	return ", ".join(parts)


# ---------------------------------------------------------------------------
# 3. `gdblood play filmstrip OUT.png [--frames 60] [--shots 6]`
# ---------------------------------------------------------------------------

func filmstrip(ask: Dictionary) -> void:
	if DisplayServer.get_name() == "headless":
		play.reply.error = "a game started with --headless draws nothing. Start it without that for filmstrip"
		return
	var out_path := str(ask.get("out", ""))
	var total_frames := int(ask.get("frames", 60))
	var shots := int(ask.get("shots", 6))
	if out_path.is_empty():
		play.reply.error = "`filmstrip` needs an output PNG path"
		return
	if total_frames < 0:
		play.reply.error = "`filmstrip --frames` must be 0 or greater"
		return
	if shots < 1 or shots > MAX_FILMSTRIP_SHOTS:
		play.reply.error = "`filmstrip --shots` must be between 1 and %d" % MAX_FILMSTRIP_SHOTS
		return

	var tps := maxf(1.0, float(Engine.physics_ticks_per_second))
	var start_frame: int = play.frame
	var captured: Array[Dictionary] = []
	var prev_offset := 0
	var has_subviewport := not play.root.find_children("*", "SubViewport", true, false).is_empty()

	for i in range(shots):
		var target_offset := 0
		if shots > 1:
			target_offset = roundi(float(i) * float(total_frames) / float(shots - 1))
		else:
			target_offset = total_frames
		var delta := target_offset - prev_offset
		if delta > 0:
			await play.frames(delta)
			prev_offset = target_offset
		play.draw()
		if has_subviewport:
			play.draw()
			play.draw()
		var tex := play.root.get_texture()
		var img: Image = tex.get_image() if tex != null else null
		if img == null or img.get_width() <= 0 or img.get_height() <= 0:
			play.reply.error = "cannot capture viewport frame %d for filmstrip" % play.frame
			return
		var ms := roundi(float(target_offset) * 1000.0 / tps)
		captured.append({
			"index": i,
			"frame": play.frame,
			"offset_frames": target_offset,
			"ms": ms,
			"image": img,
		})

	var sheet_info := _compose_contact_sheet(captured)
	var sheet: Image = sheet_info["image"]
	var save_err := sheet.save_png(out_path)
	if save_err != OK:
		play.reply.error = "cannot write %s: %s" % [out_path, error_string(save_err)]
		return

	var shot_meta: Array[Dictionary] = []
	for item in captured:
		shot_meta.append({
			"index": item["index"],
			"frame": item["frame"],
			"offset_frames": item["offset_frames"],
			"ms": item["ms"],
		})
	var cols: int = sheet_info["cols"]
	var rows: int = sheet_info["rows"]
	var w := sheet.get_width()
	var h := sheet.get_height()
	play.reply.value = {
		"path": out_path,
		"width": w,
		"height": h,
		"cols": cols,
		"rows": rows,
		"tile_width": sheet_info["tile_w"],
		"tile_height": sheet_info["tile_h"],
		"start_frame": start_frame,
		"frames_stepped": prev_offset,
		"shots": shot_meta,
	}
	play.reply.text = "%s, %dx%d (%d shots over %d frames, %dx%d grid)" % [out_path, w, h, shots, prev_offset, cols, rows]


func _compose_contact_sheet(captured: Array[Dictionary]) -> Dictionary:
	var n := captured.size()
	var cols := 1
	if n == 4:
		cols = 2
	elif n <= 9:
		cols = mini(n, 3)
	elif n <= 16:
		cols = 4
	elif n <= 25:
		cols = 5
	else:
		cols = 6
	var rows := ceili(float(n) / float(cols))

	var first_img: Image = captured[0]["image"]
	var src_w := first_img.get_width()
	var src_h := first_img.get_height()
	var tile_w := mini(src_w, MAX_TILE_WIDTH)
	var tile_h := maxi(1, roundi(float(src_h) * float(tile_w) / float(src_w)))

	var cell_w := tile_w + 2
	var cell_h := TILE_HEADER_H + tile_h + 2
	var sheet_w := TILE_PADDING + cols * (cell_w + TILE_PADDING)
	var sheet_h := TILE_PADDING + rows * (cell_h + TILE_PADDING)

	var sheet := Image.create_empty(sheet_w, sheet_h, false, Image.FORMAT_RGBA8)
	sheet.fill(Color(0.094, 0.102, 0.122, 1.0))

	var border_col := Color(0.24, 0.27, 0.33, 1.0)
	var header_col := Color(0.06, 0.07, 0.09, 1.0)
	var text_col := Color(0.95, 0.96, 0.98, 1.0)

	for idx in range(n):
		play.watch.beat += 1
		var item: Dictionary = captured[idx]
		var img: Image = item["image"]
		if img.get_format() != Image.FORMAT_RGBA8:
			img.convert(Image.FORMAT_RGBA8)
		if img.get_width() != tile_w or img.get_height() != tile_h:
			img.resize(tile_w, tile_h, Image.INTERPOLATE_BILINEAR)

		var col := idx % cols
		var row := idx / cols
		var x0 := TILE_PADDING + col * (cell_w + TILE_PADDING)
		var y0 := TILE_PADDING + row * (cell_h + TILE_PADDING)

		# Border & dark label header bar.
		sheet.fill_rect(Rect2i(x0, y0, cell_w, cell_h), border_col)
		sheet.fill_rect(Rect2i(x0 + 1, y0 + 1, tile_w, TILE_HEADER_H), header_col)
		sheet.blit_rect(img, Rect2i(0, 0, tile_w, tile_h), Vector2i(x0 + 1, y0 + 1 + TILE_HEADER_H))

		var label := "#%d F%d %dMS" % [idx + 1, int(item["frame"]), int(item["ms"])]
		_draw_pixel_text(sheet, x0 + 7, y0 + 5, label, text_col, 2)

	return {
		"image": sheet,
		"cols": cols,
		"rows": rows,
		"tile_w": tile_w,
		"tile_h": tile_h,
	}


static func _draw_pixel_text(img: Image, x: int, y: int, text: String, color: Color, scale: int = 2) -> void:
	var upper := text.to_upper()
	var cursor_x := x
	var max_w := img.get_width()
	var max_h := img.get_height()
	for i in range(upper.length()):
		var ch := upper.substr(i, 1)
		var rows: Array = FONT_5X7.get(ch, FONT_5X7[" "])
		for r in range(7):
			var bits: int = rows[r]
			for c in range(5):
				if (bits & (1 << (4 - c))) != 0:
					var px := cursor_x + c * scale
					var py := y + r * scale
					if px >= 0 and py >= 0 and px + scale <= max_w and py + scale <= max_h:
						img.fill_rect(Rect2i(px, py, scale, scale), color)
		cursor_x += 6 * scale


static func _draw_rect_outline(img: Image, rx: int, ry: int, rw: int, rh: int, color: Color, thickness: int = 2) -> void:
	var w := img.get_width()
	var h := img.get_height()
	var x0 := clampi(rx, 0, w - 1)
	var y0 := clampi(ry, 0, h - 1)
	var x1 := clampi(rx + rw - 1, 0, w - 1)
	var y1 := clampi(ry + rh - 1, 0, h - 1)
	var bw := maxi(1, x1 - x0 + 1)
	var bh := maxi(1, y1 - y0 + 1)
	var t := maxi(1, thickness)
	img.fill_rect(Rect2i(x0, y0, bw, mini(t, bh)), color)
	img.fill_rect(Rect2i(x0, maxi(y0, y1 - t + 1), bw, mini(t, bh)), color)
	img.fill_rect(Rect2i(x0, y0, mini(t, bw), bh), color)
	img.fill_rect(Rect2i(maxi(x0, x1 - t + 1), y0, mini(t, bw), bh), color)


# ---------------------------------------------------------------------------
# 4. `gdblood play diff-shot A.png B.png [--out DIFF.png] [--expect-same] [--json]`
# ---------------------------------------------------------------------------

func diff_shot(ask: Dictionary) -> void:
	var path_a := str(ask.get("a", ""))
	var path_b := str(ask.get("b", ""))
	var out_path := str(ask.get("out", ""))
	var threshold := int(ask.get("threshold", 0))
	var expect_same := bool(ask.get("expect_same", false))
	var res := diff_images(path_a, path_b, out_path, threshold, play.watch)
	if res.has("error"):
		play.reply.error = str(res["error"])
		return
	var summary := format_diff_text(res)
	play.reply.value = res
	if expect_same and not bool(res["same"]):
		play.reply.error = "images differ: " + summary
	else:
		play.reply.text = summary


static func diff_images(path_a: String, path_b: String, out_path: String = "", threshold: int = 0, watch: RefCounted = null) -> Dictionary:
	if path_a.is_empty() or path_b.is_empty():
		return {"error": "`diff-shot` needs two PNG paths: A.png B.png"}
	if not FileAccess.file_exists(path_a):
		return {"error": "cannot read %s: file not found" % path_a}
	if not FileAccess.file_exists(path_b):
		return {"error": "cannot read %s: file not found" % path_b}
	var img_a := Image.load_from_file(path_a)
	if img_a == null or img_a.is_empty():
		return {"error": "cannot decode PNG %s" % path_a}
	var img_b := Image.load_from_file(path_b)
	if img_b == null or img_b.is_empty():
		return {"error": "cannot decode PNG %s" % path_b}

	if img_a.get_format() != Image.FORMAT_RGBA8:
		img_a.convert(Image.FORMAT_RGBA8)
	if img_b.get_format() != Image.FORMAT_RGBA8:
		img_b.convert(Image.FORMAT_RGBA8)

	var wa := img_a.get_width()
	var ha := img_a.get_height()
	var wb := img_b.get_width()
	var hb := img_b.get_height()
	var w := maxi(wa, wb)
	var h := maxi(ha, hb)
	var total := w * h
	var size_mismatch := wa != wb or ha != hb
	var bytes_a := img_a.get_data()
	var bytes_b := img_b.get_data()
	var want_out := not out_path.is_empty()

	# Fast path: identical dimensions and byte-identical RGBA buffers.
	if not size_mismatch and bytes_a == bytes_b:
		if want_out:
			var dim := _make_dimmed_image(bytes_b, w, h)
			var err := dim.save_png(out_path)
			if err != OK:
				return {"error": "cannot write %s: %s" % [out_path, error_string(err)]}
		var identical := {
			"same": true,
			"size_mismatch": false,
			"size_a": [wa, ha],
			"size_b": [wb, hb],
			"total_pixels": total,
			"changed_pixels": 0,
			"changed_percent": 0.0,
			"max_channel_delta": 0,
			"bbox": null,
		}
		if want_out:
			identical["out"] = out_path
		return identical

	var out_bytes := PackedByteArray()
	if want_out:
		out_bytes.resize(total * 4)

	var changed := 0
	var max_delta := 0
	var min_x := w
	var min_y := h
	var max_x := -1
	var max_y := -1

	for y in range(h):
		if watch != null and (y & 63) == 0:
			watch.beat += 1
		var in_a_y := y < ha
		var in_b_y := y < hb
		var row_a := y * wa
		var row_b := y * wb
		var row_out := y * w
		for x in range(w):
			var in_a := in_a_y and x < wa
			var in_b := in_b_y and x < wb
			var is_diff := false
			var dr := 0
			var dg := 0
			var db := 0
			var da := 0
			var br := 0
			var bg := 0
			var bb := 0
			if in_a and in_b:
				var ia := (row_a + x) * 4
				var ib := (row_b + x) * 4
				var ar := bytes_a[ia]
				var ag := bytes_a[ia + 1]
				var ab := bytes_a[ia + 2]
				var aa := bytes_a[ia + 3]
				br = bytes_b[ib]
				bg = bytes_b[ib + 1]
				bb = bytes_b[ib + 2]
				var ba := bytes_b[ib + 3]
				if ar != br or ag != bg or ab != bb or aa != ba:
					dr = absi(ar - br)
					dg = absi(ag - bg)
					db = absi(ab - bb)
					da = absi(aa - ba)
					var d := maxi(maxi(dr, dg), maxi(db, da))
					if d > threshold:
						is_diff = true
						if d > max_delta:
							max_delta = d
			else:
				is_diff = true
				max_delta = 255
				if in_b:
					var ib2 := (row_b + x) * 4
					br = bytes_b[ib2]
					bg = bytes_b[ib2 + 1]
					bb = bytes_b[ib2 + 2]

			if is_diff:
				changed += 1
				if x < min_x:
					min_x = x
				if x > max_x:
					max_x = x
				if y < min_y:
					min_y = y
				if y > max_y:
					max_y = y
				if want_out:
					var io := (row_out + x) * 4
					out_bytes[io] = 255
					out_bytes[io + 1] = 48 if (in_a and in_b) else 220
					out_bytes[io + 2] = 96 if (in_a and in_b) else 255
					out_bytes[io + 3] = 255
			elif want_out:
				var lum := int((br * 77 + bg * 150 + bb * 29) >> 8)
				var dim_v := int(lum * 35 / 100)
				var io2 := (row_out + x) * 4
				out_bytes[io2] = dim_v
				out_bytes[io2 + 1] = dim_v
				out_bytes[io2 + 2] = dim_v
				out_bytes[io2 + 3] = 255

	var bbox: Variant = null
	if changed > 0:
		bbox = {
			"x": min_x,
			"y": min_y,
			"width": max_x - min_x + 1,
			"height": max_y - min_y + 1,
		}
	if want_out:
		var diff_img := Image.create_from_data(w, h, false, Image.FORMAT_RGBA8, out_bytes)
		if changed > 0:
			_draw_rect_outline(diff_img, min_x, min_y, max_x - min_x + 1, max_y - min_y + 1, Color(1.0, 0.92, 0.15, 1.0), 2)
		var save_err := diff_img.save_png(out_path)
		if save_err != OK:
			return {"error": "cannot write %s: %s" % [out_path, error_string(save_err)]}

	var pct := snappedf((float(changed) / float(total)) * 100.0, 0.0001) if total > 0 else 0.0
	var out := {
		"same": changed == 0 and not size_mismatch,
		"size_mismatch": size_mismatch,
		"size_a": [wa, ha],
		"size_b": [wb, hb],
		"total_pixels": total,
		"changed_pixels": changed,
		"changed_percent": pct,
		"max_channel_delta": max_delta,
		"bbox": bbox,
	}
	if want_out:
		out["out"] = out_path
	return out


static func _make_dimmed_image(bytes: PackedByteArray, w: int, h: int) -> Image:
	var n := w * h
	var out := PackedByteArray()
	out.resize(n * 4)
	for i in range(n):
		var o := i * 4
		var lum := int((bytes[o] * 77 + bytes[o + 1] * 150 + bytes[o + 2] * 29) >> 8)
		var v := int(lum * 35 / 100)
		out[o] = v
		out[o + 1] = v
		out[o + 2] = v
		out[o + 3] = 255
	return Image.create_from_data(w, h, false, Image.FORMAT_RGBA8, out)


static func format_diff_text(res: Dictionary) -> String:
	var changed := int(res["changed_pixels"])
	var total := int(res["total_pixels"])
	var pct := float(res["changed_percent"])
	var out_note := ", diff written to %s" % str(res["out"]) if res.has("out") else ""
	if bool(res["same"]):
		return "identical (%dx%d, 0 changed pixels%s)" % [int(res["size_a"][0]), int(res["size_a"][1]), out_note]
	var size_note := ""
	if bool(res["size_mismatch"]):
		size_note = " (size mismatch: %dx%d vs %dx%d)" % [int(res["size_a"][0]), int(res["size_a"][1]), int(res["size_b"][0]), int(res["size_b"][1])]
	var bbox_note := ""
	if res["bbox"] is Dictionary:
		var bb: Dictionary = res["bbox"]
		bbox_note = ", bbox (%d,%d %dx%d)" % [int(bb["x"]), int(bb["y"]), int(bb["width"]), int(bb["height"])]
	return "%d of %d pixels changed (%.2f%%)%s%s%s" % [changed, total, pct, size_note, bbox_note, out_note]


# ---------------------------------------------------------------------------
# 5. `gdblood play zoom` (crop + `--from-diff`, pure Godot Image API)
# ---------------------------------------------------------------------------

func zoom(ask: Dictionary) -> void:
	var mode := str(ask.get("mode", "crop"))
	var out_path := str(ask.get("out", ""))
	var scale := int(ask.get("scale", 3))
	var res := {}
	if mode == "from_diff":
		var path_a := str(ask.get("a", ""))
		var path_b := str(ask.get("b", ""))
		var pad := int(ask.get("pad", 16))
		var threshold := int(ask.get("threshold", 0))
		res = zoom_from_diff(path_a, path_b, pad, scale, threshold, out_path, play.watch)
	else:
		var in_path := str(ask.get("in", ""))
		var x := int(ask.get("x", 0))
		var y := int(ask.get("y", 0))
		var w := int(ask.get("w", 0))
		var h := int(ask.get("h", 0))
		res = zoom_image(in_path, x, y, w, h, scale, out_path)
	if res.has("error"):
		play.reply.error = str(res["error"])
		return
	play.reply.value = res
	play.reply.text = format_zoom_text(res)


static func zoom_image(in_path: String, x: int, y: int, w: int, h: int, scale: int, out_path: String) -> Dictionary:
	if in_path.is_empty():
		return {"error": "`zoom` needs an input PNG path"}
	if out_path.is_empty():
		return {"error": "`zoom` needs `--out OUT.png`"}
	if w < 1 or h < 1:
		return {"error": "`zoom` crop width and height must be positive"}
	if scale < 1 or scale > 8:
		return {"error": "`zoom --scale` must be between 1 and 8"}
	if not FileAccess.file_exists(in_path):
		return {"error": "cannot read %s: file not found" % in_path}
	var img := Image.load_from_file(in_path)
	if img == null or img.is_empty():
		return {"error": "cannot decode PNG %s" % in_path}
	if img.get_format() != Image.FORMAT_RGBA8:
		img.convert(Image.FORMAT_RGBA8)
	var src_w := img.get_width()
	var src_h := img.get_height()
	var x0 := clampi(x, 0, maxi(0, src_w - 1))
	var y0 := clampi(y, 0, maxi(0, src_h - 1))
	var x1 := clampi(x + w, x0 + 1, src_w)
	var y1 := clampi(y + h, y0 + 1, src_h)
	var cw := x1 - x0
	var ch := y1 - y0
	var clamped := x0 != x or y0 != y or cw != w or ch != h
	var cropped := img.get_region(Rect2i(x0, y0, cw, ch))
	var out_w := cw * scale
	var out_h := ch * scale
	if scale > 1:
		cropped.resize(out_w, out_h, Image.INTERPOLATE_NEAREST)
	var err := cropped.save_png(out_path)
	if err != OK:
		return {"error": "cannot write %s: %s" % [out_path, error_string(err)]}
	return {
		"mode": "crop",
		"in": in_path,
		"out": out_path,
		"source_size": [src_w, src_h],
		"requested": {"x": x, "y": y, "width": w, "height": h},
		"crop": {"x": x0, "y": y0, "width": cw, "height": ch},
		"clamped": clamped,
		"scale": scale,
		"width": out_w,
		"height": out_h,
	}


static func zoom_from_diff(path_a: String, path_b: String, pad: int, scale: int, threshold: int, out_path: String, watch: RefCounted = null) -> Dictionary:
	if path_a.is_empty() or path_b.is_empty():
		return {"error": "`zoom --from-diff` needs two PNG paths: A.png B.png"}
	if out_path.is_empty():
		return {"error": "`zoom --from-diff` needs `--out OUT.png`"}
	if pad < 0:
		return {"error": "`zoom --pad` must be 0 or greater"}
	if scale < 1 or scale > 8:
		return {"error": "`zoom --scale` must be between 1 and 8"}
	var diff := diff_images(path_a, path_b, "", threshold, watch)
	if diff.has("error"):
		return diff
	if bool(diff["same"]):
		return {
			"mode": "from_diff",
			"same": true,
			"a": path_a,
			"b": path_b,
			"size_a": diff["size_a"],
			"size_b": diff["size_b"],
			"changed_pixels": 0,
			"changed_percent": 0.0,
			"bbox": null,
			"pad": pad,
			"scale": scale,
			"written": false,
		}
	var img_a := Image.load_from_file(path_a)
	var img_b := Image.load_from_file(path_b)
	if img_a == null or img_a.is_empty():
		return {"error": "cannot decode PNG %s" % path_a}
	if img_b == null or img_b.is_empty():
		return {"error": "cannot decode PNG %s" % path_b}
	if img_a.get_format() != Image.FORMAT_RGBA8:
		img_a.convert(Image.FORMAT_RGBA8)
	if img_b.get_format() != Image.FORMAT_RGBA8:
		img_b.convert(Image.FORMAT_RGBA8)
	var max_w := maxi(img_a.get_width(), img_b.get_width())
	var max_h := maxi(img_a.get_height(), img_b.get_height())
	var bb: Dictionary = diff["bbox"]
	var x0 := clampi(int(bb["x"]) - pad, 0, maxi(0, max_w - 1))
	var y0 := clampi(int(bb["y"]) - pad, 0, maxi(0, max_h - 1))
	var x1 := clampi(int(bb["x"]) + int(bb["width"]) + pad, x0 + 1, max_w)
	var y1 := clampi(int(bb["y"]) + int(bb["height"]) + pad, y0 + 1, max_h)
	var cw := x1 - x0
	var ch := y1 - y0
	var tile_w := cw * scale
	var tile_h := ch * scale

	var crop_a := _safe_region(img_a, x0, y0, cw, ch)
	var crop_b := _safe_region(img_b, x0, y0, cw, ch)
	if scale > 1:
		crop_a.resize(tile_w, tile_h, Image.INTERPOLATE_NEAREST)
		crop_b.resize(tile_w, tile_h, Image.INTERPOLATE_NEAREST)

	var cell_w := tile_w + 2
	var cell_h := TILE_HEADER_H + tile_h + 2
	var sheet_w := TILE_PADDING + 2 * cell_w + TILE_PADDING + TILE_PADDING
	var sheet_h := TILE_PADDING + cell_h + TILE_PADDING
	var sheet := Image.create_empty(sheet_w, sheet_h, false, Image.FORMAT_RGBA8)
	sheet.fill(Color(0.094, 0.102, 0.122, 1.0))
	var border_col := Color(0.24, 0.27, 0.33, 1.0)
	var header_col := Color(0.06, 0.07, 0.09, 1.0)
	var text_col := Color(0.95, 0.96, 0.98, 1.0)

	var tiles := [["BEFORE", crop_a], ["AFTER", crop_b]]
	for idx in range(2):
		var tx := TILE_PADDING + idx * (cell_w + TILE_PADDING)
		var ty := TILE_PADDING
		sheet.fill_rect(Rect2i(tx, ty, cell_w, cell_h), border_col)
		sheet.fill_rect(Rect2i(tx + 1, ty + 1, tile_w, TILE_HEADER_H), header_col)
		sheet.blit_rect(tiles[idx][1], Rect2i(0, 0, tile_w, tile_h), Vector2i(tx + 1, ty + 1 + TILE_HEADER_H))
		_draw_pixel_text(sheet, tx + 7, ty + 5, tiles[idx][0], text_col, 2)

	var save_err := sheet.save_png(out_path)
	if save_err != OK:
		return {"error": "cannot write %s: %s" % [out_path, error_string(save_err)]}
	return {
		"mode": "from_diff",
		"same": false,
		"a": path_a,
		"b": path_b,
		"out": out_path,
		"written": true,
		"layout": "side_by_side",
		"size_a": diff["size_a"],
		"size_b": diff["size_b"],
		"changed_pixels": diff["changed_pixels"],
		"changed_percent": diff["changed_percent"],
		"bbox": bb,
		"crop": {"x": x0, "y": y0, "width": cw, "height": ch},
		"pad": pad,
		"scale": scale,
		"tile_width": tile_w,
		"tile_height": tile_h,
		"width": sheet_w,
		"height": sheet_h,
	}


static func _safe_region(img: Image, x0: int, y0: int, cw: int, ch: int) -> Image:
	if x0 >= 0 and y0 >= 0 and x0 + cw <= img.get_width() and y0 + ch <= img.get_height():
		return img.get_region(Rect2i(x0, y0, cw, ch))
	var out := Image.create_empty(cw, ch, false, Image.FORMAT_RGBA8)
	out.fill(Color(0.08, 0.08, 0.1, 1.0))
	var ix0 := clampi(x0, 0, img.get_width())
	var iy0 := clampi(y0, 0, img.get_height())
	var ix1 := clampi(x0 + cw, 0, img.get_width())
	var iy1 := clampi(y0 + ch, 0, img.get_height())
	if ix1 > ix0 and iy1 > iy0:
		out.blit_rect(img, Rect2i(ix0, iy0, ix1 - ix0, iy1 - iy0), Vector2i(ix0 - x0, iy0 - y0))
	return out


static func format_zoom_text(res: Dictionary) -> String:
	if str(res.get("mode", "")) == "from_diff":
		if bool(res.get("same", false)):
			var sz: Array = res.get("size_a", [0, 0])
			return "identical (%dx%d, 0 changed pixels; no zoom written)" % [int(sz[0]), int(sz[1])]
		var c: Dictionary = res["crop"]
		return "%s, %dx%d (before/after %dx%d+%d+%d @ %dx; %d changed px)" % [
			str(res["out"]), int(res["width"]), int(res["height"]),
			int(c["width"]), int(c["height"]), int(c["x"]), int(c["y"]),
			int(res["scale"]), int(res["changed_pixels"]),
		]
	var crop: Dictionary = res["crop"]
	var clamp_note := " (clamped)" if bool(res.get("clamped", false)) else ""
	return "%s, %dx%d (%dx%d+%d+%d @ %dx%s)" % [
		str(res["out"]), int(res["width"]), int(res["height"]),
		int(crop["width"]), int(crop["height"]), int(crop["x"]), int(crop["y"]),
		int(res["scale"]), clamp_note,
	]


# ---------------------------------------------------------------------------
# Shared audit formatting helpers
# ---------------------------------------------------------------------------

func _rect_arr(r: Rect2) -> Array:
	return [snappedf(r.position.x, 0.1), snappedf(r.position.y, 0.1), snappedf(r.size.x, 0.1), snappedf(r.size.y, 0.1)]


func _split_audit_tokens(text: String) -> Array[String]:
	var out: Array[String] = []
	var cur := ""
	var quote := ""
	var has_cur := false
	for i in range(text.length()):
		var ch := text.substr(i, 1)
		if not quote.is_empty():
			if ch == quote:
				quote = ""
			else:
				cur += ch
		elif ch == "\"" or ch == "'":
			quote = ch
			has_cur = true
		elif ch == " " or ch == "\t":
			if has_cur:
				out.append(cur)
				cur = ""
				has_cur = false
		else:
			cur += ch
			has_cur = true
	if has_cur:
		out.append(cur)
	return out


func _summarize_findings(findings: Array[Dictionary]) -> Dictionary:
	var errors := 0
	var warnings := 0
	var by_kind := {}
	for f in findings:
		if f.get("severity", "") == "error":
			errors += 1
		else:
			warnings += 1
		var k := str(f.get("kind", "unknown"))
		by_kind[k] = int(by_kind.get(k, 0)) + 1
	return {
		"total": findings.size(),
		"errors": errors,
		"warnings": warnings,
		"by_kind": by_kind,
	}


func _format_audit_text(name: String, summary: Dictionary, findings: Array[Dictionary], scope: String) -> String:
	var total := int(summary["total"])
	if total == 0:
		return "%s: 0 findings (%s)" % [name, scope]
	var lines: PackedStringArray = [
		"%s: %d finding%s (%d error%s, %d warning%s; %s)" % [
			name,
			total, "" if total == 1 else "s",
			int(summary["errors"]), "" if int(summary["errors"]) == 1 else "s",
			int(summary["warnings"]), "" if int(summary["warnings"]) == 1 else "s",
			scope,
		]
	]
	for f in findings:
		lines.append("  [%s] %s: %s" % [str(f.get("severity", "warning")), str(f.get("kind", "")), str(f.get("message", ""))])
	return "\n".join(lines)
