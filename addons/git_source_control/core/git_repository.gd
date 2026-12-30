@tool
extends RefCounted
## Repository discovery, status polling, and cached asynchronous baselines.
## No Git command is executed on the editor's main thread.

signal refreshed(snapshot: Dictionary)
signal baseline_ready(path: String, request_id: int, result: Dictionary)

const Runner = preload("res://addons/git_source_control/core/git_runner.gd")
const GitStatus = preload("res://addons/git_source_control/core/git_status.gd")

var project_root := ""
var git_binary := "git"
var baseline := "index"
var include_ignored := false
var show_untracked := true
var poll_interval := 2.0

var _runner: RefCounted
var _started := false
var _settings := {}
var _repository_root := ""
var _project_prefix := ""
var _git_dir := ""
var _index_path := ""
var _head_path := ""
var _available := false
var _state := "starting"
var _error := ""
var _discover_job := -1
var _status_job := -1
var _head_job := -1
var _index_job := -1
var _pending_jobs: Dictionary = {}
var _next_scan_at := 0
var _force_baseline := false
var _status_signature := ""
var _index_fingerprint := ""
var _index_fingerprint_initialized := false
var _head_revision := ""
var _baseline_generation := 0
var _snapshot: Dictionary = {}
var _latest_baselines: Dictionary = {}
var _pending_baselines: Dictionary = {}
var _baseline_cache: Dictionary = {}
var _repository_revision := 0


func start(settings: Dictionary) -> void:
	if _started:
		return
	_started = true
	_runner = Runner.new()
	_runner.completed.connect(_on_completed)
	_runner.start(settings.get("git_binary", "git"))
	configure(settings)


func configure(settings: Dictionary) -> void:
	var old_settings := _settings.duplicate(true)
	_settings = settings.duplicate(true)
	project_root = str(settings.get("project_root", "")).strip_edges()
	if project_root.is_empty():
		project_root = ProjectSettings.globalize_path("res://")
	if project_root.begins_with("res://") or project_root.begins_with("user://"):
		project_root = ProjectSettings.globalize_path(project_root)
	project_root = _normalize_disk_path(project_root)
	git_binary = str(settings.get("git_binary", "git")).strip_edges()
	if git_binary.is_empty():
		git_binary = "git"
	baseline = str(settings.get("baseline", "index"))
	if baseline not in ["index", "head"]:
		baseline = "index"
	include_ignored = bool(settings.get("include_ignored", false))
	show_untracked = bool(settings.get("show_untracked", true))
	poll_interval = clampf(float(settings.get("poll_interval", 2.0)), 0.5, 30.0)
	if not _started:
		return
	if not old_settings.is_empty() and old_settings.get("git_binary", "git") != git_binary:
		_runner.shutdown()
		_runner = Runner.new()
		_runner.completed.connect(_on_completed)
		_runner.start(git_binary)
	if old_settings.is_empty() or old_settings.get("project_root", "") != settings.get("project_root", "") or old_settings.get("git_binary", "git") != settings.get("git_binary", "git"):
		_repository_revision += 1
		_repository_root = ""
		_project_prefix = ""
		_git_dir = ""
		_index_path = ""
		_head_path = ""
		_available = false
		_state = "starting"
		_error = ""
		_discover_job = -1
		_status_job = -1
		_head_job = -1
		_index_job = -1
		_pending_jobs.clear()
		_status_signature = ""
		_index_fingerprint = ""
		_index_fingerprint_initialized = false
		_head_revision = ""
		_invalidate_baselines()
	elif old_settings.get("baseline", "index") != baseline:
		_invalidate_baselines()
	elif old_settings.get("show_untracked", true) != show_untracked or old_settings.get("include_ignored", false) != include_ignored:
		_invalidate_baselines()
		_emit_snapshot()
	request_refresh(true)


func poll() -> void:
	if not _started:
		return
	_runner.poll()
	var now := Time.get_ticks_msec()
	if now < _next_scan_at:
		return
	_next_scan_at = now + int(poll_interval * 1000.0)
	if _discover_job != -1 or _status_job != -1:
		return
	if _repository_root.is_empty():
		_start_discovery()
	else:
		_start_status()


