#!/usr/bin/env bash
# provision.sh - Provision a Debian/Ubuntu/Kali WSL environment.
#
# Can be invoked automatically by create-wsl.ps1 (running as root against a
# newly created WSL distro) or run standalone inside an existing WSL distro.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEMPLATES_DIR="$(cd "$SCRIPT_DIR/../templates" && pwd)"

# ---------------------------------------------------------------- defaults
TARGET_USER="${SUDO_USER:-$(id -un)}"
SHELL_CHOICE="zsh"            # zsh | bash
DO_UPDATE=1
CREATE_SSH_KEY=0
SSH_COMMENT=""
SSH_PASSPHRASE="${SSH_KEY_PASSPHRASE:-}"

INSTALL_DOCKER=0
INSTALL_PIO=0

INSTALL_CHROME=1
INSTALL_GO=1
INSTALL_PYTHON_UV=1
INSTALL_NODE=1
INSTALL_TERRAFORM=1
INSTALL_AWS=1
INSTALL_CLAUDE=1
INSTALL_KIRO=1
INSTALL_ANTIGRAVITY=1
INSTALL_CODEX=1
INSTALL_CODE=1
INSTALL_SETUP_SCRIPTS=1
SETUP_SCRIPTS_SRC=""
SETUP_SCRIPTS_ZIP=""
SETUP_SCRIPTS_BUNDLE=""
SETUP_SCRIPTS_REMOTE=""
SETUP_SCRIPTS_BRANCH=""

# Optional version pins ("latest" or empty means install latest)
GO_VERSION="latest"
PYTHON_VERSION="latest"
UV_VERSION="latest"
NODE_VERSION="lts"
TERRAFORM_VERSION="latest"
AWS_VERSION="latest"
CLAUDE_VERSION="latest"
KIRO_VERSION="latest"
CODEX_VERSION="latest"
PIO_VERSION="latest"

CONFIGURE_WSL_CONF=1
CONFIGURE_SHELL=1
DRY_RUN=0

TMP_DIR=""
INSTALLED_ITEMS=()
SKIPPED_ITEMS=()
FAILED_ITEMS=()

# ---------------------------------------------------------------- logging
log_info()  { printf '\033[1;34m[INFO]\033[0m  %s\n' "$*"; }
log_ok()    { printf '\033[1;32m[OK]\033[0m    %s\n' "$*"; }
log_warn()  { printf '\033[1;33m[WARN]\033[0m  %s\n' "$*" >&2; }
log_err()   { printf '\033[1;31m[ERR]\033[0m   %s\n' "$*" >&2; }
log_step()  { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }

cleanup() {
    if [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]]; then
        rm -rf "$TMP_DIR"
    fi
}
trap cleanup EXIT

usage() {
    cat <<'EOF'
Usage: provision.sh [options]

General options:
  --user <name>               Target Linux username (default: current/SUDO_USER)
  --shell <zsh|bash>          Login shell to configure (default: zsh)
  --no-update                 Skip apt update / full-upgrade
  --no-wsl-conf               Skip updating /etc/wsl.conf
  --no-shell-config           Skip modifying shell rc files (~/.zshrc, ~/.bashrc)
  --create-ssh-key            Generate ~/.ssh/id_ed25519 keypair
  --ssh-comment <text>        Comment for generated SSH key
  --dry-run                   Print planned steps without modifying the system
  -h, --help                  Show this help

Feature toggles (use --with-<name> or --without-<name>):
  docker                      Native Docker Engine + CLI inside WSL (default: off)
  pio                         PlatformIO via uv + udev rules + serial groups (default: off)
  chrome                      Google Chrome / Chromium on arm64 (default: on)
  go                          Go toolchain (default: on)
  python-uv                   Python + uv + automatic venv (default: on)
  node                        Node.js via fnm (default: on, Active LTS)
  terraform                   HashiCorp Terraform (default: on)
  aws                         AWS CLI v2 (default: on)
  claude                      Claude Code CLI (default: on)
  kiro                        Kiro CLI (default: on)
  antigravity                 Antigravity CLI (agy) (default: on)
  codex                       OpenAI Codex CLI (default: on)
  code                        VS Code CLI (prefers Windows interop) (default: on)
  setup-scripts               Copy setup-scripts repo into ~/setup-scripts (default: on)

Setup-scripts transfer options:
  --setup-scripts-src <dir>       Source directory to copy/overlay into ~/setup-scripts
  --setup-scripts-zip <file>      Zip archive to extract/overlay into ~/setup-scripts
  --setup-scripts-bundle <file>   Git bundle to clone into ~/setup-scripts (preserves git history)
  --setup-scripts-remote <url>    Git origin URL to restore after cloning bundle
  --setup-scripts-branch <name>   Branch to check out after cloning bundle

Optional version pins (default: latest):
  --go-version <ver>          e.g. 1.24.2
  --python-version <ver>      e.g. 3.13
  --uv-version <ver>          e.g. 0.6.14
  --node-version <ver>        e.g. lts, 26, 24 (default: lts)
  --terraform-version <ver>   e.g. 1.11.4
  --aws-version <ver>         e.g. 2.24.0
  --claude-version <ver>      e.g. 2.1.0 or stable
  --kiro-version <ver>        e.g. 3.0.0
  --codex-version <ver>       e.g. 0.1.0
  --pio-version <ver>         e.g. 6.2.0
EOF
}

# ---------------------------------------------------------------- helpers
is_latest() {
    local v="${1:-}"
    [[ -z "$v" || "$v" == "latest" ]]
}

