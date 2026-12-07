#!/usr/bin/env bash
# migrate-bash-to-zsh.sh - Safely migrate an existing Linux / Raspberry Pi OS / WSL
# machine from bash to zsh, install plugins, apply templates/zshrc, and import
# ~/.bash_history into ~/.zsh_history (preserving timestamps & deduplicating).
#
# Never deletes ~/.bashrc or ~/.bash_history, and backs up any existing ~/.zshrc.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEMPLATES_DIR="$(cd "$SCRIPT_DIR/../templates" && pwd)"
ZSHRC_TEMPLATE="$TEMPLATES_DIR/zshrc"

BASH_HIST="${HISTFILE_BASH:-$HOME/.bash_history}"
ZSH_HIST="${HISTFILE_ZSH:-$HOME/.zsh_history}"
TARGET_ZSHRC="$HOME/.zshrc"

INSTALL_PLUGINS=1
IMPORT_HISTORY=1
DO_CHSH=1
DRY_RUN=0

log_info() { printf '\033[1;34m[INFO]\033[0m  %s\n' "$*"; }
log_ok()   { printf '\033[1;32m[OK]\033[0m    %s\n' "$*"; }
log_warn() { printf '\033[1;33m[WARN]\033[0m  %s\n' "$*" >&2; }
log_err()  { printf '\033[1;31m[ERR]\033[0m   %s\n' "$*" >&2; }

usage() {
    cat <<'EOF'
Usage: migrate-bash-to-zsh.sh [options]

Migrates the current user from bash to zsh using templates/zshrc:
  1. Installs zsh (apt, dnf, pacman, or brew) if not already installed.
  2. Installs zsh-autosuggestions and zsh-syntax-highlighting (apt/pkg manager
     with git-clone fallback to ~/.zsh/plugins/ for older Debian / Raspberry Pi OS).
  3. Backs up any existing ~/.zshrc and installs templates/zshrc.
  4. Imports ~/.bash_history into ~/.zsh_history (deduplicated, safe to re-run,
     preserves bash #epoch timestamps and strips NUL bytes).
  5. Changes your login shell to zsh via chsh (original ~/.bashrc stays intact).

Options:
  --no-plugins            Skip zsh-autosuggestions & zsh-syntax-highlighting
                          (recommended on very slow boards like Pi Zero / Pi 1)
  --no-history            Skip importing ~/.bash_history
  --no-chsh               Do not change login shell (test zsh manually first)
  --bash-history <path>   Custom path to bash history (default: ~/.bash_history)
  --zsh-history <path>    Custom path to zsh history (default: ~/.zsh_history)
  --dry-run               Show planned actions without modifying the system
  -h, --help              Show this help
EOF
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --no-plugins)   INSTALL_PLUGINS=0; shift ;;
            --no-history)   IMPORT_HISTORY=0; shift ;;
            --no-chsh)      DO_CHSH=0; shift ;;
            --bash-history) BASH_HIST="$2"; shift 2 ;;
            --zsh-history)  ZSH_HIST="$2"; shift 2 ;;
            --dry-run)      DRY_RUN=1; shift ;;
            -h|--help)      usage; exit 0 ;;
            *)
                log_err "Unknown option: $1"
                usage >&2
                exit 1
                ;;
        esac
    done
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

detect_pkg_mgr() {
    if command -v apt-get >/dev/null 2>&1; then
        printf 'apt\n'
    elif command -v dnf >/dev/null 2>&1; then
        printf 'dnf\n'
    elif command -v pacman >/dev/null 2>&1; then
        printf 'pacman\n'
    elif command -v brew >/dev/null 2>&1; then
        printf 'brew\n'
    else
        printf 'unknown\n'
    fi
}