func request_refresh(force_baseline: bool = false) -> void:
	if not _started:
		return
	_force_baseline = _force_baseline or force_baseline
	_next_scan_at = 0


func request_baseline(path: String, request_id: int) -> void:
	var normalized := _normalize_resource_path(path)
	if normalized.is_empty():
		baseline_ready.emit(path, request_id, _unavailable("Only saved files inside the project can be compared with Git."))
		return
	if not show_untracked and _snapshot.get("files", {}).has(normalized):
		var status: Dictionary = _snapshot["files"][normalized]
		if status.get("untracked", false):
			baseline_ready.emit(normalized, request_id, _unavailable("Gutter indicators for untracked files are disabled."))
			return
	_latest_baselines[normalized] = {"id": request_id, "generation": _baseline_generation, "mode": baseline, "revision": _repository_revision}
	if not _available:
		baseline_ready.emit(normalized, request_id, _unavailable(_error if not _error.is_empty() else "No Git repository was found for this project."))
		return
	if _baseline_cache.has(normalized):
		var cached: Dictionary = _baseline_cache[normalized]
		if cached["generation"] == _baseline_generation and cached["mode"] == baseline and cached["revision"] == _repository_revision:
			baseline_ready.emit(normalized, request_id, cached["result"])
			return
	if _pending_baselines.has(normalized):
		return
	_queue_baseline(normalized)


func get_snapshot() -> Dictionary:
	return _snapshot.duplicate(true)


func shutdown() -> void:
	if not _started:
		return
	_started = false
	_runner.shutdown()
	_runner = null
	_pending_jobs.clear()
	_pending_baselines.clear()
	_baseline_cache.clear()
	_latest_baselines.clear()


func _start_discovery() -> void:
	_state = "scanning"
	_discover_job = _submit(PackedStringArray(["-C", project_root, "rev-parse", "--show-toplevel", "--show-prefix", "--is-inside-work-tree"]), "discover", _repository_revision)
	_next_scan_at = Time.get_ticks_msec() + int(poll_interval * 1000.0)


func _start_status() -> void:
	_state = "scanning"
	var args := PackedStringArray(["-C", _repository_root, "status", "--porcelain=v1", "-z", "--branch", "--untracked-files=all"])
	if include_ignored:
		args.append("--ignored=matching")
	_status_job = _submit(args, "status", _repository_revision)
	_next_scan_at = Time.get_ticks_msec() + int(poll_interval * 1000.0)


func _submit(arguments: PackedStringArray, kind: String, revision: int, path: String = "") -> int:
	var job_id: int = _runner.submit(arguments)
	if job_id != -1:
		_pending_jobs[job_id] = {"kind": kind, "revision": revision, "path": path}
	return job_id


func _on_completed(job_id: int, result: Dictionary) -> void:
	if not _pending_jobs.has(job_id):
		return
	var job: Dictionary = _pending_jobs[job_id]
	_pending_jobs.erase(job_id)
	if job["revision"] != _repository_revision:
		return
	match job["kind"]:
		"discover":
			_discover_job = -1
			_finish_discovery(result)
		"status":
			_status_job = -1
			_finish_status(result)
		"head":
			_head_job = -1
			_finish_head(result)
		"index":
			_index_job = -1
			_finish_index(result)
		"baseline":
			_finish_baseline(job["path"], result)


