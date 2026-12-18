# setup-scripts

Interactive WSL2 creation wizard and Linux developer-environment / host provisioning scripts (default WSL distro: `kali-linux`) with sensible defaults, optional version pinning, automatic per-user Python + `uv` virtualenvs, dynamic terminal tab naming, runtime version switching (`update`), selective missing-tool installation (`install`), hardened OpenSSH server, and optional native Docker Engine + Compose, Incus (LXC), KVM + `virt-manager`, and PlatformIO.

## Layout

```text
setup-scripts/
├── create-wsl.ps1             # Windows PowerShell wizard (creates & bootstraps the WSL)
├── scripts/
│   ├── provision.sh           # Linux provisioner (also runnable standalone inside any WSL)
│   ├── update.sh              # `update` (apt) & `update python|go|node` version switcher
│   ├── install-tools.sh       # `install` / `install-tools` wizard for missing tools & custom scripts
│   ├── verify.sh              # `verify-setup` inspector for installed tools/configs & interactive fixes
│   └── migrate-bash-to-zsh.sh # Migrate an existing Linux/Pi/WSL machine from bash to zsh + history
├── templates/
│   ├── zshrc                  # Portable zsh config with dynamic WSL tab title & plugins
│   ├── bashrc-snippet.sh      # Bash PATH, dynamic WSL tab title, and auto-venv hook
│   ├── auto-venv.sh           # Automatic ~/.venv + per-project .venv switcher (zsh & bash)
│   └── helpers.sh             # Shell functions (`update`, `install`, `install-tools`) & fnm init
└── tests/
    └── test_provision.sh      # Lint and functional checks for Linux scripts/templates
```

## Prerequisites (Windows)

- Windows 10/11 with WSL2 enabled.
- WSL **2.4.4+** is required for custom instance names (`--name`) and custom storage paths (`--location`). If your WSL is older, run `wsl --update` in an elevated PowerShell first.

## Quick Start (Windows PowerShell)

```powershell
# Interactive wizard (prompts with defaults)
.\create-wsl.ps1

# Preview without creating or modifying anything
.\create-wsl.ps1 -DryRun

# Example with flags (prompts only for password)
.\create-wsl.ps1 `
    -Name kali-work `
    -BaseDistro kali-linux `
    -Username dev `
    -StoragePath D:\WSL\kali-work `
    -MaxCpu 4 `
    -MaxMemory 8GB `
    -CreateSshKey `
    -WithDocker `
    -NonInteractive
```

### Running on a Linux Host, VM, MiniPC, or Existing WSL

You can run either the interactive selective installer (`scripts/install-tools.sh`) or the full provisioner (`scripts/provision.sh`) directly on any Debian, Ubuntu, or Kali Linux machine (`amd64` or `arm64`):

```bash
chmod +x scripts/install-tools.sh scripts/provision.sh

# Interactive wizard: shows only tools not yet installed (or unconfigured) on this machine
./scripts/install-tools.sh
./scripts/install-tools.sh --dry-run

# Verify installed tools & configurations (and prompt to fix any installed-but-unconfigured items like SSH)
./scripts/verify.sh
./scripts/verify.sh --check-only

# Or install specific tools directly (e.g. Docker + Incus + KVM + Zsh + SSH server + CA certs)
./scripts/install-tools.sh docker incus kvm zsh ssh-server ca-certs

