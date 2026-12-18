#!/usr/bin/env bash
# verify.sh - Verify which setup-scripts tools are installed AND properly configured,
# and optionally prompt to fix any installed-but-unconfigured items (such as
# preinstalled openssh-server missing hardening, missing user groups, etc.).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_SCRIPT="$SCRIPT_DIR/install-tools.sh"

CHECK_ONLY=0
FIX_ALL=0
DRY_RUN=0
REQUESTED_TOOLS=()

ALL_TOOLS=(
    ssh-server
    docker
    incus
    kvm
    ca-certs
    chrome
    python-uv
    zsh
    go
    node
    terraform
    aws
    claude
    kiro
    antigravity
    codex
    code
    pio
)

OK_COUNT=0
WARN_COUNT=0
MISS_COUNT=0
WARN_TOOLS=()      # entries: id|reason

log_info() { printf '\033[1;34m[INFO]\033[0m  %s\n' "$*"; }
log_ok()   { printf '\033[1;32m[OK]\033[0m    %-12s %s\n' "$1" "$2"; }
log_warn() { printf '\033[1;33m[WARN]\033[0m  %-12s %s\n' "$1" "$2"; }
log_miss() { printf '\033[0;90m[MISS]\033[0m  %-12s %s\n' "$1" "$2"; }
log_err()  { printf '\033[1;31m[ERR]\033[0m   %s\n' "$*" >&2; }

usage() {
    cat <<'EOF'
Usage: verify.sh [options] [tool ...]
   or: verify-setup [options] [tool ...]

Checks whether managed tools are installed AND properly configured on this
machine, then prompts to fix any installed tools that are missing configuration
(e.g. preinstalled openssh-server without setup-scripts hardening, missing
group memberships, missing Incus Web UI or Docker+Incus coexistence rules).

Tools not installed at all are shown as [MISS] and skipped during fixes.

Options:
  --check-only, --no-fix   Print status report only (exit 1 if any [WARN])
  --fix-all                Fix all [WARN] items without y/N prompts
  --dry-run                Preview fix actions without modifying the system
  -h, --help               Show this help
EOF
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --check-only|--no-fix) CHECK_ONLY=1; shift ;;
            --fix-all)             FIX_ALL=1; shift ;;
            --dry-run)             DRY_RUN=1; shift ;;
            -h|--help)             usage; exit 0 ;;
            -*)
                log_err "Unknown option: $1"
                usage >&2
                exit 1
                ;;
            *)
                REQUESTED_TOOLS+=("${1,,}")
                shift
                ;;
        esac
    done
}

