@tool
extends RefCounted
## A single background Git worker. Results are delivered only when poll() is
## called by the editor's main thread, never from the worker thread.

signal completed(job_id: int, result: Dictionary)

static var _nul_cache: String = ""

var _binary: String = "git"
var _mutex := Mutex.new()
var _semaphore := Semaphore.new()
var _jobs: Array[Dictionary] = []
var _results: Array[Dictionary] = []
var _thread: Thread
var _running := false
var _stop := false
var _next_id := 1


func start(binary: String = "git") -> void:
	if _running:
		return
	if _nul_cache.is_empty():
		# Initialize once on the main thread. Godot 4.8 can emit a spurious
		# Unicode diagnostic for the otherwise valid String.chr(0).
		var messages_enabled: bool = Engine.print_error_messages
		Engine.print_error_messages = false
		_nul_cache = String.chr(0)
		Engine.print_error_messages = messages_enabled
	_binary = binary.strip_edges() if not binary.strip_edges().is_empty() else "git"
	_stop = false
	_running = true
	_thread = Thread.new()
	var error := _thread.start(_work)
	if error != OK:
		_running = false
		push_error("Git Source Control: could not start the Git worker thread.")


func submit(arguments: PackedStringArray) -> int:
	if not _running:
		return -1
	_mutex.lock()
	var id := _next_id
	_next_id += 1
	_jobs.append({"id": id, "arguments": arguments})
	_mutex.unlock()
	_semaphore.post()
	return id


func poll() -> void:
	var finished: Array[Dictionary] = []
	_mutex.lock()
	finished.assign(_results)
	_results.clear()
	_mutex.unlock()
	for item in finished:
		completed.emit(item["id"], item["result"])


func shutdown() -> void:
	if not _running:
		return
	_mutex.lock()
	_stop = true
	_jobs.clear()
	_mutex.unlock()
	_semaphore.post()
	_thread.wait_to_finish()
	_thread = null
	_running = false
	_results.clear()


func _work() -> void:
	while true:
		_semaphore.wait()
		_mutex.lock()
		var stopping := _stop
		var job: Dictionary = {}
		if not stopping and not _jobs.is_empty():
			job = _jobs.pop_front()
		_mutex.unlock()
		if stopping:
			return
		if job.is_empty():
			continue
		var result := _execute(job["arguments"])
		_mutex.lock()
		if not _stop:
			_results.append({"id": job["id"], "result": result})
		_mutex.unlock()


func _execute(arguments: PackedStringArray) -> Dictionary:
	# git -C changes Git's working directory without changing the editor's.
	# Passing individual arguments also handles spaces and Unicode in paths.
	var command := PackedStringArray(["--no-optional-locks", "-c", "core.quotepath=false"])
	command.append_array(arguments)
	# An explicitly configured missing path is an expected settings error. Check
	# it before execute_with_pipe, which otherwise logs an engine creation error.
	var explicit_binary_path: bool = _binary.is_absolute_path() or _binary.contains("/") or _binary.contains("\\")
	if explicit_binary_path and not FileAccess.file_exists(_binary):
		return {"ok": false, "exit_code": -1, "text": "", "error": "Git could not be started. Install Git or set the Git executable path in Source Control settings."}
	# OS.execute returns Strings and stops at the first NUL, which truncates Git's
	# required status --porcelain=v1 -z output. Read the pipes as byte buffers so
	# porcelain record separators and blob line endings survive exactly.
	var process: Dictionary = OS.execute_with_pipe(_binary, command, false)
	if process.is_empty() or not process.has("pid") or not process.has("stdio"):
		return {"ok": false, "exit_code": -1, "text": "", "error": "Git could not be started. Install Git or set the Git executable path in Source Control settings."}
	var stdio: FileAccess = process.get("stdio") as FileAccess
	var stderr_pipe: FileAccess = process.get("stderr") as FileAccess
	var stdout_bytes: PackedByteArray = PackedByteArray()
	var stderr_bytes: PackedByteArray = PackedByteArray()
	var pid: int = int(process.get("pid", -1))
	# ReadFile on a non-blocking Windows pipe returns the bytes currently available
	# without logging an error when none remain. Drain both streams in bounded
	# chunks until the process exits and consecutive reads return no more data.
	while true:
		var running: bool = OS.is_process_running(pid)
		var stdout_chunk: PackedByteArray = stdio.get_buffer(65536) if stdio != null else PackedByteArray()
		var stderr_chunk: PackedByteArray = stderr_pipe.get_buffer(65536) if stderr_pipe != null else PackedByteArray()
		if not stdout_chunk.is_empty():
			stdout_bytes.append_array(stdout_chunk)
		if not stderr_chunk.is_empty():
			stderr_bytes.append_array(stderr_chunk)
		if not running and stdout_chunk.is_empty() and stderr_chunk.is_empty():
			break
		OS.delay_msec(1)
	if stdio != null:
		stdio.close()
	if stderr_pipe != null:
		stderr_pipe.close()
	var exit_code: int = OS.get_process_exit_code(pid)
	var text: String = _decode_utf8_with_nul(stdout_bytes)
	var error_text: String = _decode_utf8_with_nul(stderr_bytes)
	if exit_code != 0 and error_text.strip_edges().is_empty():
		error_text = text
	return {"ok": exit_code == 0, "exit_code": exit_code, "text": text, "error": "" if exit_code == 0 else error_text.strip_edges()}


static func _decode_utf8_with_nul(bytes: PackedByteArray) -> String:
	# PackedByteArray.get_string_from_utf8() also stops at the first NUL in
	# Godot 4.8. Decode each byte segment separately and reinsert real NULs.
	var parts: PackedStringArray = PackedStringArray()
	var segment_start: int = 0
	for index in range(bytes.size()):
		if bytes[index] == 0:
			parts.append(bytes.slice(segment_start, index).get_string_from_utf8())
			parts.append(_nul_cache)
			segment_start = index + 1
	if segment_start < bytes.size():
		parts.append(bytes.slice(segment_start, bytes.size()).get_string_from_utf8())
	return "".join(parts)
