# Runs install.ps1 against temp dirs and checks the result. Exit code 1 on any failure.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$install = Join-Path $root 'install.ps1'
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("herdr-resume-test-" + [guid]::NewGuid().ToString('N'))
$failed = 0

function Check([string]$name, [bool]$ok) {
    if ($ok) { Write-Host "PASS  $name" } else { Write-Host "FAIL  $name"; $script:failed++ }
}
function Install([string]$dir, [string]$prof, [switch]$Uninstall) {
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $install, '-ClaudeDir', $dir, '-ProfilePath', $prof)
    if ($Uninstall) { $a += '-Uninstall' }
    & powershell.exe @a *> $null
    if ($LASTEXITCODE) { throw "install exited $LASTEXITCODE" }
}
function Count([string]$text, [string]$needle) { ([regex]::Matches($text, [regex]::Escape($needle))).Count }
function Own-Hooks($settings) {
    @($settings.hooks.PSObject.Properties | ForEach-Object { $_.Value } | ForEach-Object { $_.hooks } |
        Where-Object { $_.command -like '*herdr-resume.ps1*' }).Count
}
function Other-Json($settings) {
    # Settings without the hooks we own, as canonical JSON text.
    $copy = ConvertFrom-Json (ConvertTo-Json -InputObject $settings -Depth 100)
    if ($copy.hooks) { $copy.hooks.PSObject.Properties.Remove('SessionStart'); $copy.hooks.PSObject.Properties.Remove('UserPromptSubmit'); $copy.hooks.PSObject.Properties.Remove('SessionEnd') }
    ConvertTo-Json -InputObject $copy -Depth 100
}

try {
    # 1. fresh install
    $c1 = Join-Path $tmp 'c1'; $p1 = Join-Path $tmp 'p1.ps1'
    Install $c1 $p1
    $s = Get-Content (Join-Path $c1 'settings.json') -Raw | ConvertFrom-Json
    $prof = Get-Content $p1 -Raw
    Check 'fresh: script copied' (Test-Path (Join-Path $c1 'herdr-resume\herdr-resume.ps1'))
    Check 'fresh: 3 hooks' ((Own-Hooks $s) -eq 3)
    Check 'fresh: SessionEnd uses end' ($s.hooks.SessionEnd[0].hooks[0].command -like '* end')
    Check 'fresh: forward slashes' ($s.hooks.SessionStart[0].hooks[0].command -like '*/herdr-resume/herdr-resume.ps1"*')
    Check 'fresh: timeout 10' ($s.hooks.SessionStart[0].hooks[0].timeout -eq 10)
    Check 'fresh: one profile block' ((Count $prof '# >>> herdr-resume >>>') -eq 1)
    Check 'fresh: no BOM' ([IO.File]::ReadAllBytes((Join-Path $c1 'settings.json'))[0] -eq [byte][char]'{')

    # 2. idempotent
    Install $c1 $p1
    $s = Get-Content (Join-Path $c1 'settings.json') -Raw | ConvertFrom-Json
    Check 'again: still 3 hooks' ((Own-Hooks $s) -eq 3)
    Check 'again: still one block' ((Count (Get-Content $p1 -Raw) '# >>> herdr-resume >>>') -eq 1)

    # 3. unrelated settings survive
    $c2 = Join-Path $tmp 'c2'; $p2 = Join-Path $tmp 'p2.ps1'
    New-Item -ItemType Directory $c2 | Out-Null
    $orig = @'
{
  "model": "x",
  "note": "it's <ok> & fine",
  "permissions": { "allow": ["Bash(ls)"] },
  "hooks": {
    "SessionStart": [ { "matcher": "startup", "hooks": [ { "type": "command", "command": "echo hi" } ] } ],
    "Stop": [ { "hooks": [ { "type": "command", "command": "echo stop" } ] } ]
  }
}
'@
    [IO.File]::WriteAllText((Join-Path $c2 'settings.json'), $orig)
    Set-Content $p2 "Write-Host 'mine'"
    $before = Other-Json (ConvertFrom-Json $orig)
    Install $c2 $p2
    $raw = Get-Content (Join-Path $c2 'settings.json') -Raw
    $s = $raw | ConvertFrom-Json
    Check 'merge: 3 own hooks' ((Own-Hooks $s) -eq 3)
    Check 'merge: other keys equal' ((Other-Json $s) -eq $before)
    Check 'merge: apostrophe literal' ($raw.Contains("it's <ok> & fine"))
    Check 'merge: single-element array kept' ($raw -match '"allow":\s*\[')
    Check 'merge: existing SessionStart hook kept' ($s.hooks.SessionStart.Count -eq 2 -and $s.hooks.SessionStart[0].hooks[0].command -eq 'echo hi')
    Check 'merge: backup made' (@(Get-ChildItem $c2 -Filter 'settings.json.bak-*').Count -ge 1)
    Check 'merge: profile content kept' ((Get-Content $p2 -Raw) -like "*Write-Host 'mine'*")

    # 4. uninstall removes only ours
    Install $c2 $p2 -Uninstall
    $s = Get-Content (Join-Path $c2 'settings.json') -Raw | ConvertFrom-Json
    Check 'uninstall: no own hooks' ((Own-Hooks $s) -eq 0)
    Check 'uninstall: other hooks kept' ($s.hooks.SessionStart.Count -eq 1 -and $s.hooks.Stop.Count -eq 1)
    Check 'uninstall: other keys equal' ((Other-Json $s) -eq $before)
    Check 'uninstall: profile block gone, rest kept' ((Get-Content $p2 -Raw) -notlike '*herdr-resume*' -and (Get-Content $p2 -Raw) -like "*Write-Host 'mine'*")
    Check 'uninstall: script dir removed' (-not (Test-Path (Join-Path $c2 'herdr-resume')))

    # 5. legacy unmarked block is replaced
    $p3 = Join-Path $tmp 'p3.ps1'
    $legacy = @'
# herdr-resume: old
# Resume the Claude Code session each one had.
if ($env:HC_TERMINAL_ID) {
    $__hr = & "$HOME\.claude\herdr-resume\herdr-resume.ps1" restore
    if ($__hr) {
        claude --resume $__sid
    }
    Remove-Variable __hr, __sid, __cwd -ErrorAction SilentlyContinue
}
'@
    Set-Content $p3 $legacy
    Install (Join-Path $tmp 'c3') $p3
    $t = Get-Content $p3 -Raw
    Check 'legacy: one block, no leftover' ((Count $t 'restore') -eq 1 -and (Count $t '# >>> herdr-resume >>>') -eq 1 -and (Count $t 'if ($env:HC_TERMINAL_ID)') -eq 1)
}
catch { Write-Host "ERROR $_"; $failed++ }
finally { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }

if ($failed) { Write-Host "$failed failure(s)"; exit 1 }
Write-Host 'all passed'