func _finish_discovery(result: Dictionary) -> void:
	if not result.get("ok", false):
		_available = false
		_repository_root = ""
		_project_prefix = ""
		_state = "unavailable"
		var error_text: String = result.get("error", "")
		if result.get("exit_code", 0) == -1:
			_error = error_text
		elif "not a git repository" in error_text.to_lower():
			_error = "This project is not inside a Git repository."
			_state = "no_repository"
		else:
			_error = error_text if not error_text.is_empty() else "Git repository discovery failed."
		_invalidate_baselines()
		_emit_snapshot()
		return
	# A project at the worktree root has an intentionally EMPTY show-prefix line.
	# Preserve empty lines (and path whitespace); only drop the final LF/CRLF.
	var discovery_text: String = str(result.get("text", "")).replace("\r\n", "\n")
	var lines: PackedStringArray = discovery_text.split("\n", true)
	while not lines.is_empty() and lines[lines.size() - 1].is_empty():
		lines.remove_at(lines.size() - 1)
	if lines.size() != 3 or lines[2].strip_edges() != "true":
		_available = false
		_state = "unavailable"
		_error = "Open a project inside a Git working tree (bare repositories are not supported)."
		_emit_snapshot()
		return
	_repository_root = _normalize_disk_path(lines[0])
	_project_prefix = _normalize_relative_path(lines[1])
	if not _project_prefix.is_empty():
		_project_prefix = _project_prefix.trim_suffix("/") + "/"
	_git_dir = project_root.path_join(".git")
	var root_git_dir := _repository_root.path_join(".git")
	if DirAccess.dir_exists_absolute(root_git_dir):
		_git_dir = root_git_dir
	elif FileAccess.file_exists(root_git_dir):
		# A .git file (worktrees and submodules) points to the actual Git dir.
		var config := ConfigFile.new()
		if config.load(root_git_dir) == OK:
			var pointer := str(config.get_value("", "gitdir", "")).strip_edges()
			if not pointer.is_empty():
				_git_dir = _normalize_disk_path(pointer if pointer.is_absolute_path() else _repository_root.path_join(pointer))
	_index_path = _git_dir.path_join("index")
	_head_path = _git_dir.path_join("HEAD")
	_available = true
	_error = ""
	_state = "ready"
	_invalidate_baselines()
	_next_scan_at = 0
	_emit_snapshot()


func _finish_status(result: Dictionary) -> void:
	if not result.get("ok", false):
		_available = false
		_state = "error"
		_error = str(result.get("error", "Git status failed."))
		_invalidate_baselines()
		_emit_snapshot()
		return
	var parsed: Dictionary = GitStatus.parse_porcelain(str(result.get("text", "")))
	if not str(parsed.get("error", "")).is_empty():
		_available = false
		_state = "error"
		_error = str(parsed["error"])
		_invalidate_baselines()
		_emit_snapshot()
		return
	var project_files: Dictionary = {}
	var resource_files: Dictionary = {}
	var relative_files: Dictionary = parsed.get("files", {})
	for key in relative_files:
		var entry: Dictionary = relative_files[key].duplicate(true)
		var repo_path := _normalize_relative_path(str(key))
		var relative := _project_relative_path(repo_path)
		if relative.is_empty() and not _project_prefix.is_empty():
			continue
		entry["repo_path"] = repo_path
		entry["path"] = "res://" + relative
		if not str(entry.get("orig_path", "")).is_empty():
			var original_relative := _project_relative_path(_normalize_relative_path(str(entry["orig_path"])))
			entry["orig_path"] = "" if original_relative.is_empty() else "res://" + original_relative
		project_files[relative] = entry
		resource_files[entry["path"]] = entry
	var project_changed_count: int = 0
	for value in project_files.values():
		var project_entry: Dictionary = value
		if not bool(project_entry.get("ignored", false)):
			project_changed_count += 1
	# Scope both the visible count and the status signature to this Godot
	# project so repository siblings are not part of its file-status cache.
	var signature: String = JSON.stringify(project_files) + "|" + str(parsed.get("branch", "")) + "|" + str(parsed.get("upstream", ""))
	var index_fingerprint_changed: bool = false
	if _project_prefix.is_empty():
		var index_fingerprint: String = _file_fingerprint(_index_path)
		index_fingerprint_changed = _index_fingerprint_initialized and index_fingerprint != _index_fingerprint
		_index_fingerprint = index_fingerprint
		_index_fingerprint_initialized = true
	var changed: bool = signature != _status_signature or index_fingerprint_changed or _force_baseline
	_status_signature = signature
	_force_baseline = false
	_available = true
	_state = "ready"
	_error = ""
	_snapshot = {
		"available": true,
		"state": "ready",
		"error": "",
		"repository_root": _repository_root,
		"project_prefix": _project_prefix,
		"branch": str(parsed.get("branch", "")),
		"upstream": str(parsed.get("upstream", "")),
		"ahead": int(parsed.get("ahead", 0)),
		"behind": int(parsed.get("behind", 0)),
		"detached": bool(parsed.get("detached", false)),
		"unborn": bool(parsed.get("unborn", false)),
		"files": resource_files,
		"directories": _resource_directories(GitStatus.aggregate_directories(project_files, include_ignored)),
		"changed_count": project_changed_count,
		"baseline": baseline,
		"baseline_generation": _baseline_generation,
	}
	if changed:
		_invalidate_baselines()
	# HEAD can change even when the short branch/status text does not.
	if baseline == "head" and _head_job == -1:
		_head_job = _submit(PackedStringArray(["-C", _repository_root, "rev-parse", "--verify", "HEAD"]), "head", _repository_revision)
	# Nested projects need an index fingerprint too, but the whole-repository
	# index file would include sibling staging. ls-files exposes exact blob IDs,
	# including same-size replacements, only for this literal project prefix.
	if not _project_prefix.is_empty() and _index_job == -1:
		_index_job = _submit(PackedStringArray([
			"-C", _repository_root, "--literal-pathspecs", "ls-files", "--stage", "-z", "--", _project_prefix,
		]), "index", _repository_revision)
	_emit_snapshot()


