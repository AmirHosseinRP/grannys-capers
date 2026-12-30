# Git Source Control — Godot 4.8

Copy this folder into your Godot project's `addons/` directory, then enable **Git Source Control** in **Project → Project Settings → Plugins**.

Requires Godot 4.8 and Git on `PATH`. The project must be inside a Git working tree; `git init` is enough for a new repository.

## Use

- Open a saved script to see green added lines, blue modified lines, and a red deletion triangle beside the line numbers.
- Hover a marker and click the rollback arrow. Choose the rollback action to restore that change; **Ctrl+Z** undoes it.
- FileSystem items show `M`, `U`, `A`, `R`, `D`, `C`, `T`, and optionally `I`. Folders containing changes receive a small colored dot.
- The **Git** bottom panel shows the branch, file count, errors, legend, refresh control, and settings.

## Safe by design

The default baseline is the **Git index**, so gutter markers show working-buffer changes against the index. **HEAD** is available as an alternative.

Rollback changes only the editor buffer, is undoable with Godot's native Undo/Redo, and never runs `git reset` or `git checkout`. It does not save files, stage changes, or create commits. Removing added lines in an untracked file clears only the editor buffer after confirmation; it does not delete the file.

## Configuration

Open **Git → Settings** in the bottom panel, or edit the `git_source_control/` section in `project.godot`.

- `gutter/enabled`
- `filesystem/enabled`
- `gutter/baseline` — `"index"` or `"head"`
- `gutter/show_untracked`
- `filesystem/show_ignored`
- `git/executable`
- `git/project_path`
- `git/poll_interval_seconds`

The default Git executable is `git`. The default project path is this project; leave it empty for automatic Git-root discovery. Nested repositories and linked Git worktrees are supported.

Disabling the plugin restores native gutter space, FileSystem item decorations, and the native FileSystem list.
