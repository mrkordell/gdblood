# Written by gdblood. It keeps this file up to date, so changes to it are lost.
@tool
extends RefCounted
## Pure-GDScript source hashing and `.made-from` library freshness verification.
##
## Matches `pkg/gdblood_cli/source_hash.blood` and `pkg/gdblood_cli/library_source.blood` bit-for-bit
## (including Windows CRLF/CR/binary normalization) with zero Bash or `gdblood(.exe)` dependency so
## opening a project with an up-to-date prebuilt library lets Play start immediately on any platform.

const OWN_MARK := "Written by gdblood."
const OWNED_LIBRARY_MARKER := "GDBLOOD_OWNED_LIBRARY_V1"
const MARKER_CHUNK_BYTES := 262144
const MARKER_OVERLAP_BYTES := 32
const FALLBACK_WANTED_BLOOD := "0.0.30"
const FALLBACK_GDBLOOD_VERSION := "0.7.0"
const OWN_SOURCE: Array[String] = ["pkg", "scripts/author_lines_table.sh", "scripts/lines-clang"]

const UP_TO_DATE := 0
const OUTDATED := 3
const NOT_OURS := 4
const OTHER_COMPILER := 5
const UNVERIFIABLE := -1


## Reads the expected Blood version from `<gdblood>/pkg/gdblood_cli/library_source.blood` (or
## `scripts/library_source.sh`), falling back to `FALLBACK_WANTED_BLOOD`.
static func read_wanted_blood(gdblood: String) -> String:
	if not gdblood.is_empty():
		var blood_src := gdblood.path_join("pkg/gdblood_cli/library_source.blood")
		if FileAccess.file_exists(blood_src):
			var text := FileAccess.get_file_as_string(blood_src)
			var marker := "pub const WANTED_BLOOD: str = \""
			var start := text.find(marker)
			if start >= 0:
				var from := start + marker.length()
				var end := text.find("\"", from)
				if end > from:
					return text.substr(from, end - from)
		var sh_src := gdblood.path_join("scripts/library_source.sh")
		if FileAccess.file_exists(sh_src):
			var text := FileAccess.get_file_as_string(sh_src)
			var marker := "\nBLOOD_VERSION=\"blood "
			var start := text.find(marker)
			if start >= 0:
				var from := start + marker.length()
				var end := text.find("\"", from)
				if end > from:
					return text.substr(from, end - from)
	return FALLBACK_WANTED_BLOOD


## Reads the gdblood release version from `<gdblood>/VERSION` or `<gdblood>/pkg/gdblood_cli/version.blood`,
## falling back to `FALLBACK_GDBLOOD_VERSION`. Returns a validated semver string without leading `"v"`.
static func read_gdblood_version(gdblood: String) -> String:
	var ver_re := RegEx.create_from_string("^v?(\\d+\\.\\d+\\.\\d+(?:-[A-Za-z0-9._-]+)?)$")
	if not gdblood.is_empty():
		var version_file := gdblood.path_join("VERSION")
		if FileAccess.file_exists(version_file):
			var first := FileAccess.get_file_as_string(version_file).replace("\r\n", "\n").strip_edges().get_slice("\n", 0).strip_edges()
			var m := ver_re.search(first)
			if m != null:
				return m.get_string(1)
		var blood_ver := gdblood.path_join("pkg/gdblood_cli/version.blood")
		if FileAccess.file_exists(blood_ver):
			var text := FileAccess.get_file_as_string(blood_ver)
			var marker := "pub const GDBLOOD_VERSION: str = \""
			var start := text.find(marker)
			if start >= 0:
				var from := start + marker.length()
				var end := text.find("\"", from)
				if end > from:
					var m := ver_re.search(text.substr(from, end - from).strip_edges())
					if m != null:
						return m.get_string(1)
	return FALLBACK_GDBLOOD_VERSION


## Returns the release tag matching `<gdblood>` (e.g. `"v0.4.0"`), safe to interpolate into GitHub URLs.
static func release_tag(gdblood: String) -> String:
	return "v" + read_gdblood_version(gdblood)


