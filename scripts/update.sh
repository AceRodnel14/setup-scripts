#!/usr/bin/env bash
# update.sh - System and runtime version updater/switcher for WSL.
#
# Usage:
#   update.sh                      -> sudo apt-get update && sudo apt-get -y upgrade
#   update.sh python [version]     -> install/switch Python via uv + refresh ~/.venv
#   update.sh go [version]         -> install/switch Go via /usr/local/go-versions symlink
#   update.sh node [version]       -> install/switch Node.js via fnm (default: lts)

set -euo pipefail

DRY_RUN=0
DELETE_OLD="ask"   # ask | yes | no
TOOL=""
TARGET_VER=""
TMP_DIR=""

log_info() { printf '\033[1;34m[INFO]\033[0m  %s\n' "$*"; }
log_ok()   { printf '\033[1;32m[OK]\033[0m    %s\n' "$*"; }
log_warn() { printf '\033[1;33m[WARN]\033[0m  %s\n' "$*" >&2; }
log_err()  { printf '\033[1;31m[ERR]\033[0m   %s\n' "$*" >&2; }

cleanup() {
    if [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]]; then
        rm -rf "$TMP_DIR"
    fi
}
trap cleanup EXIT

usage() {
    cat <<'EOF'
Usage: update [tool] [version] [options]

Commands:
  update                    Run `sudo apt-get update && sudo apt-get -y upgrade`
  update python [version]   Install or switch Python via uv and update ~/.venv
  update go [version]       Install or switch Go (/usr/local/go-versions + symlink)
  update node [version]     Install or switch Node.js via fnm (default: lts)

Options:
  --dry-run                 Show actions without modifying the system
  --keep-old                Keep previous runtime version without prompting (default on prompt)
  --delete-old              Delete previous runtime version without prompting
  -h, --help                Show this help
EOF
}

prompt_default() {
    local msg="$1" def="$2" reply=""
    read -r -p "${msg} [${def}]: " reply || true
    if [[ -z "${reply// }" ]]; then
        printf '%s\n' "$def"
    else
        printf '%s\n' "$reply"
    fi
}

prompt_yes_no() {
    local msg="$1" def="${2:-n}" hint reply=""
    if [[ "$def" == "y" ]]; then hint="Y/n"; else hint="y/N"; fi
    while true; do
        read -r -p "${msg} [${hint}]: " reply || true
        reply="${reply:-$def}"
        case "${reply,,}" in
            y|yes) return 0 ;;
            n|no)  return 1 ;;
            *)     printf 'Please answer y or n.\n' ;;
        esac
    done
}

should_delete_old() {
    local label="$1"
    case "$DELETE_OLD" in
        yes) return 0 ;;
        no)  return 1 ;;
        ask) prompt_yes_no "Delete previous ${label}?" "n" ;;
    esac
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

validate_ver() {
    local v="$1"
    if [[ ! "$v" =~ ^[A-Za-z0-9._+-]+$ ]]; then
        log_err "Invalid version string: '$v'"
        exit 1
    fi
}

# ---------------------------------------------------------------- apt update & upgrade
update_system() {
    log_info "Running sudo apt-get update && sudo apt-get -y upgrade..."
    run_root apt-get update
    run_root apt-get -y upgrade
    log_ok "System packages updated."
}