install_zsh_and_plugins() {
    local pm
    pm="$(detect_pkg_mgr)"

    if ! command -v zsh >/dev/null 2>&1; then
        log_info "Installing zsh using package manager: $pm"
        case "$pm" in
            apt)
                run_root env DEBIAN_FRONTEND=noninteractive apt-get update -y
                run_root env DEBIAN_FRONTEND=noninteractive apt-get install -y zsh
                ;;
            dnf)    run_root dnf install -y zsh ;;
            pacman) run_root pacman -Sy --noconfirm zsh ;;
            brew)
                if [[ "$DRY_RUN" -eq 1 ]]; then
                    log_info "[dry-run] brew install zsh"
                else
                    brew install zsh
                fi
                ;;
            *)
                log_err "Could not detect supported package manager to install zsh. Install zsh manually and re-run."
                exit 1
                ;;
        esac
    else
        log_ok "zsh is already installed ($(zsh --version 2>/dev/null || echo 'unknown'))"
    fi

    if [[ "$INSTALL_PLUGINS" -eq 0 ]]; then
        log_info "Skipping zsh plugins (--no-plugins)."
        return 0
    fi

    local plugin repo
    for plugin in zsh-autosuggestions zsh-syntax-highlighting; do
        if [[ -r "/usr/share/$plugin/$plugin.zsh" || -r "/usr/share/zsh/plugins/$plugin/$plugin.zsh" || -r "$HOME/.zsh/plugins/$plugin/$plugin.zsh" ]]; then
            log_ok "$plugin already installed."
            continue
        fi

        if [[ "$DRY_RUN" -eq 1 ]]; then
            log_info "[dry-run] Would install $plugin via $pm (or clone to ~/.zsh/plugins/$plugin)"
            continue
        fi

        local installed_via_pm=0
        case "$pm" in
            apt)
                if apt-cache show "$plugin" >/dev/null 2>&1; then
                    run_root env DEBIAN_FRONTEND=noninteractive apt-get install -y "$plugin" && installed_via_pm=1 || true
                fi
                ;;
            dnf)    run_root dnf install -y "$plugin" && installed_via_pm=1 || true ;;
            pacman) run_root pacman -S --noconfirm "$plugin" && installed_via_pm=1 || true ;;
            brew)   brew install "$plugin" && installed_via_pm=1 || true ;;
        esac

        if [[ "$installed_via_pm" -eq 0 && ! -r "/usr/share/$plugin/$plugin.zsh" && ! -r "/usr/share/zsh/plugins/$plugin/$plugin.zsh" ]]; then
            if command -v git >/dev/null 2>&1; then
                repo="https://github.com/zsh-users/${plugin}.git"
                log_info "$plugin not available via $pm; cloning into ~/.zsh/plugins/$plugin"
                mkdir -p "$HOME/.zsh/plugins"
                git clone --depth=1 "$repo" "$HOME/.zsh/plugins/$plugin"
            else
                log_warn "$plugin not in $pm and git is not installed; skipping $plugin (zshrc handles missing plugins gracefully)."
            fi
        fi
    done
}

install_zshrc() {
    if [[ ! -r "$ZSHRC_TEMPLATE" ]]; then
        log_err "zshrc template not found at $ZSHRC_TEMPLATE"
        exit 1
    fi

    if [[ "$DRY_RUN" -eq 1 ]]; then
        log_info "[dry-run] Would back up existing $TARGET_ZSHRC (if any) and install $ZSHRC_TEMPLATE"
        return 0
    fi

    if [[ -f "$TARGET_ZSHRC" ]]; then
        local stamp backup
        stamp="$(date +%Y%m%d-%H%M%S)"
        backup="${TARGET_ZSHRC}.pre-migrate.${stamp}.bak"
        cp "$TARGET_ZSHRC" "$backup"
        log_info "Backed up existing ~/.zshrc to $backup"
    fi

    install -m 0644 "$ZSHRC_TEMPLATE" "$TARGET_ZSHRC"
    log_ok "Installed $TARGET_ZSHRC"
}