## Extracts member folder paths from `workspace.blood`, excluding `.gdblood/` entries.
## Matches `quoted_members` in `pkg/gdblood_cli/source_hash.blood`.
static func quoted_members(manifest: String) -> Array[String]:
	var members: Array[String] = []
	for line in manifest.split("\n"):
		var code := line.split("//")[0]
		var parts := code.split("\"")
		var i := 1
		while i + 1 < parts.size():
			var member := parts[i]
			for ending: String in ["/**", "/*"]:
				if member.ends_with(ending):
					member = member.substr(0, member.length() - ending.length())
					break
			if not member.is_empty() and not member.begins_with(".gdblood/"):
				members.append(member)
			i += 2
	return members


static func _is_left_out(name: String) -> bool:
	return (name.length() > 1 and name.begins_with(".")) or name == "gdblood_generated"


## Walks `starts` under `folder`, matching `source_files` in `pkg/gdblood_cli/source_hash.blood`.
## Returns `{"ok": bool, "files": Array[String]}`.
static func source_files(folder: String, starts: Array[String]) -> Dictionary:
	var files: Array[String] = []
	var pending: Array[String] = []
	for raw_start in starts:
		var start := raw_start
		while start.length() > 1 and start.ends_with("/"):
			start = start.substr(0, start.length() - 1)
		if _is_left_out(start.get_file()):
			continue
		var full := folder.path_join(start)
		if DirAccess.dir_exists_absolute(full):
			pending.append(start)
		else:
			files.append(start)
	while not pending.is_empty():
		var at: String = pending.pop_back()
		var full_dir := folder.path_join(at)
		var dir := DirAccess.open(full_dir)
		if dir == null:
			return {"ok": false, "files": []}
		dir.include_hidden = true
		dir.include_navigational = false
		if dir.list_dir_begin() != OK:
			return {"ok": false, "files": []}
		var entries: Array[Dictionary] = []
		var has_project := false
		while true:
			var entry_name := dir.get_next()
			if entry_name.is_empty():
				break
			if entry_name == "project.godot":
				has_project = true
			entries.append({
				"name": entry_name,
				"is_dir": dir.current_is_dir() and not dir.is_link(entry_name),
			})
		dir.list_dir_end()
		if has_project:
			continue
		for entry in entries:
			var entry_name: String = entry["name"]
			if _is_left_out(entry_name):
				continue
			var rel := (at + entry_name) if at.ends_with("/") else (at + "/" + entry_name)
			if entry["is_dir"]:
				pending.append(rel)
			else:
				files.append(rel)
	files.sort()
	var deduped: Array[String] = []
	for path in files:
		if deduped.is_empty() or deduped[-1] != path:
			deduped.append(path)
	return {"ok": true, "files": deduped}


## Strips `\r` bytes immediately preceding `\n` or at EOF (matching `bytes_without_returns` in `source_hash.blood`).
static func strip_crlf_bytes(bytes: PackedByteArray) -> PackedByteArray:
	var n := bytes.size()
	var kept := PackedByteArray()
	var start := 0
	var pos := bytes.find(13, 0)
	while pos != -1:
		if pos + 1 == n or bytes[pos + 1] == 10:
			if pos > start:
				kept.append_array(bytes.slice(start, pos))
			start = pos + 1
		pos = bytes.find(13, pos + 1)
	if start < n:
		kept.append_array(bytes.slice(start, n))
	return kept


## SHA-256 hex digest of a single file with exact `source_hash.blood` LF/CRLF/binary normalization.
## Returns empty string if the file cannot be read.
static func hash_file_normalized(full_path: String) -> String:
	if not FileAccess.file_exists(full_path):
		return ""
	var bytes := FileAccess.get_file_as_bytes(full_path)
	if FileAccess.get_open_error() != OK:
		return ""
	if bytes.find(13) != -1 and bytes.find(0) == -1:
		bytes = strip_crlf_bytes(bytes)
	var ctx := HashingContext.new()
	if ctx.start(HashingContext.HASH_SHA256) != OK:
		return ""
	if not bytes.is_empty():
		ctx.update(bytes)
	return ctx.finish().hex_encode()


