@tool
extends RefCounted

static var _nul_cache: String = ""

## Pure helpers for Git status --porcelain=v1 -z --branch
## --untracked-files=all --ignored=matching.
##
## Use this script through preload(); it intentionally has no global class_name.
## Paths are repository-relative POSIX paths, never res:// paths. Spaces,
## literal quotes, newlines, and Unicode in -z filenames are not quoted,
## trimmed, or Unicode-normalized. A trailing '/' is retained on ignored
## directory records because Git uses it to distinguish a directory match.
##
## Detached headers use branch="HEAD". A header beginning with either
## "No commits yet on " or "Initial commit on " sets unborn=true. [gone] is
## accepted without an error; the configured upstream is retained and the
## unavailable ahead/behind information is reported as zero.
##
## Conflicts are any XY containing U, plus AA and DD, as required by this API.
## Consequently display_code can be C for both a conflict and a Git copy.
## The conflict flag and index_code/worktree_code distinguish them; copies
## have color_key="added" and a "Copied" description, not a conflict status.
##
## staged/unstaged describe ordinary tracked changes. Untracked files are
## unstaged, ignored files are neither staged nor unstaged, and unmerged
## conflicts are marked unstaged rather than misinterpreting their merge XY
## as ordinary index/worktree changes.
##
## Malformed records produce a nonempty error and no partially trusted file
## list. Branch information successfully parsed before the error is retained.
## Absolute paths and paths which escape the repository root are rejected.
## Internal "." and ".." components are resolved safely.
##
## Git can emit both "D " and "??" for a file removed from the index but left
## on disk. Since files is keyed by path, these records are merged into a D?
## status: the staged deletion and untracked working file are both described,
## and the flags reflect both states. Ordinary records always retain their
## exact index_code and worktree_code, including spaces.

const _INDEX_CODES: String = "MTADRCU"
const _WORKTREE_CODES: String = "MTDRCU"
const _ALL_CODES: String = "MTADRCU?!"
const _DISPLAY_CODES: String = "MTADRCUI"
const _COLOR_KEYS: Array[String] = [
	"untracked", "ignored", "conflict", "deleted", "added", "staged", "modified"
]
const _KIND_ORDER: Array[String] = [
	"conflict", "deleted", "modified", "added", "staged", "untracked", "ignored"
]
const _KIND_PRIORITY: Dictionary = {
	"conflict": 6,
	"deleted": 5,
	"modified": 4,
	"added": 3,
	"staged": 3,
	"untracked": 2,
	"ignored": 1,
}
const _MAX_STATUS_COUNT: int = 9223372036854775807


static func parse_porcelain(data: String) -> Dictionary:
	var result: Dictionary = _empty_result()
	if data.is_empty():
		return result
	var nul: String = _nul_character()

	# A normal Git invocation has one trailing NUL. Extra trailing NULs are
	# harmless too, but an empty record between actual records is malformed.
	var source: String = data
	while source.ends_with(nul):
		source = source.substr(0, source.length() - 1)
	if source.is_empty():
		return result

	var records: PackedStringArray = source.split(nul, true)
	var parsed_files: Dictionary = {}
	var record_index: int = 0

	if records[0].begins_with("##"):
		var header_error: String = _parse_branch_header(records[0], result)
		if not header_error.is_empty():
			return _error_result(result, header_error)
		record_index = 1

	while record_index < records.size():
		var record: String = records[record_index]
		if record.is_empty():
			return _error_result(result, "malformed status: empty NUL-separated record")
		if record.begins_with("##"):
			return _error_result(result, "malformed status: branch header must be the first record")
		if record.length() < 3 or record.substr(2, 1) != " ":
			return _error_result(result, "malformed status: expected 'XY path' without quoting")
		if record.length() < 4:
			return _error_result(result, "malformed status: empty path")

		var index_code: String = record.substr(0, 1)
		var worktree_code: String = record.substr(1, 1)
		if not _valid_status_pair(index_code, worktree_code):
			return _error_result(result, "malformed status: unknown or inconsistent XY code '%s%s'" % [
				index_code, worktree_code
			])

		var path: String = _normalize_path(record.substr(3))
		if path.is_empty():
			return _error_result(result, "malformed status: invalid repository-relative path '%s'" % record.substr(3))

		var orig_path: String = ""
		var has_origin: bool = index_code == "R" or index_code == "C" \
				or worktree_code == "R" or worktree_code == "C"
		if has_origin:
			if record_index + 1 >= records.size():
				return _error_result(result, "malformed rename/copy: missing NUL-terminated original path")
			orig_path = _normalize_path(records[record_index + 1])
			if orig_path.is_empty():
				return _error_result(result, "malformed rename/copy: invalid original path")
			record_index += 2
		else:
			record_index += 1

		var entry: Dictionary = _make_file_status(path, index_code, worktree_code, orig_path)
		if parsed_files.has(path):
			parsed_files[path] = _merge_file_statuses(parsed_files[path], entry)
		else:
			parsed_files[path] = entry

	result["files"] = parsed_files
	var changed_count: int = 0
	for entry in parsed_files.values():
		if not bool(entry["ignored"]):
			changed_count += 1
	result["changed_count"] = changed_count
	return result