# Import ~/.bash_history into ~/.zsh_history in zsh extended_history format:
#   - Strips NUL bytes (from unclean shutdowns) and trailing CR
#   - Preserves original bash `#<epoch>` timestamps when present
#   - Deduplicates against existing entries in ~/.zsh_history (safe to re-run)
#   - Never modifies or deletes ~/.bash_history
import_bash_history() {
    [[ "$IMPORT_HISTORY" -eq 1 ]] || return 0

    if [[ ! -r "$BASH_HIST" ]]; then
        log_warn "No readable bash history at $BASH_HIST; skipping history import."
        return 0
    fi

    if [[ "$DRY_RUN" -eq 1 ]]; then
        log_info "[dry-run] Would import deduplicated history from $BASH_HIST into $ZSH_HIST"
        return 0
    fi

    local now_ts
    now_ts="$(date +%s)"
    mkdir -p "$(dirname "$ZSH_HIST")"
    touch "$ZSH_HIST"
    chmod 600 "$ZSH_HIST" 2>/dev/null || true

    local imported_count=0
    imported_count="$(awk -v now_ts="$now_ts" -v zsh_hist="$ZSH_HIST" '
        function normalize(s) {
            gsub(/\r$/, "", s)
            gsub(/[[:space:]]+/, " ", s)
            sub(/^ /, "", s)
            sub(/ $/, "", s)
            return s
        }
        BEGIN {
            # Seed seen map from existing ~/.zsh_history (supports both extended and plain format).
            while ((getline zline < zsh_hist) > 0) {
                cmd = zline
                if (cmd ~ /^:[[:space:]]*[0-9]+:[0-9]+;/) {
                    sub(/^:[[:space:]]*[0-9]+:[0-9]+;/, "", cmd)
                }
                key = normalize(cmd)
                if (key != "") seen[key] = 1
            }
            close(zsh_hist)
            pending_ts = ""
            count = 0
        }
        {
            line = $0
            gsub(/\r$/, "", line)
            if (line ~ /^#[0-9]+$/) {
                pending_ts = substr(line, 2)
                next
            }
            key = normalize(line)
            if (key == "" || (key in seen)) {
                pending_ts = ""
                next
            }
            seen[key] = 1
            ts = (pending_ts != "" ? pending_ts : now_ts)
            pending_ts = ""
            printf ": %s:0;%s\n", ts, line >> zsh_hist
            count++
        }
        END {
            close(zsh_hist)
            print count
        }
    ' < <(tr -d '\000' < "$BASH_HIST"))"

    log_ok "Imported $imported_count new command(s) from $BASH_HIST into $ZSH_HIST"
}

switch_login_shell() {
    [[ "$DO_CHSH" -eq 1 ]] || {
        log_info "Skipped changing login shell (--no-chsh). Test zsh anytime by running: zsh"
        return 0
    }

    local zsh_bin current_shell
    zsh_bin="$(command -v zsh 2>/dev/null || true)"
    if [[ -z "$zsh_bin" ]]; then
        if [[ "$DRY_RUN" -eq 1 ]]; then
            log_info "[dry-run] Would set login shell to zsh via chsh"
            return 0
        fi
        log_err "zsh binary not found in PATH."
        exit 1
    fi

    current_shell="$(getent passwd "$(id -un)" 2>/dev/null | cut -d: -f7 || printf '%s' "${SHELL:-}")"
    if [[ "$current_shell" == "$zsh_bin" ]]; then
        log_ok "Login shell is already $zsh_bin."
        return 0
    fi

    if [[ "$DRY_RUN" -eq 1 ]]; then
        log_info "[dry-run] Would ensure $zsh_bin is in /etc/shells and run: chsh -s $zsh_bin"
        return 0
    fi

    if [[ -r /etc/shells ]] && ! grep -qxF "$zsh_bin" /etc/shells; then
        log_info "Adding $zsh_bin to /etc/shells..."
        printf '%s\n' "$zsh_bin" | run_root tee -a /etc/shells >/dev/null
    fi

    log_info "Changing default login shell to $zsh_bin (you may be prompted for your password)..."
    chsh -s "$zsh_bin"
    log_ok "Default login shell changed to $zsh_bin"
}

main() {
    parse_args "$@"
    install_zsh_and_plugins
    install_zshrc
    import_bash_history
    switch_login_shell

    printf '\n================================================================\n'
    printf '  Migration to zsh complete!\n'
    printf '================================================================\n'
    printf '  - Start zsh now:            exec zsh\n'
    printf '  - Existing aliases:         ~/.bash_aliases is sourced automatically\n'
    printf '  - Machine-local overrides:  add them to ~/.zshrc.local\n'
    printf '  - Roll back anytime:        chsh -s "%s"\n' "$(command -v bash)"
    printf '  (Your original ~/.bashrc and ~/.bash_history were left untouched.)\n\n'
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
