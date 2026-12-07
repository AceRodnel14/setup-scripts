# shellcheck shell=bash
# bashrc-snippet.sh - sourced from ~/.bashrc by setup-scripts
# Provides PATH setup, dynamic WSL terminal tab title, and auto-venv support.

_create_wsl_prepend_path() {
    local dir="$1"
    [ -d "$dir" ] || return 0
    case ":$PATH:" in
        *":$dir:"*) ;;
        *) PATH="$dir:$PATH" ;;
    esac
}

_create_wsl_prepend_path "/usr/local/go/bin"
_create_wsl_prepend_path "$HOME/go/bin"
_create_wsl_prepend_path "$HOME/.local/bin"
export PATH
unset -f _create_wsl_prepend_path

# Dynamically set terminal tab/window title to the WSL distro name.
_create_wsl_set_title() {
    case "${WT_SESSION:+wt}:${TERM:-}" in
        wt:*|*:xterm*|*:rxvt*|*:alacritty|*:ghostty*|*:wezterm|*:foot*|*:tmux*|*:screen*)
            if [ -n "${WSL_DISTRO_NAME:-}" ]; then
                printf '\033]0;%s\007' "$WSL_DISTRO_NAME"
            else
                printf '\033]0;%s@%s\007' "${USER:-$(id -un)}" "${HOSTNAME:-$(hostname -s)}"
            fi
            ;;
    esac
}

case ";${PROMPT_COMMAND:-};" in
    *";_create_wsl_set_title;"*) ;;
    *)
        if [ -n "${PROMPT_COMMAND:-}" ]; then
            PROMPT_COMMAND="_create_wsl_set_title;${PROMPT_COMMAND}"
        else
            PROMPT_COMMAND="_create_wsl_set_title"
        fi
        ;;
esac

# Auto-activate default ~/.venv and switch to per-project .venv on cd.
export VIRTUAL_ENV_DISABLE_PROMPT=1
if [ -r "$HOME/.config/setup-scripts/auto-venv.sh" ]; then
    # shellcheck source=/dev/null
    . "$HOME/.config/setup-scripts/auto-venv.sh"
fi

# Interactive helpers (`update`, `install`, `install-tools`) and fnm (Node.js).
if [ -r "$HOME/.config/setup-scripts/helpers.sh" ]; then
    # shellcheck source=/dev/null
    . "$HOME/.config/setup-scripts/helpers.sh"
fi