## Return every ancestor directory of every eligible file, including root "".
## Directory keys never have a trailing '/'. An ignored path ending in '/'
## also aggregates that directory itself, so an ignored directory match can
## still be displayed when Git has not emitted its children.
##
## count includes all eligible statuses in the subtree, including ignored
## entries when include_ignored=true and rename-source deletion markers. kind
## uses conflict > deleted > modified > added/staged > untracked > ignored.
## The added kind covers additions, renames, and copies (all use code A).
## Staged-only M/T files have kind="staged", code="M", color_key="staged".
## statuses is a unique, alphabetically sorted PackedStringArray of kinds.
##
## In addition to the requested fields, file_statuses maps each normalized
## path in the subtree to its individual status dictionary. Each includes the
## original description and XY/flags, plus kind. This is data for a UI tooltip,
## not a preformatted string. A synthetic rename source also has
## is_rename_source=true and rename_target.
##
## Only renames (R), not copies (C), create deleted source markers: a copy
## does not delete its source. An old path is not added when any real status
## already represents it, even an ignored one. Thus include_ignored=false
## does not manufacture a deletion in place of an excluded real status.
## Invalid/escaping paths and malformed values are skipped without mutation.
static func aggregate_directories(files: Dictionary, include_ignored: bool = true) -> Dictionary:
	if files.is_empty():
		return {}

	var real_statuses: Dictionary = {}
	var original_keys: PackedStringArray = _sorted_string_keys(files)
	for original_key in original_keys:
		var raw_value: Variant = files[original_key]
		if typeof(raw_value) != TYPE_DICTIONARY:
			continue
		var raw: Dictionary = raw_value

		# A nonempty supplied dictionary key is authoritative. If it is invalid,
		# do not silently replace it with a different path from the value.
		var path: String = ""
		if not original_key.is_empty():
			path = _normalize_path(original_key)
		else:
			path = _normalize_path(_string_field(raw, "path"))
		if path.is_empty():
			continue

		var status: Dictionary = _normalize_aggregate_file_status(path, raw)
		if status.is_empty():
			continue
		if real_statuses.has(path):
			var existing: Dictionary = real_statuses[path]
			if _kind_priority(status["kind"]) > _kind_priority(existing["kind"]):
				real_statuses[path] = status
		else:
			real_statuses[path] = status

	# Collect real statuses before filtering ignored files. "Already represented"
	# refers to a real supplied status, not just one eligible for this call.
	var represented_paths: Dictionary = {}
	for path in real_statuses.keys():
		represented_paths[path] = true

	var rename_sources: Dictionary = {}
	var real_paths: PackedStringArray = _sorted_string_keys(real_statuses)
	for path in real_paths:
		var status: Dictionary = real_statuses[path]
		if not _is_rename_status(status):
			continue
		var orig_path: String = _normalize_path(_string_field(status, "orig_path"))
		if orig_path.is_empty() or orig_path == path or represented_paths.has(orig_path):
			continue
		if not rename_sources.has(orig_path):
			rename_sources[orig_path] = _make_rename_source_status(orig_path, path, status)

	var directories: Dictionary = {}
	for path in real_paths:
		var status: Dictionary = real_statuses[path]
		if not include_ignored and bool(status["ignored"]):
			continue
		_add_file_to_directories(directories, status)

	var source_paths: PackedStringArray = _sorted_string_keys(rename_sources)
	for path in source_paths:
		_add_file_to_directories(directories, rename_sources[path])

	var result: Dictionary = {}
	var directory_names: PackedStringArray = _sorted_string_keys(directories)
	for directory_name in directory_names:
		var internal: Dictionary = directories[directory_name]
		var kinds: PackedStringArray = _sorted_string_keys(internal["kinds"])
		var primary_kind: String = _primary_kind(kinds)
		var file_statuses: Dictionary = _sort_dictionary_by_key(internal["file_statuses"])
		result[directory_name] = {
			"count": file_statuses.size(),
			"kind": primary_kind,
			"code": _kind_code(primary_kind),
			"color_key": primary_kind,
			"description": _directory_description(file_statuses.size(), kinds),
			"statuses": kinds,
			"has_conflicts": kinds.has("conflict"),
			"file_statuses": file_statuses,
		}
	return result


