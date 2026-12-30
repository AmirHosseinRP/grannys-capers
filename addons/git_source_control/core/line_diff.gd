@tool
extends RefCounted

## Pure, line-oriented diff and rollback helpers for the Git editor integration.
##
## This script deliberately has no class_name. It can be used through a preload.
## A content-line token includes its terminal LF, for example "name\n". Therefore
## "" has no tokens, "\n" has one token, and "a\n" has one token rather than a
## phantom second content line. CRLF and lone CR are normalized to LF; a UTF-8
## BOM is ordinary content and is never removed.
##
## Hunk positions and counts refer to content-line tokens. line_markers instead
## refer to actual TextEdit line indices. When a changed final token has a
## terminal LF, the editor's blank EOF line is marked as belonging to that hunk.
## deleted_markers only describes deleted hunks (no replacement lines), and
## clamps their insertion boundary to the actual editor's last line, including
## line 0 in an empty editor.
##
## Myers aligns line content independently of the terminal LF. This makes an
## insertion or deletion at the end of a file remain added/deleted even when the
## preceding line gains or loses its separating LF. The hunk records that EOL
## boundary in has_boundary_before/old_boundary_line/new_boundary_line. Rollback
## verifies both boundary tokens before changing their terminal LFs. A change
## which only adds or removes the final LF is an ordinary modified hunk.

## Combined original + modified content-line limit for unequal inputs.
## Equal inputs are always accepted. Common prefix/suffix removal reduces the
## Myers input, but the total-size guard still applies to the complete files.
const MAX_TOTAL_LINES: int = 20000

## Maximum Myers edit distance: line-content deletions + line insertions.
## Replacing a line counts as one deletion and one insertion. Terminal-LF-only
## modifications are represented separately and do not consume edit steps.
const MAX_EDIT_DISTANCE: int = 512

## Hard work budget for diagonal evaluations and line comparisons in one diff.
## This also bounds repeated-line cases which could otherwise do many snakes.
const MAX_MYERS_WORK: int = 2000000

## Myers stores a complete V-frontier trace, not just its latest frontier.
## Its memory is O(D²), with only the active diagonals in each snapshot.
## Any exceeded limit returns one safe full-file replacement hunk with
## truncated=true, rather than a partial or incorrect diff. The explicit empty-
## file cases are exact, bypass these limits, and retain their added/deleted kind.
static func diff(original: String, modified: String) -> Dictionary:
	var normalized_original: String = _normalize_eol(original)
	var normalized_modified: String = _normalize_eol(modified)
	var old_lines: PackedStringArray = _tokenize(normalized_original)
	var new_lines: PackedStringArray = _tokenize(normalized_modified)
	if _same_tokens(old_lines, new_lines):
		return _make_result([], {}, {}, false)

	# These cases are exact, need no Myers trace, and define empty-file behavior.
	if old_lines.is_empty() or new_lines.is_empty():
		var empty_case_hunks: Array[Dictionary] = []
		empty_case_hunks.append(_make_hunk(0, old_lines, 0, new_lines, false))
		return _result_with_markers(old_lines, new_lines, empty_case_hunks, false)

	# Bound total work before constructing any trace or backtracking arrays.
	if old_lines.size() + new_lines.size() > MAX_TOTAL_LINES:
		return _truncated_result(old_lines, new_lines)

	var old_keys: PackedStringArray = _line_keys(old_lines)
	var new_keys: PackedStringArray = _line_keys(new_lines)
	var prefix_count: int = _common_prefix(old_keys, new_keys)
	var suffix_count: int = _common_suffix(old_keys, new_keys, prefix_count)
	var old_end: int = old_lines.size() - suffix_count
	var new_end: int = new_lines.size() - suffix_count
	var old_key_middle: PackedStringArray = old_keys.slice(prefix_count, old_end)
	var new_key_middle: PackedStringArray = new_keys.slice(prefix_count, new_end)

	# The middle can be empty on both sides when only a terminal LF changed.
	# Otherwise an empty side denotes a pure insertion or deletion.
	if old_key_middle.size() + new_key_middle.size() > MAX_TOTAL_LINES \
			or abs(old_key_middle.size() - new_key_middle.size()) > MAX_EDIT_DISTANCE:
		return _truncated_result(old_lines, new_lines)

	var middle_operations: Array[Dictionary] = []
	if not old_key_middle.is_empty() or not new_key_middle.is_empty():
		middle_operations = _myers_script(old_key_middle, new_key_middle)
		if middle_operations.is_empty():
			return _truncated_result(old_lines, new_lines)
	var operations: Array[Dictionary] = _join_trimmed_operations(
		old_lines.size(), new_lines.size(), prefix_count, suffix_count, middle_operations
	)
	if not _valid_script(old_keys, new_keys, operations):
		return _truncated_result(old_lines, new_lines)

	var hunks: Array[Dictionary] = _build_hunks(old_lines, new_lines, operations)
	if hunks.is_empty():
		# Unequal token lists must produce at least an EOL modification hunk.
		# If an internal consistency check ever fails, replacement remains safe.
		return _truncated_result(old_lines, new_lines)
	return _result_with_markers(old_lines, new_lines, hunks, false)