validate_version() {
    local name="$1" val="$2"
    if is_latest "$val"; then
        return 0
    fi
    if [[ ! "$val" =~ ^[A-Za-z0-9._+-]+$ ]]; then
        log_err "Invalid version for $name: '$val'"
        exit 1
    fi
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --user)              TARGET_USER="$2"; shift 2 ;;
            --shell)             SHELL_CHOICE="$2"; shift 2 ;;
            --no-update)         DO_UPDATE=0; shift ;;
            --no-wsl-conf)       CONFIGURE_WSL_CONF=0; shift ;;
            --no-shell-config)   CONFIGURE_SHELL=0; shift ;;
            --create-ssh-key)    CREATE_SSH_KEY=1; shift ;;
            --ssh-comment)       SSH_COMMENT="$2"; shift 2 ;;
            --dry-run)           DRY_RUN=1; shift ;;

            --with-docker)       INSTALL_DOCKER=1; shift ;;
            --without-docker)    INSTALL_DOCKER=0; shift ;;
            --with-pio)          INSTALL_PIO=1; shift ;;
            --without-pio)       INSTALL_PIO=0; shift ;;
            --with-chrome)       INSTALL_CHROME=1; shift ;;
            --without-chrome)    INSTALL_CHROME=0; shift ;;
            --with-go)           INSTALL_GO=1; shift ;;
            --without-go)        INSTALL_GO=0; shift ;;
            --with-python-uv)    INSTALL_PYTHON_UV=1; shift ;;
            --without-python-uv) INSTALL_PYTHON_UV=0; shift ;;
            --with-node)         INSTALL_NODE=1; shift ;;
            --without-node)      INSTALL_NODE=0; shift ;;
            --with-terraform)    INSTALL_TERRAFORM=1; shift ;;
            --without-terraform) INSTALL_TERRAFORM=0; shift ;;
            --with-aws)          INSTALL_AWS=1; shift ;;
            --without-aws)       INSTALL_AWS=0; shift ;;
            --with-claude)       INSTALL_CLAUDE=1; shift ;;
            --without-claude)    INSTALL_CLAUDE=0; shift ;;
            --with-kiro)         INSTALL_KIRO=1; shift ;;
            --without-kiro)      INSTALL_KIRO=0; shift ;;
            --with-antigravity)  INSTALL_ANTIGRAVITY=1; shift ;;
            --without-antigravity) INSTALL_ANTIGRAVITY=0; shift ;;
            --with-codex)        INSTALL_CODEX=1; shift ;;
            --without-codex)     INSTALL_CODEX=0; shift ;;
            --with-code)         INSTALL_CODE=1; shift ;;
            --without-code)      INSTALL_CODE=0; shift ;;
            --with-setup-scripts)    INSTALL_SETUP_SCRIPTS=1; shift ;;
            --without-setup-scripts) INSTALL_SETUP_SCRIPTS=0; shift ;;
            --setup-scripts-src)     SETUP_SCRIPTS_SRC="$2"; shift 2 ;;
            --setup-scripts-zip)     SETUP_SCRIPTS_ZIP="$2"; shift 2 ;;
            --setup-scripts-bundle)  SETUP_SCRIPTS_BUNDLE="$2"; shift 2 ;;
            --setup-scripts-remote)  SETUP_SCRIPTS_REMOTE="$2"; shift 2 ;;
            --setup-scripts-branch)  SETUP_SCRIPTS_BRANCH="$2"; shift 2 ;;

            --go-version)        GO_VERSION="$2"; shift 2 ;;
            --python-version)    PYTHON_VERSION="$2"; shift 2 ;;
            --uv-version)        UV_VERSION="$2"; shift 2 ;;
            --node-version)      NODE_VERSION="$2"; shift 2 ;;
            --terraform-version) TERRAFORM_VERSION="$2"; shift 2 ;;
            --aws-version)       AWS_VERSION="$2"; shift 2 ;;
            --claude-version)    CLAUDE_VERSION="$2"; shift 2 ;;
            --kiro-version)      KIRO_VERSION="$2"; shift 2 ;;
            --codex-version)     CODEX_VERSION="$2"; shift 2 ;;
            --pio-version)       PIO_VERSION="$2"; shift 2 ;;

            -h|--help)           usage; exit 0 ;;
            *)
                log_err "Unknown option: $1"
                usage >&2
                exit 1
                ;;
        esac
    done

    if [[ "$SHELL_CHOICE" != "zsh" && "$SHELL_CHOICE" != "bash" ]]; then
        log_err "--shell must be 'zsh' or 'bash' (got '$SHELL_CHOICE')"
        exit 1
    fi

    validate_version "go" "$GO_VERSION"
    validate_version "python" "$PYTHON_VERSION"
    validate_version "uv" "$UV_VERSION"
    validate_version "node" "$NODE_VERSION"
    validate_version "terraform" "$TERRAFORM_VERSION"
    validate_version "aws" "$AWS_VERSION"
    validate_version "claude" "$CLAUDE_VERSION"
    validate_version "kiro" "$KIRO_VERSION"
    validate_version "codex" "$CODEX_VERSION"
    validate_version "pio" "$PIO_VERSION"
}

run_root() {
    if [[ "$DRY_RUN" -eq 1 ]]; then
        log_info "[dry-run root] $*"
        return 0
    fi
    if [[ "$(id -u)" -eq 0 ]]; then
        "$@"
    else
        sudo "$@"
    fi
}

run_as_user() {
    local cmd="$1"
    if [[ "$DRY_RUN" -eq 1 ]]; then
        log_info "[dry-run user=$TARGET_USER] $cmd"
        return 0
    fi
    local user_path="$USER_HOME/.local/bin:/usr/local/go/bin:$USER_HOME/go/bin:$PATH"
    if [[ "$(id -un)" == "$TARGET_USER" ]]; then
        env HOME="$USER_HOME" USER="$TARGET_USER" PATH="$user_path" bash -c "$cmd"
    else
        run_root su - "$TARGET_USER" -s /bin/bash -c "export PATH=\"\$HOME/.local/bin:/usr/local/go/bin:\$HOME/go/bin:\$PATH\"; $cmd"
    fi
}

detect_system() {
    ARCH_RAW="$(uname -m)"
    case "$ARCH_RAW" in
        x86_64|amd64)
            ARCH_DEB="amd64"
            ARCH_GO="amd64"
            ARCH_AWS="x86_64"
            ARCH_VSCODE="x64"
            ;;
        aarch64|arm64)
            ARCH_DEB="arm64"
            ARCH_GO="arm64"
            ARCH_AWS="aarch64"
            ARCH_VSCODE="arm64"
            ;;
        *)
            log_err "Unsupported architecture: $ARCH_RAW"
            exit 1
            ;;
    esac

    OS_ID="debian"
    OS_CODENAME=""
    if [[ -r /etc/os-release ]]; then
        # shellcheck source=/dev/null
        . /etc/os-release
        OS_ID="${ID:-debian}"
        OS_CODENAME="${VERSION_CODENAME:-}"
    fi

    if [[ "$DRY_RUN" -eq 0 ]]; then
        if ! id "$TARGET_USER" >/dev/null 2>&1; then
            log_err "Target user '$TARGET_USER' does not exist."
            exit 1
        fi
        USER_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
    else
        USER_HOME="$(getent passwd "$TARGET_USER" 2>/dev/null | cut -d: -f6 || true)"
        [[ -z "$USER_HOME" ]] && USER_HOME="/home/$TARGET_USER"
    fi

    if [[ -z "$SSH_COMMENT" ]]; then
        SSH_COMMENT="${TARGET_USER}@${WSL_DISTRO_NAME:-$(hostname -s)}"
    fi

    log_info "Target user: $TARGET_USER (home: $USER_HOME)"
    log_info "Detected OS: $OS_ID (${OS_CODENAME:-rolling}), arch: $ARCH_DEB ($ARCH_RAW)"
}

