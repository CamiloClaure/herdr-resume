# Installs (or removes) herdr-resume: script, 3 Claude Code hooks, PowerShell profile block.
param(
    [string]$ClaudeDir = (Join-Path $HOME '.claude'),
    [string]$ProfilePath = $PROFILE.CurrentUserCurrentHost,
    [switch]$Uninstall,
    [switch]$Purge   # with -Uninstall: also delete the state file
)

$ErrorActionPreference = 'Stop'
$marker = 'herdr-resume.ps1'
$begin = '# >>> herdr-resume >>>'
$end = '# <<< herdr-resume <<<'
$installDir = Join-Path $ClaudeDir 'herdr-resume'
$scriptPath = Join-Path $installDir 'herdr-resume.ps1'
$settingsPath = Join-Path $ClaudeDir 'settings.json'
$utf8 = New-Object Text.UTF8Encoding $false
$stamp = Get-Date -Format 'yyyyMMddHHmmss'
$changes = New-Object System.Collections.ArrayList

function Backup([string]$path) {
    if (Test-Path $path) { Copy-Item $path "$path.bak-$stamp"; [void]$changes.Add("backup: $path.bak-$stamp") }
}

function Write-Utf8([string]$path, [string]$text) {
    New-Item -ItemType Directory -Force (Split-Path $path) | Out-Null
    [IO.File]::WriteAllText($path, $text, $utf8)
}

function ConvertTo-JsonText($obj) {
    $json = ConvertTo-Json -InputObject $obj -Depth 100
    # PowerShell 5.1 escapes these as \uXXXX; restore the literal characters.
    foreach ($c in 0x27, 0x3c, 0x3e, 0x26) { $json = $json.Replace('\u' + ('{0:x4}' -f $c), [string][char]$c) }
    $json
}

function Test-OwnHook($hook) { $hook.command -and $hook.command.Contains($marker) }