## Restore exactly one hunk, without changing any tokens outside its new range.
## The original argument is checked as well, so a malformed hunk cannot inject
## unrelated text. Hunks must come from diff() on the supplied current text (or
## describe the same valid ranges); callers should recompute diff after a stale
## hunk is rejected. Optional metadata is not required for rollback.
##
## Failure returns ok=false, a nonempty error, and the exact, untouched current
## input in text. Success returns LF-normalized text and an empty error.
static func rollback(original: String, current: String, hunk: Dictionary) -> Dictionary:
	var validation_error: String = _validate_hunk(hunk)
	if not validation_error.is_empty():
		return _rollback_error(current, validation_error)

	var original_tokens: PackedStringArray = _tokenize(_normalize_eol(original))
	var current_tokens: PackedStringArray = _tokenize(_normalize_eol(current))
	var old_start: int = hunk["old_start"]
	var old_count: int = hunk["old_count"]
	var new_start: int = hunk["new_start"]
	var new_count: int = hunk["new_count"]
	var old_hunk_lines: PackedStringArray = hunk["old_lines"]
	var new_hunk_lines: PackedStringArray = hunk["new_lines"]
	var boundary: Dictionary = _hunk_boundary(hunk)
	var has_boundary: bool = boundary["present"]
	var old_boundary_line: String = boundary["old_line"]
	var new_boundary_line: String = boundary["new_line"]

	# Subtraction avoids overflow in start + count checks.
	if old_count > original_tokens.size() or old_start > original_tokens.size() - old_count:
		return _rollback_error(current, "invalid hunk: old range is outside the original text")
	if new_count > current_tokens.size() or new_start > current_tokens.size() - new_count:
		return _rollback_error(current, "invalid hunk: new range is outside the current text")

	var current_range: PackedStringArray = current_tokens.slice(new_start, new_start + new_count)
	if not _same_tokens(current_range, new_hunk_lines):
		return _rollback_error(current, "stale hunk: current changed range no longer matches hunk.new_lines")

	var original_range: PackedStringArray = original_tokens.slice(old_start, old_start + old_count)
	if not _same_tokens(original_range, old_hunk_lines):
		return _rollback_error(current, "stale hunk: original range no longer matches hunk.old_lines")

	# A boundary EOL is outside old_lines/new_lines. Verify both the original
	# and current boundary lines before adjusting it, so user edits cannot be
	# overwritten merely because the changed range itself still matches.
	if has_boundary:
		var original_boundary_index: int = old_start - 1
		var current_boundary_index: int = new_start - 1
		if original_tokens[original_boundary_index] != old_boundary_line:
			return _rollback_error(current, "stale hunk: original boundary line no longer matches")
		if current_tokens[current_boundary_index] != new_boundary_line:
			return _rollback_error(current, "stale hunk: current boundary line no longer matches")

	var restored_tokens: PackedStringArray = PackedStringArray()
	if new_start > 0:
		restored_tokens.append_array(current_tokens.slice(0, new_start))
	restored_tokens.append_array(old_hunk_lines)
	var after_changed_range: int = new_start + new_count
	if after_changed_range < current_tokens.size():
		restored_tokens.append_array(
			current_tokens.slice(after_changed_range, current_tokens.size())
		)

	if has_boundary:
		var restored_boundary_index: int = new_start - 1
		restored_tokens[restored_boundary_index] = _set_terminal_newline(
			restored_tokens[restored_boundary_index], old_boundary_line.ends_with("\n")
		)

	return {"ok": true, "text": _join_tokens(restored_tokens), "error": ""}