prompt_yes_no() {
    local msg="$1" def="${2:-y}" hint reply=""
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

record_ok() {
    OK_COUNT=$((OK_COUNT + 1))
    log_ok "$1" "$2"
}

record_warn() {
    WARN_COUNT=$((WARN_COUNT + 1))
    WARN_TOOLS+=("${1}|${2}")
    log_warn "$1" "$2"
}

record_miss() {
    MISS_COUNT=$((MISS_COUNT + 1))
    log_miss "$1" "$2"
}

join_by() {
    local sep="$1"
    shift
    local out="" item
    for item in "$@"; do
        if [[ -z "$out" ]]; then
            out="$item"
        else
            out="${out}${sep}${item}"
        fi
    done
    printf '%s' "$out"
}

# Returns 0 if current user is root or listed in group (active session OR /etc/group).
# Sets GROUP_NEEDS_RELOGIN=1 if listed in /etc/group but not yet in active session.
GROUP_NEEDS_RELOGIN=0
user_in_group() {
    local grp="$1"
    GROUP_NEEDS_RELOGIN=0
    if [[ "$(id -u)" -eq 0 ]]; then
        return 0
    fi
    if id -nG 2>/dev/null | tr ' ' '\n' | grep -qx "$grp"; then
        return 0
    fi
    local cur_user
    cur_user="$(id -un)"
    if getent group "$grp" 2>/dev/null | awk -F: '{print $4}' | tr ',' '\n' | grep -qx "$cur_user"; then
        GROUP_NEEDS_RELOGIN=1
        return 0
    fi
    return 1
}

systemd_active() {
    [[ -d /run/systemd/system ]] && command -v systemctl >/dev/null 2>&1
}

check_ssh_server() {
    if ! command -v sshd >/dev/null 2>&1 && [[ ! -x /usr/sbin/sshd ]]; then
        record_miss "ssh-server" "not installed"
        return 0
    fi

    local conf="/etc/ssh/sshd_config.d/99-setup-scripts.conf"
    local issues=()
    local allow_users="" pw_auth=""

    if [[ ! -f "$conf" ]]; then
        issues+=("not hardened (missing $conf)")
    else
        if ! grep -Eq '^[[:space:]]*PermitRootLogin[[:space:]]+no' "$conf" 2>/dev/null; then
            issues+=("PermitRootLogin no missing in $conf")
        fi
        allow_users="$(awk '/^[[:space:]]*AllowUsers[[:space:]]+/ {$1=""; sub(/^[[:space:]]+/, ""); print}' "$conf" 2>/dev/null | head -n 1 || true)"
        if [[ -z "$allow_users" ]]; then
            issues+=("AllowUsers missing in $conf")
        fi
        pw_auth="$(awk '/^[[:space:]]*PasswordAuthentication[[:space:]]+/ {print $2}' "$conf" 2>/dev/null | head -n 1 || true)"
    fi

    if systemd_active; then
        if ! systemctl is-active --quiet ssh 2>/dev/null && ! systemctl is-active --quiet sshd 2>/dev/null; then
            issues+=("ssh service not active")
        fi
    fi

    if [[ ${#issues[@]} -gt 0 ]]; then
        record_warn "ssh-server" "installed, needs config: $(join_by '; ' "${issues[@]}")"
    else
        local auth_label="password+key"
        [[ "$pw_auth" == "no" ]] && auth_label="key-only"
        record_ok "ssh-server" "hardened (PermitRootLogin=no, AllowUsers=$allow_users, auth=$auth_label)"
    fi
}

check_docker() {
    if ! command -v docker >/dev/null 2>&1; then
        record_miss "docker" "not installed"
        return 0
    fi

    local issues=()
    local notes=()

    if ! docker compose version >/dev/null 2>&1; then
        issues+=("docker compose plugin missing")
    fi

    if ! user_in_group docker; then
        issues+=("user '$(id -un)' not in docker group")
    elif [[ "$GROUP_NEEDS_RELOGIN" -eq 1 ]]; then
        notes+=("re-login for docker group")
    fi

    if systemd_active; then
        if ! systemctl is-active --quiet docker 2>/dev/null && \
           ! systemctl is-active --quiet docker.socket 2>/dev/null && \
           ! docker info >/dev/null 2>&1; then
            issues+=("docker.service not active")
        fi
    fi

    # Check Docker + Incus/KVM bridge coexistence drop-in if either is also installed.
    if command -v incus >/dev/null 2>&1 || command -v virsh >/dev/null 2>&1; then
        if [[ ! -f /etc/systemd/system/docker.service.d/99-setup-scripts-coexist.conf ]]; then
            issues+=("missing Docker + Incus/KVM DOCKER-USER coexistence rules")
        fi
    fi

    if [[ ${#issues[@]} -gt 0 ]]; then
        record_warn "docker" "installed, needs config: $(join_by '; ' "${issues[@]}")"
    else
        local ver
        ver="$(docker --version 2>/dev/null | sed 's/Docker version //; s/,.*//' || echo 'installed')"
        if [[ ${#notes[@]} -gt 0 ]]; then
            record_ok "docker" "v${ver} + compose (${notes[*]})"
        else
            record_ok "docker" "v${ver} + compose"
        fi
    fi
}

check_incus() {
    if ! command -v incus >/dev/null 2>&1; then
        record_miss "incus" "not installed"
        return 0
    fi

    local issues=()
    local notes=()

    if command -v dpkg >/dev/null 2>&1 && ! dpkg -s incus-ui-canonical >/dev/null 2>&1; then
        issues+=("incus-ui-canonical Web UI not installed")
    fi

    if ! user_in_group incus-admin; then
        issues+=("user '$(id -un)' not in incus-admin group")
    elif [[ "$GROUP_NEEDS_RELOGIN" -eq 1 ]]; then
        notes+=("re-login for incus-admin group")
    fi

    if systemd_active; then
        if ! systemctl is-active --quiet incus.socket 2>/dev/null && ! systemctl is-active --quiet incus.service 2>/dev/null; then
            issues+=("incus.socket not active")
        fi
    fi

    local https_addr=""
    if [[ "$(id -u)" -eq 0 ]] || id -nG 2>/dev/null | tr ' ' '\n' | grep -qx "incus-admin"; then
        https_addr="$(incus config get core.https_address 2>/dev/null || true)"
        if [[ -z "$https_addr" ]]; then
            issues+=("core.https_address not set for local Web UI")
        elif [[ "$https_addr" != 127.0.0.1:* && "$https_addr" != "[::1]:"* && "$https_addr" != localhost:* ]]; then
            notes+=("Web UI bound to $https_addr (non-localhost)")
        else
            notes+=("Web UI: https://${https_addr}")
        fi
    fi

    if [[ ${#issues[@]} -gt 0 ]]; then
        record_warn "incus" "installed, needs config: $(join_by '; ' "${issues[@]}")"
    else
        local ver
        ver="$(incus version 2>/dev/null | head -n 1 || echo 'installed')"
        if [[ ${#notes[@]} -gt 0 ]]; then
            record_ok "incus" "${ver} ($(join_by ', ' "${notes[@]}"))"
        else
            record_ok "incus" "${ver}"
        fi
    fi
}

check_kvm() {
    if ! command -v virsh >/dev/null 2>&1 && ! command -v virt-manager >/dev/null 2>&1; then
        record_miss "kvm" "not installed"
        return 0
    fi

    local issues=()
    local notes=()

    command -v virt-manager >/dev/null 2>&1 || issues+=("virt-manager not installed")
    command -v virsh >/dev/null 2>&1 || issues+=("libvirt-clients (virsh) not installed")

    if ! user_in_group libvirt; then
        issues+=("user '$(id -un)' not in libvirt group")
    elif [[ "$GROUP_NEEDS_RELOGIN" -eq 1 ]]; then
        notes+=("re-login for libvirt group")
    fi

    if ! user_in_group kvm; then
        issues+=("user '$(id -un)' not in kvm group")
    fi

    if [[ ! -d /var/lib/libvirt/images ]]; then
        issues+=("/var/lib/libvirt/images directory missing")
    fi

    if systemd_active; then
        if ! systemctl is-active --quiet libvirtd 2>/dev/null; then
            issues+=("libvirtd not active")
        fi
        if systemctl is-active --quiet libvirtd-tcp.socket 2>/dev/null || systemctl is-active --quiet libvirtd-tls.socket 2>/dev/null; then
            issues+=("libvirt TCP/TLS socket is active (expected local-only)")
        fi
    fi

    if [[ ! -e /dev/kvm ]]; then
        notes+=("/dev/kvm not present")
    fi

    if [[ ${#issues[@]} -gt 0 ]]; then
        record_warn "kvm" "installed, needs config: $(join_by '; ' "${issues[@]}")"
    else
        if [[ ${#notes[@]} -gt 0 ]]; then
            record_ok "kvm" "virt-manager + libvirt local-only, pool /var/lib/libvirt/images ($(join_by ', ' "${notes[@]}"))"
        else
            record_ok "kvm" "virt-manager + libvirt local-only, pool /var/lib/libvirt/images"
        fi
    fi
}

check_ca_certs() {
    local custom_count=0
    if [[ -d /usr/local/share/ca-certificates ]]; then
        custom_count="$(find /usr/local/share/ca-certificates -maxdepth 1 -type f -name '*.crt' 2>/dev/null | wc -l | tr -d ' ')"
    fi

    local has_certutil=0
    command -v certutil >/dev/null 2>&1 && has_certutil=1

    if [[ "$has_certutil" -eq 0 && "$custom_count" -eq 0 ]]; then
        record_miss "ca-certs" "no custom CA certs or libnss3-tools installed"
        return 0
    fi

    if [[ "$has_certutil" -eq 0 && "$custom_count" -gt 0 ]]; then
        record_warn "ca-certs" "${custom_count} custom CA(s) in OS store, but libnss3-tools (certutil) missing for Chrome"
    else
        record_ok "ca-certs" "ca-certificates + libnss3-tools (${custom_count} custom CA(s) in /usr/local/share/ca-certificates)"
    fi
}

check_chrome() {
    local bin=""
    if command -v google-chrome-stable >/dev/null 2>&1; then
        bin="google-chrome-stable"
    elif command -v google-chrome >/dev/null 2>&1; then
        bin="google-chrome"
    elif command -v chromium >/dev/null 2>&1; then
        bin="chromium"
    elif command -v chromium-browser >/dev/null 2>&1; then
        bin="chromium-browser"
    fi

    if [[ -z "$bin" ]]; then
        record_miss "chrome" "not installed"
        return 0
    fi

    local def_note=""
    if command -v xdg-settings >/dev/null 2>&1; then
        local def_browser
        def_browser="$(xdg-settings get default-web-browser 2>/dev/null || true)"
        if [[ "$def_browser" == *chrome* || "$def_browser" == *chromium* ]]; then
            def_note=" (default browser)"
        fi
    fi
    record_ok "chrome" "${bin}${def_note}"
}

check_python_uv() {
    local has_uv=0 has_venv=0 has_hook=0
    command -v uv >/dev/null 2>&1 && has_uv=1
    [[ -d "$HOME/.venv" ]] && has_venv=1
    [[ -r "$HOME/.config/setup-scripts/auto-venv.sh" ]] && has_hook=1

    if [[ "$has_uv" -eq 0 && "$has_venv" -eq 0 ]]; then
        record_miss "python-uv" "not installed"
        return 0
    fi

    local issues=()
    [[ "$has_uv" -eq 0 ]] && issues+=("uv not installed")
    [[ "$has_venv" -eq 0 ]] && issues+=("default ~/.venv missing")
    [[ "$has_hook" -eq 0 ]] && issues+=("auto-venv.sh hook not installed")

    if [[ ${#issues[@]} -gt 0 ]]; then
        record_warn "python-uv" "partially configured: $(join_by '; ' "${issues[@]}")"
    else
        local uv_ver py_ver
        uv_ver="$(uv --version 2>/dev/null | awk '{print $2}' || echo 'installed')"
        py_ver="$("$HOME/.venv/bin/python" --version 2>/dev/null | awk '{print $2}' || echo 'ready')"
        record_ok "python-uv" "uv ${uv_ver}, Python ${py_ver} (~/.venv + auto-venv)"
    fi
}

check_zsh() {
    if ! command -v zsh >/dev/null 2>&1; then
        record_miss "zsh" "not installed"
        return 0
    fi

    local issues=()
    [[ ! -f "$HOME/.zshrc" ]] && issues+=("$HOME/.zshrc missing")

    local login_sh
    login_sh="$(getent passwd "$(id -un)" 2>/dev/null | cut -d: -f7 || printf '%s' "${SHELL:-}")"
    if [[ "$(basename "$login_sh")" != "zsh" ]]; then
        issues+=("login shell is '$login_sh' (not zsh)")
    fi

    if [[ ${#issues[@]} -gt 0 ]]; then
        record_warn "zsh" "installed, needs config: $(join_by '; ' "${issues[@]}")"
    else
        local zver
        zver="$(zsh --version 2>/dev/null | awk '{print $2}' || echo 'installed')"
        record_ok "zsh" "v${zver} (default login shell + ~/.zshrc)"
    fi
}

check_pio() {
    if ! command -v pio >/dev/null 2>&1; then
        record_miss "pio" "not installed"
        return 0
    fi

    local issues=()
    [[ ! -f /etc/udev/rules.d/99-platformio-udev.rules ]] && issues+=("99-platformio-udev.rules missing")
    if ! user_in_group dialout; then
        issues+=("user '$(id -un)' not in dialout group")
    fi

    if [[ ${#issues[@]} -gt 0 ]]; then
        record_warn "pio" "installed, needs config: $(join_by '; ' "${issues[@]}")"
    else
        record_ok "pio" "installed + udev rules + serial groups"
    fi
}

check_simple_tool() {
    local id="$1" bin="$2"
    if command -v "$bin" >/dev/null 2>&1; then
        record_ok "$id" "installed ($(command -v "$bin"))"
    else
        record_miss "$id" "not installed"
    fi
}

check_tool() {
    local tool="$1"
    case "$tool" in
        ssh-server)  check_ssh_server ;;
        docker)      check_docker ;;
        incus)       check_incus ;;
        kvm)         check_kvm ;;
        ca-certs)    check_ca_certs ;;
        chrome)      check_chrome ;;
        python-uv)   check_python_uv ;;
        zsh)         check_zsh ;;
        pio)         check_pio ;;
        go)
            if command -v go >/dev/null 2>&1 || [[ -x /usr/local/go/bin/go ]]; then
                local gbin
                gbin="$(command -v go 2>/dev/null || printf '/usr/local/go/bin/go')"
                record_ok "go" "$("$gbin" version 2>/dev/null | awk '{print $3}' || echo 'installed')"
            else
                record_miss "go" "not installed"
            fi
            ;;
        node)
            if command -v fnm >/dev/null 2>&1 && (command -v node >/dev/null 2>&1 || fnm list 2>/dev/null | grep -q 'v[0-9]'); then
                local nver
                nver="$(node --version 2>/dev/null || echo 'installed via fnm')"
                record_ok "node" "${nver} (fnm)"
            else
                record_miss "node" "not installed"
            fi
            ;;
        terraform)   check_simple_tool "terraform" "terraform" ;;
        aws)         check_simple_tool "aws" "aws" ;;
        claude)      check_simple_tool "claude" "claude" ;;
        kiro)        check_simple_tool "kiro" "kiro-cli" ;;
        antigravity) check_simple_tool "antigravity" "agy" ;;
        codex)       check_simple_tool "codex" "codex" ;;
        code)        check_simple_tool "code" "code" ;;
        *)
            log_err "Unknown tool: '$tool'"
            exit 1
            ;;
    esac
}

main() {
    parse_args "$@"
    export PATH="$HOME/.local/bin:/usr/local/go/bin:$HOME/go/bin:$HOME/.local/share/fnm:$PATH"

    local targets=()
    if [[ ${#REQUESTED_TOOLS[@]} -gt 0 ]]; then
        targets=("${REQUESTED_TOOLS[@]}")
    else
        targets=("${ALL_TOOLS[@]}")
    fi

    printf '\n================================================================\n'
    printf '  setup-scripts verification report (user: %s)\n' "$(id -un)"
    printf '================================================================\n\n'

    local t
    for t in "${targets[@]}"; do
        check_tool "$t"
    done

    printf '\n----------------------------------------------------------------\n'
    printf '  Summary: %d OK, %d need attention, %d not installed\n' "$OK_COUNT" "$WARN_COUNT" "$MISS_COUNT"
    printf -- '----------------------------------------------------------------\n'

    if [[ "$WARN_COUNT" -eq 0 ]]; then
        log_info "All installed tools are properly configured."
        exit 0
    fi

    if [[ "$CHECK_ONLY" -eq 1 ]]; then
        exit 1
    fi

    if [[ ! -x "$INSTALL_SCRIPT" ]]; then
        log_err "install-tools.sh not found at $INSTALL_SCRIPT"
        exit 1
    fi

    local to_fix=()
    local entry id reason
    if [[ "$FIX_ALL" -eq 1 ]]; then
        for entry in "${WARN_TOOLS[@]}"; do
            IFS='|' read -r id _ <<<"$entry"
            to_fix+=("$id")
        done
    else
        printf '\nInstalled tools that need configuration:\n'
        for entry in "${WARN_TOOLS[@]}"; do
            IFS='|' read -r id reason <<<"$entry"
            if prompt_yes_no "Fix / configure '${id}' (${reason})?" "y"; then
                to_fix+=("$id")
            fi
        done
    fi

    if [[ ${#to_fix[@]} -eq 0 ]]; then
        log_info "No fixes selected. Exiting."
        exit 0
    fi

    local fix_args=("--force")
    if [[ "$DRY_RUN" -eq 1 ]]; then
        fix_args+=("--dry-run")
    fi

    for id in "${to_fix[@]}"; do
        log_info "Configuring '${id}' via install-tools.sh..."
        "$INSTALL_SCRIPT" "${fix_args[@]}" "$id"
    done
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