# ---------------------------------------------------------------- Python (uv + ~/.venv)
update_python() {
    if ! command -v uv >/dev/null 2>&1; then
        log_err "uv is not installed. Run 'install' (or install-tools) to install Python + uv first."
        exit 1
    fi

    local default_venv="${AUTO_VENV_DEFAULT:-$HOME/.venv}"
    local old_ver="" old_real="" old_is_uv=0
    if [[ -x "$default_venv/bin/python" ]]; then
        old_ver="$("$default_venv/bin/python" -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}.{sys.version_info.micro}")' 2>/dev/null || true)"
        old_real="$(readlink -f "$default_venv/bin/python" 2>/dev/null || true)"
        if [[ "$old_real" == *"/uv/python/"* ]]; then
            old_is_uv=1
        fi
    fi

    printf '\nCurrent default venv (~/.venv) Python: %s\n' "${old_ver:-none}"
    printf 'Installed Python versions (uv):\n'
    uv python list --only-installed 2>/dev/null || true
    printf '\n'

    local ver="$TARGET_VER"
    if [[ -z "$ver" ]]; then
        ver="$(prompt_default "Python version to install/switch to (e.g. 3.14, 3.13, 3.12, or 'latest')" "latest")"
    fi
    validate_ver "$ver"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        log_info "[dry-run] Would run: uv python install ${ver}"
        log_info "[dry-run] Would recreate $default_venv with Python ${ver}"
        if [[ -n "$old_ver" && "$old_is_uv" -eq 1 ]]; then
            log_info "[dry-run] Would ask whether to delete previous uv Python ($old_ver) [default: N]"
        fi
        return 0
    fi

    local py_flag=()
    if [[ "$ver" == "latest" ]]; then
        log_info "Installing latest CPython via uv..."
        uv python install
        # Pick the highest uv-managed cpython installed.
        local latest_bin=""
        latest_bin="$(uv python find --managed-python 2>/dev/null || true)"
        if [[ -n "$latest_bin" ]]; then
            py_flag=(--python "$latest_bin")
        fi
    else
        log_info "Installing Python ${ver} via uv..."
        uv python install "$ver"
        py_flag=(--python "$ver")
    fi

    log_info "Updating default virtualenv ($default_venv)..."
    uv venv --seed --clear "${py_flag[@]}" "$default_venv"

    local new_ver=""
    new_ver="$("$default_venv/bin/python" -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}.{sys.version_info.micro}")' 2>/dev/null || true)"
    log_ok "Default venv (~/.venv) is now using Python ${new_ver:-$ver}."

    # Offer to refresh current project's .venv if inside one.
    if [[ -d "$PWD/.venv" && "$PWD/.venv" != "$default_venv" ]]; then
        if [[ "$DELETE_OLD" == "ask" ]] && prompt_yes_no "Also recreate current project's .venv ($PWD/.venv) with Python ${new_ver:-$ver}?" "n"; then
            uv venv --seed --clear "${py_flag[@]}" "$PWD/.venv"
            log_ok "Recreated $PWD/.venv with Python ${new_ver:-$ver}. Run 'uv sync' if this project uses pyproject.toml."
        fi
    fi

    if [[ -n "$old_ver" && -n "$new_ver" && "$old_ver" != "$new_ver" && "$old_is_uv" -eq 1 ]]; then
        if should_delete_old "uv Python version ($old_ver)"; then
            uv python uninstall "$old_ver" || log_warn "Could not uninstall Python $old_ver"
            log_ok "Removed previous Python $old_ver."
        else
            log_info "Kept Python $old_ver cached in uv for quick switching later."
        fi
    fi
}

# ---------------------------------------------------------------- Go (/usr/local/go-versions + symlink)
update_go() {
    local arch_raw arch_go
    arch_raw="$(uname -m)"
    case "$arch_raw" in
        x86_64|amd64)  arch_go="amd64" ;;
        aarch64|arm64) arch_go="arm64" ;;
        *) log_err "Unsupported architecture: $arch_raw"; exit 1 ;;
    esac

    local versions_dir="/usr/local/go-versions"
    local old_ver=""
    if [[ -x /usr/local/go/bin/go ]]; then
        old_ver="$(/usr/local/go/bin/go env GOVERSION 2>/dev/null | sed 's/^go//' || true)"
    elif command -v go >/dev/null 2>&1; then
        old_ver="$(go env GOVERSION 2>/dev/null | sed 's/^go//' || true)"
    fi

    printf '\nCurrent active Go version: %s\n' "${old_ver:-none}"
    if [[ -d "$versions_dir" ]]; then
        printf 'Installed Go versions in %s:\n' "$versions_dir"
        find "$versions_dir" -mindepth 1 -maxdepth 1 -type d -printf '  - %f\n' | sort || true
    fi
    printf '\n'

    local ver="$TARGET_VER"
    if [[ -z "$ver" ]]; then
        ver="$(prompt_default "Go version to install/switch to (e.g. 1.24.2 or 'latest')" "latest")"
    fi
    validate_ver "$ver"

    if [[ "$ver" == "latest" ]]; then
        if [[ "$DRY_RUN" -eq 1 ]]; then
            ver="latest"
        else
            ver="$(curl -fsSL "https://go.dev/VERSION?m=text" | head -n 1 | sed 's/^go//')"
        fi
    else
        ver="${ver#go}"
    fi

    local target_dir="${versions_dir}/go${ver}"
    if [[ "$DRY_RUN" -eq 1 ]]; then
        log_info "[dry-run] Would install/switch Go to $target_dir and point /usr/local/go -> $target_dir"
        if [[ -n "$old_ver" && "$old_ver" != "$ver" ]]; then
            log_info "[dry-run] Would ask whether to delete previous Go version ($old_ver) [default: N]"
        fi
        return 0
    fi

    run_root mkdir -p "$versions_dir"

    # Migrate legacy non-symlink /usr/local/go into /usr/local/go-versions/go<old_ver> before switching.
    if [[ -d /usr/local/go && ! -L /usr/local/go ]]; then
        local legacy_ver="${old_ver:-legacy}"
        local legacy_dir="${versions_dir}/go${legacy_ver}"
        if [[ ! -d "$legacy_dir" ]]; then
            log_info "Migrating existing /usr/local/go to $legacy_dir..."
            run_root mv /usr/local/go "$legacy_dir"
        else
            run_root rm -rf /usr/local/go
        fi
    fi

    if [[ -d "$target_dir" ]]; then
        log_info "Go ${ver} is already installed at ${target_dir}; switching immediately."
    else
        TMP_DIR="$(mktemp -d)"
        local tarball="go${ver}.linux-${arch_go}.tar.gz"
        local url="https://go.dev/dl/${tarball}"
        log_info "Downloading ${url}..."
        curl -fsSL "$url" -o "$TMP_DIR/$tarball"
        mkdir -p "$TMP_DIR/extract"
        tar -C "$TMP_DIR/extract" -xzf "$TMP_DIR/$tarball"
        run_root mv "$TMP_DIR/extract/go" "$target_dir"
    fi

    run_root ln -sfn "$target_dir" /usr/local/go
    log_ok "Active Go version is now $(/usr/local/go/bin/go version)."

    if [[ -n "$old_ver" && "$old_ver" != "$ver" && -d "${versions_dir}/go${old_ver}" ]]; then
        if should_delete_old "Go version ($old_ver)"; then
            run_root rm -rf "${versions_dir}/go${old_ver}"
            log_ok "Removed previous Go $old_ver."
        else
            log_info "Kept Go $old_ver in ${versions_dir}/go${old_ver} for quick switching later."
        fi
    fi
}