ensure_user_owner() {
    local target_path="$1"
    if [[ "$(id -u)" -eq 0 ]]; then
        chown -R "$TARGET_USER:$TARGET_USER" "$target_path"
    fi
}

ensure_wsl_conf() {
    [[ "$CONFIGURE_WSL_CONF" -eq 1 ]] || return 0
    log_step "Configuring /etc/wsl.conf (systemd=true, default user=$TARGET_USER)"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        log_info "[dry-run] Would ensure [boot] systemd=true and [user] default=$TARGET_USER in /etc/wsl.conf"
        return 0
    fi

    local conf="/etc/wsl.conf"
    local tmp_conf="$TMP_DIR/wsl.conf"
    if [[ ! -f "$conf" ]]; then
        cat > "$tmp_conf" <<EOF
[boot]
systemd=true

[user]
default=$TARGET_USER
EOF
    else
        awk -v target_user="$TARGET_USER" '
            BEGIN { section=""; seen_boot=0; seen_user=0; set_systemd=0; set_default=0 }
            function flush_section() {
                if (section == "boot" && !set_systemd) { print "systemd=true"; set_systemd=1 }
                if (section == "user" && !set_default) { print "default=" target_user; set_default=1 }
            }
            /^[[:space:]]*\[.*\][[:space:]]*$/ {
                flush_section()
                s = $0
                gsub(/^[[:space:]]*\[|\][[:space:]]*$/, "", s)
                section = tolower(s)
                if (section == "boot") seen_boot = 1
                if (section == "user") seen_user = 1
                print $0
                next
            }
            section == "boot" && /^[[:space:]]*systemd[[:space:]]*=/ {
                print "systemd=true"
                set_systemd = 1
                next
            }
            section == "user" && /^[[:space:]]*default[[:space:]]*=/ {
                print "default=" target_user
                set_default = 1
                next
            }
            { print $0 }
            END {
                flush_section()
                if (!seen_boot) { print ""; print "[boot]"; print "systemd=true" }
                if (!seen_user) { print ""; print "[user]"; print "default=" target_user }
            }
        ' "$conf" > "$tmp_conf"
    fi
    run_root install -m 0644 "$tmp_conf" "$conf"
    log_ok "Updated /etc/wsl.conf"
}

apt_update_and_prereqs() {
    log_step "Updating package lists and installing base prerequisites"
    run_root env DEBIAN_FRONTEND=noninteractive apt-get update -y

    if [[ "$DO_UPDATE" -eq 1 ]]; then
        log_info "Upgrading installed packages to latest distro versions..."
        run_root env DEBIAN_FRONTEND=noninteractive apt-get \
            -o Dpkg::Options::="--force-confdef" \
            -o Dpkg::Options::="--force-confold" \
            full-upgrade -y
        run_root env DEBIAN_FRONTEND=noninteractive apt-get autoremove -y
    fi

    run_root env DEBIAN_FRONTEND=noninteractive apt-get install -y \
        ca-certificates curl wget gnupg git unzip tar xz-utils jq \
        openssh-client sudo locales lsb-release
    log_ok "Base packages ready"
}

# ---------------------------------------------------------------- shell & auto-venv
install_shell_config() {
    [[ "$CONFIGURE_SHELL" -eq 1 ]] || return 0
    log_step "Configuring shell ($SHELL_CHOICE), dynamic WSL tab title, and update/install helpers"

    local cfg_dir="$USER_HOME/.config/setup-scripts"
    run_as_user "mkdir -p \"$cfg_dir/scripts\" \"$cfg_dir/templates\" \"$USER_HOME/.local/bin\""

    if [[ "$DRY_RUN" -eq 0 ]]; then
        install -m 0644 "$TEMPLATES_DIR/auto-venv.sh" "$cfg_dir/auto-venv.sh"
        install -m 0644 "$TEMPLATES_DIR/bashrc-snippet.sh" "$cfg_dir/bashrc.sh"
        install -m 0644 "$TEMPLATES_DIR/helpers.sh" "$cfg_dir/helpers.sh"
        # Copy scripts/templates as fallback when ~/setup-scripts isn't present.
        for s in provision.sh update.sh install-tools.sh; do
            [[ -f "$SCRIPT_DIR/$s" ]] && install -m 0755 "$SCRIPT_DIR/$s" "$cfg_dir/scripts/$s"
        done
        for t in zshrc auto-venv.sh bashrc-snippet.sh helpers.sh; do
            [[ -f "$TEMPLATES_DIR/$t" ]] && install -m 0644 "$TEMPLATES_DIR/$t" "$cfg_dir/templates/$t"
        done
        ensure_user_owner "$cfg_dir"
    else
        log_info "[dry-run] Would copy shell templates (auto-venv.sh, bashrc-snippet.sh, helpers.sh) and helper scripts to $cfg_dir"
    fi

    # Wire bashrc snippet idempotently (even if zsh is primary, bash gets PATH + tab title + auto-venv).
    # shellcheck disable=SC2016 # $HOME must expand inside the target user's shell
    run_as_user '
        BASHRC="$HOME/.bashrc"
        touch "$BASHRC"
        if ! grep -q "# >>> setup-scripts >>>" "$BASHRC"; then
            cat >> "$BASHRC" <<'\''EOF'\''

# >>> setup-scripts >>>
if [ -r "$HOME/.config/setup-scripts/bashrc.sh" ]; then
    . "$HOME/.config/setup-scripts/bashrc.sh"
fi
# <<< setup-scripts <<<
EOF
        fi
    '

    if [[ "$SHELL_CHOICE" == "zsh" ]]; then
        run_root env DEBIAN_FRONTEND=noninteractive apt-get install -y zsh

        # Install zsh plugins via apt when available; fall back to git clone on older Debian.
        local plugin repo
        for plugin in zsh-autosuggestions zsh-syntax-highlighting; do
            if [[ "$DRY_RUN" -eq 1 ]]; then
                log_info "[dry-run] Would install zsh plugin $plugin via apt or ~/.zsh/plugins/$plugin"
                continue
            fi
            if env DEBIAN_FRONTEND=noninteractive apt-cache show "$plugin" >/dev/null 2>&1; then
                run_root env DEBIAN_FRONTEND=noninteractive apt-get install -y "$plugin" || true
            fi
            if [[ ! -r "/usr/share/$plugin/$plugin.zsh" && ! -r "/usr/share/zsh/plugins/$plugin/$plugin.zsh" ]]; then
                repo="https://github.com/zsh-users/${plugin}.git"
                log_info "$plugin not found in apt; cloning into ~/.zsh/plugins/$plugin"
                run_as_user "mkdir -p \"\$HOME/.zsh/plugins\" && if [ ! -d \"\$HOME/.zsh/plugins/$plugin\" ]; then git clone --depth=1 \"$repo\" \"\$HOME/.zsh/plugins/$plugin\"; fi"
            fi
        done

        if [[ "$DRY_RUN" -eq 0 ]]; then
            if [[ -f "$USER_HOME/.zshrc" && ! -f "$USER_HOME/.zshrc.pre-setup-scripts.bak" ]]; then
                cp "$USER_HOME/.zshrc" "$USER_HOME/.zshrc.pre-setup-scripts.bak"
                ensure_user_owner "$USER_HOME/.zshrc.pre-setup-scripts.bak"
            fi
            install -m 0644 "$TEMPLATES_DIR/zshrc" "$USER_HOME/.zshrc"
            ensure_user_owner "$USER_HOME/.zshrc"
            local zsh_bin
            zsh_bin="$(command -v zsh)"
            run_root chsh -s "$zsh_bin" "$TARGET_USER"
        else
            log_info "[dry-run] Would install templates/zshrc to $USER_HOME/.zshrc and set login shell to zsh"
        fi
        INSTALLED_ITEMS+=("zsh (with plugins + WSL tab title)")
    else
        if [[ "$DRY_RUN" -eq 0 ]]; then
            local bash_bin
            bash_bin="$(command -v bash)"
            run_root chsh -s "$bash_bin" "$TARGET_USER"
        else
            log_info "[dry-run] Would keep/set login shell to bash"
        fi
        INSTALLED_ITEMS+=("bash (with WSL tab title)")
    fi
    log_ok "Shell configured ($SHELL_CHOICE)"
}