function Get-HookSpecs {
    $cmd = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File "{0}" {1}'
    $path = $scriptPath.Replace('\', '/')
    @(
        @{ Event = 'SessionStart'; Command = ($cmd -f $path, 'record') },
        @{ Event = 'UserPromptSubmit'; Command = ($cmd -f $path, 'record') },
        @{ Event = 'SessionEnd'; Command = ($cmd -f $path, 'end') }
    )
}

function Read-Settings {
    if (-not (Test-Path $settingsPath)) { return (ConvertFrom-Json '{}') }
    $raw = [IO.File]::ReadAllText($settingsPath)
    if (-not $raw.Trim()) { return (ConvertFrom-Json '{}') }
    ConvertFrom-Json $raw
}

function Save-Settings($settings) {
    $text = ConvertTo-JsonText $settings
    [void](ConvertFrom-Json $text)   # throws if the result is not valid JSON
    Backup $settingsPath
    Write-Utf8 $settingsPath $text
}

function Add-Hooks {
    $s = Read-Settings
    if (-not $s.PSObject.Properties['hooks']) { $s | Add-Member -NotePropertyName hooks -NotePropertyValue (ConvertFrom-Json '{}') }
    $added = 0
    foreach ($spec in Get-HookSpecs) {
        $groups = @()
        if ($s.hooks.PSObject.Properties[$spec.Event]) { $groups = @($s.hooks.($spec.Event)) }
        $present = $groups | Where-Object { $_.hooks | Where-Object { Test-OwnHook $_ } }
        if ($present) { continue }
        $hook = [pscustomobject]@{ type = 'command'; command = $spec.Command; timeout = 10 }
        $group = [pscustomobject]@{ hooks = [object[]]@($hook) }
        $groups = [object[]]($groups + $group)
        if ($s.hooks.PSObject.Properties[$spec.Event]) { $s.hooks.($spec.Event) = $groups }
        else { $s.hooks | Add-Member -NotePropertyName $spec.Event -NotePropertyValue $groups }
        $added++
    }
    if ($added) { Save-Settings $s; [void]$changes.Add("settings.json: added $added hook(s)") }
    else { [void]$changes.Add('settings.json: hooks already present') }
}

function Remove-Hooks {
    if (-not (Test-Path $settingsPath)) { return }
    $s = Read-Settings
    if (-not $s.PSObject.Properties['hooks']) { return }
    $removed = 0
    foreach ($ev in @($s.hooks.PSObject.Properties.Name)) {
        $keep = @()
        foreach ($group in @($s.hooks.$ev)) {
            $own = @($group.hooks | Where-Object { Test-OwnHook $_ })
            if (-not $own) { $keep += $group; continue }
            $removed += $own.Count
            $rest = [object[]]@($group.hooks | Where-Object { -not (Test-OwnHook $_) })
            if ($rest.Count) { $group.hooks = $rest; $keep += $group }
        }
        if ($keep.Count) { $s.hooks.$ev = [object[]]$keep } else { $s.hooks.PSObject.Properties.Remove($ev) }
    }
    if (-not $s.hooks.PSObject.Properties.Name) { $s.PSObject.Properties.Remove('hooks') }
    if ($removed) { Save-Settings $s; [void]$changes.Add("settings.json: removed $removed hook(s)") }
}

function Get-ProfileBlock {
    $p = $scriptPath
    if ($p.StartsWith($HOME, [StringComparison]::OrdinalIgnoreCase)) { $p = '$HOME' + $p.Substring($HOME.Length) }
    @($begin,
        '# After a reboot, herdr-core recovers kept terminals as fresh shells.',
        '# Resume the Claude Code session each one had.',
        'if ($env:HC_TERMINAL_ID) {',
        "    `$__hr = & `"$p`" restore",
        '    if ($__hr) {',
        "        `$__sid, `$__cwd = `$__hr -split '\|', 2",
        '        if (Test-Path $__cwd) { Set-Location $__cwd }',
        '        Write-Host "herdr-resume: claude --resume $__sid" -ForegroundColor DarkGray',
        '        claude --resume $__sid',
        '    }',
        '    Remove-Variable __hr, __sid, __cwd -ErrorAction SilentlyContinue',
        '}',
        $end) -join "`r`n"
}

function Remove-ProfileBlock([string]$text) {
    $marked = '(?s)[ \t]*' + [regex]::Escape($begin) + '.*?' + [regex]::Escape($end) + '(\r?\n)?'
    if ($text -match [regex]::Escape($begin)) { return [regex]::Replace($text, $marked, '') }
    # Older install without markers: comment lines plus the if-block that calls "... herdr-resume.ps1" restore.
    $legacy = '(?s)(#[^\r\n]*herdr-resume[^\r\n]*\r?\n(#[^\r\n]*\r?\n)*)?if \(\$env:HC_TERMINAL_ID\) \{[^\r\n]*\r?\n\s*\$__hr = [^\r\n]*herdr-resume\.ps1" restore.*?Remove-Variable __hr[^\r\n]*\r?\n\}(\r?\n)?'
    [regex]::Replace($text, $legacy, '')
}

function Read-Profile { if (Test-Path $ProfilePath) { [IO.File]::ReadAllText($ProfilePath) } else { '' } }

function Set-ProfileBlock {
    $text = Remove-ProfileBlock (Read-Profile)
    if ($text -and -not $text.EndsWith("`n")) { $text += "`r`n" }
    Backup $ProfilePath
    Write-Utf8 $ProfilePath ($text + (Get-ProfileBlock) + "`r`n")
    [void]$changes.Add("profile: block written to $ProfilePath")
}

function Clear-ProfileBlock {
    if (-not (Test-Path $ProfilePath)) { return }
    $old = Read-Profile
    $new = Remove-ProfileBlock $old
    if ($new -eq $old) { return }
    Backup $ProfilePath
    Write-Utf8 $ProfilePath $new
    [void]$changes.Add("profile: block removed from $ProfilePath")
}

function Test-Prerequisites {
    foreach ($tool in 'hc', 'claude') {
        if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { Write-Warning "'$tool' is not on PATH. herdr-resume needs it at run time." }
    }
    $policy = Get-ExecutionPolicy -List | Where-Object { $_.Scope -ne 'Process' -and $_.ExecutionPolicy -ne 'Undefined' } | Select-Object -First 1
    $effective = if ($policy) { "$($policy.ExecutionPolicy)" } else { 'Restricted' }
    if ($effective -in 'Restricted', 'AllSigned') {
        Write-Warning "Execution policy is $effective, so PowerShell will not load your profile. Fix: Set-ExecutionPolicy -Scope CurrentUser RemoteSigned"
    }
}

if ($Uninstall) {
    Remove-Hooks
    Clear-ProfileBlock
    if (Test-Path $installDir) { Remove-Item $installDir -Recurse -Force; [void]$changes.Add("removed: $installDir") }
    $state = Join-Path $env:LOCALAPPDATA 'herdr-resume'
    if ($Purge -and (Test-Path $state)) { Remove-Item $state -Recurse -Force; [void]$changes.Add("removed: $state") }
    elseif (Test-Path $state) { [void]$changes.Add("kept: $state (use -Purge to delete)") }
} else {
    Test-Prerequisites
    New-Item -ItemType Directory -Force $installDir | Out-Null
    Copy-Item (Join-Path $PSScriptRoot 'herdr-resume.ps1') $scriptPath -Force
    [void]$changes.Add("script: $scriptPath")
    Add-Hooks
    Set-ProfileBlock
}

Write-Host ''
$changes | ForEach-Object { Write-Host "  $_" }