## Human-readable labels for the single-character display codes. C is Conflict;
## use index_code/worktree_code and conflict to recognize Git's C copy code.
## Lowercase codes are accepted; unknown or empty codes return "Unknown".
static func display_name(code: String) -> String:
	match code.to_upper():
		"A":
			return "Added"
		"M":
			return "Modified"
		"D":
			return "Deleted"
		"R":
			return "Renamed"
		"T":
			return "Type changed"
		"U":
			return "Untracked"
		"I":
			return "Ignored"
		"C":
			return "Conflict"
		_:
			return "Unknown"


static func _nul_character() -> String:
	# Godot 4.8 prints a spurious Unicode diagnostic when constructing a valid
	# NUL. Suppress that engine diagnostic, not real script/runtime errors, and
	# cache the character so parsing remains warning-free in the editor too.
	if _nul_cache.is_empty():
		var messages_enabled: bool = Engine.print_error_messages
		Engine.print_error_messages = false
		_nul_cache = String.chr(0)
		Engine.print_error_messages = messages_enabled
	return _nul_cache


static func _empty_result() -> Dictionary:
	return {
		"files": {},
		"branch": "",
		"upstream": "",
		"ahead": 0,
		"behind": 0,
		"detached": false,
		"unborn": false,
		"error": "",
		"changed_count": 0,
	}


static func _error_result(result: Dictionary, message: String) -> Dictionary:
	result["files"] = {}
	result["changed_count"] = 0
	result["error"] = message
	return result


static func _parse_branch_header(header: String, result: Dictionary) -> String:
	if not header.begins_with("## "):
		return "malformed branch header: expected '## <branch>'"

	var info: String = header.substr(3)
	# Accept one optional LF/CRLF for direct callers of this pure helper. Status
	# records themselves are still strictly NUL-separated, never line-based.
	if info.ends_with("\r\n"):
		info = info.substr(0, info.length() - 2)
	elif info.ends_with("\n"):
		info = info.substr(0, info.length() - 1)
	if info.is_empty() or info.contains("\n") or info.contains("\r"):
		return "malformed branch header: empty branch or embedded newline"

	var tracking: Dictionary = _take_tracking_suffix(info)
	var tracking_error: String = tracking["error"]
	if not tracking_error.is_empty():
		return tracking_error
	info = tracking["text"]
	result["ahead"] = tracking["ahead"]
	result["behind"] = tracking["behind"]

	var unborn: bool = false
	for prefix in PackedStringArray(["No commits yet on ", "Initial commit on "]):
		if info.begins_with(prefix):
			unborn = true
			info = info.substr(prefix.length())
			break

	var branch_text: String = info
	var upstream: String = ""
	var separator: int = info.find("...")
	if separator >= 0:
		branch_text = info.substr(0, separator)
		upstream = info.substr(separator + 3)
		if branch_text.is_empty() or upstream.is_empty():
			return "malformed branch header: empty branch or upstream around '...'"

	if branch_text.is_empty():
		return "malformed branch header: empty branch"
	var detached: bool = branch_text == "HEAD (no branch)" or branch_text == "HEAD (detached)"
	if unborn and detached:
		return "malformed branch header: HEAD cannot be both detached and unborn"
	if detached and not upstream.is_empty():
		return "malformed branch header: detached HEAD cannot name an upstream"

	result["branch"] = "HEAD" if detached else branch_text
	result["upstream"] = upstream
	result["detached"] = detached
	result["unborn"] = unborn
	return ""