# ---------------------------------------------------------------- SSH key
setup_ssh_key() {
    [[ "$CREATE_SSH_KEY" -eq 1 ]] || return 0
    log_step "Generating SSH key (~/.ssh/id_ed25519)"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        log_info "[dry-run] Would generate ed25519 SSH key for $TARGET_USER (comment: $SSH_COMMENT)"
        INSTALLED_ITEMS+=("ssh-key (ed25519)")
        return 0
    fi

    run_as_user "
        mkdir -p \"\$HOME/.ssh\"
        chmod 700 \"\$HOME/.ssh\"
        if [ -f \"\$HOME/.ssh/id_ed25519\" ]; then
            echo 'Existing ~/.ssh/id_ed25519 found; preserving it.'
        else
            ssh-keygen -t ed25519 -C $(printf '%q' "$SSH_COMMENT") -f \"\$HOME/.ssh/id_ed25519\" -N $(printf '%q' "$SSH_PASSPHRASE")
            chmod 600 \"\$HOME/.ssh/id_ed25519\"
            chmod 644 \"\$HOME/.ssh/id_ed25519.pub\"
        fi
        if [ ! -f \"\$HOME/.ssh/config\" ]; then
            cat > \"\$HOME/.ssh/config\" <<'EOF'
Host *
    AddKeysToAgent yes
    IdentitiesOnly yes
EOF
            chmod 600 \"\$HOME/.ssh/config\"
        fi
    "
    INSTALLED_ITEMS+=("ssh-key (~/.ssh/id_ed25519)")
    log_ok "SSH key ready"
}

# ---------------------------------------------------------------- Python + uv + auto-venv
install_python_uv() {
    if [[ "$INSTALL_PYTHON_UV" -eq 0 && "$INSTALL_PIO" -eq 0 ]]; then
        return 0
    fi
    log_step "Installing Python + uv and configuring automatic venv"

    run_root env DEBIAN_FRONTEND=noninteractive apt-get install -y \
        python3 python3-venv python3-pip
    # Install python-is-python3 if available in distro repos.
    if [[ "$DRY_RUN" -eq 0 ]] && apt-cache show python-is-python3 >/dev/null 2>&1; then
        run_root env DEBIAN_FRONTEND=noninteractive apt-get install -y python-is-python3 || true
    fi

    local uv_url="https://astral.sh/uv/install.sh"
    if ! is_latest "$UV_VERSION"; then
        uv_url="https://astral.sh/uv/${UV_VERSION}/install.sh"
    fi
    run_as_user "curl -LsSf $(printf '%q' "$uv_url") | env UV_NO_MODIFY_PATH=1 sh"

    if [[ "$INSTALL_PYTHON_UV" -eq 1 ]]; then
        local py_arg=""
        if ! is_latest "$PYTHON_VERSION"; then
            run_as_user "uv python install $(printf '%q' "$PYTHON_VERSION")"
            py_arg="--python $(printf '%q' "$PYTHON_VERSION")"
        else
            run_as_user "uv python install"
        fi

        # Create default ~/.venv with pip seeded so python, python3, pip, and uv work immediately.
        run_as_user "
            if [ ! -d \"\$HOME/.venv\" ]; then
                uv venv --seed $py_arg \"\$HOME/.venv\"
            fi
        "
        INSTALLED_ITEMS+=("python ($PYTHON_VERSION) + uv ($UV_VERSION) + auto-venv (~/.venv)")
    else
        INSTALLED_ITEMS+=("uv ($UV_VERSION) [for PlatformIO]")
    fi
    log_ok "Python + uv ready"
}

# ---------------------------------------------------------------- Google Chrome
install_chrome() {
    [[ "$INSTALL_CHROME" -eq 1 ]] || return 0
    log_step "Installing Google Chrome"

    if [[ "$ARCH_DEB" != "amd64" ]]; then
        log_warn "Google Chrome does not publish an official Linux arm64 .deb; installing Chromium instead."
        run_root env DEBIAN_FRONTEND=noninteractive apt-get install -y chromium || \
            run_root env DEBIAN_FRONTEND=noninteractive apt-get install -y chromium-browser
        INSTALLED_ITEMS+=("chromium (arm64 fallback for Chrome)")
        return 0
    fi

    local deb="$TMP_DIR/google-chrome-stable_current_amd64.deb"
    if [[ "$DRY_RUN" -eq 1 ]]; then
        log_info "[dry-run] Would download and install google-chrome-stable_current_amd64.deb"
        INSTALLED_ITEMS+=("google-chrome-stable (latest)")
        return 0
    fi

    curl -fsSL "https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb" -o "$deb"
    run_root env DEBIAN_FRONTEND=noninteractive apt-get install -y "$deb"
    INSTALLED_ITEMS+=("google-chrome-stable (latest)")
    log_ok "Google Chrome installed"
}

# ---------------------------------------------------------------- Go
install_go() {
    [[ "$INSTALL_GO" -eq 1 ]] || return 0
    log_step "Installing Go ($GO_VERSION)"

    local ver="$GO_VERSION"
    if is_latest "$ver"; then
        if [[ "$DRY_RUN" -eq 1 ]]; then
            ver="latest"
        else
            ver="$(curl -fsSL "https://go.dev/VERSION?m=text" | head -n 1 | sed 's/^go//')"
        fi
    else
        ver="${ver#go}"
    fi

    local tarball="go${ver}.linux-${ARCH_GO}.tar.gz"
    local url="https://go.dev/dl/${tarball}"
    local versions_dir="/usr/local/go-versions"
    local target_dir="${versions_dir}/go${ver}"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        log_info "[dry-run] Would download $url to $target_dir and symlink /usr/local/go -> $target_dir"
        INSTALLED_ITEMS+=("go ($ver)")
        return 0
    fi

    curl -fsSL "$url" -o "$TMP_DIR/$tarball"
    run_root mkdir -p "$versions_dir"
    if [[ -d /usr/local/go && ! -L /usr/local/go ]]; then
        run_root rm -rf /usr/local/go
    fi
    run_root rm -rf "$target_dir"
    mkdir -p "$TMP_DIR/go-extract"
    tar -C "$TMP_DIR/go-extract" -xzf "$TMP_DIR/$tarball"
    run_root mv "$TMP_DIR/go-extract/go" "$target_dir"
    run_root ln -sfn "$target_dir" /usr/local/go
    # shellcheck disable=SC2016 # $HOME must expand inside the target user's shell
    run_as_user 'mkdir -p "$HOME/go/bin"'
    INSTALLED_ITEMS+=("go ($ver)")
    log_ok "Go $ver installed at $target_dir (linked at /usr/local/go)"
}

# ---------------------------------------------------------------- Node.js (fnm)
install_node() {
    [[ "$INSTALL_NODE" -eq 1 ]] || return 0
    log_step "Installing Node.js ($NODE_VERSION) via fnm"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        log_info "[dry-run] Would install fnm to ~/.local/bin and install Node.js ($NODE_VERSION)"
        INSTALLED_ITEMS+=("node ($NODE_VERSION via fnm)")
        return 0
    fi

    # shellcheck disable=SC2016 # $HOME must expand inside the target user's shell
    run_as_user 'mkdir -p "$HOME/.local/bin" && curl -fsSL https://fnm.vercel.app/install | bash -s -- --install-dir "$HOME/.local/bin" --skip-shell'

    if [[ "$NODE_VERSION" == "lts" || "$NODE_VERSION" == "latest" ]]; then
        run_as_user 'fnm install --lts && fnm default lts-latest'
    else
        run_as_user "fnm install $(printf '%q' "$NODE_VERSION") && fnm default $(printf '%q' "$NODE_VERSION")"
    fi

    INSTALLED_ITEMS+=("node ($NODE_VERSION via fnm)")
    log_ok "Node.js ($NODE_VERSION) installed via fnm"
}

# ---------------------------------------------------------------- Terraform
install_terraform() {
    [[ "$INSTALL_TERRAFORM" -eq 1 ]] || return 0
    log_step "Installing Terraform ($TERRAFORM_VERSION)"

    local ver="$TERRAFORM_VERSION"
    if is_latest "$ver"; then
        if [[ "$DRY_RUN" -eq 1 ]]; then
            ver="latest"
        else
            ver="$(curl -fsSL "https://checkpoint-api.hashicorp.com/v1/check/terraform" | jq -r '.current_version')"
        fi
    fi

    local zip="terraform_${ver}_linux_${ARCH_DEB}.zip"
    local base="https://releases.hashicorp.com/terraform/${ver}"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        log_info "[dry-run] Would download ${base}/${zip}, verify SHA256SUMS, and install to /usr/local/bin/terraform"
        INSTALLED_ITEMS+=("terraform ($ver)")
        return 0
    fi

    curl -fsSL "${base}/${zip}" -o "$TMP_DIR/$zip"
    curl -fsSL "${base}/terraform_${ver}_SHA256SUMS" -o "$TMP_DIR/terraform_SHA256SUMS"
    (
        cd "$TMP_DIR"
        grep "  ${zip}$" terraform_SHA256SUMS | sha256sum -c -
    )
    unzip -qo "$TMP_DIR/$zip" -d "$TMP_DIR/tf"
    run_root install -m 0755 "$TMP_DIR/tf/terraform" /usr/local/bin/terraform
    INSTALLED_ITEMS+=("terraform ($ver)")
    log_ok "Terraform $ver installed"
}

# ---------------------------------------------------------------- AWS CLI v2
install_aws() {
    [[ "$INSTALL_AWS" -eq 1 ]] || return 0
    log_step "Installing AWS CLI v2 ($AWS_VERSION)"

    local url
    if is_latest "$AWS_VERSION"; then
        url="https://awscli.amazonaws.com/awscli-exe-linux-${ARCH_AWS}.zip"
    else
        url="https://awscli.amazonaws.com/awscli-exe-linux-${ARCH_AWS}-${AWS_VERSION}.zip"
    fi

    if [[ "$DRY_RUN" -eq 1 ]]; then
        log_info "[dry-run] Would download $url and install via ./aws/install --update"
        INSTALLED_ITEMS+=("aws-cli ($AWS_VERSION)")
        return 0
    fi

    curl -fsSL "$url" -o "$TMP_DIR/awscliv2.zip"
    unzip -qo "$TMP_DIR/awscliv2.zip" -d "$TMP_DIR/awscli"
    run_root "$TMP_DIR/awscli/aws/install" --update
    INSTALLED_ITEMS+=("aws-cli ($AWS_VERSION)")
    log_ok "AWS CLI installed"
}

# ---------------------------------------------------------------- AI & Editor CLIs
install_claude() {
    [[ "$INSTALL_CLAUDE" -eq 1 ]] || return 0
    log_step "Installing Claude CLI ($CLAUDE_VERSION)"
    if is_latest "$CLAUDE_VERSION"; then
        run_as_user 'curl -fsSL https://claude.ai/install.sh | bash'
    else
        run_as_user "curl -fsSL https://claude.ai/install.sh | bash -s -- $(printf '%q' "$CLAUDE_VERSION")"
    fi
    INSTALLED_ITEMS+=("claude ($CLAUDE_VERSION)")
    log_ok "Claude CLI installed"
}

install_kiro() {
    [[ "$INSTALL_KIRO" -eq 1 ]] || return 0
    log_step "Installing Kiro CLI ($KIRO_VERSION)"
    if is_latest "$KIRO_VERSION"; then
        run_as_user 'curl -fsSL https://cli.kiro.dev/install | bash -s -- --force --no-modify-path'
    else
        run_as_user "curl -fsSL https://cli.kiro.dev/install | bash -s -- --force --no-modify-path --version $(printf '%q' "$KIRO_VERSION")"
    fi
    INSTALLED_ITEMS+=("kiro-cli ($KIRO_VERSION)")
    log_ok "Kiro CLI installed"
}

install_antigravity() {
    [[ "$INSTALL_ANTIGRAVITY" -eq 1 ]] || return 0
    log_step "Installing Antigravity CLI (agy)"
    run_as_user 'curl -fsSL https://antigravity.google/cli/install.sh | bash'
    INSTALLED_ITEMS+=("antigravity cli (agy, latest)")
    log_ok "Antigravity CLI installed"
}

install_codex() {
    [[ "$INSTALL_CODEX" -eq 1 ]] || return 0
    log_step "Installing Codex CLI ($CODEX_VERSION)"
    local rel="$CODEX_VERSION"
    is_latest "$rel" && rel="latest"
    run_as_user "CODEX_NON_INTERACTIVE=true CODEX_RELEASE=$(printf '%q' "$rel") curl -fsSL https://chatgpt.com/codex/install.sh | sh"
    INSTALLED_ITEMS+=("codex ($rel)")
    log_ok "Codex CLI installed"
}

install_code() {
    [[ "$INSTALL_CODE" -eq 1 ]] || return 0
    log_step "Configuring VS Code CLI (code)"

    # Prefer Windows VS Code interop (inherited in PATH) or existing Linux 'code'.
    if [[ "$DRY_RUN" -eq 0 ]]; then
        local existing_code=""
        existing_code="$(command -v code 2>/dev/null || run_as_user 'command -v code 2>/dev/null || true')"
        if [[ -n "$existing_code" ]]; then
            log_ok "Detected existing 'code' CLI ($existing_code); skipping Linux install."
            INSTALLED_ITEMS+=("code (detected: $existing_code)")
            return 0
        fi
    fi

    local url="https://code.visualstudio.com/sha/download?build=stable&os=cli-alpine-${ARCH_VSCODE}"
    if [[ "$DRY_RUN" -eq 1 ]]; then
        log_info "[dry-run] Would check for Windows 'code' interop, else install standalone Linux CLI from $url to ~/.local/bin/code"
        INSTALLED_ITEMS+=("code (interop or standalone Linux CLI)")
        return 0
    fi

    log_info "Windows 'code' interop not detected; installing standalone Linux VS Code CLI to ~/.local/bin/code"
    curl -fsSL "$url" -o "$TMP_DIR/vscode_cli.tar.gz"
    tar -xzf "$TMP_DIR/vscode_cli.tar.gz" -C "$TMP_DIR"
    # shellcheck disable=SC2016 # $HOME must expand inside the target user's shell
    run_as_user 'mkdir -p "$HOME/.local/bin"'
    install -m 0755 "$TMP_DIR/code" "$USER_HOME/.local/bin/code"
    ensure_user_owner "$USER_HOME/.local/bin/code"
    INSTALLED_ITEMS+=("code (standalone Linux CLI)")
    log_ok "Standalone VS Code CLI installed"
}

# ---------------------------------------------------------------- Native Docker Engine (no Docker Desktop)
resolve_docker_repo() {
    local repo_os="debian"
    local repo_suite="bookworm"

    case "$OS_ID" in
        ubuntu)
            repo_os="ubuntu"
            repo_suite="${OS_CODENAME:-noble}"
            ;;
        debian)
            repo_os="debian"
            repo_suite="${OS_CODENAME:-bookworm}"
            ;;
        kali)
            # Kali rolling tracks Debian testing; Docker publishes official Debian suites.
            repo_os="debian"
            if curl -fsI "https://download.docker.com/linux/debian/dists/trixie/Release" >/dev/null 2>&1; then
                repo_suite="trixie"
            else
                repo_suite="bookworm"
            fi
            ;;
        *)
            repo_os="debian"
            repo_suite="bookworm"
            ;;
    esac

    printf '%s %s\n' "$repo_os" "$repo_suite"
}