static func _normalize_eol(text: String) -> String:
	# The order matters: a CRLF must become one LF, not two.
	return text.replace("\r\n", "\n").replace("\r", "\n")


static func _tokenize(text: String) -> PackedStringArray:
	var tokens: PackedStringArray = PackedStringArray()
	if text.is_empty():
		return tokens

	var parts: PackedStringArray = text.split("\n", true)
	var has_terminal_lf: bool = text.ends_with("\n")
	var content_count: int = parts.size() - (1 if has_terminal_lf else 0)
	tokens.resize(content_count)
	for i in range(content_count):
		tokens[i] = parts[i] + ("\n" if i < content_count - 1 or has_terminal_lf else "")
	return tokens


static func _join_tokens(tokens: PackedStringArray) -> String:
	# Distinct content-line tokens always need a separating LF. Normally only
	# the last token can lack one, but rollback can put an unterminated original
	# line before restored lines. Repairing that internal boundary does not add
	# a phantom EOF line: the final token's own terminal LF is never changed.
	if tokens.is_empty():
		return ""
	var joined_tokens: PackedStringArray = tokens.duplicate()
	for i in range(joined_tokens.size() - 1):
		if not joined_tokens[i].ends_with("\n"):
			joined_tokens[i] += "\n"
	return "".join(joined_tokens)


static func _same_tokens(left: PackedStringArray, right: PackedStringArray) -> bool:
	if left.size() != right.size():
		return false
	for i in range(left.size()):
		if left[i] != right[i]:
			return false
	return true


static func _line_keys(tokens: PackedStringArray) -> PackedStringArray:
	# GDScript String lengths and substrings count Unicode characters, not bytes.
	# Only a single terminal LF is removed; BOM, spaces and other text stay exact.
	var keys: PackedStringArray = PackedStringArray()
	keys.resize(tokens.size())
	for i in range(tokens.size()):
		var token: String = tokens[i]
		keys[i] = token.substr(0, token.length() - 1) if token.ends_with("\n") else token
	return keys


static func _line_key(token: String) -> String:
	return token.substr(0, token.length() - 1) if token.ends_with("\n") else token


static func _set_terminal_newline(token: String, has_newline: bool) -> String:
	if token.ends_with("\n") == has_newline:
		return token
	if has_newline:
		return token + "\n"
	return token.substr(0, token.length() - 1)


static func _common_prefix(old_lines: PackedStringArray, new_lines: PackedStringArray) -> int:
	var count: int = 0
	var limit: int = mini(old_lines.size(), new_lines.size())
	while count < limit and old_lines[count] == new_lines[count]:
		count += 1
	return count


static func _common_suffix(
	old_lines: PackedStringArray,
	new_lines: PackedStringArray,
	prefix_count: int
) -> int:
	var count: int = 0
	var old_index: int = old_lines.size() - 1
	var new_index: int = new_lines.size() - 1
	while old_index >= prefix_count and new_index >= prefix_count \
			and old_lines[old_index] == new_lines[new_index]:
		count += 1
		old_index -= 1
		new_index -= 1
	return count


static func _join_trimmed_operations(
	old_count: int,
	new_count: int,
	prefix_count: int,
	suffix_count: int,
	middle_operations: Array[Dictionary]
) -> Array[Dictionary]:
	# Restore full-file indices. Keeping equal prefix/suffix operations lets the
	# hunk builder see terminal-LF differences outside the trimmed middle too.
	var operations: Array[Dictionary] = []
	for i in range(prefix_count):
		operations.append({"kind": "equal", "old_index": i, "new_index": i})
	for operation in middle_operations:
		operations.append({
			"kind": operation["kind"],
			"old_index": operation["old_index"] + prefix_count,
			"new_index": operation["new_index"] + prefix_count,
		})
	var old_suffix_start: int = old_count - suffix_count
	var new_suffix_start: int = new_count - suffix_count
	for i in range(suffix_count):
		operations.append({
			"kind": "equal",
			"old_index": old_suffix_start + i,
			"new_index": new_suffix_start + i,
		})
	return operations