## Computes the 64-char hex source hash of `workspace` + `gdblood`, bit-for-bit identical to
## `pkg/gdblood_cli/source_hash.blood` (`hash_source_in`) and `scripts/library_source.sh hash`.
## Returns empty string on any read/traversal failure (fail closed).
static func hash_source(workspace: String, gdblood: String) -> String:
	if workspace.is_empty() or gdblood.is_empty():
		return ""
	var manifest_path := workspace.path_join("workspace.blood")
	if not FileAccess.file_exists(manifest_path):
		return ""
	var manifest := FileAccess.get_file_as_string(manifest_path)
	if FileAccess.get_open_error() != OK:
		return ""
	var members: Array[String] = []
	for member in quoted_members(manifest):
		if DirAccess.dir_exists_absolute(workspace.path_join(member)):
			members.append(member)
	var ws_walk := source_files(workspace, members)
	if not ws_walk["ok"]:
		return ""
	var engine_walk := source_files(gdblood, OWN_SOURCE)
	if not engine_walk["ok"]:
		return ""

	var outer := HashingContext.new()
	if outer.start(HashingContext.HASH_SHA256) != OK:
		return ""

	var ws_paths: Array[String] = ["workspace.blood"]
	ws_paths.append_array(ws_walk["files"])
	for rel in ws_paths:
		var digest := hash_file_normalized(workspace.path_join(rel))
		if digest.is_empty():
			return ""
		outer.update(("%s  %s\n" % [digest, rel]).to_utf8_buffer())

	for rel: String in engine_walk["files"]:
		var digest := hash_file_normalized(gdblood.path_join(rel))
		if digest.is_empty():
			return ""
		outer.update(("%s  %s\n" % [digest, rel]).to_utf8_buffer())

	return outer.finish().hex_encode()


## Parses `<library>.made-from` into a dictionary of its fields.
static func read_notes(library: String) -> Dictionary:
	var notes_path := library + ".made-from"
	if not FileAccess.file_exists(notes_path):
		return {"is_there": false, "is_marked": false, "fields": {}}
	var text := FileAccess.get_file_as_string(notes_path)
	if FileAccess.get_open_error() != OK:
		return {"is_there": false, "is_marked": false, "fields": {}}
	var lines := text.replace("\r\n", "\n").split("\n")
	var fields := {}
	for line in lines:
		var space := line.find(" ")
		if space > 0:
			var key := line.substr(0, space)
			if not fields.has(key):
				fields[key] = line.substr(space + 1).trim_suffix("\r")
	return {
		"is_there": true,
		"is_marked": lines.size() > 0 and lines[0].contains(OWN_MARK),
		"fields": fields,
	}


## Streams `library` in 256 KB chunks with 32-byte overlap looking for `OWNED_LIBRARY_MARKER`.
## Only called as a fallback when `.made-from` is missing or mismatched — never loads the full library.
static func has_owned_library_marker(library: String) -> bool:
	if library.is_empty() or not FileAccess.file_exists(library):
		return false
	var dir := DirAccess.open(library.get_base_dir())
	if dir != null and dir.is_link(library.get_file()):
		return false
	var file := FileAccess.open(library, FileAccess.READ)
	if file == null:
		return false
	var needle := OWNED_LIBRARY_MARKER.to_ascii_buffer()
	var tail := PackedByteArray()
	while not file.eof_reached():
		var chunk := file.get_buffer(MARKER_CHUNK_BYTES)
		if chunk.is_empty():
			break
		var buf := PackedByteArray()
		if not tail.is_empty():
			buf.append_array(tail)
		buf.append_array(chunk)
		if _bytes_contain(buf, needle):
			file.close()
			return true
		if chunk.size() < MARKER_CHUNK_BYTES:
			break
		var keep := mini(buf.size(), MARKER_OVERLAP_BYTES)
		tail = buf.slice(buf.size() - keep, buf.size())
	file.close()
	return false


