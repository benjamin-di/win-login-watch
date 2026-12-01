# win-login-watch

Lightweight, event-driven Windows 10/11 login & failed-attempt monitor written in **pure, auditable PowerShell** — no resident polling daemon, no opaque compiled binaries, and no Python/OpenCV bloat.

Unlike most Windows login monitors that only watch Security Event `4625`, **win-login-watch** also hooks **Windows Hello PIN failures (`HelloForBusiness/Operational` `7001`)** and **Biometric unlocks (`Biometrics/Operational` `1605`)**, deduplicates multi-event bursts with a named mutex, optionally captures a webcam snapshot via `ffmpeg`, and sends off-box alerts (Telegram or generic Webhook with optional base64 photo).

---

## Try It Immediately (Zero Install, No Admin)

Inspect your recent Windows Hello sign-ins and failed PIN attempts right now without installing anything:

```powershell
.\scripts\Show-Log.ps1 -Live
```

---

## Features

- **Covers Password, Windows Hello PIN, and Biometrics:**
  - `Security` `4625` — Failed password / NTLM / Kerberos / CloudAP sign-in
  - `Security` `4624` — Successful sign-in (XPath-filtered at Task Scheduler level to `LogonType` `2`, `7`, `10`, `11` — zero background/service noise)
  - `Security` `4801` / `4800` — Workstation unlock (and optional lock)
  - `Microsoft-Windows-HelloForBusiness/Operational` `7001` — Failed Windows Hello PIN / gesture (with `SoftwareLockoutCounter` and status decoding)
  - `Microsoft-Windows-HelloForBusiness/Operational` `5001` — Windows Hello sign-in
  - `Microsoft-Windows-Biometrics/Operational` `1605` — Biometric authorization (Face / Fingerprint)
- **Dual-Session Camera Capture:**
  - `SystemAudit` (`SYSTEM`, Session 0) writes the hardened audit log, sends alerts, and attempts Session 0 capture when no user session is active.
  - `UserCapture` (Session 1) triggers on `HelloForBusiness 7001` inside your active locked user session, where Windows 11 camera privacy policy is far more permissive than Session 0.
  - Automatically skips IR/virtual cameras (`*IR*`, `*Virtual*`, `*OBS*`) to avoid colliding with Windows Hello Face, and tags `black_frame` via pixel luminance check.
  - Optional **"snap on next unlock"** fallback if lock-screen capture is blocked.
- **Hardened Storage & Secrets:**
  - Logs and photos live in `C:\ProgramData\win-login-watch\` with NTFS ACLs locked to `SYSTEM` + `Administrators` (inheritance disabled).
  - Alert tokens are encrypted via Windows **DPAPI** (`LocalMachine` + entropy) on an admin-only `secrets.dpapi` file.
  - Automatic photo retention pruning by age (default 90 days) and disk cap (default 500 MB).
- **Pluggable Off-Box Alerts:**
  - **Telegram Bot** (`sendPhoto` with caption, or `sendMessage` if no photo).
  - **Generic Webhook** (`json` with optional `photoBase64` for custom email/relay backends, Discord/Slack, or `text` for `ntfy.sh`).

---

## Quickstart (Elevated PowerShell)

```powershell
# 1. Install audit policies, hardened ProgramData folder, pinned ffmpeg, and Scheduled Tasks
.\scripts\Install.ps1 -InstallFfmpeg

# 2. Test webcam capture in both User Session (Session 1) and SYSTEM (Session 0)
.\scripts\Test-Capture.ps1 -TestSystemSession

# 3. View recorded login & failed-attempt history
.\scripts\Show-Log.ps1
.\scripts\Show-Log.ps1 -FailedOnly
```

### Enable Off-Box Alerts (Optional)

```powershell
# SMTP email (STARTTLS 587 — embeds webcam photo inline inside the HTML card + JPEG attachment)
.\scripts\Set-Secrets.ps1 `
  -SmtpHost "smtp.gmail.com" `
  -SmtpPort 587 `
  -SmtpUsername "alerts@gmail.com" `
  -SmtpSecret "your-app-password" `
  -SmtpTo "you@example.com"

# Telegram bot (sends photo + caption)
.\scripts\Set-Secrets.ps1 -TelegramBotToken "123456:ABC..." -TelegramChatId "987654321"

# Generic webhook / ntfy / custom email relay
.\scripts\Set-Secrets.ps1 -WebhookUrl "https://ntfy.sh/my-secret-topic" -WebhookFormat text

# Stateless HTTP MCP email (e.g. outlook-mcp / outlook-fleet with HTML + inline JPEG attachment)
.\scripts\Set-Secrets.ps1 `
  -McpEmailUrl "https://your-outlook-mcp.example.com/mcp" `
  -McpEmailToken "your-bearer-token" `
  -McpEmailTo "you@example.com" `
  -McpEmailToolName "send_with_attachments" `
  -McpEmailHeaderName "X-Fleet-Person" `
  -McpEmailHeaderValue "ben"
```

To include the JPEG photo as `photoBase64` in JSON webhooks (e.g., for a custom email backend), set `"includePhotoBase64": true` under `alerts.webhook` in `C:\ProgramData\win-login-watch\config.json`.

### Uninstall

```powershell
.\scripts\Uninstall.ps1
# Or remove logs & photos too:
.\scripts\Uninstall.ps1 -PurgeData
```

---

## Honest Windows 11 Camera Caveats

1. **Hardware LED:** Modern laptop webcams hardwire the indicator LED to camera power — it will briefly light up when taking a photo.
2. **Lock-screen Session 0 vs. Session 1:** Windows 11 `FrameServer` often restricts `SYSTEM` (Session 0) camera access while locked. `win-login-watch` registers a Session 1 `UserCapture` task for locked-screen `7001` events and includes `Test-Capture.ps1 -TestSystemSession` so you can verify your exact hardware.
3. **Privacy Shutter / IR Contention:** Closed physical shutters produce `black_frame` entries; IR cameras are automatically ignored so Windows Hello Face isn't disrupted.

---

## Development & Tests

```powershell
# Run PSScriptAnalyzer + Pester 5 tests
Invoke-ScriptAnalyzer -Path . -Recurse -Severity Error,Warning -ExcludeRule PSAvoidUsingWriteHost
Invoke-Pester -Path ./tests -Output Detailed
```

## License

MIT
