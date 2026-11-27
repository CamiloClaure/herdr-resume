# herdr-resume

After a reboot, Herdr terminals come back and each one resumes the Claude Code session it had.

## How it works

1. Herdr's keep recovery recreates your kept terminals as fresh PowerShell shells after a reboot. It does not know about Claude.
2. Claude Code hooks record which session runs in which terminal. `SessionStart` and `UserPromptSubmit` write the terminal id, session id, working directory and terminal creation time to `%LOCALAPPDATA%\herdr-resume\sessions.json`. `SessionEnd` marks the entry closed when you quit on purpose.
3. Your PowerShell profile asks the script to `restore`. It prints `session_id|cwd` only if all three guards pass:
   - the state file has an open entry for this terminal;
   - the shell's parent process is `herdr-core` (not a shell you started by hand);
   - the terminal's `created_ms` from `hc get <terminal> --json` equals the saved value (not a new terminal that reused the id).

   Then the profile runs `Set-Location` and `claude --resume <session_id>`.

## Requirements

- Windows
- Windows PowerShell 5.1 profile (`powershell.exe`)
- Herdr with `hc` (herdr-core) on PATH
- Claude Code (`claude` on PATH)

## Install

```powershell
git clone https://github.com/CamiloClaure/herdr-resume
cd herdr-resume
powershell -ExecutionPolicy Bypass -File install.ps1
```

The installer copies the script to `~\.claude\herdr-resume\`, adds three hooks to `~\.claude\settings.json`, and adds a marked block to your PowerShell profile. It backs up both files first (`*.bak-<timestamp>`). Running it again changes nothing. Options: `-ClaudeDir`, `-ProfilePath`.

## Verify

1. Open a Herdr terminal, start `claude`, send a prompt.
2. Look at the state file:
   ```powershell
   Get-Content $env:LOCALAPPDATA\herdr-resume\sessions.json
   ```
   Your terminal id should be there with `"open": true`.
3. Reboot and open Herdr. The terminal should print `herdr-resume: claude --resume <id>` and start Claude.

## What is and is not resumed

- Resumed: sessions that were running when the PC went down.
- Not resumed: a session you ended with `/exit` or logout. That is deliberate.
- Not restored: the permission mode and any flags you started `claude` with. Only the session and its folder come back.
- Plain shells (no Claude) come back empty.
- Nothing runs until you open Herdr.

## Troubleshooting

- Errors are written to `%LOCALAPPDATA%\herdr-resume\error.log`. The hooks never fail Claude; they log and exit 0.
- Nothing happens at shell start: check the execution policy. PowerShell does not load a profile under `Restricted` or `AllSigned`. Fix: `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`.
- Cost: the hook starts PowerShell on every prompt, about 0.2 s. After the first prompt of a session it exits early when nothing changed.

## Uninstall

```powershell
powershell -ExecutionPolicy Bypass -File install.ps1 -Uninstall
```

Removes the three hooks (other hooks stay), the profile block, and `~\.claude\herdr-resume\`. The state file stays unless you add `-Purge`.

## Files

| File | Purpose |
|---|---|
| `herdr-resume.ps1` | The script: modes `record`, `end`, `restore` |
| `install.ps1` | Installs or removes script, hooks and profile block |
| `test/test-install.ps1` | Tests the installer against temp directories |
| `LICENSE` | MIT |

## License

MIT, see `LICENSE`.