static func _make_result(
	hunks: Array[Dictionary],
	line_markers: Dictionary,
	deleted_markers: Dictionary,
	truncated: bool
) -> Dictionary:
	return {
		"hunks": hunks,
		"line_markers": line_markers,
		"deleted_markers": deleted_markers,
		"truncated": truncated,
	}


static func _result_with_markers(
	old_lines: PackedStringArray,
	new_lines: PackedStringArray,
	hunks: Array[Dictionary],
	truncated: bool
) -> Dictionary:
	var line_markers: Dictionary = {}
	var deleted_markers: Dictionary = {}
	for hunk_index in range(hunks.size()):
		var hunk: Dictionary = hunks[hunk_index]
		var kind: String = hunk["kind"]
		var new_start: int = hunk["new_start"]
		var new_count: int = hunk["new_count"]
		if new_count > 0:
			for offset in range(new_count):
				line_markers[new_start + offset] = {"kind": kind, "hunk": hunk_index}

			# A final token's LF creates TextEdit's blank EOF line. It is an
			# editor line, but not another content-line token in the hunk.
			var last_token_index: int = new_start + new_count - 1
			if last_token_index == new_lines.size() - 1 \
					and new_lines[last_token_index].ends_with("\n"):
				line_markers[last_token_index + 1] = {"kind": kind, "hunk": hunk_index}

		if kind == "deleted":
			var last_editor_line: int = _editor_line_count(new_lines) - 1
			var boundary: int = clampi(new_start, 0, last_editor_line)
			deleted_markers[boundary] = hunk_index

	return _make_result(hunks, line_markers, deleted_markers, truncated)


static func _truncated_result(
	old_lines: PackedStringArray,
	new_lines: PackedStringArray
) -> Dictionary:
	var hunks: Array[Dictionary] = []
	hunks.append(_make_hunk(0, old_lines, 0, new_lines, true))
	return _result_with_markers(old_lines, new_lines, hunks, true)


static func _make_hunk(
	old_start: int,
	old_lines: PackedStringArray,
	new_start: int,
	new_lines: PackedStringArray,
	truncated: bool,
	old_boundary_line: String = "",
	new_boundary_line: String = ""
) -> Dictionary:
	var kind: String = "modified"
	if old_lines.is_empty():
		kind = "added"
	elif new_lines.is_empty():
		kind = "deleted"
	var has_boundary: bool = not old_boundary_line.is_empty() or not new_boundary_line.is_empty()
	return {
		"kind": kind,
		"old_start": old_start,
		"old_count": old_lines.size(),
		"new_start": new_start,
		"new_count": new_lines.size(),
		"old_lines": old_lines,
		"new_lines": new_lines,
		"truncated": truncated,
		"old_lines_end_with_newline": _tokens_end_with_newline(old_lines),
		"new_lines_end_with_newline": _tokens_end_with_newline(new_lines),
		"has_boundary_before": has_boundary,
		"old_boundary_line": old_boundary_line,
		"new_boundary_line": new_boundary_line,
	}


static func _tokens_end_with_newline(tokens: PackedStringArray) -> bool:
	return not tokens.is_empty() and tokens[tokens.size() - 1].ends_with("\n")


static func _editor_line_count(tokens: PackedStringArray) -> int:
	if tokens.is_empty():
		return 1
	return tokens.size() + (1 if _tokens_end_with_newline(tokens) else 0)