install_docker() {
    [[ "$INSTALL_DOCKER" -eq 1 ]] || return 0
    log_step "Installing native Docker Engine + CLI inside WSL (no Docker Desktop)"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        log_info "[dry-run] Would configure official Docker CE apt repo, install docker-ce + cli + compose + buildx, add $TARGET_USER to docker group, and enable docker.service"
        INSTALLED_ITEMS+=("docker-ce + docker-ce-cli + compose + buildx (native WSL systemd)")
        return 0
    fi

    local repo_os repo_suite
    read -r repo_os repo_suite < <(resolve_docker_repo)
    log_info "Using Docker apt repository: $repo_os / $repo_suite"

    run_root install -m 0755 -d /etc/apt/keyrings
    curl -fsSL "https://download.docker.com/linux/${repo_os}/gpg" | \
        run_root gpg --dearmor --yes -o /etc/apt/keyrings/docker.gpg
    run_root chmod a+r /etc/apt/keyrings/docker.gpg

    local list_file="$TMP_DIR/docker.list"
    printf 'deb [arch=%s signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/%s %s stable\n' \
        "$ARCH_DEB" "$repo_os" "$repo_suite" > "$list_file"
    run_root install -m 0644 "$list_file" /etc/apt/sources.list.d/docker.list

    run_root env DEBIAN_FRONTEND=noninteractive apt-get update -y
    run_root env DEBIAN_FRONTEND=noninteractive apt-get install -y \
        docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

    run_root usermod -aG docker "$TARGET_USER"

    if [[ -d /run/systemd/system ]]; then
        run_root systemctl enable --now docker
        log_ok "Docker daemon enabled and running via systemd"
    else
        # Systemd is enabled in /etc/wsl.conf and will boot after WSL restarts.
        run_root ln -sf /lib/systemd/system/docker.service /etc/systemd/system/multi-user.target.wants/docker.service 2>/dev/null || true
        log_warn "systemd is not yet PID 1 in this session. Restart WSL (wsl --terminate <name>) to start dockerd automatically."
    fi

    INSTALLED_ITEMS+=("docker-ce + docker-ce-cli + compose + buildx (native WSL)")
}