# Full provisioner standalone (auto-skips /etc/wsl.conf when not in WSL)
./scripts/provision.sh --dry-run
./scripts/provision.sh --with-docker --with-incus --with-kvm --with-ssh-server --ssh-allow-users myuser --create-ssh-key --ssh-authorize-key --ca-cert /path/to/my-ca.crt
```

- **Root vs. non-root:** When run as `root`, commands execute directly without `sudo`. When run as a non-root user and `sudo` is not yet installed (e.g. minimal Debian), `provision.sh` installs and configures `sudo` via `su` first, then runs privileged steps with `sudo`. Per-user tools (including Python + `uv` + `~/.venv`) are configured for the user running the script (or `--user <name>`).
- Run `./scripts/provision.sh --help` for all toggles and version-pinning flags.

## What Gets Configured

### 1. WSL Identity, Resources & Storage
- **Base distro & name:** Defaults to `kali-linux`; supports any distro from `wsl --list --online` (including Debian and Ubuntu).
- **Username & password:** Created with `sudo` access; password is read via `SecureString` and piped over stdin to `chpasswd` (never echoed or written to disk).
- **Storage path:** Optional custom folder (`--location`); leave blank to use WSL's default storage.
- **CPU & Memory:** Optional max cores and RAM written safely to `%UserProfile%\.wslconfig` (backs up any existing file first).
  - *Note:* `.wslconfig` applies **globally to the shared WSL2 VM** across all WSL2 distros and takes effect after `wsl --shutdown`.

### 2. Shell, Old Debian Compatibility & Terminal Tab Name
- **Default shell:** Choose `zsh` (default) or `bash`.
- **Zsh compatibility:** Works on **zsh 5.1+** (Debian 9+ / Ubuntu 18.04+ / Kali). If `zsh-autosuggestions` or `zsh-syntax-highlighting` are not available via `apt` on an older Debian release, `provision.sh` automatically falls back to cloning them into `~/.zsh/plugins/`.
- **Automatic terminal tab title:** Both `zsh` and `bash` dynamically set the terminal tab/window title to `$WSL_DISTRO_NAME` via OSC 0 (Windows Terminal, VS Code terminal, xterm/alacritty/ghostty/wezterm/tmux).

### 3. Python + `uv` with Automatic Virtualenvs (No `source` Needed)
- Installs `uv` and Python (latest or pinned version), creates a seeded default virtualenv at `~/.venv`, and wires `templates/auto-venv.sh` into both `zsh` and `bash`.
- **Works immediately:** `python`, `python3`, `pip`, and `uv` are active on shell startup with zero manual `source` commands and no PEP 668 errors.
- **Per-project switching:** When you `cd` into (or run `uv venv` / `mkvenv` inside) a project directory containing `.venv`, your shell automatically switches to that project's `.venv` and shows `(<project-name>)` in your prompt. Leaving the project switches back to `~/.venv`.
- **Manual overrides respected:** If you explicitly activate a custom virtualenv, auto-venv leaves it alone until you `deactivate`.

### 4. Developer Tools & Optional Version Pinning
Installed by default (customizable in the wizard; all default to `latest`/`lts` with optional version pinning):
- **Google Chrome** (`google-chrome-stable` on `amd64`; falls back to `chromium` on `arm64`), with an interactive prompt / `--set-chrome-default` flag to set it as the default web browser (`xdg-settings` + `update-alternatives`)
- **Go** (`/usr/local/go-versions/go<ver>` linked at `/usr/local/go`, supports `amd64` and `arm64`)
- **Python + `uv`** (with auto-venv)
- **Node.js** (via `fnm`, defaults to current Active LTS — Node 26 — with easy switching to Maintenance LTS Node 24 or any version)
- **Terraform** (direct HashiCorp release with `SHA256SUMS` verification, `amd64` and `arm64`)
- **AWS CLI v2** (`x86_64` and `aarch64`)
- **Claude CLI**, **Kiro CLI**, **Antigravity CLI (`agy`)**, **Codex CLI**
- **VS Code (`code`)**: detects Windows VS Code interop first; installs the standalone Linux `code` CLI into `~/.local/bin/code` only if Windows interop is not found.

### 5. Optional Containers & Virtualization (Docker, Incus + Web UI, KVM + `virt-manager`)
All three are independent opt-in choices, keep their management interfaces **strictly local** (`127.0.0.1` / local Unix sockets only), and can coexist on the same Linux host or miniPC:
- **Docker Engine + Compose (`docker`):** Installs official Docker CE (`docker-ce`, `docker-ce-cli`, `containerd.io`, `docker-buildx-plugin`, `docker-compose-plugin`, mapping Kali to Debian automatically), keeps the daemon on the local Unix socket (`/var/run/docker.sock`), adds your user to `docker`, and enables `docker.service` (and `systemd=true` in `/etc/wsl.conf` when running inside WSL).
- **Incus + Web UI (`incus`):** Configures the official Zabbly repository (`stable` or `lts-6.0`, `amd64` & `arm64`), installs `incus` and `incus-ui-canonical`, adds your user to `incus-admin`, enables `incus.socket`, checks port availability, and binds the Incus Web UI strictly to localhost at **`https://127.0.0.1:1443`** (configurable via `--incus-ui-port`). Run `incus admin init` after re-login to create your storage pool and `incusbr0`, then generate a browser client certificate from the Web UI and trust it with `incus config trust add-certificate <file.crt>`.
- **KVM + libvirt + `virt-manager` (`kvm`):** Always installs `virt-manager` alongside QEMU/KVM (`qemu-kvm` + `ovmf` on `amd64`, `qemu-system-arm` + `qemu-efi-aarch64` on `arm64`), `libvirt-daemon-system`, `virtinst`, and `dnsmasq-base`. Keeps libvirt **local-only** (Unix socket `qemu:///system`, TCP/TLS sockets disabled), adds your user to `libvirt` and `kvm`, and starts + autostarts the `default` NAT network (`virbr0`) and the `default` VM storage pool at `/var/lib/libvirt/images`.
- **Automatic Docker + Incus/KVM coexistence:** When Docker is installed alongside Incus or KVM, `provision.sh` enables IPv4 forwarding (`/etc/sysctl.d/99-setup-scripts-forwarding.conf`) and installs a `docker.service` `ExecStartPost` drop-in (`/usr/local/sbin/setup-scripts-bridge-coexist.sh`) so Docker's `FORWARD DROP` policy allows `incusbr0` and `virbr0` traffic automatically across restarts and reboots.