## Return a forward-order edit script: equal, delete, insert. An empty array
## denotes failure here; unequal nonempty inputs cannot have a valid empty script.
static func _myers_script(
	old_lines: PackedStringArray,
	new_lines: PackedStringArray
) -> Array[Dictionary]:
	var old_count: int = old_lines.size()
	var new_count: int = new_lines.size()
	var maximum_distance: int = mini(old_count + new_count, MAX_EDIT_DISTANCE)
	if abs(old_count - new_count) > maximum_distance:
		return []

	# V[k] is the furthest x reached on diagonal y = x - k. The offset permits
	# negative k while PackedInt32Array stores only a flat, compact frontier.
	var offset: int = maximum_distance
	var frontier: PackedInt32Array = PackedInt32Array()
	frontier.resize(maximum_distance * 2 + 1)
	frontier.fill(-1)
	frontier[offset + 1] = 0
	var trace: Array[PackedInt32Array] = []
	var work: int = 0

	for distance in range(maximum_distance + 1):
		var snapshot: PackedInt32Array = PackedInt32Array()
		snapshot.resize(distance * 2 + 1)
		snapshot.fill(-1)

		for diagonal in range(-distance, distance + 1, 2):
			work += 1
			if work > MAX_MYERS_WORK:
				return []
			var x: int = -1
			var y: int = -1

			# Insertion moves down from diagonal k+1; deletion moves right
			# from diagonal k-1. Keep only in-grid, valid predecessors.
			if distance > 0 and diagonal < distance:
				var insertion_x: int = frontier[offset + diagonal + 1]
				var insertion_y: int = insertion_x - (diagonal + 1)
				if insertion_x >= 0 and insertion_x <= old_count \
						and insertion_y >= 0 and insertion_y < new_count:
					x = insertion_x
					y = insertion_y + 1

			if distance > 0 and diagonal > -distance:
				var deletion_x: int = frontier[offset + diagonal - 1]
				var deletion_y: int = deletion_x - (diagonal - 1)
				if deletion_x >= 0 and deletion_x < old_count \
						and deletion_y >= 0 and deletion_y <= new_count:
					# A right move is preferred on ties, deterministically.
					if x < 0 or deletion_x + 1 > x:
						x = deletion_x + 1
						y = deletion_y

			if distance == 0:
				x = 0
				y = 0
			if x < 0:
				frontier[offset + diagonal] = -1
				snapshot[diagonal + distance] = -1
				continue

			# Follow every matching diagonal (a snake), not just one match.
			while x < old_count and y < new_count:
				work += 1
				if work > MAX_MYERS_WORK:
					return []
				if old_lines[x] != new_lines[y]:
					break
				x += 1
				y += 1

			frontier[offset + diagonal] = x
			snapshot[diagonal + distance] = x
			if x == old_count and y == new_count:
				# Keep the goal frontier too. All earlier frontiers make a
				# complete trace from which the actual path can be recovered.
				trace.append(snapshot)
				return _backtrack(old_lines, new_lines, trace)

		trace.append(snapshot)
	return []


static func _backtrack(
	old_lines: PackedStringArray,
	new_lines: PackedStringArray,
	trace: Array[PackedInt32Array]
) -> Array[Dictionary]:
	var operations: Array[Dictionary] = []
	var x: int = old_lines.size()
	var y: int = new_lines.size()

	# Walk backwards through the stored V snapshots. The chosen predecessor
	# is the same one selected in the forward pass, including its tie-break.
	for distance in range(trace.size() - 1, 0, -1):
		var diagonal: int = x - y
		if abs(diagonal) > distance:
			return []
		var previous: PackedInt32Array = trace[distance - 1]
		var insertion_previous_x: int = _frontier_value(previous, diagonal + 1)
		var insertion_previous_y: int = insertion_previous_x - (diagonal + 1)
		var chosen_x: int = -1
		var chosen_y: int = -1
		var previous_x: int = -1
		var previous_y: int = -1
		var is_insertion: bool = false

		if insertion_previous_x >= 0 and insertion_previous_x <= old_lines.size() \
				and insertion_previous_y >= 0 and insertion_previous_y < new_lines.size():
			chosen_x = insertion_previous_x
			chosen_y = insertion_previous_y + 1
			previous_x = insertion_previous_x
			previous_y = insertion_previous_y
			is_insertion = true

		var deletion_previous_x: int = _frontier_value(previous, diagonal - 1)
		var deletion_previous_y: int = deletion_previous_x - (diagonal - 1)
		if deletion_previous_x >= 0 and deletion_previous_x < old_lines.size() \
				and deletion_previous_y >= 0 and deletion_previous_y <= new_lines.size():
			if chosen_x < 0 or deletion_previous_x + 1 > chosen_x:
				chosen_x = deletion_previous_x + 1
				chosen_y = deletion_previous_y
				previous_x = deletion_previous_x
				previous_y = deletion_previous_y
				is_insertion = false

		if chosen_x < 0:
			return []

		# Undo the snake between the edit and the end of this frontier.
		while x > chosen_x and y > chosen_y:
			x -= 1
			y -= 1
			if old_lines[x] != new_lines[y]:
				return []
			operations.append({"kind": "equal", "old_index": x, "new_index": y})
		if x != chosen_x or y != chosen_y:
			return []

		if is_insertion:
			operations.append({
				"kind": "insert", "old_index": previous_x, "new_index": previous_y
			})
		else:
			operations.append({
				"kind": "delete", "old_index": previous_x, "new_index": previous_y
			})
		x = previous_x
		y = previous_y

	while x > 0 and y > 0:
		x -= 1
		y -= 1
		if old_lines[x] != new_lines[y]:
			return []
		operations.append({"kind": "equal", "old_index": x, "new_index": y})
	if x != 0 or y != 0:
		return []
	operations.reverse()
	return operations


