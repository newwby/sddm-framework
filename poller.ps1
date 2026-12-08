#Requires -Version 7.3
<#
.SYNOPSIS
    SDDM poller. Run by Windows Task Scheduler every minute (see README).
    Picks up one `sddm:approved` issue across repos.txt, runs `claude -p` on it,
    then merges the PR once CI passes. One job at a time (global lock file).
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

$fw        = $PSScriptRoot
$config    = Get-Content (Join-Path $fw 'config.json') -Raw | ConvertFrom-Json
$runDir    = Join-Path $fw '.sddm/run'
$lockPath  = Join-Path $runDir 'lock_file.json'
$denyLog   = Join-Path $runDir 'denial_log.jsonl'
$reposFile = Join-Path $fw 'repos.txt'

# --- Helpers -----------------------------------------------------------------
function Write-Lock([hashtable]$State) {
    $State | ConvertTo-Json | Set-Content $lockPath -Encoding utf8NoBOM
}

function Set-Labels($Repo, $Issue, [string[]]$Add = @(), [string[]]$Remove = @()) {
    $args_ = @('issue', 'edit', $Issue, '--repo', $Repo)
    foreach ($l in $Add)    { $args_ += @('--add-label', $l) }
    foreach ($l in $Remove) { $args_ += @('--remove-label', $l) }
    gh @args_ | Out-Null
}

function Add-Comment($Repo, $Issue, $Body) {
    gh issue comment $Issue --repo $Repo --body $Body | Out-Null
}

# Runs claude -p headless. Returns the parsed JSON result, or a stand-in object on failure.
function Invoke-Claude([string]$Prompt, [string[]]$Allow, [string[]]$Deny, [string]$Resume) {
    $cli = @('-p', '--output-format', 'json', '--settings', $hookSettings)
    if ($Resume) { $cli += @('--resume', $Resume) }
    if ($Allow)  { $cli += @('--allowedTools') + $Allow }
    if ($Deny)   { $cli += @('--disallowedTools') + $Deny }

    $PSNativeCommandUseErrorActionPreference = $false
    $raw = $Prompt | claude @cli 2>&1 | Out-String
    $code = $LASTEXITCODE
    $PSNativeCommandUseErrorActionPreference = $true

    try { return $raw | ConvertFrom-Json }
    catch { return [pscustomobject]@{ is_error = $true; result = "exit $code`: $raw"; permission_denials = @(); session_id = $null } }
}

function Get-OpenPr($Repo, $Branch) {
    gh pr list --repo $Repo --head $Branch --state open --json number --jq '.[0].number'
}

# --- Lock ----------------------------------------------------------------------
$lock = Get-Content $lockPath -Raw | ConvertFrom-Json
if ($lock.locked) {
    if ($lock.pid -and (Get-Process -Id $lock.pid -ErrorAction SilentlyContinue)) { exit 0 }
    Write-Warning "Clearing stale lock for $($lock.repo)#$($lock.issue) (process $($lock.pid) gone)"
}

# --- Find work: oldest approved issue, repos in repos.txt order ---------------
$repo = $null; $issue = $null
foreach ($r in Get-Content $reposFile | Where-Object { $_.Trim() }) {
    $n = gh issue list --repo $r.Trim() --label 'sddm:approved' --state open `
        --search 'sort:created-asc' --limit 1 --json number --jq '.[0].number'
    if ($n) { $repo = $r.Trim(); $issue = [int]$n; break }
}
if (-not $repo) {
    Write-Lock @{ locked = $false; repo = $null; issue = $null; started = $null; pid = $null }
    exit 0
}

Write-Lock @{ locked = $true; repo = $repo; issue = $issue; started = (Get-Date).ToString('o'); pid = $PID }
Start-Transcript -Append (Join-Path $runDir 'poller.log') | Out-Null
Write-Host "=== $repo#$issue"

try {
    Set-Labels $repo $issue -Add 'sddm:in-progress' -Remove 'sddm:approved'
    $branch = "sddm/issue-$issue"

    # --- Fresh local clone at main ---------------------------------------------
    $path = Join-Path $config.LOCAL_PATH ($repo.Split('/')[1])
    if (-not (Test-Path $path)) { gh repo clone $repo $path }
    git -C $path fetch --quiet origin
    git -C $path checkout --quiet main
    git -C $path reset --quiet --hard origin/main
    git -C $path clean --quiet -fd

    # --- Issue + tools ---------------------------------------------------------
    $info   = gh issue view $issue --repo $repo --json title,body,labels | ConvertFrom-Json
    $labels = @($info.labels.name)
    $stacks = @()
    if ($info.body -match '(?im)^\s*Stacks:\s*(.+?)\s*$') {
        $stacks = @($Matches[1] -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    }
    $tools = & (Join-Path $path '.sddm/scripts/resolve-tools.ps1') -TaskStack $stacks
    $deny  = @($tools.deny)
    $writeTests = 'sddm:write-tests' -in $labels
    if (-not $writeTests) { $deny += @('Edit(tests/acceptance/**)', 'Write(tests/acceptance/**)') }

    # MAX_TOOL_FAILURES: hooks/tool-limit.ps1 counts unapproved tool calls for this issue
    # (across retries) and stops Claude at the limit. Installed for poller runs only.
    $env:SDDM_TOOL_FAILURE_FILE = Join-Path $runDir 'tool_failures.txt'
    $env:SDDM_MAX_TOOL_FAILURES = $config.MAX_TOOL_FAILURES
    Set-Content $env:SDDM_TOOL_FAILURE_FILE 0
    $hookSettings = Join-Path $runDir 'hook_settings.json'
    @{ hooks = @{ PermissionRequest = @(@{ hooks = @(@{
        type    = 'command'
        command = "pwsh -NoProfile -File `"$(Join-Path $fw 'hooks/tool-limit.ps1')`""
    }) }) } } | ConvertTo-Json -Depth 8 | Set-Content $hookSettings -Encoding utf8NoBOM

    $prompt = @"