### 6. Optional Hardened OpenSSH Server (`ssh-server`)
- Installs and enables `openssh-server` with `/etc/ssh/sshd_config.d/99-setup-scripts.conf` (validated via `sshd -t` before reload):
  - `PermitRootLogin no` (root SSH login is always disabled and rejected from `AllowUsers`)
  - `AllowUsers <selected-non-root-users>` (prompted interactively in `install-tools.sh` or passed via `--ssh-allow-users`)
  - Supports both password and SSH key login by default (`--ssh-password-auth`, or `--ssh-key-only` for key-only)
  - Optionally generates `~/.ssh/id_ed25519` in the allowed user's home directory and adds its public key to `~/.ssh/authorized_keys` (`--create-ssh-key --ssh-authorize-key`).

### 7. Optional Custom CA Certificates (`ca-certs`)
- Installs `ca-certificates` and `libnss3-tools` (for Chrome/Chromium NSS trust).
- Accepts one or more `.crt`/`.pem` files or directories (`--ca-cert <path>`, or prompted interactively in `install-tools.sh`), normalizes `.pem` → `.crt` into `/usr/local/share/ca-certificates/`, runs `update-ca-certificates`, imports them into `~/.pki/nssdb` via `certutil`, and restarts `docker.service` if active so Docker trusts self-hosted HTTPS registries.

### 8. Optional PlatformIO (`pio`)
- Installs `platformio` via `uv tool install platformio` (`pio`, `platformio`, `piodebuggdb` in `~/.local/bin`).
- Installs `build-essential`, `libusb-1.0-0`, `udev`, and `/etc/udev/rules.d/99-platformio-udev.rules`.
- Adds your user to `dialout` and `plugdev` for USB-serial access via `usbipd-win`.