static func _frontier_value(frontier: PackedInt32Array, diagonal: int) -> int:
	var index: int = diagonal + int(frontier.size() / 2)
	if index < 0 or index >= frontier.size():
		return -1
	return frontier[index]


static func _valid_script(
	old_lines: PackedStringArray,
	new_lines: PackedStringArray,
	operations: Array[Dictionary]
) -> bool:
	var old_cursor: int = 0
	var new_cursor: int = 0
	for operation in operations:
		var kind: String = operation["kind"]
		var old_index: int = operation["old_index"]
		var new_index: int = operation["new_index"]
		if old_index != old_cursor or new_index != new_cursor:
			return false
		match kind:
			"equal":
				if old_cursor >= old_lines.size() or new_cursor >= new_lines.size():
					return false
				if old_lines[old_cursor] != new_lines[new_cursor]:
					return false
				old_cursor += 1
				new_cursor += 1
			"delete":
				if old_cursor >= old_lines.size():
					return false
				old_cursor += 1
			"insert":
				if new_cursor >= new_lines.size():
					return false
				new_cursor += 1
			_:
				return false
	return old_cursor == old_lines.size() and new_cursor == new_lines.size()


static func _build_hunks(
	old_lines: PackedStringArray,
	new_lines: PackedStringArray,
	operations: Array[Dictionary]
) -> Array[Dictionary]:
	var hunks: Array[Dictionary] = []
	var old_cursor: int = 0
	var new_cursor: int = 0
	var in_hunk: bool = false
	var old_start: int = 0
	var new_start: int = 0
	var old_hunk_lines: PackedStringArray = PackedStringArray()
	var new_hunk_lines: PackedStringArray = PackedStringArray()
	var active_old_boundary_line: String = ""
	var active_new_boundary_line: String = ""
	var pending_boundary: bool = false
	var pending_old_boundary_line: String = ""
	var pending_new_boundary_line: String = ""
	var pending_old_index: int = 0
	var pending_new_index: int = 0

	for operation_index in range(operations.size()):
		var operation: Dictionary = operations[operation_index]
		var kind: String = operation["kind"]
		if kind == "equal":
			var old_token: String = old_lines[old_cursor]
			var new_token: String = new_lines[new_cursor]
			if old_token == new_token:
				if in_hunk:
					hunks.append(_make_hunk(
						old_start, old_hunk_lines, new_start, new_hunk_lines, false,
						active_old_boundary_line, active_new_boundary_line
					))
					in_hunk = false
					active_old_boundary_line = ""
					active_new_boundary_line = ""
				if pending_boundary:
					# Defensive fallback: never discard an EOL-only difference.
					hunks.append(_make_hunk(
						pending_old_index, PackedStringArray([pending_old_boundary_line]),
						pending_new_index, PackedStringArray([pending_new_boundary_line]), false
					))
					pending_boundary = false
				old_cursor += 1
				new_cursor += 1
				continue

			var next_kind: String = ""
			if operation_index + 1 < operations.size():
				next_kind = operations[operation_index + 1]["kind"]
			var old_has_newline: bool = old_token.ends_with("\n")
			var new_has_newline: bool = new_token.ends_with("\n")
			var before_end_insertion: bool = next_kind == "insert" \
					and old_cursor == old_lines.size() - 1 \
					and not old_has_newline and new_has_newline
			var before_end_deletion: bool = next_kind == "delete" \
					and new_cursor == new_lines.size() - 1 \
					and old_has_newline and not new_has_newline
			if before_end_insertion or before_end_deletion:
				# The equal content line is immediately before an end insertion
				# or deletion. Its separating LF belongs to that boundary rather
				# than turning a pure added/deleted hunk into a modified hunk.
				if in_hunk:
					hunks.append(_make_hunk(
						old_start, old_hunk_lines, new_start, new_hunk_lines, false,
						active_old_boundary_line, active_new_boundary_line
					))
					in_hunk = false
					active_old_boundary_line = ""
					active_new_boundary_line = ""
				pending_boundary = true
				pending_old_boundary_line = old_token
				pending_new_boundary_line = new_token
				pending_old_index = old_cursor
				pending_new_index = new_cursor
				old_cursor += 1
				new_cursor += 1
				continue

			# A terminal-LF-only change elsewhere is a real line modification,
			# and adjacent deletions/insertions must merge with it as usual.
			if not in_hunk:
				in_hunk = true
				old_start = old_cursor
				new_start = new_cursor
				old_hunk_lines = PackedStringArray()
				new_hunk_lines = PackedStringArray()
				active_old_boundary_line = ""
				active_new_boundary_line = ""
				if pending_boundary:
					active_old_boundary_line = pending_old_boundary_line
					active_new_boundary_line = pending_new_boundary_line
					pending_boundary = false
			old_hunk_lines.append(old_token)
			new_hunk_lines.append(new_token)
			old_cursor += 1
			new_cursor += 1
			continue

		if not in_hunk:
			in_hunk = true
			old_start = old_cursor
			new_start = new_cursor
			old_hunk_lines = PackedStringArray()
			new_hunk_lines = PackedStringArray()
			active_old_boundary_line = ""
			active_new_boundary_line = ""
			if pending_boundary:
				active_old_boundary_line = pending_old_boundary_line
				active_new_boundary_line = pending_new_boundary_line
				pending_boundary = false
		if kind == "delete":
			old_hunk_lines.append(old_lines[old_cursor])
			old_cursor += 1
		else:
			new_hunk_lines.append(new_lines[new_cursor])
			new_cursor += 1

	if in_hunk:
		hunks.append(_make_hunk(
			old_start, old_hunk_lines, new_start, new_hunk_lines, false,
			active_old_boundary_line, active_new_boundary_line
		))
	elif pending_boundary:
		hunks.append(_make_hunk(
			pending_old_index, PackedStringArray([pending_old_boundary_line]),
			pending_new_index, PackedStringArray([pending_new_boundary_line]), false
		))
	return hunks