func _finish_index(result: Dictionary) -> void:
	if not _available or not bool(result.get("ok", false)):
		return
	var fingerprint: String = str(result.get("text", ""))
	var changed: bool = _index_fingerprint_initialized and fingerprint != _index_fingerprint
	_index_fingerprint = fingerprint
	_index_fingerprint_initialized = true
	if changed:
		_invalidate_baselines()
		_emit_snapshot()


func _finish_head(result: Dictionary) -> void:
	var revision := str(result.get("text", "")).strip_edges() if result.get("ok", false) else "<unborn>"
	if revision != _head_revision:
		_head_revision = revision
		_invalidate_baselines()
		_emit_snapshot()


func _queue_baseline(path: String) -> void:
	var latest: Dictionary = _latest_baselines.get(path, {})
	if latest.is_empty():
		return
	var status: Dictionary = _snapshot.get("files", {}).get(path, {})
	if bool(status.get("conflict", false)):
		_cache_and_emit(path, latest, _unavailable("Resolve the merge conflict before using Git line indicators."))
		return
	if bool(status.get("ignored", false)):
		_cache_and_emit(path, latest, _unavailable("This file is ignored by Git."))
		return
	if bool(status.get("untracked", false)):
		if not show_untracked:
			_cache_and_emit(path, latest, _unavailable("Gutter indicators for untracked files are disabled."))
		else:
			_cache_and_emit(path, latest, {"available": true, "text": "", "is_new": true, "error": "", "baseline": baseline})
		return
	var repo_relative := _normalize_relative_path(path.trim_prefix("res://"))
	if not _project_prefix.is_empty():
		repo_relative = _project_prefix + repo_relative
	var revision := "HEAD:" if baseline == "head" else ":0:"
	var job_id := _submit(PackedStringArray(["-C", _repository_root, "cat-file", "blob", revision + repo_relative]), "baseline", _repository_revision, path)
	if job_id != -1:
		_pending_baselines[path] = {"job_id": job_id, "generation": latest["generation"], "mode": latest["mode"], "revision": latest["revision"]}


func _finish_baseline(path: String, result: Dictionary) -> void:
	var pending: Dictionary = _pending_baselines.get(path, {})
	_pending_baselines.erase(path)
	var latest: Dictionary = _latest_baselines.get(path, {})
	if latest.is_empty() or pending.is_empty():
		return
	if latest["generation"] != pending["generation"] or latest["mode"] != pending["mode"]:
		_queue_baseline(path)
		return
	var baseline_result: Dictionary
	if result.get("ok", false):
		baseline_result = {"available": true, "text": str(result.get("text", "")), "is_new": false, "error": "", "baseline": pending["mode"]}
	else:
		var status: Dictionary = _snapshot.get("files", {}).get(path, {})
		var missing_object := "not a valid object" in str(result.get("error", "")).to_lower() or "does not exist" in str(result.get("error", "")).to_lower() or "exists on disk, but not in" in str(result.get("error", "")).to_lower() or "invalid object name" in str(result.get("error", "")).to_lower()
		if missing_object and bool(status.get("index_code", "") == "A") and pending["mode"] == "head":
			baseline_result = {"available": true, "text": "", "is_new": true, "error": "", "baseline": pending["mode"]}
		elif missing_object and bool(_snapshot.get("unborn", false)) and pending["mode"] == "head":
			baseline_result = {"available": true, "text": "", "is_new": true, "error": "", "baseline": pending["mode"]}
		else:
			baseline_result = _unavailable(str(result.get("error", "Git could not read this file's baseline.")))
			if missing_object:
				baseline_result["error"] = "No Git baseline exists for this file yet." if pending["mode"] == "head" else "This deleted or unmerged file has no version in the Git index."
	_cache_and_emit(path, latest, baseline_result)


