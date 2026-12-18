# shellcheck shell=bash
# helpers.sh - interactive shell functions (`update`, `install`, `install-tools`)
# and fnm (Node.js) initialization for zsh and bash.
#
# Resolves scripts from ~/setup-scripts/scripts first (so `git pull`
# updates them automatically), falling back to ~/.config/setup-scripts/scripts.

_setup_scripts_dir() {
    if [ -d "$HOME/setup-scripts/scripts" ]; then
        printf '%s\n' "$HOME/setup-scripts/scripts"
    elif [ -d "$HOME/.config/setup-scripts/scripts" ]; then
        printf '%s\n' "$HOME/.config/setup-scripts/scripts"
    else
        return 1
    fi
}

# Initialize fnm (Fast Node Manager) if installed.
if command -v fnm >/dev/null 2>&1; then
    if [ -n "${ZSH_VERSION:-}" ]; then
        eval "$(fnm env --use-on-cd --shell zsh)"
    elif [ -n "${BASH_VERSION:-}" ]; then
        eval "$(fnm env --use-on-cd --shell bash)"
    fi
fi

# `update` -> sudo apt update && sudo apt -y upgrade
# `update python|go|node [version]` -> install/switch runtime version
update() {
    local scripts_dir
    if ! scripts_dir="$(_setup_scripts_dir)" || [ ! -x "$scripts_dir/update.sh" ]; then
        printf 'update: update.sh not found in ~/setup-scripts/scripts or ~/.config/setup-scripts/scripts\n' >&2
        return 1
    fi

    "$scripts_dir/update.sh" "$@"
    local rc=$?
    [ "$rc" -eq 0 ] || return "$rc"

    # Refresh the current shell immediately so version switches take effect without restarting.
    case "${1:-}" in
        python)
            if type _auto_venv_sync >/dev/null 2>&1; then
                if [ -n "${VIRTUAL_ENV:-}" ] && [ "$VIRTUAL_ENV" = "${_AUTO_VENV_MANAGED:-}" ] && type deactivate >/dev/null 2>&1; then
                    deactivate >/dev/null 2>&1 || true
                    _AUTO_VENV_MANAGED=""
                fi
                _auto_venv_sync
            fi
            ;;
        node)
            if command -v fnm >/dev/null 2>&1; then
                fnm use default >/dev/null 2>&1 || true
            fi
            ;;
        go)
            if [ -n "${ZSH_VERSION:-}" ]; then
                rehash 2>/dev/null || true
            else
                hash -r 2>/dev/null || true
            fi
            ;;
    esac
}

# `install-tools [flags]` -> interactive installer for missing tools/scripts
install-tools() {
    local scripts_dir
    if ! scripts_dir="$(_setup_scripts_dir)" || [ ! -x "$scripts_dir/install-tools.sh" ]; then
        printf 'install-tools: install-tools.sh not found in ~/setup-scripts/scripts or ~/.config/setup-scripts/scripts\n' >&2
        return 1
    fi
    "$scripts_dir/install-tools.sh" "$@"
}

# `verify-setup [flags] [tool ...]` -> verify installed tools/configs & prompt to fix issues
verify-setup() {
    local scripts_dir
    if ! scripts_dir="$(_setup_scripts_dir)" || [ ! -x "$scripts_dir/verify.sh" ]; then
        printf 'verify-setup: verify.sh not found in ~/setup-scripts/scripts or ~/.config/setup-scripts/scripts\n' >&2
        return 1
    fi
    "$scripts_dir/verify.sh" "$@"
}

# Safe interactive wrapper for `install`:
#   - `install` (no arguments): opens the missing-tools wizard.
#   - `install <args>`: passes straight through to GNU /usr/bin/install so
#     standard commands like `install -m 0755 src dst` never break.
install() {
    if [ "$#" -eq 0 ]; then
        install-tools "$@"
    else
        command install "$@"
    fi
}
