# AI @ UNC ChatGPT Installer

Cross-platform installers (macOS, Windows 11, and Linux/HPC) that configure **ChatGPT Desktop** and **Codex CLI** to use UNC's managed Azure OpenAI endpoint (`https://azureaiapi.cloud.unc.edu/openai/v1`).

> **Prerequisite:** You need a valid UNC Azure OpenAI API key issued through UNC's authorization process before running setup. The installer does not grant API access by itself.

---

## Quick Start

### macOS (Apple Silicon, macOS 14+)
1. Download `AI-UNC-ChatGPT-Installer-AppleSilicon.zip` from **Releases** and unzip it.
2. Open `AI @ UNC ChatGPT Installer.app`.
3. Paste your UNC Azure OpenAI API key and click **Run Recommended Setup**.
4. Once the connection test succeeds, install or open ChatGPT Desktop (or Codex CLI) from the final screen.

### Windows 11
1. Download `AI-UNC-ChatGPT-Installer-Windows.exe` from **Releases** and double-click it (single self-contained `.exe`; no extraction or separate .NET install needed).
2. Paste your UNC Azure OpenAI API key and click **Run Recommended Setup**.

### Linux / HPC (Terminal Only)
1. Download `AI-UNC-ChatGPT-Installer-Linux-HPC.zip` from **Releases** and unzip it on the cluster.
2. Run:
   ```bash
   chmod +x setup-codex-unc-cli.sh
   ./setup-codex-unc-cli.sh
   ```
3. Enter your UNC API key, pick a model (or press Enter for the recommended default), optionally install Codex CLI, and let the script write and verify your Codex configuration.

---

## Replacing an API Key Later

- **macOS:** Reopen the installer, click **Reconfigure API Key** (or **Run Recommended Setup**), and paste the new key. The installer updates Keychain and the live GUI environment immediately—just **Quit (`Cmd-Q`) and reopen ChatGPT Desktop** (no logout or reboot needed).
- **Windows:** Reopen the installer, paste the new key, and run setup. Fully quit ChatGPT Desktop (including from the system tray if running in the background) and reopen it.
- **Linux/HPC:** Re-run `./setup-codex-unc-cli.sh` with the new key, then open a new Bash session or run `source ~/.bashrc`.

---

## Models & Defaults

- **Default model:** `gpt-6.1-sol` with `medium` reasoning effort.
- Only approved UNC text/code deployments are offered (image, embedding, and audio deployments are excluded).
- When Codex is installed, the installer writes a filtered model catalog (`<Codex home>/unc/model-catalog.json`) and sets `model_catalog_json` in `config.toml` so Codex only lists approved UNC models.
- Existing `config.toml` files are backed up with a timestamp before any changes are written, and setup is only marked complete after a live test call to UNC's Responses API succeeds.

---

## Technical & Security Summary

- **No administrator privileges required:** All three installers run strictly in user space and only modify the current user's Codex settings and credentials.
- **Credentials stay out of `config.toml` by default:** Codex reads the key via `env_key = "UNC_AZURE_API_KEY"`:
  - **macOS:** Stored in macOS login Keychain (`UNC_AZURE_API_KEY`) and exported to the user GUI session via `launchctl setenv` and a per-user LaunchAgent (`~/Library/LaunchAgents/edu.unc.codex.env.plist`).
  - **Windows:** Stored as a per-user Windows environment variable (`UNC_AZURE_API_KEY`) and broadcast to the shell via `WM_SETTINGCHANGE`.
  - **Linux/HPC:** Stored in a single installer-marked block appended to `~/.bashrc` (preserving file permissions, symlinks, and all content outside the block).
  - Mac and Windows also include an opt-in plaintext fallback (`experimental_bearer_token` in a user-restricted `config.toml`) strictly for troubleshooting cases where environment-based auth cannot work.
- **No secrets in logs or reports:** API keys are never written to setup receipts, logs, or diagnostic reports.
- **Safe backups & clean removal:** Every installer backs up an existing `config.toml` before writing, and uninstall/reset restores or archives config files without deleting user project folders (`Documents/ChatGPT` or existing `Documents/Codex`).
- **Endpoint & config locations:**
  - Endpoint: `https://azureaiapi.cloud.unc.edu/openai/v1` (`wire_api = "responses"`)
  - Codex home: `$CODEX_HOME` if set, otherwise `~/.codex` (Mac/Linux) or `%USERPROFILE%\.codex` (Windows)
  - Support files (model catalog, receipts, helper scripts/logs): `<Codex home>/unc/`

See the platform READMEs below for complete file paths, signing/notarization details, and build commands.

---

## Repository Layout

```text
Mac/
  AI-UNC-ChatGPT-Installer/
    README.md
    AI-UNC-ChatGPT-Installer.xcodeproj
    AI-UNC-ChatGPT-Installer/
Windows/
  AI-UNC-ChatGPT-Installer/
    README.md
    Native/
      AIUNCChatGPTInstaller.csproj
      MainForm.cs
      Services/
Linux/
  AI-UNC-ChatGPT-Installer/
    README.md
    setup-codex-unc-cli.sh
```

Do not commit local builds, `DerivedData/`, `bin/`, `obj/`, `.exe`, or `.zip` packages to the repository. Publish packaged releases via GitHub Releases or an internal UNC channel:
- `AI-UNC-ChatGPT-Installer-AppleSilicon.zip` (Developer ID signed & Apple notarized)
- `AI-UNC-ChatGPT-Installer-Windows.exe` (Authenticode signed for production distribution)
- `AI-UNC-ChatGPT-Installer-Linux-HPC.zip`

## Platform Guides

- [macOS Installer Guide](Mac/AI-UNC-ChatGPT-Installer/README.md)
- [Windows 11 Installer Guide](Windows/AI-UNC-ChatGPT-Installer/README.md)
- [Linux / HPC Installer Guide](Linux/AI-UNC-ChatGPT-Installer/README.md)