You are SDDM's headless developer. No human is present. Follow CLAUDE.md.

Task: GitHub issue #$issue in $repo.
1. Create branch $branch from main.
2. Complete the issue below. Make the acceptance tests in tests/acceptance/ pass.
3. Commit, push $branch, and open a pull request with gh pr create. Its body must contain "Closes #$issue".

If a tool you need is denied, comment on the issue with gh issue comment $issue, starting "blocked:" and naming the exact rule needed.

Issue title: $($info.title)

Issue body:
$($info.body)
"@

    # --- Run, retrying while no PR appears -------------------------------------
    $denials = @(); $session = $null; $pr = $null
    for ($attempt = 0; $attempt -le $config.MAX_RETRIES; $attempt++) {
        Push-Location $path
        try {
            $r = if ($attempt -eq 0) {
                Invoke-Claude $prompt $tools.allow $deny
            } else {
                Invoke-Claude "No open pull request exists for branch $branch. Finish the issue and open the PR." $tools.allow $deny $session
            }
        } finally { Pop-Location }

        if ($r.session_id) { $session = $r.session_id }
        foreach ($d in @($r.permission_denials)) {
            if (-not $d) { continue }
            $denials += $d
            @{ time = (Get-Date).ToString('o'); repo = $repo; issue = $issue; tool = $d.tool_name; input = $d.tool_input } |
                ConvertTo-Json -Compress -Depth 5 | Add-Content $denyLog
        }

        if ($r.is_error -and "$($r.result)" -match 'usage limit|limit reached|rate limit') {
            Set-Labels $repo $issue -Add 'sddm:approved' -Remove 'sddm:in-progress'
            Add-Comment $repo $issue 'sddm: usage limit hit; issue returned to `sddm:approved` for a later run.'
            return
        }

        $pr = Get-OpenPr $repo $branch
        if ($pr -or $denials) { break }
    }

    # --- Outcome ---------------------------------------------------------------
    if (-not $pr -and $denials) {
        $lines = $denials | ForEach-Object {
            $in = $_.tool_input | ConvertTo-Json -Compress -Depth 5
            "- ``$($_.tool_name)`` with ``$in``"
        } | Select-Object -Unique
        Set-Labels $repo $issue -Add 'sddm:blocked-tool' -Remove 'sddm:in-progress'
        Add-Comment $repo $issue (@(
            'sddm: run blocked by denied tools:'
            $lines
            ''
            'Add the rule to a stack''s `tools_approved.json`, then relabel `sddm:approved`.'
        ) -join "`n")
        return
    }
    if (-not $pr) {
        Set-Labels $repo $issue -Add 'sddm:failed' -Remove 'sddm:in-progress'
        Add-Comment $repo $issue "sddm: no pull request after $($config.MAX_RETRIES + 1) attempts.`n`nLast result:`n``````n$($r.result)`n``````"
        return
    }

    if ($writeTests) { gh pr edit $pr --repo $repo --add-label 'sddm:write-tests' | Out-Null }

    # --- Merge gate: CI must pass; Claude can't merge, this script does --------
    $PSNativeCommandUseErrorActionPreference = $false
    gh pr checks $pr --repo $repo --watch --interval 30 | Out-Host
    $ciPassed = $LASTEXITCODE -eq 0
    $PSNativeCommandUseErrorActionPreference = $true

    if ($ciPassed) {
        gh pr merge $pr --repo $repo --squash --delete-branch
        Set-Labels $repo $issue -Add 'sddm:done' -Remove 'sddm:in-progress'
    } else {
        Set-Labels $repo $issue -Add 'sddm:failed' -Remove 'sddm:in-progress'
        Add-Comment $repo $issue "sddm: CI did not pass on #$pr (or no checks ran); not merged."
    }
}
catch {
    Write-Warning $_
    try {
        Set-Labels $repo $issue -Add 'sddm:failed' -Remove 'sddm:in-progress'
        Add-Comment $repo $issue "sddm: poller error: $($_.Exception.Message)"
    } catch { Write-Warning "Could not report failure: $_" }
}
finally {
    Write-Lock @{ locked = $false; repo = $null; issue = $null; started = $null; pid = $null }
    Stop-Transcript | Out-Null
}