# ---------------------------------------------------------------- PlatformIO (pio)
install_platformio() {
    [[ "$INSTALL_PIO" -eq 1 ]] || return 0
    log_step "Installing PlatformIO (pio) via uv + udev rules + serial groups"

    run_root env DEBIAN_FRONTEND=noninteractive apt-get install -y \
        build-essential libusb-1.0-0 udev

    local pio_pkg="platformio"
    if ! is_latest "$PIO_VERSION"; then
        pio_pkg="platformio==${PIO_VERSION}"
    fi
    run_as_user "uv tool install --upgrade $(printf '%q' "$pio_pkg")"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        log_info "[dry-run] Would install 99-platformio-udev.rules and add $TARGET_USER to dialout,plugdev"
    else
        curl -fsSL "https://raw.githubusercontent.com/platformio/platformio-core/develop/platformio/assets/system/99-platformio-udev.rules" \
            -o "$TMP_DIR/99-platformio-udev.rules"
        run_root install -m 0644 "$TMP_DIR/99-platformio-udev.rules" /etc/udev/rules.d/99-platformio-udev.rules
        run_root usermod -aG dialout,plugdev "$TARGET_USER"
    fi

    INSTALLED_ITEMS+=("platformio ($PIO_VERSION) + udev rules + dialout/plugdev")
    log_ok "PlatformIO (pio) installed"
}