static func _take_tracking_suffix(text: String) -> Dictionary:
	var result: Dictionary = {"text": text, "ahead": 0, "behind": 0, "error": ""}
	var open_bracket: int = text.rfind(" [")
	if open_bracket < 0:
		return result
	if not text.ends_with("]"):
		result["error"] = "malformed branch tracking information: missing closing bracket"
		return result

	var content: String = text.substr(open_bracket + 2, text.length() - open_bracket - 3)
	var branch_text: String = text.substr(0, open_bracket)
	if branch_text.is_empty() or content.is_empty():
		result["error"] = "malformed branch tracking information"
		return result
	result["text"] = branch_text

	if content == "gone":
		return result

	var tokens: PackedStringArray = content.split(",", true)
	var have_ahead: bool = false
	var have_behind: bool = false
	for raw_token in tokens:
		var token: String = raw_token.strip_edges()
		var count: int = -1
		if token.begins_with("ahead "):
			if have_ahead:
				result["error"] = "malformed branch tracking information: duplicate ahead count"
				return result
			count = _parse_nonnegative_int(token.substr(6))
			result["ahead"] = count
			have_ahead = true
		elif token.begins_with("behind "):
			if have_behind:
				result["error"] = "malformed branch tracking information: duplicate behind count"
				return result
			count = _parse_nonnegative_int(token.substr(7))
			result["behind"] = count
			have_behind = true
		else:
			result["error"] = "malformed branch tracking information: expected ahead N, behind N, or gone"
			return result
		if count < 0:
			result["error"] = "malformed branch tracking information: invalid nonnegative count"
			return result
	return result


static func _parse_nonnegative_int(text: String) -> int:
	if text.is_empty():
		return -1
	var value: int = 0
	for character in text:
		var digit: int = character.unicode_at(0) - 48
		if digit < 0 or digit > 9:
			return -1
		if value > int((_MAX_STATUS_COUNT - digit) / 10):
			return -1
		value = value * 10 + digit
	return value


static func _valid_status_pair(index_code: String, worktree_code: String) -> bool:
	if index_code.length() != 1 or worktree_code.length() != 1:
		return false
	var xy: String = index_code + worktree_code
	if xy == "??" or xy == "!!":
		return true
	# The API deliberately broadens conflict detection to every XY with U,
	# including U<space> and <space>U, while still rejecting unknown letters.
	if _is_conflict(index_code, worktree_code):
		return (index_code == " " or _INDEX_CODES.contains(index_code)) \
				and (worktree_code == " " or _INDEX_CODES.contains(worktree_code))
	if index_code == " " and _WORKTREE_CODES.contains(worktree_code):
		return true
	if _INDEX_CODES.contains(index_code):
		return worktree_code == " " or _WORKTREE_CODES.contains(worktree_code)
	return false


static func _is_conflict(index_code: String, worktree_code: String) -> bool:
	return index_code == "U" or worktree_code == "U" \
			or (index_code == "A" and worktree_code == "A") \
			or (index_code == "D" and worktree_code == "D")


static func _make_file_status(
	path: String,
	index_code: String,
	worktree_code: String,
	orig_path: String
) -> Dictionary:
	var xy: String = index_code + worktree_code
	var untracked: bool = xy == "??"
	var ignored: bool = xy == "!!"
	var conflict: bool = _is_conflict(index_code, worktree_code)
	var staged: bool = not untracked and not ignored and not conflict and index_code != " "
	var unstaged: bool = not ignored and (untracked or conflict or worktree_code != " ")
	var staged_only: bool = staged and not unstaged
	var staged_and_modified: bool = staged and unstaged

	var display_code: String = worktree_code if worktree_code != " " else index_code
	if untracked:
		display_code = "U"
	elif ignored:
		display_code = "I"
	elif conflict:
		display_code = "C"

	var color_key: String = _file_color_key(display_code, untracked, ignored, conflict, staged_only)
	var description: String = _status_description(
		index_code, worktree_code, orig_path, untracked, ignored, conflict
	)
	return {
		"path": path,
		"index_code": index_code,
		"worktree_code": worktree_code,
		"display_code": display_code,
		"description": description,
		"color_key": color_key,
		"untracked": untracked,
		"ignored": ignored,
		"conflict": conflict,
		"staged": staged,
		"unstaged": unstaged,
		"staged_only": staged_only,
		"staged_and_modified": staged_and_modified,
		"orig_path": orig_path,
	}


static func _file_color_key(
	display_code: String,
	untracked: bool,
	ignored: bool,
	conflict: bool,
	staged_only: bool
) -> String:
	if untracked:
		return "untracked"
	if ignored:
		return "ignored"
	if conflict:
		return "conflict"
	match display_code:
		"D":
			return "deleted"
		"A", "R", "C":
			return "added"
		"M", "T":
			return "staged" if staged_only else "modified"
		_:
			return "modified"


