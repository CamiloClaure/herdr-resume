# Keeps a map of Herdr terminal -> Claude Code session so sessions come back after a reboot.
#   record  : Claude hook (SessionStart / UserPromptSubmit). Stdin = hook JSON.
#   end     : Claude hook (SessionEnd). Marks the session closed on a deliberate exit.
#   restore : PowerShell profile. In a shell herdr-core recovered, resumes that terminal's session.
param([Parameter(Mandatory)][ValidateSet('record', 'end', 'restore')][string]$Mode)

$ErrorActionPreference = 'Stop'
$dir = Join-Path $env:LOCALAPPDATA 'herdr-resume'
$file = Join-Path $dir 'sessions.json'
$id = $env:HC_TERMINAL_ID
if (-not $id) { exit 0 }

function Read-Map {
    if (Test-Path $file) { try { return (Get-Content $file -Raw | ConvertFrom-Json) } catch {} }
    [pscustomobject]@{}
}

function Update-Map([scriptblock]$change) {
    # Several Claude sessions can fire hooks at once; serialize writes.
    $mutex = New-Object System.Threading.Mutex($false, 'Local\herdr-resume')
    [void]$mutex.WaitOne(5000)
    try {
        New-Item -ItemType Directory -Force $dir | Out-Null
        $map = Read-Map
        & $change $map
        $tmp = "$file.tmp"
        $map | ConvertTo-Json -Depth 5 | Set-Content $tmp -Encoding utf8
        Move-Item $tmp $file -Force
    } finally { $mutex.ReleaseMutex() }
}

function Get-Terminal { hc get $id --json | ConvertFrom-Json }

try {
    switch ($Mode) {
        'record' {
            $hook = [Console]::In.ReadToEnd() | ConvertFrom-Json
            $old = (Read-Map).$id
            # Fast path: UserPromptSubmit fires every prompt; skip when nothing changed.
            if ($old -and $old.session_id -eq $hook.session_id -and $old.open) { exit 0 }
            $created = (Get-Terminal).created_ms
            Update-Map {
                param($m)
                $m | Add-Member -Force -NotePropertyName $id -NotePropertyValue ([pscustomobject]@{
                        session_id = $hook.session_id
                        cwd        = $hook.cwd
                        created_ms = $created
                        open       = $true
                        ts         = (Get-Date).ToString('o')
                    })
            }
        }
        'end' {
            $hook = [Console]::In.ReadToEnd() | ConvertFrom-Json
            # Only a deliberate quit closes it. Power-off kills Claude without this reason.
            if ($hook.reason -notin @('prompt_input_exit', 'logout')) { exit 0 }
            Update-Map {
                param($m)
                $e = $m.$id
                if ($e -and $e.session_id -eq $hook.session_id) { $e.open = $false }
            }
        }
        'restore' {
            $e = (Read-Map).$id
            if (-not $e -or -not $e.open) { exit 0 }
            # Only a shell started directly by herdr-core (launch or keep recovery).
            $parent = (Get-CimInstance Win32_Process -Filter "ProcessId=$PID").ParentProcessId
            if ((Get-Process -Id $parent -ErrorAction SilentlyContinue).Name -ne 'herdr-core') { exit 0 }
            # Same terminal record, not a new terminal that reused the address.
            if ((Get-Terminal).created_ms -ne $e.created_ms) { exit 0 }
            Write-Output "$($e.session_id)|$($e.cwd)"
        }
    }
} catch {
    Add-Content (Join-Path $dir 'error.log') "$(Get-Date -Format o) [$Mode $id] $_" -ErrorAction SilentlyContinue
    exit 0
}
