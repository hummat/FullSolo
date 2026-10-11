#requires -Version 5.1
<#
.SYNOPSIS
Blocks only Darktide and its launcher/crash-report helpers, or restores those rules.
.DESCRIPTION
Run from an elevated Windows PowerShell session. Steam, SSH and streaming processes
are not blocked. Close the game before Block or Unblock. On a partial Block failure,
leave the game closed and run Unblock; existing blocks are deliberately retained.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Block', 'Unblock', 'Status')]
    [string] $Action,

    [string] $GameDir = 'C:\Program Files (x86)\Steam\steamapps\common\Warhammer 40,000 DARKTIDE'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$group = 'FullSolo'
$prefix = 'FullSolo - Darktide - '
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Elevation required: run Windows PowerShell as Administrator (including the SSH session).'
}
Import-Module NetSecurity -ErrorAction Stop

function Get-FullSoloRules {
    param([string] $Store)
    # Enumerate first: querying a missing group directly can emit a CIM error.
    Get-NetFirewallRule -PolicyStore $Store | Where-Object { $_.Group -eq $group }
}

function Show-FullSoloStatus {
    Get-NetFirewallProfile -PolicyStore ActiveStore |
        Select-Object Name, Enabled, AllowLocalFirewallRules | Format-Table -AutoSize
    $rules = @(Get-FullSoloRules -Store ActiveStore)
    Write-Output ('FullSolo effective rules: {0}' -f $rules.Count)
    foreach ($rule in $rules) {
        $application = $rule | Get-NetFirewallApplicationFilter
        [pscustomobject]@{
            Name = $rule.Name
            DisplayName = $rule.DisplayName
            Group = $rule.Group
            Enabled = $rule.Enabled
            Direction = $rule.Direction
            Action = $rule.Action
            Profile = $rule.Profile
            Program = $application.Program
        } | Format-List
    }
    Write-Output ('FullSolo persistent rules: {0}' -f @(Get-FullSoloRules -Store PersistentStore).Count)
}

if ($Action -eq 'Status') {
    Show-FullSoloStatus
    return
}

if ($Action -eq 'Unblock') {
    $rules = @(Get-FullSoloRules -Store PersistentStore | Where-Object {
        $_.DisplayName.StartsWith($prefix, [StringComparison]::Ordinal)
    })
    # Delete exact CIM objects, never a wildcard name or a rule outside our group.
    foreach ($rule in $rules) {
        $rule | Remove-NetFirewallRule
    }
    Write-Output ('Removed {0} FullSolo Darktide rules.' -f $rules.Count)
    Show-FullSoloStatus
    return
}

if (@(Get-FullSoloRules -Store PersistentStore).Count -gt 0 -or
    @(Get-FullSoloRules -Store ActiveStore).Count -gt 0) {
    throw 'FullSolo rules already exist. Inspect Status, then Unblock before a new Block.'
}
$profiles = @(Get-NetFirewallProfile -PolicyStore ActiveStore)
if ($profiles.Count -ne 3 -or @($profiles | Where-Object { $_.Enabled -ne 'True' }).Count -gt 0) {
    throw 'Block refused: all three effective firewall profiles must be enabled.'
}
if (@($profiles | Where-Object { $_.AllowLocalFirewallRules -eq 'False' }).Count -gt 0) {
    throw 'Block refused: policy disables local firewall rules on a profile.'
}
if ((Get-Service -Name MpsSvc).Status -ne 'Running') {
    throw 'Block refused: Windows Defender Firewall service is not running.'
}

$programs = @()
foreach ($relative in @('binaries\Darktide.exe', 'launcher\Launcher.exe')) {
    $path = Join-Path $GameDir $relative
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw ('Block refused: executable does not exist: {0}' -f $path)
    }
    $programs += (Get-Item -LiteralPath $path).FullName
}
# Reporter locations differ by release. Match only the two named game helpers,
# within this installation, rather than blocking every bundled executable.
$reporters = @(Get-ChildItem -LiteralPath $GameDir -Recurse -File | Where-Object {
    $_.Name -in @('CrashReporter.exe', 'CrashifyUploader.exe')
})
$programs += @($reporters | ForEach-Object { $_.FullName })
$programs = @($programs | Sort-Object -Unique)
if ($reporters.Count -eq 0) {
    Write-Warning 'No CrashReporter.exe or CrashifyUploader.exe found. Record this and do not submit crash reports.'
}

$created = @()
foreach ($program in $programs) {
    foreach ($direction in @('Outbound', 'Inbound')) {
        $name = 'FullSolo-Darktide-' + [guid]::NewGuid().ToString()
        $created += New-NetFirewallRule -PolicyStore PersistentStore -Name $name `
            -DisplayName ($prefix + [IO.Path]::GetFileName($program) + ' - ' + $direction) `
            -Group $group -Program $program -Direction $direction -Action Block `
            -Enabled True -Profile Any -Protocol Any
    }
}
$effective = @(Get-FullSoloRules -Store ActiveStore)
foreach ($rule in $created) {
    $match = @($effective | Where-Object {
        $_.Name -eq $rule.Name -and $_.Enabled -eq 'True' -and $_.Action -eq 'Block'
    })
    if ($match.Count -ne 1) {
        throw 'Block failed to appear in effective policy. Do not launch; inspect Status and run Unblock.'
    }
}
Write-Output ('Created {0} program-scoped block rules. Keep them until the game and helpers have exited.' -f $created.Count)
Show-FullSoloStatus