static func _status_description(
	index_code: String,
	worktree_code: String,
	orig_path: String,
	untracked: bool,
	ignored: bool,
	conflict: bool
) -> String:
	if untracked:
		return "Untracked (unstaged)"
	if ignored:
		return "Ignored"
	if conflict:
		match index_code + worktree_code:
			"DD":
				return "Conflict: both deleted"
			"AU":
				return "Conflict: added by us"
			"UD":
				return "Conflict: deleted by them"
			"UA":
				return "Conflict: added by them"
			"DU":
				return "Conflict: deleted by us"
			"AA":
				return "Conflict: both added"
			"UU":
				return "Conflict: both modified"
			_:
				return "Conflict (%s%s)" % [index_code, worktree_code]

	var descriptions: PackedStringArray = PackedStringArray()
	var origin_shown: bool = false
	if index_code != " ":
		var index_description: String = _change_phrase(index_code, true, orig_path)
		if (index_code == "R" or index_code == "C") and not orig_path.is_empty():
			origin_shown = true
		descriptions.append(index_description)
	if worktree_code != " ":
		var worktree_description: String = _change_phrase(worktree_code, false, orig_path)
		if origin_shown:
			worktree_description = _remove_origin_phrase(worktree_description)
		descriptions.append(worktree_description)
	return _join_descriptions(descriptions)


static func _change_phrase(code: String, staged: bool, orig_path: String) -> String:
	var label: String = _change_label(code)
	var phrase: String = label + (" (staged)" if staged else " (unstaged)")
	if (code == "R" or code == "C") and not orig_path.is_empty():
		phrase += " from " + orig_path
	return phrase


static func _change_label(code: String) -> String:
	match code:
		"M":
			return "Modified"
		"T":
			return "Type changed"
		"A":
			return "Added"
		"D":
			return "Deleted"
		"R":
			return "Renamed"
		"C":
			return "Copied"
		_:
			return "Unknown"


static func _remove_origin_phrase(text: String) -> String:
	var origin_start: int = text.find(" from ")
	return text.substr(0, origin_start) if origin_start >= 0 else text


static func _join_descriptions(descriptions: PackedStringArray) -> String:
	var result: String = ""
	for description in descriptions:
		if description.is_empty():
			continue
		var part: String = description
		if not result.is_empty():
			part = _lower_first(part)
			result += "; "
		result += part
	return result


static func _lower_first(text: String) -> String:
	if text.is_empty():
		return ""
	return text.substr(0, 1).to_lower() + text.substr(1)


static func _merge_file_statuses(existing: Dictionary, incoming: Dictionary) -> Dictionary:
	var merged: Dictionary = existing.duplicate(true)
	var incoming_status: Dictionary = incoming
	var conflict: bool = bool(existing["conflict"]) or bool(incoming_status["conflict"])
	var untracked: bool = bool(existing["untracked"]) or bool(incoming_status["untracked"])
	var ignored: bool = bool(existing["ignored"]) or bool(incoming_status["ignored"])
	var index_code: String = existing["index_code"]
	var worktree_code: String = existing["worktree_code"]
	var incoming_index: String = incoming_status["index_code"]
	var incoming_worktree: String = incoming_status["worktree_code"]
	var existing_special: bool = _is_special_pair(index_code, worktree_code)
	var incoming_special: bool = _is_special_pair(incoming_index, incoming_worktree)

	if existing_special and not incoming_special:
		index_code = incoming_index
		worktree_code = incoming_worktree
	elif not existing_special and not incoming_special:
		if index_code == " ":
			index_code = incoming_index
		if incoming_worktree != " ":
			worktree_code = incoming_worktree
		elif worktree_code == " ":
			worktree_code = incoming_worktree

	if conflict and not untracked and not ignored:
		if bool(existing["conflict"]):
			index_code = existing["index_code"]
			worktree_code = existing["worktree_code"]
		else:
			index_code = incoming_index
			worktree_code = incoming_worktree
	if untracked:
		if _is_special_pair(index_code, worktree_code):
			index_code = "?"
		worktree_code = "?"
	elif ignored:
		if _is_special_pair(index_code, worktree_code):
			index_code = "!"
		worktree_code = "!"

	# A D?/?? merge has both a staged index deletion and an untracked
	# working file. Preserve the staged side instead of treating every
	# untracked path as having no staged changes.
	var staged: bool = not ignored and not conflict \
			and index_code != " " and index_code != "?" and index_code != "!"
	var unstaged: bool = not ignored and (untracked or conflict or worktree_code != " ")
	var staged_only: bool = staged and not unstaged
	var display_code: String = worktree_code if worktree_code != " " else index_code
	if untracked:
		display_code = "U"
	elif ignored:
		display_code = "I"
	elif conflict:
		display_code = "C"

	var orig_path: String = existing["orig_path"]
	if orig_path.is_empty():
		orig_path = incoming_status["orig_path"]
	var descriptions: PackedStringArray = PackedStringArray()
	for description in PackedStringArray([existing["description"], incoming_status["description"]]):
		if not description.is_empty() and not descriptions.has(description):
			descriptions.append(description)

	merged["index_code"] = index_code
	merged["worktree_code"] = worktree_code
	merged["display_code"] = display_code
	merged["description"] = _join_descriptions(descriptions)
	merged["color_key"] = _file_color_key(display_code, untracked, ignored, conflict, staged_only)
	merged["untracked"] = untracked
	merged["ignored"] = ignored
	merged["conflict"] = conflict
	merged["staged"] = staged
	merged["unstaged"] = unstaged
	merged["staged_only"] = staged_only
	merged["staged_and_modified"] = staged and unstaged
	merged["orig_path"] = orig_path
	return merged