func _cache_and_emit(path: String, latest: Dictionary, result: Dictionary) -> void:
	_baseline_cache[path] = {"generation": latest["generation"], "mode": latest["mode"], "revision": latest["revision"], "result": result}
	baseline_ready.emit(path, int(latest["id"]), result)


func _invalidate_baselines() -> void:
	_baseline_generation += 1
	_baseline_cache.clear()
	# In-flight requests are still tracked. Their results are checked against
	# the latest generation before they reach an editor.


func _emit_snapshot() -> void:
	if _available and not _snapshot.is_empty():
		_snapshot["baseline"] = baseline
		_snapshot["baseline_generation"] = _baseline_generation
	else:
		_snapshot = {
			"available": false,
			"state": _state,
			"error": _error,
			"repository_root": _repository_root,
			"project_prefix": _project_prefix,
			"branch": "",
			"upstream": "",
			"ahead": 0,
			"behind": 0,
			"detached": false,
			"unborn": false,
			"files": {},
			"directories": {},
			"changed_count": 0,
			"baseline": baseline,
			"baseline_generation": _baseline_generation,
		}
	refreshed.emit(_snapshot.duplicate(true))


func _resource_directories(directories: Dictionary) -> Dictionary:
	var result: Dictionary = {}
	for path in directories:
		var resource_path := "res://" if str(path).is_empty() else "res://" + str(path)
		var entry: Dictionary = directories[path].duplicate(true)
		if entry.has("file_statuses"):
			var resource_statuses: Dictionary = {}
			for file_path in entry["file_statuses"]:
				var file_entry: Dictionary = entry["file_statuses"][file_path].duplicate(true)
				file_entry["path"] = "res://" + str(file_path)
				if not str(file_entry.get("rename_target", "")).is_empty():
					file_entry["rename_target"] = "res://" + str(file_entry["rename_target"])
				resource_statuses[file_entry["path"]] = file_entry
			entry["file_statuses"] = resource_statuses
		result[resource_path] = entry
	return result


func _project_relative_path(repo_path: String) -> String:
	if _project_prefix.is_empty():
		return repo_path
	var without_slash := _project_prefix.trim_suffix("/")
	if repo_path == without_slash:
		return ""
	if repo_path.begins_with(_project_prefix):
		return repo_path.trim_prefix(_project_prefix)
	return ""


func _file_fingerprint(path: String) -> String:
	if path.is_empty() or not FileAccess.file_exists(path):
		return ""
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return ""
	var length := file.get_length()
	file.close()
	return str(FileAccess.get_modified_time(path)) + ":" + str(length)


static func _normalize_resource_path(path: String) -> String:
	var normalized := path.replace("\\", "/")
	if not normalized.begins_with("res://"):
		return ""
	var trailing_slash: bool = normalized.ends_with("/")
	normalized = normalized.simplify_path()
	if normalized.contains("::"):
		return ""
	var relative: String = normalized.trim_prefix("res://")
	if relative == ".." or relative.begins_with("../"):
		return ""
	if trailing_slash and normalized != "res://":
		normalized += "/"
	return normalized


static func _normalize_relative_path(path: String) -> String:
	var normalized := path.replace("\\", "/")
	while normalized.begins_with("./"):
		normalized = normalized.trim_prefix("./")
	var trailing_slash: bool = normalized.ends_with("/")
	normalized = normalized.simplify_path().trim_prefix("/")
	if not normalized.is_empty() and trailing_slash:
		normalized += "/"
	return normalized


static func _normalize_disk_path(path: String) -> String:
	return path.replace("\\", "/").simplify_path().trim_suffix("/")


static func _unavailable(message: String) -> Dictionary:
	return {"available": false, "text": "", "is_new": false, "error": message, "baseline": ""}