static func _bytes_contain(haystack: PackedByteArray, needle: PackedByteArray) -> bool:
	var n := needle.size()
	var h := haystack.size()
	if n == 0:
		return true
	if h < n:
		return false
	var first := needle[0]
	var limit := h - n
	var pos := haystack.find(first, 0)
	while pos != -1 and pos <= limit:
		var matched := true
		for j in range(1, n):
			if haystack[pos + j] != needle[j]:
				matched = false
				break
		if matched:
			return true
		pos = haystack.find(first, pos + 1)
	return false


## Verifies whether `library` + `<library>.made-from` match the current source on disk without needing
## `gdblood(.exe)`, Blood, or Bash.
## Returns `{"code": int, "reason": String, "source": String}` using the same exit codes as `gdblood library check`:
##   0  (UP_TO_DATE)     - prebuilt library and `.made-from` match current source on disk
##   3  (OUTDATED)       - library missing, Blood version mismatch, source changed, or gdblood-marked library missing `.made-from`
##   4  (NOT_OURS)       - `.made-from` missing or library SHA-256 does not match `.made-from` (and no embedded marker)
##   5  (OTHER_COMPILER) - built with a custom `BLOOD_CC` not set now
##  -1  (UNVERIFIABLE)   - source hash could not be computed (missing workspace/gdblood files)
static func check_library(workspace: String, gdblood: String, library: String, kind: String) -> Dictionary:
	var notes := read_notes(library)
	var fields: Dictionary = notes["fields"]
	var compiler: String = fields.get("compiler", "")
	var wanted_compiler := OS.get_environment("BLOOD_CC").get_file()
	if not FileAccess.file_exists(library):
		if kind == "release" and wanted_compiler.is_empty() and not compiler.is_empty():
			return {
				"code": OTHER_COMPILER,
				"reason": "%s was built with BLOOD_CC=%s, which is not set now. Run `gdblood build --exports` as you did then, and export again. Or delete %s.made-from for a plain one." % [library, compiler, library.get_file()],
				"source": "",
			}
		return {"code": OUTDATED, "reason": "There is no %s." % library, "source": ""}

	var hash_matches := false
	if notes["is_there"]:
		var lib_hash := FileAccess.get_sha256(library)
		hash_matches = not lib_hash.is_empty() and fields.get("library", "") == lib_hash
	if not hash_matches:
		if has_owned_library_marker(library):
			return {
				"code": OUTDATED,
				"reason": "%s is a gdblood library whose %s.made-from note is missing or mismatched, so it will be rebuilt." % [library, library.get_file()],
				"source": "",
				"unverified": true,
			}
		return {
			"code": NOT_OURS,
			"reason": "Nothing says what %s was made from, so it may be old. If you copied it here, copy the file %s.made-from that was beside it too. If it is an old build of this game, move it to another place and build again." % [library, library.get_file()],
			"source": "",
		}

	var wanted_blood := read_wanted_blood(gdblood)
	var built_blood := str(fields.get("blood", ""))
	var has_right_blood := (built_blood + " ").begins_with("blood " + wanted_blood + " ")
	var is_any := kind == "any"
	var is_right_kind := is_any or str(fields.get("kind", "")) == kind
	var is_right_compiler := is_any or wanted_compiler.is_empty() or wanted_compiler == compiler

	var current_source := hash_source(workspace, gdblood)
	if current_source.is_empty():
		return {
			"code": UNVERIFIABLE,
			"reason": "Could not compute the Blood source hash for %s." % workspace,
			"source": "",
		}

	if has_right_blood and is_right_kind and is_right_compiler and fields.get("source", "") == current_source:
		return {"code": UP_TO_DATE, "reason": "", "source": current_source}
	if not is_any and not compiler.is_empty() and wanted_compiler.is_empty():
		return {
			"code": OTHER_COMPILER,
			"reason": "%s is outdated, and was built with BLOOD_CC=%s, which is not set now. Run `gdblood build --exports` as you did then, and export again." % [library, compiler],
			"source": current_source,
		}
	return {
		"code": OUTDATED,
		"reason": "%s was made from other source than what is there now." % library,
		"source": current_source,
	}