static func _is_special_pair(index_code: String, worktree_code: String) -> bool:
	return (index_code == "?" and worktree_code == "?") \
			or (index_code == "!" and worktree_code == "!")


## The shared path normalizer resolves internal parent components but never
## allows a path to leave the repository. res:// is recognized as Godot's
## repository/project-root spelling and removed; other absolute paths fail.
static func _normalize_path(path: String) -> String:
	if path.is_empty():
		return ""
	var normalized: String = path.replace("\\", "/")
	if normalized.begins_with("res://"):
		normalized = normalized.substr(6)
	if normalized.begins_with("/") or normalized.begins_with("user://") \
			or normalized.begins_with("file://"):
		return ""
	if normalized.length() >= 2 and normalized.substr(1, 1) == ":" \
			and _is_ascii_letter(normalized.unicode_at(0)):
		return ""

	var trailing_slash: bool = normalized.ends_with("/")
	var components: PackedStringArray = normalized.split("/", true)
	var resolved: PackedStringArray = PackedStringArray()
	for component in components:
		if component.is_empty() or component == ".":
			continue
		if component == "..":
			if resolved.is_empty():
				return ""
			resolved.remove_at(resolved.size() - 1)
		else:
			resolved.append(component)
	if resolved.is_empty():
		return ""
	var result: String = "/".join(resolved)
	if trailing_slash:
		result += "/"
	return result


static func _is_ascii_letter(value: int) -> bool:
	return (value >= 65 and value <= 90) or (value >= 97 and value <= 122)


