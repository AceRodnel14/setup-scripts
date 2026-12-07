# shellcheck shell=bash
# auto-venv.sh - automatic Python virtual environment switcher for zsh and bash.
#
# Behavior:
#   - On shell startup, directory change, or after creating a project .venv:
#     1. Walks upward from $PWD (stopping above $HOME) looking for .venv/bin/activate.
#     2. If found, activates that project's .venv automatically.
#     3. Otherwise, activates the default user venv (~/.venv) automatically so
#        `python`, `python3`, `pip`, and `uv` work immediately without `source`.
#   - Respects manually activated virtualenvs: if you explicitly activate another
#     venv, auto-venv will not override it until you deactivate it.
#   - Exports AUTO_VENV_LABEL (empty for default ~/.venv, project dir name for a
#     project .venv, or venv basename for a manual venv) for clean prompts.

AUTO_VENV_DEFAULT="${AUTO_VENV_DEFAULT:-$HOME/.venv}"
_AUTO_VENV_MANAGED=""

_auto_venv_find_project() {
    local dir="$PWD"
    local default_real="$AUTO_VENV_DEFAULT"

    while [ -n "$dir" ]; do
        if [ -f "$dir/.venv/bin/activate" ] && [ "$dir/.venv" != "$default_real" ]; then
            printf '%s\n' "$dir/.venv"
            return 0
        fi
        # Stop walking once we reach $HOME or filesystem root.
        if [ "$dir" = "$HOME" ] || [ "$dir" = "/" ]; then
            break
        fi
        dir="${dir%/*}"
        [ -z "$dir" ] && dir="/"
    done
    return 1
}

_auto_venv_update_label() {
    if [ -z "${VIRTUAL_ENV:-}" ]; then
        AUTO_VENV_LABEL=""
    elif [ "$VIRTUAL_ENV" = "$AUTO_VENV_DEFAULT" ]; then
        AUTO_VENV_LABEL=""
    elif [ "${VIRTUAL_ENV##*/}" = ".venv" ]; then
        local parent="${VIRTUAL_ENV%/.venv}"
        AUTO_VENV_LABEL="${parent##*/}"
    else
        AUTO_VENV_LABEL="${VIRTUAL_ENV##*/}"
    fi
    export AUTO_VENV_LABEL
}

_auto_venv_sync() {
    # If the user manually activated a venv we do not manage, leave it alone.
    if [ -n "${VIRTUAL_ENV:-}" ] && [ "$VIRTUAL_ENV" != "$_AUTO_VENV_MANAGED" ]; then
        _auto_venv_update_label
        return 0
    fi

    local target=""
    if target="$(_auto_venv_find_project)"; then
        :
    elif [ -f "$AUTO_VENV_DEFAULT/bin/activate" ]; then
        target="$AUTO_VENV_DEFAULT"
    fi

    if [ -n "$target" ]; then
        if [ "${VIRTUAL_ENV:-}" != "$target" ]; then
            if [ -n "${VIRTUAL_ENV:-}" ] && type deactivate >/dev/null 2>&1; then
                deactivate >/dev/null 2>&1 || true
            fi
            # shellcheck source=/dev/null
            VIRTUAL_ENV_DISABLE_PROMPT=1 . "$target/bin/activate"
            _AUTO_VENV_MANAGED="$target"
        fi
    else
        if [ -n "${VIRTUAL_ENV:-}" ] && [ "$VIRTUAL_ENV" = "$_AUTO_VENV_MANAGED" ]; then
            if type deactivate >/dev/null 2>&1; then
                deactivate >/dev/null 2>&1 || true
            fi
            _AUTO_VENV_MANAGED=""
        fi
    fi

    _auto_venv_update_label
}

# Helper to create a project-local .venv using uv and activate it immediately.
mkvenv() {
    if ! command -v uv >/dev/null 2>&1; then
        printf 'mkvenv: uv is not installed\n' >&2
        return 1
    fi
    if [ "$#" -gt 0 ]; then
        uv venv --seed --python "$1" .venv || return $?
    else
        uv venv --seed .venv || return $?
    fi
    _auto_venv_sync
}

# Register shell hooks and run once immediately on shell startup.
if [ -n "${ZSH_VERSION:-}" ]; then
    autoload -Uz add-zsh-hook
    add-zsh-hook chpwd _auto_venv_sync
    add-zsh-hook precmd _auto_venv_sync
elif [ -n "${BASH_VERSION:-}" ]; then
    case ";${PROMPT_COMMAND:-};" in
        *";_auto_venv_sync;"*) ;;
        *)
            if [ -n "${PROMPT_COMMAND:-}" ]; then
                PROMPT_COMMAND="_auto_venv_sync;${PROMPT_COMMAND}"
            else
                PROMPT_COMMAND="_auto_venv_sync"
            fi
            ;;
    esac
fi

_auto_venv_sync
