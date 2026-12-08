# AI @ UNC ChatGPT Installer for Mac

Native SwiftUI installer for **Apple Silicon Macs (macOS 14+)** that configures ChatGPT Desktop and Codex CLI for UNC's managed Azure OpenAI endpoint.

> **Prerequisite:** Have your UNC Azure OpenAI API key ready before starting.

---

## Quick Start

1. Download `AI-UNC-ChatGPT-Installer-AppleSilicon.zip` from **Releases** and unzip it.
2. Open `AI @ UNC ChatGPT Installer.app`.
3. Paste your UNC Azure OpenAI API key and keep the recommended model (`gpt-6.1-sol`, `medium` reasoning) unless you need another approved model.
4. Click **Run Recommended Setup**.
   - The app saves your key, backs up any existing `config.toml`, writes the UNC config, and tests the live UNC endpoint before marking setup complete.
5. On the **Finish** screen, install or open **ChatGPT Desktop** (recommended) or **Codex CLI** (optional).
6. Click **Finish**. By default, the app asks whether you want to save a setup receipt, opens ChatGPT Desktop (without creating an empty project entry), and moves the installer `.app` to Trash if macOS allows it.

> **Expected macOS notification:** On first setup, macOS may show a one-time *"Background Items Added"* notification. This is normal—it is the per-user login item (`edu.unc.codex.env`) that loads `UNC_AZURE_API_KEY` from your Keychain when you sign in.

---

## Replacing an API Key

1. Open `AI @ UNC ChatGPT Installer.app` (it opens to the **Dashboard** once configured).
2. Click **Reconfigure API Key** (or **Run Recommended Setup** in the header) and paste the new key.
3. Finish the guided check.
4. **Quit (`Cmd-Q`) and reopen ChatGPT Desktop** so it picks up the updated environment variable—no logout or reboot is required.
   - For Terminal sessions using Codex CLI, either open Codex CLI from the installer's **Open Codex CLI** button (which reads Keychain directly) or quit (`Cmd-Q`) and reopen Terminal.

---

## Reset & Uninstall Options (Dashboard)

All maintenance tools live under **Maintenance and Removal** on the Dashboard and never delete project parent folders or user files:

- **Reload LaunchAgent:** Refreshes the helper script and reloads `UNC_AZURE_API_KEY` from Keychain into the live GUI environment.
- **Rewrite Codex Config:** Backs up the current `config.toml` and rewrites the recommended UNC configuration.
- **Uninstall Desktop / Uninstall CLI:** Removes `ChatGPT.app` / `Codex.app` (only from `/Applications` or `~/Applications`) or standalone `~/.local/bin/codex`.
- **Reset and Restore:** Backs up the current config, restores a backup you choose, deletes the Keychain item, unloads/removes the LaunchAgent and helper script, and clears the GUI environment variable.
- **Uninstall UNC Setup:** Removes the Keychain key, LaunchAgent files, `<Codex home>/unc/` support files, restores (or archives) `config.toml`, and removes detected Desktop/CLI installs from safe known locations.

---

## Troubleshooting

- **Endpoint test fails with 401/403:** Click **Reconfigure API Key** and verify you pasted the full UNC Azure OpenAI key.
- **Endpoint test fails with 404:** Confirm the selected model deployment is active on UNC's Responses API endpoint.
- **ChatGPT Desktop still uses an old key:** Press **`Cmd-Q`** to fully quit ChatGPT Desktop and reopen it. You can also run **Run Diagnostics** on the Dashboard—it checks whether `launchctl getenv UNC_AZURE_API_KEY` matches Keychain.
- **Keychain owner error across different builds:** If switching between an ad-hoc development build and a Developer ID build fails to update Keychain, open **Keychain Access**, delete the `UNC_AZURE_API_KEY` entry in your `login` keychain, and re-run setup.
- **Codex CLI install fails:** Expand **Install Details** to inspect command output, or install Codex manually from `https://openai.com/codex/`.
- **Need support:** Use **Copy Report** or **Send Support Report** in the Diagnostics panel. Reports omit your API key.

---

## Technical & Security Details

