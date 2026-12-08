# sddm-framework

Repository for building the spec-driven development model, sharing a template, and handling releases. Holds the SDDM server files that live on the always-on local PC.


## Files

| File | Purpose |
|---|---|
| `config.json` | User settings (see below) |
| `repos.txt` | Repos the poller watches, one `owner/name` per line. Written by `setup.ps1` |
| `.sddm/run/lock_file.json` | Global one-job lock (runtime state) |
| `.sddm/run/denial_log.jsonl` | Tool denials from `claude -p`, for human review (runtime state) |
| `stacks/.core/` | Stack every repo imports (not offered as a choice) |
| `stacks/<stack>/` | Selectable stacks: `npm`, `python`, `godot`. Will later hold more than tools, e.g. style guides |
| `stacks/<stack>/tools_approved.json` | Tools allowed by this stack (JSON array of rules) |
| `stacks/<stack>/tools_denied.json` | Tools denied by this stack (deny beats allow) |
| `stacks/<stack>/ci.sh` | Optional. Installs deps and runs `tests/acceptance/` in the repo's `ci.yml` (Ubuntu, from repo root) |
| `sddm.ps1` | `sddm new` / `sddm adopt` |
| `hooks/tool-limit.ps1` | Claude Code hook that enforces `MAX_TOOL_FAILURES` during poller runs |
| `poller.ps1` | Task Scheduler script: runs one approved issue, then merges once CI passes |
| `.sddm/run/poller.log` | Transcript of poller runs that found work (not committed) |

### `config.json`

| Key | Meaning |
|---|---|
| `GITHUB_OWNER` | GitHub account that owns SDDM repos |
| `TEMPLATE_REPO` | Name of the template repo under `GITHUB_OWNER` |
| `LOCAL_PATH` | Poller clones repos to `LOCAL_PATH/<repo>` |
| `MAX_TOOL_FAILURES` | Unapproved tool calls in one issue run before the hook stops Claude |
| `MAX_RETRIES` | Re-attempts of an issue before it fails |

## One-time setup (Windows)

Needs PowerShell 7.3+ (`pwsh`), `gh` (signed in) and `git`.

```powershell
git clone https://github.com/newwby/sddm-framework C:\sddm\framework
cd C:\sddm\framework
# Keep local runtime state out of commits (.gitignore can't do this for tracked files)
git update-index --skip-worktree repos.txt .sddm/run/lock_file.json .sddm/run/denial_log.jsonl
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
- `-Stack` omitted: prompts a numbered pick from `stacks/`.
- The whole stack folder (and `.core`) is copied to the repo's `.sddm/stacks/`.
- `adopt` copies template files but keeps any file that already exists (warns).

## Poller

Each run (every minute):
1. Skips if another run holds the lock (a lock whose process is gone is cleared).
2. Takes the oldest `sddm:approved` issue, checking repos in `repos.txt` order.
3. Relabels it `sddm:in-progress`, resets the local clone (`LOCAL_PATH/<repo>`) to `origin/main`.
4. Reads the issue's `Stacks:` line and resolves tools with the repo's `resolve-tools.ps1`.
   Without `sddm:write-tests`, edits to `tests/acceptance/` are denied.
5. Runs `claude -p`. If no PR appears and no tool was denied, resumes the session up to `MAX_RETRIES` times.
   - **`MAX_TOOL_FAILURES`** is enforced by `hooks/tool-limit.ps1`, a `PermissionRequest` hook passed with `--settings` (poller runs only).
     In `claude -p`, any call no allow rule covers reaches this hook. It denies the call, counts it for the issue (across retries), and stops Claude at the limit.
     Calls matching a deny rule (e.g. `gh pr merge`) are refused before the hook and not counted.
6. Outcome:

| Result | Label | Comment |
|---|---|---|
| Usage limit hit | back to `sddm:approved` | yes |
| No PR, tools denied | `sddm:blocked-tool` | denied tools; also logged to `denial_log.jsonl` |
| No PR after retries | `sddm:failed` | last result |
| PR, CI passes | `sddm:done` (squash-merged) | no |
| PR, CI fails or no checks | `sddm:failed` | yes |

If a repo has no CI checks, `gh pr checks` finds none, so every PR ends `sddm:failed`.

### Register with Task Scheduler

Run once in PowerShell, as the account that is signed in to `gh` and `claude`:

```powershell
$action   = New-ScheduledTaskAction -Execute 'pwsh.exe' `
    -Argument '-NoProfile -WindowStyle Hidden -File "C:\sddm\framework\poller.ps1"'
$trigger  = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 1)
$settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -StartWhenAvailable `
    -ExecutionTimeLimit (New-TimeSpan -Hours 6)
Register-ScheduledTask -TaskName 'SDDM Poller' -Action $action -Trigger $trigger -Settings $settings
```

Also disable sleep (Settings > System > Power) so the PC stays reachable.
