# sddm-framework

Repository for building the spec-driven development model, sharing a template, and handling releases. Holds the SDDM server files that live on the always-on local PC.


## Files

| File | Purpose |
|---|---|
| `config.json` | User settings (see below) |
| `repos.txt` | Repos the poller watches, one `owner/name` per line. Written by `setup.ps1` |
| `lock_file.json` | Global one-job lock (runtime state) |
| `denial_log.jsonl` | Tool denials from `claude -p`, for human review (runtime state) |
| `tools/core.json` | Tools allowed in every repo |
| `tools/denial.json` | Tools always denied in every repo (deny beats allow) |
| `tools/stack/<stack>.json` | Extra allowed tools per stack (`npm`, `python`, `godot`) |
| `sddm.ps1` | `sddm new` / `sddm adopt` |
| `poller.ps1` | Task Scheduler script (milestone 2) |

### `config.json`

| Key | Meaning |
|---|---|
| `GITHUB_OWNER` | GitHub account that owns SDDM repos |
| `TEMPLATE_REPO` | Name of the template repo under `GITHUB_OWNER` |
| `LOCAL_PATH` | Poller clones repos to `LOCAL_PATH/<repo>` |
| `MAX_TOOL_FAILURES` | Tool denials before an attempt counts as blocked |
| `MAX_RETRIES` | Re-attempts of an issue before it fails |

## One-time setup (Windows)

Needs PowerShell 7.3+ (`pwsh`), `gh` (signed in) and `git`.

```powershell
git clone https://github.com/newwby/sddm-framework C:\sddm\framework
cd C:\sddm\framework
# Keep local runtime state out of commits (.gitignore can't do this for tracked files)
git update-index --skip-worktree repos.txt lock_file.json denial_log.jsonl
# Put sddm on PATH (current user)
[Environment]::SetEnvironmentVariable('Path', "$env:Path;C:\sddm\framework", 'User')
```

Then edit `config.json`.

## Usage

```powershell
sddm new <repo> [-Path <folder>] [-Stack <a,b>]     # create from template
sddm adopt <repo> [-Path <folder>] [-Stack <a,b>]   # add SDDM to an existing repo
```

- `-Path` defaults to the current folder; the repo goes in `<Path>/<repo>`.
- `-Stack` omitted: prompts a numbered pick from `tools/stack/`.
- `adopt` copies template files but keeps any file that already exists (warns).
