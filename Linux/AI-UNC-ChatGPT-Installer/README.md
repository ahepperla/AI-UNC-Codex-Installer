# AI @ UNC ChatGPT Installer for Linux / HPC

Plain Bash setup script for terminal-only Linux environments such as HPC clusters. Configures **Codex CLI** for UNC's managed Azure OpenAI endpoint (ChatGPT Desktop is not part of the Linux/HPC workflow).

> **Prerequisite:** Have your UNC Azure OpenAI API key ready before starting.

---

## Quick Start

1. Download `AI-UNC-ChatGPT-Installer-Linux-HPC.zip` from **Releases** and unzip it on the cluster.
2. Run:
   ```bash
   chmod +x setup-codex-unc-cli.sh
   ./setup-codex-unc-cli.sh
   ```
3. Follow the prompts:
   - Enter your UNC Azure OpenAI API key.
   - Choose an approved model (press **Enter** for the recommended default `gpt-6.1-sol` with `medium` reasoning).
   - Optionally install Codex CLI before the config is written (so the filtered UNC model catalog can be generated on the first run).
   - The script writes your config, tests the UNC Responses API, and offers to launch `codex`.

The active setup process receives the key immediately. To update any already-open Bash shell, run:

```bash
source ~/.bashrc
```

*(If your cluster blocks internet downloads on login nodes, skip the CLI install step, install Codex via your cluster's supported software mechanism, and re-run `./setup-codex-unc-cli.sh` so it can generate the filtered model catalog.)*

---

## Replacing an API Key or Uninstalling

- **Replace key or change model:** Re-run `./setup-codex-unc-cli.sh`, then run `source ~/.bashrc` in open shells.
- **Uninstall:** Run `./setup-codex-unc-cli.sh --uninstall` (or choose option `2) Uninstall UNC ChatGPT/Codex setup` from the menu).
  - Removes the marked API key block from `~/.bashrc`, restores the newest `config.toml` backup (if present), removes `<Codex home>/unc/` support files, and optionally removes standalone `~/.local/bin/codex`. Workspace folders and user files are never deleted.

---

## Technical & Security Details

### Safe `~/.bashrc` Handling
- **In-place marked block only:** On first run, appends one clearly marked `export UNC_AZURE_API_KEY=...` block to `~/.bashrc` without replacing the file.
- **Preserves file integrity:** Updates and uninstall preserve the existing file's inode, permissions, symlink target (symlink-backed dotfiles remain symlinks), and all content outside the marked block.
- **Refuses ambiguous edits:** Aborts rather than corrupting `~/.bashrc` if it detects an incomplete or duplicated marker block.
- **Private creation:** Only creates `~/.bashrc` (with private permissions) if it does not already exist; exports the key directly to the current process instead of sourcing the user's full HPC shell init files.
- *(Note: The script updates `~/.bashrc` only; if your login shell is `zsh` or another shell, it notifies you.)*

### Files Written & External Endpoints
- **Codex home:** `$CODEX_HOME` if set, otherwise `~/.codex`
- **Config & backups:** `<Codex home>/config.toml` (with `env_key = "UNC_AZURE_API_KEY"`) and timestamped `config.toml.backup.*`
- **Filtered model catalog:** `<Codex home>/unc/model-catalog.json` (generated via `codex debug models` + `python3` when both are available, limiting the model list to approved UNC text/code deployments)
- **Endpoint tested:** `https://azureaiapi.cloud.unc.edu/openai/v1/responses` (setup is only reported verified when the selected model returns the expected confirmation)
- **Optional CLI install:** Downloads and runs OpenAI's standalone installer non-interactively (`CODEX_NON_INTERACTIVE=1 CI=1`) so Codex does not launch mid-setup. Uninstall only removes `~/.local/bin/codex` and will not touch package-manager installs.