# ---------------------------------------------------------------- Node.js (fnm)
update_node() {
    export PATH="$HOME/.local/bin:$HOME/.local/share/fnm:$PATH"
    if ! command -v fnm >/dev/null 2>&1; then
        if [[ "$DRY_RUN" -eq 1 ]]; then
            log_info "[dry-run] fnm not found; would install fnm to ~/.local/bin first"
        else
            log_info "fnm not found; installing fnm to ~/.local/bin..."
            mkdir -p "$HOME/.local/bin"
            curl -fsSL https://fnm.vercel.app/install | bash -s -- --install-dir "$HOME/.local/bin" --skip-shell
        fi
    fi

    local old_ver=""
    if command -v fnm >/dev/null 2>&1; then
        old_ver="$(fnm list 2>/dev/null | awk '/default/ { for (i=1; i<=NF; i++) if ($i ~ /^v[0-9]/) { print $i; exit } }' || true)"
        if [[ -z "$old_ver" ]] && command -v node >/dev/null 2>&1; then
            old_ver="$(node -v 2>/dev/null || true)"
        fi
    fi

    printf '\nCurrent default Node.js version: %s\n' "${old_ver:-none}"
    if command -v fnm >/dev/null 2>&1; then
        printf 'Installed Node.js versions (fnm):\n'
        fnm list 2>/dev/null || true
    fi
    printf '\n'

    local ver="$TARGET_VER"
    if [[ -z "$ver" ]]; then
        ver="$(prompt_default "Node.js version to install/switch to (e.g. lts, 26, 24, 24.11.0)" "lts")"
    fi
    validate_ver "$ver"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        log_info "[dry-run] Would run fnm install ${ver} and set fnm default"
        if [[ -n "$old_ver" ]]; then
            log_info "[dry-run] Would ask whether to delete previous Node version ($old_ver) [default: N]"
        fi
        return 0
    fi

    local target_spec="$ver"
    if [[ "$ver" == "lts" || "$ver" == "latest" ]]; then
        log_info "Installing current Active LTS Node.js via fnm..."
        fnm install --lts
        # Resolve the newly installed LTS version.
        target_spec="lts-latest"
    else
        log_info "Installing Node.js ${ver} via fnm..."
        fnm install "$ver"
    fi

    fnm default "$target_spec"
    local new_ver=""
    new_ver="$(fnm list 2>/dev/null | awk '/default/ { for (i=1; i<=NF; i++) if ($i ~ /^v[0-9]/) { print $i; exit } }' || true)"
    log_ok "Default Node.js version is now ${new_ver:-$ver}."

    if [[ -n "$old_ver" && -n "$new_ver" && "$old_ver" != "$new_ver" && "$old_ver" == v* ]]; then
        if should_delete_old "Node.js version ($old_ver)"; then
            fnm uninstall "$old_ver" || log_warn "Could not uninstall Node $old_ver"
            log_ok "Removed previous Node.js $old_ver."
        else
            log_info "Kept Node.js $old_ver in fnm for quick switching later (fnm use $old_ver)."
        fi
    fi
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --dry-run)    DRY_RUN=1; shift ;;
            --keep-old)   DELETE_OLD="no"; shift ;;
            --delete-old) DELETE_OLD="yes"; shift ;;
            -h|--help)    usage; exit 0 ;;
            -*)
                log_err "Unknown option: $1"
                usage >&2
                exit 1
                ;;
            *)
                if [[ -z "$TOOL" ]]; then
                    TOOL="${1,,}"
                elif [[ -z "$TARGET_VER" ]]; then
                    TARGET_VER="$1"
                else
                    log_err "Unexpected argument: $1"
                    usage >&2
                    exit 1
                fi
                shift
                ;;
        esac
    done
}

main() {
    parse_args "$@"
    case "$TOOL" in
        "")     update_system ;;
        python) update_python ;;
        go)     update_go ;;
        node)   update_node ;;
        *)
            log_err "Unsupported update target: '$TOOL' (supported: python, go, node, or no args for apt update/upgrade)"
            exit 1
            ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