static func _normalize_aggregate_file_status(path: String, raw: Dictionary) -> Dictionary:
	var index_code: String = _code_field(raw, "index_code")
	var worktree_code: String = _code_field(raw, "worktree_code")
	var display_code: String = _string_field(raw, "display_code")
	if display_code.length() != 1 or not _DISPLAY_CODES.contains(display_code):
		display_code = ""
	var supplied_color: String = _string_field(raw, "color_key")
	if not _COLOR_KEYS.has(supplied_color):
		supplied_color = ""

	var ignored: bool = _bool_field(raw, "ignored") \
			or (index_code == "!" and worktree_code == "!") or display_code == "I"
	var untracked: bool = _bool_field(raw, "untracked") \
			or (index_code == "?" and worktree_code == "?") or display_code == "U"
	var conflict_flag: bool = _bool_field(raw, "conflict") or _is_conflict(index_code, worktree_code)
	# Without concrete XY or an added color, C has the documented conflict
	# meaning. A C/blank XY is a Git copy because its index code is concrete.
	var has_concrete_xy: bool = (not index_code.is_empty() and index_code != " ") \
			or (not worktree_code.is_empty() and worktree_code != " ")
	var default_conflict_code: bool = display_code == "C" and supplied_color != "added" \
			and not has_concrete_xy
	var conflict: bool = conflict_flag or (default_conflict_code and not untracked and not ignored)
	var staged_flag: bool = _bool_field(raw, "staged")
	var unstaged_flag: bool = _bool_field(raw, "unstaged")
	var staged_only_flag: bool = _bool_field(raw, "staged_only")

	if display_code.is_empty():
		if index_code == "?" and worktree_code == "?":
			display_code = "U"
		elif index_code == "!" and worktree_code == "!":
			display_code = "I"
		elif not index_code.is_empty() or not worktree_code.is_empty():
			display_code = worktree_code if worktree_code != " " else index_code

	var deleted: bool = display_code == "D" or supplied_color == "deleted" \
			or index_code == "D" or worktree_code == "D"
	var staged_kind: bool = supplied_color == "staged" or staged_only_flag \
			or (staged_flag and not unstaged_flag and display_code in ["M", "T", ""]) \
			or (index_code in ["M", "T"] and worktree_code == " ")
	var modified: bool = supplied_color == "modified" or worktree_code in ["M", "T"] \
			or (display_code in ["M", "T"] and not staged_kind)
	var added: bool = display_code in ["A", "R", "C"] or supplied_color == "added"

	var kind: String = ""
	if conflict:
		kind = "conflict"
	elif deleted:
		kind = "deleted"
	elif modified:
		kind = "modified"
	elif added:
		kind = "added"
	elif staged_kind:
		kind = "staged"
	elif untracked:
		kind = "untracked"
	elif ignored:
		kind = "ignored"
	else:
		return {}

	if untracked:
		display_code = "U"
	elif ignored:
		display_code = "I"
	elif conflict:
		display_code = "C"

	if not raw.has("staged") or typeof(raw["staged"]) != TYPE_BOOL:
		staged_flag = (not ignored and not untracked and not conflict \
				and index_code in ["M", "T", "A", "D", "R", "C"]) or staged_only_flag
	if not raw.has("unstaged") or typeof(raw["unstaged"]) != TYPE_BOOL:
		unstaged_flag = not ignored and (untracked or conflict or worktree_code != " " \
				or _bool_field(raw, "staged_and_modified"))
	var staged_only: bool = staged_flag and not unstaged_flag
	var staged_and_modified: bool = staged_flag and unstaged_flag

	if untracked:
		index_code = "?" if index_code.is_empty() else index_code
		worktree_code = "?" if worktree_code.is_empty() else worktree_code
	elif ignored:
		index_code = "!" if index_code.is_empty() else index_code
		worktree_code = "!" if worktree_code.is_empty() else worktree_code
	elif conflict:
		index_code = "U" if index_code.is_empty() else index_code
		worktree_code = "U" if worktree_code.is_empty() else worktree_code
	elif deleted:
		index_code = "D" if index_code.is_empty() else index_code
		worktree_code = (" " if staged_flag and not unstaged_flag else "D") \
				if worktree_code.is_empty() else worktree_code
	elif added:
		if index_code.is_empty():
			index_code = display_code if display_code in ["A", "R", "C"] else "A"
		if worktree_code.is_empty():
			worktree_code = " "
	elif staged_kind or modified:
		if index_code.is_empty():
			index_code = "M"
		if worktree_code.is_empty():
			worktree_code = " " if staged_kind and not modified else "M"

	if display_code.is_empty():
		match kind:
			"deleted":
				display_code = "D"
			"added":
				display_code = index_code if index_code in ["A", "R", "C"] else "A"
			"staged", "modified":
				display_code = index_code if index_code in ["M", "T"] else "M"

	var orig_path: String = _normalize_path(_string_field(raw, "orig_path"))
	var description: String = _string_field(raw, "description")
	if description.is_empty():
		if untracked and index_code in ["M", "T", "A", "D", "R", "C"]:
			description = _change_phrase(index_code, staged_flag, orig_path) + "; untracked (unstaged)"
		else:
			description = _status_description(
				index_code, worktree_code, orig_path, untracked, ignored, conflict
			)
	if description.is_empty():
		description = display_name(display_code)

	# The requested display color precedence also resolves mixed D?/U statuses.
	var color_key: String = kind
	if untracked:
		color_key = "untracked"
	elif ignored:
		color_key = "ignored"
	elif conflict:
		color_key = "conflict"

	return {
		"path": path,
		"index_code": index_code,
		"worktree_code": worktree_code,
		"display_code": display_code,
		"description": description,
		"color_key": color_key,
		"untracked": untracked,
		"ignored": ignored,
		"conflict": conflict,
		"staged": staged_flag,
		"unstaged": unstaged_flag,
		"staged_only": staged_only,
		"staged_and_modified": staged_and_modified,
		"orig_path": orig_path,
		"kind": kind,
	}


static func _is_rename_status(status: Dictionary) -> bool:
	var index_code: String = status["index_code"]
	var worktree_code: String = status["worktree_code"]
	if index_code == "R" or worktree_code == "R":
		return true
	return status["display_code"] == "R" and status["kind"] == "added"


