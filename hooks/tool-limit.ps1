#Requires -Version 7.3
<#
.SYNOPSIS
    PermissionRequest hook, installed only for poller runs (via claude --settings).

.DESCRIPTION
    In `claude -p`, a tool call that no allow rule covers would prompt, and nobody can
    answer, so this hook fires instead. Calls matching a deny rule never reach it.
    It counts these calls across the whole issue run, denies each one, and stops
    Claude once the count reaches MAX_TOOL_FAILURES.

    Env (set by poller.ps1): SDDM_TOOL_FAILURE_FILE, SDDM_MAX_TOOL_FAILURES
#>
$ErrorActionPreference = 'Stop'
if (-not $env:SDDM_TOOL_FAILURE_FILE) { exit 0 }   # not a poller run: no decision

$req   = [Console]::In.ReadToEnd() | ConvertFrom-Json
$file  = $env:SDDM_TOOL_FAILURE_FILE
$max   = [int]$env:SDDM_MAX_TOOL_FAILURES
$count = 1 + $(if (Test-Path $file) { [int](Get-Content $file -Raw) } else { 0 })
Set-Content $file $count

$call = "$($req.tool_name) $($req.tool_input | ConvertTo-Json -Compress -Depth 5)"
$out = @{
    hookSpecificOutput = @{
        hookEventName = 'PermissionRequest'
        decision      = @{
            behavior = 'deny'
            message  = "Not approved for SDDM runs: $call ($count/$max). Do not work around it; comment on the issue starting 'blocked:' with the exact rule needed."
        }
    }
}
if ($count -ge $max) {
    $out.hookSpecificOutput.decision.interrupt = $true
    $out.continue   = $false
    $out.stopReason = "SDDM: $count unapproved tool calls (MAX_TOOL_FAILURES = $max). Run stopped."
}
$out | ConvertTo-Json -Depth 6 -Compress
