# AI @ UNC ChatGPT Installer for Windows 11

Native Windows GUI installer (C# / WinForms) that configures ChatGPT Desktop and Codex CLI for UNC's managed Azure OpenAI endpoint. Ships as a single self-contained `.exe`—no extraction step, console window, or separate .NET installation required.

> **Prerequisite:** Have your UNC Azure OpenAI API key ready before starting.

---

## Quick Start 

1. Download `AI-UNC-ChatGPT-Installer-Windows.exe` from **Releases** and double-click it.
2. Paste your UNC Azure OpenAI API key.
3. Keep the recommended model (`gpt-6.1-sol`, `medium` reasoning) unless you need another approved model.
4. Click **Run Recommended Setup**.
   - The app backs up any existing `config.toml`, writes the UNC config, tests the UNC endpoint, and installs or launches ChatGPT Desktop / Codex CLI as needed.

---

## Replacing an API Key

1. Reopen `AI-UNC-ChatGPT-Installer-Windows.exe`, paste your new API key, and click **Run Recommended Setup** (or **Write Config** on the **Advanced Tools** tab).
2. The installer updates `UNC_AZURE_API_KEY` and broadcasts `WM_SETTINGCHANGE` immediately—**fully quit ChatGPT Desktop** (check the system tray if minimized there) and reopen it so it picks up the new key without logging out or rebooting.

---

## Advanced Tools & Removal

The **Advanced Tools** tab includes recovery and troubleshooting actions (project parent folders and user files are never deleted):

- **Detect / Install Apps / Write Config / Test Connection:** Run individual setup steps on demand.
- **Support Report:** Writes `AI-UNC-ChatGPT-Installer-Support-Report.txt` to your Desktop (API key is never included).
- **Reset Config:** Clears `UNC_AZURE_API_KEY` and restores the most recent `config.toml` backup (or archives the active config if no backup exists).
- **Uninstall Desktop / Uninstall CLI:** Removes the `OpenAI.Codex` Store package (via `winget` or **Installed Apps**) or standalone user-local Codex CLI.
- **Uninstall UNC Setup:** Removes `UNC_AZURE_API_KEY`, installer support files, restores or archives `config.toml`, and removes detected Desktop/CLI installs from safe known locations.

---

## Technical & Security Details

### Security Model
- **Standard user only:** Runs as the current Windows user and does not request UAC elevation or administrator access.
- **No services or background agents:** Automates user-level setup steps only; installs no Windows service, scheduled task, or alternate access path.
- **Credential storage (default):** Stores `UNC_AZURE_API_KEY` as a current-user environment variable (`EnvironmentVariableTarget.User`), updates the installer's process environment, and broadcasts `WM_SETTINGCHANGE` (`"Environment"`) via `SendMessageTimeout`. The key is not written to `config.toml`, logs, receipts, or support reports.
- **Plaintext fallback (advanced):** Optionally writes `experimental_bearer_token` directly into `config.toml` and restricts NTFS ACLs on that file exclusively to the current user (`FileSecurity` with inheritance disabled).
- **Verified app downloads:**
  - Downloads OpenAI's official Microsoft web installer first and validates its **Authenticode signature and Microsoft signer** (`AuthenticodeVerifier`) before executing it.
  - Falls back to `winget` with exact Microsoft Store product ID `9PLM9XGG6VKS`.
  - Runs OpenAI's official Codex PowerShell installer (`https://chatgpt.com/codex/install.ps1`) as a hidden non-interactive subprocess (`CODEX_NON_INTERACTIVE=1`, `CI=1`) only when the standalone CLI is missing.
  - Detects only the `OpenAI.Codex` Store package, not ChatGPT Classic or unrelated Start menu entries.
- **Code signing:** Internal production builds should be Authenticode-signed with UNC's Windows code-signing certificate; unsigned test builds may trigger a Microsoft Defender SmartScreen warning.

### Files Written & Settings
- **Codex home:** `%CODEX_HOME%` if set, otherwise `%USERPROFILE%\.codex`
- **Config & backups:** `<Codex home>\config.toml` and timestamped `config.toml.backup.*`
- **Filtered model catalog:** `<Codex home>\unc\model-catalog.json` (generated from `codex debug models` when Codex CLI is available, refreshed after CLI install)
- **Logs & receipts:** `<Codex home>\unc\windows-installer.log`, `setup-receipt.txt`, `workspace-path.txt`
- **Default project parent:** `Documents\Codex` if it already exists, otherwise `Documents\ChatGPT` (not passed to ChatGPT Desktop on launch, avoiding automatic empty sidebar projects)
- **Endpoint tested:** `https://azureaiapi.cloud.unc.edu/openai/v1/responses`

---

## Build & Verification

Source lives in `Native/`. Build the self-contained x64 single-file executable with:

```powershell
dotnet publish .\Native\AIUNCChatGPTInstaller.csproj -c Release -r win-x64 --self-contained true -p:PublishSingleFile=true
```

Output path:

```text
Native\bin\Release\net10.0-windows10.0.17763.0\win-x64\publish\AI-UNC-ChatGPT-Installer.exe
```

The x64 build runs on Windows 11 x64 and under emulation on Windows 11 ARM64 (use `-r win-arm64` for a native ARM64 build).

To run the built-in DPI layout audit across simulated 100%–200% text scaling (exits `0` only if every control fits cleanly):

```powershell
.\AI-UNC-ChatGPT-Installer.exe --layout-audit-report="$PWD\windows-layout-audit.txt"
```