### Security Model
- **Runs without administrator privileges** and does not require a system daemon; all changes are scoped to the current macOS user.
- **API key storage (default):** Stored in the user's `login` Keychain (`kSecClassGenericPassword`, service `UNC_AZURE_API_KEY`, account `NSUserName()`) with an ACL trusting the installer and `/usr/bin/security`. The key is **not** written to `config.toml`, logs, setup receipts, or diagnostic reports.
- **Plaintext fallback (advanced):** Optionally writes `experimental_bearer_token = "<USER_KEY>"` directly to `config.toml` with `0600` permissions (atomic write). Intended only for support cases where Keychain/LaunchAgent cannot be used.
- **Why not App Sandbox:** Setup writes to `~/.codex` (or `CODEX_HOME`), `~/Library/LaunchAgents`, and `launchd`'s user GUI environment, which App Sandbox disallows without a privileged helper architecture.

### LaunchAgent & Live Environment Updates
- **Plist:** `~/Library/LaunchAgents/edu.unc.codex.env.plist` (`0644`, label `edu.unc.codex.env`, `RunAtLoad = true`)
- **Helper script:** `<Codex home>/unc/load_unc_codex_env.sh` (`0700`)
- On login or reload, the helper script reads `UNC_AZURE_API_KEY` from Keychain via `/usr/bin/security find-generic-password` and runs:
  ```sh
  /bin/launchctl setenv UNC_AZURE_API_KEY "$KEY"
  ```
- During setup or key replacement, the installer updates `launchd` immediately via `launchctl setenv`, syncs its own process environment, kickstarts (`launchctl kickstart -k`) or cleanly reloads the LaunchAgent, and verifies `launchctl getenv UNC_AZURE_API_KEY` matches the new key.

### Files Written & External Endpoints
- **Codex home:** `$CODEX_HOME` if visible to the app, otherwise `~/.codex`
- **Config & backups:** `<Codex home>/config.toml` and `<Codex home>/config.toml.backup.<yyyyMMdd_HHmmss>.<uuid>`
- **Filtered model catalog:** `<Codex home>/unc/model-catalog.json` (generated from `codex debug models`, restricted to approved UNC deployments; automatically populated after Desktop/CLI install if Codex wasn't present yet)
- **LaunchAgent logs:** `<Codex home>/unc/launchagent.out.log` and `launchagent.err.log` (never log the key)
- **Project parent preference:** Stored in `UserDefaults` (`~/Documents/Codex` if it already exists, otherwise `~/Documents/ChatGPT`; empty legacy `~/Documents/Codex/ChatGPT` is cleaned up if unused). Not passed to ChatGPT Desktop on launch.
- **Network endpoints contacted:**
  - UNC Responses API test: `https://azureaiapi.cloud.unc.edu/openai/v1/responses`
  - Optional ChatGPT Desktop DMG (Apple Silicon): `https://persistent.oaistatic.com/codex-app-prod/ChatGPT.dmg` (fallback page: `https://chatgpt.com/download/`)
  - Optional Codex CLI installer: `https://chatgpt.com/codex/install.sh` (run non-interactively with `CODEX_NON_INTERACTIVE=1 CI=1`)

---

## Build & Distribution

1. Open `Mac/AI-UNC-ChatGPT-Installer/AI-UNC-ChatGPT-Installer.xcodeproj` in Xcode (Swift 6.0, macOS 14.0+ deployment target).
2. Select the `AI @ UNC ChatGPT Installer` scheme and build (`Release`, `arm64`).
   - Frameworks used: `SwiftUI`, `AppKit`, `Foundation`, `Security` (no external dependencies).
3. **Code signing & notarization:**
   - Local builds use ad-hoc signing (`CODE_SIGN_IDENTITY = "-"`), which runs locally without warnings but triggers macOS Gatekeeper popups when downloaded on other Macs.
   - For distribution to other users without Gatekeeper warnings, sign the `.app` with a **Developer ID Application** certificate (`--options runtime --timestamp`), notarize via `xcrun notarytool`, staple the ticket via `xcrun stapler`, and package as `AI-UNC-ChatGPT-Installer-AppleSilicon.zip` (or a DMG/MDM package).
