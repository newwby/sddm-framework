#Requires -Version 7.3
<#
.SYNOPSIS
    Create or adopt a repository managed by SDDM. Uses no Claude usage.

.EXAMPLE
    sddm new my-app -Stack python
    sddm adopt existing-repo -Path D:\code -Stack npm,godot
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory, Position = 0)]
    [ValidateSet('new', 'adopt')]
    [string]$Command,

    [Parameter(Mandatory, Position = 1)]
    [string]$Repo,

    [string]$Path = (Get-Location).Path,

    [string[]]$Stack
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true   # non-zero exit from gh/git throws

$FrameworkPath = $PSScriptRoot
$config   = Get-Content (Join-Path $FrameworkPath 'config.json') -Raw | ConvertFrom-Json
$owner    = $config.GITHUB_OWNER
$template = "$owner/$($config.TEMPLATE_REPO)"
$fullName = "$owner/$Repo"
$repoPath = Join-Path $Path $Repo

# --- Stack selection ---------------------------------------------------------
# Each folder in stacks/ is a stack. '.core' is imported by every repo, so it isn't offered.
$known = @(Get-ChildItem (Join-Path $FrameworkPath 'stacks') -Directory -Force |
    Where-Object Name -NotLike '.*' | ForEach-Object Name | Sort-Object)

if (-not $Stack) {
    Write-Host 'Known stacks:'
    for ($i = 0; $i -lt $known.Count; $i++) { Write-Host "  [$($i + 1)] $($known[$i])" }
    $answer = Read-Host 'Select stacks (comma-separated numbers, blank for none)'
    $Stack = @($answer -split ',' | Where-Object { $_.Trim() } | ForEach-Object {
        $n = [int]$_.Trim()
        if ($n -lt 1 -or $n -gt $known.Count) { throw "No stack numbered $n" }
        $known[$n - 1]
    })
}
# Accept "-Stack a,b" passed as one string as well as an array
$Stack = @($Stack -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
foreach ($s in $Stack) {
    if ($s -notin $known) { throw "Unknown stack '$s'. Known: $($known -join ', ')" }
}

# --- Get the repository locally ---------------------------------------------
if ($Command -eq 'new') {
    if (Test-Path $repoPath) { throw "$repoPath already exists" }
    Push-Location $Path
    try {
        gh repo create $fullName --template $template --private --clone
    } finally { Pop-Location }

    # GitHub copies template files asynchronously; the first clone can be empty.
    $setupScript = Join-Path $repoPath '.sddm/scripts/setup.ps1'
    for ($try = 1; -not (Test-Path $setupScript); $try++) {
        if ($try -gt 10) { throw "Template files never arrived in $fullName" }
        Start-Sleep -Seconds 3
        try { git -C $repoPath pull --quiet origin main } catch { }
    }
}
else {
    if (-not (Test-Path $repoPath)) { gh repo clone $fullName $repoPath }

    $tmp = Join-Path ([IO.Path]::GetTempPath()) "sddm-template-$([guid]::NewGuid())"
    gh repo clone $template $tmp -- --depth 1 --quiet
    try {
        $skip = @('README.md', 'LICENSE')
        Get-ChildItem $tmp -Recurse -File -Force | ForEach-Object {
            $rel = [IO.Path]::GetRelativePath($tmp, $_.FullName)
            if ($rel -like '.git[\/]*' -or $rel -in $skip) { return }
            $dest = Join-Path $repoPath $rel
            if (Test-Path $dest) { Write-Warning "Kept existing $rel"; return }
            New-Item -ItemType Directory -Force (Split-Path $dest) | Out-Null
            Copy-Item $_.FullName $dest
        }
    } finally { Remove-Item $tmp -Recurse -Force }
}

# --- Configure ---------------------------------------------------------------
& (Join-Path $repoPath '.sddm/scripts/setup.ps1') -Repo $fullName -Stack $Stack -FrameworkPath $FrameworkPath

Write-Host "Done: $fullName at $repoPath (stacks: $(if ($Stack) { $Stack -join ', ' } else { 'none' }))"