static func _make_rename_source_status(orig_path: String, target: String, source: Dictionary) -> Dictionary:
	var source_staged: bool = source["index_code"] == "R" and not bool(source["conflict"])
	var source_unstaged: bool = source["worktree_code"] == "R" and not bool(source["conflict"])
	if not source_staged and not source_unstaged:
		source_staged = true
	var description: String = "Deleted (rename source)"
	if source_staged and not source_unstaged:
		description = "Deleted (staged rename source)"
	elif source_unstaged and not source_staged:
		description = "Deleted (unstaged rename source)"
	elif source_staged and source_unstaged:
		description = "Deleted (staged and unstaged rename source)"
	return {
		"path": orig_path,
		"index_code": "D" if source_staged else " ",
		"worktree_code": "D" if source_unstaged else " ",
		"display_code": "D",
		"description": description,
		"color_key": "deleted",
		"untracked": false,
		"ignored": false,
		"conflict": false,
		"staged": source_staged,
		"unstaged": source_unstaged,
		"staged_only": source_staged and not source_unstaged,
		"staged_and_modified": source_staged and source_unstaged,
		"orig_path": "",
		"kind": "deleted",
		"is_rename_source": true,
		"rename_target": target,
	}


static func _add_file_to_directories(directories: Dictionary, status: Dictionary) -> void:
	var path: String = status["path"]
	var ancestors: PackedStringArray = _ancestor_directories(path)
	for directory_name in ancestors:
		var entry: Dictionary
		if directories.has(directory_name):
			entry = directories[directory_name]
		else:
			entry = {"kinds": {}, "file_statuses": {}}
			directories[directory_name] = entry
		var file_statuses: Dictionary = entry["file_statuses"]
		if file_statuses.has(path):
			continue
		file_statuses[path] = status
		var kinds: Dictionary = entry["kinds"]
		for kind in _file_kinds(status):
			kinds[kind] = true


static func _ancestor_directories(path: String) -> PackedStringArray:
	var directories: PackedStringArray = PackedStringArray([""])
	var is_directory: bool = path.ends_with("/")
	var path_without_slash: String = path.substr(0, path.length() - 1) if is_directory else path
	var components: PackedStringArray = path_without_slash.split("/", true)
	var count: int = components.size() if is_directory else components.size() - 1
	var current: String = ""
	for i in range(count):
		if components[i].is_empty():
			continue
		current = components[i] if current.is_empty() else current + "/" + components[i]
		directories.append(current)
	return directories


static func _file_kinds(status: Dictionary) -> PackedStringArray:
	var kinds: PackedStringArray = PackedStringArray([status["kind"]])
	# A merged D?/?? record has two real status kinds. Ordinary mixed files
	# still have their single primary kind, avoiding a second generic "staged".
	if bool(status["conflict"]) and not kinds.has("conflict"):
		kinds.append("conflict")
	if bool(status["untracked"]) and not kinds.has("untracked"):
		kinds.append("untracked")
	if bool(status["ignored"]) and not kinds.has("ignored"):
		kinds.append("ignored")
	return kinds


static func _primary_kind(kinds: PackedStringArray) -> String:
	for kind in _KIND_ORDER:
		if kinds.has(kind):
			return kind
	return kinds[0] if not kinds.is_empty() else ""


static func _kind_priority(kind: String) -> int:
	return int(_KIND_PRIORITY.get(kind, 0))


static func _kind_code(kind: String) -> String:
	match kind:
		"conflict":
			return "C"
		"deleted":
			return "D"
		"modified", "staged":
			return "M"
		"added":
			return "A"
		"untracked":
			return "U"
		"ignored":
			return "I"
		_:
			return ""


static func _directory_description(count: int, statuses: PackedStringArray) -> String:
	var file_word: String = "file" if count == 1 else "files"
	if statuses.size() == 1 and statuses[0] == "ignored":
		return "%d ignored %s" % [count, file_word]
	if statuses.has("ignored"):
		return "%d %s: %s" % [count, file_word, ", ".join(statuses)]
	return "%d changed %s: %s" % [count, file_word, ", ".join(statuses)]


static func _sorted_string_keys(dictionary: Dictionary) -> PackedStringArray:
	var keys: PackedStringArray = PackedStringArray()
	for key in dictionary.keys():
		if typeof(key) == TYPE_STRING:
			keys.append(key)
	keys.sort()
	return keys


static func _sort_dictionary_by_key(dictionary: Dictionary) -> Dictionary:
	var result: Dictionary = {}
	for key in _sorted_string_keys(dictionary):
		result[key] = dictionary[key]
	return result


static func _string_field(dictionary: Dictionary, key: String) -> String:
	var value: Variant = dictionary.get(key, "")
	return value if typeof(value) == TYPE_STRING else ""


static func _bool_field(dictionary: Dictionary, key: String) -> bool:
	var value: Variant = dictionary.get(key, false)
	return value if typeof(value) == TYPE_BOOL else false


static func _code_field(dictionary: Dictionary, key: String) -> String:
	var code: String = _string_field(dictionary, key)
	if code.length() != 1 or not _ALL_CODES.contains(code):
		return ""
	return code