# ---------------------------------------------------------------- Copy setup-scripts repo into ~/setup-scripts
install_setup_scripts() {
    [[ "$INSTALL_SETUP_SCRIPTS" -eq 1 ]] || return 0
    log_step "Copying setup-scripts repository into ~/setup-scripts"

    local dest="$USER_HOME/setup-scripts"
    local default_src=""
    if [[ -f "$SCRIPT_DIR/../create-wsl.ps1" && -d "$SCRIPT_DIR/../templates" ]]; then
        default_src="$(cd "$SCRIPT_DIR/.." && pwd)"
    fi

    local src="$SETUP_SCRIPTS_SRC"
    if [[ -z "$src" && -z "$SETUP_SCRIPTS_ZIP" && -z "$SETUP_SCRIPTS_BUNDLE" ]]; then
        src="$default_src"
    fi

    if [[ -z "$src" && -z "$SETUP_SCRIPTS_ZIP" && -z "$SETUP_SCRIPTS_BUNDLE" ]]; then
        log_warn "No setup-scripts source directory, zip, or git bundle found; skipping."
        SKIPPED_ITEMS+=("setup-scripts (source not found)")
        return 0
    fi

    if [[ "$DRY_RUN" -eq 1 ]]; then
        if [[ -n "$SETUP_SCRIPTS_BUNDLE" ]]; then
            log_info "[dry-run] Would clone git bundle '$SETUP_SCRIPTS_BUNDLE' into '$dest' (remote: ${SETUP_SCRIPTS_REMOTE:-none}, overlay: ${SETUP_SCRIPTS_ZIP:-${src:-none}})"
        elif [[ -n "$SETUP_SCRIPTS_ZIP" ]]; then
            log_info "[dry-run] Would extract '$SETUP_SCRIPTS_ZIP' into '$dest'"
        else
            log_info "[dry-run] Would copy '$src' into '$dest'"
        fi
        INSTALLED_ITEMS+=("setup-scripts (~/setup-scripts)")
        return 0
    fi

    # Extract staged zip archive into TMP_DIR (runs after unzip is installed).
    if [[ -n "$SETUP_SCRIPTS_ZIP" && -r "$SETUP_SCRIPTS_ZIP" ]]; then
        local zip_dir="$TMP_DIR/setup-scripts-zip"
        mkdir -p "$zip_dir"
        unzip -qo "$SETUP_SCRIPTS_ZIP" -d "$zip_dir"
        src="$zip_dir"
    fi

    # If no bundle was passed from Windows (e.g. git.exe wasn't installed on Windows)
    # but the staged directory includes .git, create a clean Linux git bundle here
    # so ~/setup-scripts gets a proper Linux git checkout where `git pull` works.
    if [[ -z "$SETUP_SCRIPTS_BUNDLE" && -n "$src" && -d "$src/.git" ]]; then
        if git -C "$src" rev-parse --verify HEAD >/dev/null 2>&1; then
            local auto_bundle="$TMP_DIR/auto-setup-scripts.bundle"
            if git -C "$src" bundle create "$auto_bundle" --all >/dev/null 2>&1; then
                chmod 0755 "$TMP_DIR"
                chmod 0644 "$auto_bundle"
                SETUP_SCRIPTS_BUNDLE="$auto_bundle"
                if [[ -z "$SETUP_SCRIPTS_REMOTE" ]]; then
                    SETUP_SCRIPTS_REMOTE="$(git -C "$src" remote get-url origin 2>/dev/null || true)"
                fi
                if [[ -z "$SETUP_SCRIPTS_BRANCH" ]]; then
                    local cur_br
                    cur_br="$(git -C "$src" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
                    [[ "$cur_br" != "HEAD" ]] && SETUP_SCRIPTS_BRANCH="$cur_br"
                fi
                # Build an overlay containing only modified/untracked files so git status stays clean.
                local overlay_dir="$TMP_DIR/auto-overlay"
                mkdir -p "$overlay_dir"
                local has_overlay=0 line xy rel_path
                while IFS= read -r line; do
                    [[ -z "$line" || ${#line} -lt 4 ]] && continue
                    xy="${line:0:2}"
                    [[ "$xy" == *D* ]] && continue
                    rel_path="${line:3}"
                    rel_path="${rel_path##* -> }"
                    rel_path="${rel_path%\"}"
                    rel_path="${rel_path#\"}"
                    if [[ -f "$src/$rel_path" ]]; then
                        mkdir -p "$overlay_dir/$(dirname "$rel_path")"
                        cp -a "$src/$rel_path" "$overlay_dir/$rel_path"
                        has_overlay=1
                    fi
                done < <(git -C "$src" status --porcelain --untracked-files=all 2>/dev/null || true)
                if [[ "$has_overlay" -eq 1 ]]; then
                    src="$overlay_dir"
                else
                    src=""
                fi
            fi
        fi
    fi

    # If running standalone directly from ~/setup-scripts already, nothing to copy.
    if [[ -n "$src" && -d "$dest" ]]; then
        local src_real dest_real
        src_real="$(cd "$src" && pwd -P)"
        dest_real="$(cd "$dest" && pwd -P)"
        if [[ "$src_real" == "$dest_real" ]]; then
            log_ok "setup-scripts is already present at $dest"
            INSTALLED_ITEMS+=("setup-scripts (already at ~/setup-scripts)")
            return 0
        fi
    fi

    local normalized_from_plain=0
    if [[ -n "$SETUP_SCRIPTS_BUNDLE" && -r "$SETUP_SCRIPTS_BUNDLE" ]]; then
        if [[ -d "$dest/.git" ]]; then
            log_info "Existing git repo at $dest; preserving it."
        else
            rm -rf "$dest"
            chmod 0644 "$SETUP_SCRIPTS_BUNDLE" 2>/dev/null || true
            run_as_user "git clone $(printf '%q' "$SETUP_SCRIPTS_BUNDLE") $(printf '%q' "$dest")"
            if [[ -n "$SETUP_SCRIPTS_BRANCH" ]]; then
                run_as_user "git -C $(printf '%q' "$dest") checkout $(printf '%q' "$SETUP_SCRIPTS_BRANCH") 2>/dev/null || true"
            fi
            if [[ -n "$SETUP_SCRIPTS_REMOTE" ]]; then
                run_as_user "git -C $(printf '%q' "$dest") remote set-url origin $(printf '%q' "$SETUP_SCRIPTS_REMOTE")"
            fi
            run_as_user "git -C $(printf '%q' "$dest") config core.autocrlf input"
            # Ensure the active branch tracks origin/<branch> so plain `git pull` works.
            local active_branch=""
            active_branch="$(run_as_user "git -C $(printf '%q' "$dest") rev-parse --abbrev-ref HEAD 2>/dev/null || true")"
            if [[ -n "$active_branch" && "$active_branch" != "HEAD" ]]; then
                run_as_user "git -C $(printf '%q' "$dest") show-ref --verify --quiet refs/remotes/origin/$(printf '%q' "$active_branch") && git -C $(printf '%q' "$dest") branch --set-upstream-to=origin/$(printf '%q' "$active_branch") $(printf '%q' "$active_branch") >/dev/null 2>&1 || true"
            fi
        fi

        # Overlay any uncommitted/untracked working-tree files copied from host.
        if [[ -n "$src" && -d "$src" ]]; then
            while IFS= read -r -d '' sh_file; do
                sed -i 's/\r$//' "$sh_file"
                chmod +x "$sh_file"
            done < <(find "$src" -type f -name '*.sh' -print0)
            cp -a "$src/." "$dest/"
            ensure_user_owner "$dest"
        fi
    elif [[ -n "$src" && -d "$src" ]]; then
        mkdir -p "$dest"
        tar -C "$src" --exclude='.git' --exclude='.venv' --exclude='node_modules' --exclude='__pycache__' -cf - . | tar -C "$dest" -xf -
        normalized_from_plain=1
    fi

    if [[ "$normalized_from_plain" -eq 1 ]]; then
        while IFS= read -r -d '' sh_file; do
            sed -i 's/\r$//' "$sh_file"
            chmod +x "$sh_file"
        done < <(find "$dest" -type f -name '*.sh' -not -path '*/.git/*' -print0)
        ensure_user_owner "$dest"
    fi

    INSTALLED_ITEMS+=("setup-scripts (~/setup-scripts)")
    log_ok "setup-scripts copied to $dest"
}

# ---------------------------------------------------------------- safe step wrapper
run_optional_step() {
    local label="$1"
    shift
    if "$@"; then
        return 0
    else
        log_err "Step failed: $label (continuing with remaining steps)"
        FAILED_ITEMS+=("$label")
        return 0
    fi
}

print_summary() {
    printf '\n================================================================\n'
    printf '  setup-scripts provisioning summary\n'
    printf '================================================================\n'

    if [[ ${#INSTALLED_ITEMS[@]} -gt 0 ]]; then
        printf '\nConfigured / Installed:\n'
        local item
        for item in "${INSTALLED_ITEMS[@]}"; do
            printf '  [OK]   %s\n' "$item"
        done
    fi

    if [[ ${#SKIPPED_ITEMS[@]} -gt 0 ]]; then
        printf '\nSkipped:\n'
        local item
        for item in "${SKIPPED_ITEMS[@]}"; do
            printf '  [SKIP] %s\n' "$item"
        done
    fi

    if [[ ${#FAILED_ITEMS[@]} -gt 0 ]]; then
        printf '\nFailed (re-run or check output above):\n'
        local item
        for item in "${FAILED_ITEMS[@]}"; do
            printf '  [FAIL] %s\n' "$item"
        done
    fi

    if [[ "$CREATE_SSH_KEY" -eq 1 && "$DRY_RUN" -eq 0 && -r "$USER_HOME/.ssh/id_ed25519.pub" ]]; then
        printf '\n----------------------------------------------------------------\n'
        printf '  SSH Public Key (copy this to GitLab / GitHub):\n'
        printf '----------------------------------------------------------------\n'
        cat "$USER_HOME/.ssh/id_ed25519.pub"
        printf '----------------------------------------------------------------\n'
    fi

    printf '\n'
}

main() {
    parse_args "$@"
    TMP_DIR="$(mktemp -d)"
    detect_system

    ensure_wsl_conf
    apt_update_and_prereqs
    install_shell_config
    setup_ssh_key

    run_optional_step "python-uv"   install_python_uv
    run_optional_step "node"        install_node
    run_optional_step "chrome"      install_chrome
    run_optional_step "go"          install_go
    run_optional_step "terraform"   install_terraform
    run_optional_step "aws-cli"     install_aws
    run_optional_step "claude"      install_claude
    run_optional_step "kiro-cli"    install_kiro
    run_optional_step "antigravity" install_antigravity
    run_optional_step "codex"       install_codex
    run_optional_step "code"        install_code
    run_optional_step "docker"      install_docker
    run_optional_step "platformio"  install_platformio
    run_optional_step "setup-scripts" install_setup_scripts

    print_summary

    if [[ ${#FAILED_ITEMS[@]} -gt 0 ]]; then
        exit 1
    fi
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