### 9. Copying `setup-scripts` into `~/setup-scripts`
- Enabled by default (disable with `-WithoutSetupScripts` / `--without-setup-scripts` or in the customize prompt).
- Places the repository into the created user's home directory (`~/setup-scripts`) so all sibling scripts and tools are immediately usable.
- Preserves full git history, active branch tracking, and the original `origin` remote (whether **GitHub** or **GitLab**, SSH or HTTPS) so **`git pull` works out of the box** inside `~/setup-scripts` (once your SSH key or credentials are configured on GitHub/GitLab):
  - If `git` is installed on Windows, transfers via `git bundle` + overlays any uncommitted/untracked local files.
  - If `git` is not installed on Windows (but `.git` exists in your folder), transfers the folder with `.git` and reconstructs a clean Linux git clone inside WSL so `git pull` still works without Windows mode/CRLF issues.
  - If the folder has no `.git` directory at all, copies all files cleanly and normalizes `*.sh` scripts to LF + executable.

### 10. Built-in `update` and `install` Shell Helpers (No Extra Binaries)
Sourced into both `zsh` and `bash` via `templates/helpers.sh` (automatically resolving scripts from `~/setup-scripts/scripts/` so `git pull` updates them immediately):

- **`update`** — runs `sudo apt-get update && sudo apt-get -y upgrade`.
- **`update python [version]`** — installs/switches Python via `uv`, updates `~/.venv` (and optionally the current project's `.venv`), refreshes your current shell automatically, and asks whether to delete the previous `uv` Python (default `N` so switching back is instant).
- **`update go [version]`** — installs/switches Go side-by-side under `/usr/local/go-versions/go<ver>` via `/usr/local/go` symlink, and asks whether to delete the previous version (default `N`).
- **`update node [version]`** — installs/switches Node.js via `fnm` (`lts` default, e.g. Node 26 Active LTS, or `24` Maintenance LTS), updates `fnm default` + your current shell, and asks whether to delete the previous version (default `N`).
- **`install`** (no args) / **`install-tools`** — scans the machine, **hides tools that are already installed**, prompts only for missing tools (or unhardened preinstalled `ssh-server`) and any custom scripts under `~/setup-scripts/extras/<name>/install.sh` (or `~/setup-scripts/<name>/install.sh`), and installs only what you select. Use `--force <tool>` to reconfigure an already-installed tool. Passing arguments to `install` (e.g. `install -m 0755 src dst`) transparently forwards to GNU `/usr/bin/install`.
- **`verify-setup`** (`scripts/verify.sh`) — inspects all managed tools and reports `[OK]` (installed and configured), `[WARN]` (installed, missing configuration such as SSH hardening, group membership, Incus Web UI, or Docker+Incus coexistence rules), or `[MISS]` (not installed), then prompts to fix only the `[WARN]` items. Use `--check-only` for a read-only status report.

On already-built machines, you can run them directly from your cloned repo:
```bash
~/setup-scripts/scripts/verify.sh
~/setup-scripts/scripts/install-tools.sh
~/setup-scripts/scripts/update.sh python
```

### 11. Migrating Existing Linux / Raspberry Pi Machines from `bash` to `zsh`
Run [scripts/migrate-bash-to-zsh.sh](scripts/migrate-bash-to-zsh.sh) on an existing machine to switch safely from `bash` to `zsh` without losing your history:

```bash
# Preview first
./scripts/migrate-bash-to-zsh.sh --dry-run

# Migrate (installs zsh + plugins, backs up ~/.zshrc, imports ~/.bash_history, runs chsh)
./scripts/migrate-bash-to-zsh.sh

# On low-power boards (e.g. Raspberry Pi Zero / Pi 1), skip live plugins for zero input lag:
./scripts/migrate-bash-to-zsh.sh --no-plugins
```

- Preserves original bash `#<epoch>` timestamps, strips NUL bytes, and deduplicates against any existing `~/.zsh_history` (safe to re-run).
- Never deletes `~/.bashrc` or `~/.bash_history`; roll back anytime with `chsh -s "$(command -v bash)"`.

## Running Tests & Local CI Lint (Linux / WSL)

```bash
# Functional & syntax tests
./tests/test_provision.sh

# Exact GitLab CI lint containers (shellcheck, yamllint, gitleaks)
./manual_cicd_lint.sh
```

---

_Developed with assistance from AI (Gemini 4 Neon in Antigravity)._