static func _hunk_boundary(hunk: Dictionary) -> Dictionary:
	var present: bool = false
	var old_line: String = ""
	var new_line: String = ""
	if hunk.has("has_boundary_before") and typeof(hunk["has_boundary_before"]) == TYPE_BOOL:
		present = hunk["has_boundary_before"]
	if hunk.has("old_boundary_line") and typeof(hunk["old_boundary_line"]) == TYPE_STRING:
		old_line = hunk["old_boundary_line"]
	if hunk.has("new_boundary_line") and typeof(hunk["new_boundary_line"]) == TYPE_STRING:
		new_line = hunk["new_boundary_line"]
	if not old_line.is_empty() or not new_line.is_empty():
		present = true
	return {"present": present, "old_line": old_line, "new_line": new_line}


static func _validate_hunk(hunk: Dictionary) -> String:
	var required_keys: PackedStringArray = PackedStringArray([
		"kind", "old_start", "old_count", "new_start", "new_count", "old_lines", "new_lines"
	])
	for key in required_keys:
		if not hunk.has(key):
			return "malformed hunk: missing " + key

	if typeof(hunk["kind"]) != TYPE_STRING:
		return "malformed hunk: kind must be a String"
	for key in PackedStringArray(["old_start", "old_count", "new_start", "new_count"]):
		if typeof(hunk[key]) != TYPE_INT:
			return "malformed hunk: " + key + " must be an integer"
	for key in PackedStringArray(["old_lines", "new_lines"]):
		if typeof(hunk[key]) != TYPE_PACKED_STRING_ARRAY:
			return "malformed hunk: " + key + " must be a PackedStringArray"

	var kind: String = hunk["kind"]
	var old_start: int = hunk["old_start"]
	var old_count: int = hunk["old_count"]
	var new_start: int = hunk["new_start"]
	var new_count: int = hunk["new_count"]
	var old_lines: PackedStringArray = hunk["old_lines"]
	var new_lines: PackedStringArray = hunk["new_lines"]
	if old_start < 0 or new_start < 0 or old_count < 0 or new_count < 0:
		return "malformed hunk: negative position or count"
	if old_count != old_lines.size() or new_count != new_lines.size():
		return "malformed hunk: counts do not match line arrays"

	if hunk.has("truncated") and typeof(hunk["truncated"]) != TYPE_BOOL:
		return "malformed hunk: truncated must be a bool"
	for key in PackedStringArray(["old_lines_end_with_newline", "new_lines_end_with_newline"]):
		if hunk.has(key) and typeof(hunk[key]) != TYPE_BOOL:
			return "malformed hunk: " + key + " must be a bool"
	if hunk.has("old_lines_end_with_newline") \
			and hunk["old_lines_end_with_newline"] != _tokens_end_with_newline(old_lines):
		return "malformed hunk: old newline metadata does not match old_lines"
	if hunk.has("new_lines_end_with_newline") \
			and hunk["new_lines_end_with_newline"] != _tokens_end_with_newline(new_lines):
		return "malformed hunk: new newline metadata does not match new_lines"
	if hunk.has("has_boundary_before") and typeof(hunk["has_boundary_before"]) != TYPE_BOOL:
		return "malformed hunk: has_boundary_before must be a bool"
	for key in PackedStringArray(["old_boundary_line", "new_boundary_line"]):
		if hunk.has(key) and typeof(hunk[key]) != TYPE_STRING:
			return "malformed hunk: " + key + " must be a String"
	if hunk.has("has_boundary_before") and not hunk["has_boundary_before"] \
			and (not String(hunk.get("old_boundary_line", "")).is_empty() \
			or not String(hunk.get("new_boundary_line", "")).is_empty()):
		return "malformed hunk: boundary tokens contradict has_boundary_before"
	var boundary: Dictionary = _hunk_boundary(hunk)
	var has_boundary: bool = boundary["present"]
	var old_boundary_line: String = boundary["old_line"]
	var new_boundary_line: String = boundary["new_line"]

	match kind:
		"added":
			if old_count != 0 or new_count == 0:
				return "malformed hunk: added kind requires no old lines and at least one new line"
		"deleted":
			if old_count == 0 or new_count != 0:
				return "malformed hunk: deleted kind requires old lines and no new lines"
		"modified":
			if old_count == 0 or new_count == 0:
				return "malformed hunk: modified kind requires nonempty old and new ranges"
		_:
			return "malformed hunk: unknown kind"

	for token in old_lines:
		if not _valid_line_token(token):
			return "malformed hunk: old_lines must contain normalized content-line tokens"
	for token in new_lines:
		if not _valid_line_token(token):
			return "malformed hunk: new_lines must contain normalized content-line tokens"
	if has_boundary:
		if old_start == 0 or new_start == 0 or old_boundary_line.is_empty() \
				or new_boundary_line.is_empty():
			return "malformed hunk: boundary lines require nonzero positions and both tokens"
		if not _valid_line_token(old_boundary_line) or not _valid_line_token(new_boundary_line):
			return "malformed hunk: boundary lines must be normalized content-line tokens"
		if _line_key(old_boundary_line) != _line_key(new_boundary_line):
			return "malformed hunk: boundary line contents must match"
	return ""


static func _rollback_error(current: String, error: String) -> Dictionary:
	return {"ok": false, "text": current, "error": error}


static func _valid_line_token(token: String) -> bool:
	if token.is_empty() or token.contains("\r"):
		return false
	var first_lf: int = token.find("\n")
	return first_lf == -1 or first_lf == token.length() - 1
