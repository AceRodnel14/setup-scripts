#!/usr/bin/env bash
# install-tools.sh - Interactive installer for tools and sibling setup-scripts
# that are not yet installed on this machine.
#
# Works on both newly created WSLs and already-built machines.
# Only displays and prompts for tools that are currently missing.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROVISION_SCRIPT="$SCRIPT_DIR/provision.sh"

# Locate repo root (for discovering custom scripts under extras/<name>/install.sh or <name>/install.sh).
REPO_ROOT=""
if [[ -d "$HOME/setup-scripts/scripts" ]]; then
    REPO_ROOT="$HOME/setup-scripts"
elif [[ -f "$SCRIPT_DIR/../create-wsl.ps1" ]]; then
    REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
fi

DRY_RUN=0
LIST_ONLY=0
INSTALL_ALL=0
FORCE_RECONFIG=0
REQUESTED_TOOLS=()

# Managed tool catalog: id|label|version_flag|default_ver
CATALOG=(
    "chrome|Google Chrome (or Chromium on arm64)||"
    "go|Go toolchain|--go-version|latest"
    "python-uv|Python + uv + auto-venv (~/.venv)|--python-version|latest"
    "node|Node.js (via fnm, Active LTS)|--node-version|lts"
    "terraform|HashiCorp Terraform|--terraform-version|latest"
    "aws|AWS CLI v2|--aws-version|latest"
    "claude|Claude Code CLI|--claude-version|latest"
    "kiro|Kiro CLI|--kiro-version|latest"
    "antigravity|Antigravity CLI (agy)||"
    "codex|OpenAI Codex CLI|--codex-version|latest"
    "code|VS Code CLI (code)||"
    "docker|Native Docker Engine + CLI + Compose||"
    "ssh-server|OpenSSH Server (no root login, user allowlist, key/password)||"
    "incus|Incus (LXC/VMs + local Web UI on 127.0.0.1:1443 via Zabbly)||"
    "kvm|KVM + libvirt + virt-manager (local-only VMs, /var/lib/libvirt/images)||"
    "ca-certs|Custom CA Certificates (OS store + Chrome NSS for self-hosted HTTPS)||"
    "pio|PlatformIO (pio) + udev rules + serial groups|--pio-version|latest"
    "zsh|Zsh + plugins + portable .zshrc||"
)

log_info() { printf '\033[1;34m[INFO]\033[0m  %s\n' "$*"; }
log_ok()   { printf '\033[1;32m[OK]\033[0m    %s\n' "$*"; }
log_warn() { printf '\033[1;33m[WARN]\033[0m  %s\n' "$*" >&2; }
log_err()  { printf '\033[1;31m[ERR]\033[0m   %s\n' "$*" >&2; }

usage() {
    cat <<'EOF'
Usage: install-tools [options] [tool ...]
   or: install                    (interactive shell wrapper with no arguments)

Detects which tools and sibling setup-scripts are NOT yet installed on this
machine, hides everything already present, and prompts to install what you want.

Options:
  --list          Print missing tools/scripts and exit
  --all           Select all missing tools without individual y/N prompts
  --force         Re-run/reconfigure specified tool(s) even if already installed
  --dry-run       Preview actions without installing anything
  -h, --help      Show this help
EOF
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

prompt_default() {
    local msg="$1" def="$2" reply=""
    read -r -p "${msg} [${def}]: " reply || true
    if [[ -z "${reply// }" ]]; then
        printf '%s\n' "$def"
    else
        printf '%s\n' "$reply"
    fi
}

is_tool_installed() {
    local tool="$1"
    export PATH="$HOME/.local/bin:/usr/local/go/bin:$HOME/go/bin:$HOME/.local/share/fnm:$PATH"
    case "$tool" in
        chrome)
            command -v google-chrome >/dev/null 2>&1 || \
            command -v google-chrome-stable >/dev/null 2>&1 || \
            command -v chromium >/dev/null 2>&1 || \
            command -v chromium-browser >/dev/null 2>&1
            ;;
        go)
            command -v go >/dev/null 2>&1 || [[ -x /usr/local/go/bin/go ]]
            ;;
        python-uv)
            command -v uv >/dev/null 2>&1 && [[ -d "$HOME/.venv" ]]
            ;;
        node)
            command -v fnm >/dev/null 2>&1 && (command -v node >/dev/null 2>&1 || fnm list 2>/dev/null | grep -q 'v[0-9]')
            ;;
        terraform)   command -v terraform >/dev/null 2>&1 ;;
        aws)         command -v aws >/dev/null 2>&1 ;;
        claude)      command -v claude >/dev/null 2>&1 ;;
        kiro)        command -v kiro-cli >/dev/null 2>&1 ;;
        antigravity) command -v agy >/dev/null 2>&1 ;;
        codex)       command -v codex >/dev/null 2>&1 ;;
        code)        command -v code >/dev/null 2>&1 ;;
        docker)      command -v docker >/dev/null 2>&1 ;;
        ssh-server)
            (command -v sshd >/dev/null 2>&1 || [[ -x /usr/sbin/sshd ]]) && \
            [[ -f /etc/ssh/sshd_config.d/99-setup-scripts.conf ]]
            ;;
        incus)       command -v incus >/dev/null 2>&1 ;;
        kvm)         command -v virt-manager >/dev/null 2>&1 && command -v virsh >/dev/null 2>&1 ;;
        ca-certs)    return 1 ;; # Always allow installing/adding custom CA certs
        pio)         command -v pio >/dev/null 2>&1 ;;
        zsh)         command -v zsh >/dev/null 2>&1 && [[ -f "$HOME/.zshrc" ]] ;;
        *)           return 1 ;;
    esac
}

discover_missing_sibling_scripts() {
    MISSING_SIBLINGS=()
    [[ -n "$REPO_ROOT" && -d "$REPO_ROOT" ]] || return 0

    local search_roots=("$REPO_ROOT")
    [[ -d "$REPO_ROOT/extras" ]] && search_roots+=("$REPO_ROOT/extras")

    local base dir name script check_script
    for base in "${search_roots[@]}"; do
        for dir in "$base"/*/; do
            [[ -d "$dir" ]] || continue
            name="$(basename "$dir")"
            case "$name" in
                scripts|templates|tests|extras|.*) continue ;;
            esac
            script="${dir}install.sh"
            [[ -f "$script" ]] || continue

            # Optional check hook: if is-installed.sh exists and exits 0, hide it.
            check_script="${dir}is-installed.sh"
            if [[ -x "$check_script" ]] && "$check_script" >/dev/null 2>&1; then
                continue
            fi
            MISSING_SIBLINGS+=("${name}|${script}")
        done
    done
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --list)    LIST_ONLY=1; shift ;;
            --all)     INSTALL_ALL=1; shift ;;
            --force|--reconfigure) FORCE_RECONFIG=1; shift ;;
            --dry-run) DRY_RUN=1; shift ;;
            -h|--help) usage; exit 0 ;;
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

main() {
    parse_args "$@"

    if [[ ! -x "$PROVISION_SCRIPT" ]]; then
        log_err "provision.sh not found at $PROVISION_SCRIPT"
        exit 1
    fi

    # Collect only tools that are NOT yet installed.
    local missing_catalog=()
    local entry id label vflag vdef
    for entry in "${CATALOG[@]}"; do
        IFS='|' read -r id label vflag vdef <<<"$entry"
        if ! is_tool_installed "$id"; then
            missing_catalog+=("$entry")
        fi
    done

    discover_missing_sibling_scripts

    if [[ ${#missing_catalog[@]} -eq 0 && ${#MISSING_SIBLINGS[@]} -eq 0 && "$FORCE_RECONFIG" -eq 0 ]]; then
        log_ok "All managed tools and setup scripts are already installed."
        exit 0
    fi

    if [[ "$LIST_ONLY" -eq 1 ]]; then
        printf 'Not yet installed:\n'
        for entry in "${missing_catalog[@]}"; do
            IFS='|' read -r id label _ _ <<<"$entry"
            printf '  %-14s %s\n' "$id" "$label"
        done
        for entry in "${MISSING_SIBLINGS[@]}"; do
            IFS='|' read -r id label <<<"$entry"
            printf '  %-14s [script] %s\n' "$id" "$label"
        done
        exit 0
    fi

    local selected_tools=()
    local selected_siblings=()
    local version_args=()
    local extra_prov_args=()

    if [[ ${#REQUESTED_TOOLS[@]} -gt 0 ]]; then
        local req found
        local search_catalog=()
        if [[ "$FORCE_RECONFIG" -eq 1 ]]; then
            search_catalog=("${CATALOG[@]}")
        else
            search_catalog=("${missing_catalog[@]}")
        fi
        for req in "${REQUESTED_TOOLS[@]}"; do
            found=0
            for entry in "${search_catalog[@]}"; do
                IFS='|' read -r id _ _ _ <<<"$entry"
                if [[ "$id" == "$req" ]]; then
                    selected_tools+=("$entry")
                    found=1
                    break
                fi
            done
            if [[ "$found" -eq 0 ]]; then
                for entry in "${MISSING_SIBLINGS[@]}"; do
                    IFS='|' read -r id _ <<<"$entry"
                    if [[ "$id" == "$req" ]]; then
                        selected_siblings+=("$entry")
                        found=1
                        break
                    fi
                done
            fi
            if [[ "$found" -eq 0 ]]; then
                if is_tool_installed "$req"; then
                    log_info "'$req' is already installed; skipping."
                else
                    log_err "Unknown tool or script: '$req'"
                    exit 1
                fi
            fi
        done
    else
        printf '\nTools/scripts not yet installed on this machine:\n'
        for entry in "${missing_catalog[@]}"; do
            IFS='|' read -r id label _ _ <<<"$entry"
            printf '  - %-13s %s\n' "$id" "$label"
        done
        for entry in "${MISSING_SIBLINGS[@]}"; do
            IFS='|' read -r id label <<<"$entry"
            printf '  - %-13s [script] %s\n' "$id" "$label"
        done
        printf '\n'

        if [[ "$INSTALL_ALL" -eq 1 ]]; then
            selected_tools=("${missing_catalog[@]}")
            selected_siblings=("${MISSING_SIBLINGS[@]}")
        else
            for entry in "${missing_catalog[@]}"; do
                IFS='|' read -r id label _ _ <<<"$entry"
                if prompt_yes_no "Install ${label}?" "n"; then
                    selected_tools+=("$entry")
                fi
            done
            for entry in "${MISSING_SIBLINGS[@]}"; do
                IFS='|' read -r id label <<<"$entry"
                if prompt_yes_no "Run additional setup script '${id}' (${label})?" "n"; then
                    selected_siblings+=("$entry")
                fi
            done
        fi
    fi

    if [[ ${#selected_tools[@]} -eq 0 && ${#selected_siblings[@]} -eq 0 ]]; then
        log_info "Nothing selected. Exiting."
        exit 0
    fi

    # Optional version pinning for selected version-pinnable tools (interactive only).
    if [[ ${#selected_tools[@]} -gt 0 && "$INSTALL_ALL" -eq 0 && ${#REQUESTED_TOOLS[@]} -eq 0 ]]; then
        local has_pinnable=0
        for entry in "${selected_tools[@]}"; do
            IFS='|' read -r _ _ vflag _ <<<"$entry"
            [[ -n "$vflag" ]] && has_pinnable=1
        done
        if [[ "$has_pinnable" -eq 1 ]] && prompt_yes_no "Pin specific versions for any selected tools (otherwise latest/LTS)?" "n"; then
            for entry in "${selected_tools[@]}"; do
                IFS='|' read -r id label vflag vdef <<<"$entry"
                if [[ -n "$vflag" ]]; then
                    local chosen
                    chosen="$(prompt_default "  Version for ${id}" "$vdef")"
                    version_args+=("$vflag" "$chosen")
                fi
            done
        fi
    fi

    # Tool-specific interactive prompts (Chrome default browser, SSH server config, Incus channel).
    local run_tool_prompts=0
    if [[ ${#selected_tools[@]} -gt 0 && "$INSTALL_ALL" -eq 0 ]]; then
        if [[ ${#REQUESTED_TOOLS[@]} -eq 0 ]] || [[ -t 0 && "$DRY_RUN" -eq 0 ]]; then
            run_tool_prompts=1
        fi
    fi
    if [[ "$run_tool_prompts" -eq 1 ]]; then
        for entry in "${selected_tools[@]}"; do
            IFS='|' read -r id _ _ _ <<<"$entry"
            case "$id" in
                chrome)
                    if prompt_yes_no "Set Google Chrome (or Chromium) as the default web browser?" "n"; then
                        extra_prov_args+=("--set-chrome-default")
                    fi
                    ;;
                ssh-server)
                    local cur_user ssh_users valid_users u
                    cur_user="$(id -un)"
                    while true; do
                        if [[ "$cur_user" != "root" ]]; then
                            ssh_users="$(prompt_default "Allowed SSH username(s) (space-separated, root is disabled)" "$cur_user")"
                        else
                            read -r -p "Allowed non-root SSH username(s) (space-separated): " ssh_users || true
                        fi
                        ssh_users="${ssh_users//,/ }"
                        valid_users=1
                        if [[ -z "${ssh_users// /}" ]]; then
                            printf 'Please enter at least one non-root username.\n'
                            valid_users=0
                        else
                            for u in $ssh_users; do
                                if [[ "$u" == "root" ]]; then
                                    printf "Root SSH login is disabled; do not include 'root'.\n"
                                    valid_users=0
                                    break
                                fi
                                if [[ ! "$u" =~ ^[a-z_][a-z0-9_-]*[$]?$ ]]; then
                                    printf "Invalid Linux username: '%s'\n" "$u"
                                    valid_users=0
                                    break
                                fi
                            done
                        fi
                        [[ "$valid_users" -eq 1 ]] && break
                    done
                    extra_prov_args+=("--ssh-allow-users" "$ssh_users")

                    if prompt_yes_no "Allow BOTH password and SSH key authentication (choose 'n' for SSH key only)?" "y"; then
                        extra_prov_args+=("--ssh-password-auth")
                    else
                        extra_prov_args+=("--ssh-key-only")
                    fi

                    if prompt_yes_no "Generate ed25519 SSH key in the allowed user's ~/.ssh/ and add it to authorized_keys?" "y"; then
                        extra_prov_args+=("--create-ssh-key" "--ssh-authorize-key")
                    fi
                    ;;
                incus)
                    local incus_ch incus_port
                    while true; do
                        incus_ch="$(prompt_default "Incus Zabbly channel (stable or lts-6.0)" "stable")"
                        if [[ "$incus_ch" == "stable" || "$incus_ch" == "lts-6.0" ]]; then
                            break
                        fi
                        printf "Please enter 'stable' or 'lts-6.0'.\n"
                    done
                    while true; do
                        incus_port="$(prompt_default "Incus Web UI port (localhost-only, 127.0.0.1:<port>)" "1443")"
                        if [[ "$incus_port" =~ ^[0-9]+$ ]] && (( incus_port >= 1 && incus_port <= 65535 )); then
                            break
                        fi
                        printf "Please enter a valid port number (1-65535).\n"
                    done
                    extra_prov_args+=("--incus-channel" "$incus_ch" "--incus-ui-port" "$incus_port")
                    ;;
                ca-certs)
                    local cert_path=""
                    while true; do
                        read -r -p "Path to CA cert file (.crt/.pem) or folder (leave blank for tools only / done): " cert_path || true
                        cert_path="${cert_path#"${cert_path%%[![:space:]]*}"}"
                        cert_path="${cert_path%"${cert_path##*[![:space:]]}"}"
                        [[ -z "$cert_path" ]] && break
                        cert_path="${cert_path/#\~/$HOME}"
                        if [[ -f "$cert_path" || -d "$cert_path" ]]; then
                            extra_prov_args+=("--ca-cert" "$cert_path")
                            if ! prompt_yes_no "Add another CA certificate file or folder?" "n"; then
                                break
                            fi
                        else
                            printf "Path not found: '%s'. Please try again or leave blank.\n" "$cert_path"
                        fi
                    done
                    ;;
            esac
        done
    fi

    # Run provision.sh for selected core/optional tools only (without touching existing ones).
    if [[ ${#selected_tools[@]} -gt 0 ]]; then
        local want_zsh=0
        local prov_args=(
            "--user" "$(id -un)"
            "--no-update"
            "--no-wsl-conf"
            "--without-setup-scripts"
            "--without-chrome"
            "--without-go"
            "--without-python-uv"
            "--without-node"
            "--without-terraform"
            "--without-aws"
            "--without-claude"
            "--without-kiro"
            "--without-antigravity"
            "--without-codex"
            "--without-code"
            "--without-docker"
            "--without-ssh-server"
            "--without-incus"
            "--without-kvm"
            "--without-ca-certs"
            "--without-pio"
        )
        for entry in "${selected_tools[@]}"; do
            IFS='|' read -r id _ _ _ <<<"$entry"
            if [[ "$id" == "zsh" ]]; then
                want_zsh=1
            else
                prov_args+=("--with-${id}")
            fi
        done

        if [[ "$want_zsh" -eq 1 ]]; then
            prov_args+=("--shell" "zsh")
        else
            prov_args+=("--no-shell-config")
        fi

        if [[ ${#version_args[@]} -gt 0 ]]; then
            prov_args+=("${version_args[@]}")
        fi
        if [[ ${#extra_prov_args[@]} -gt 0 ]]; then
            prov_args+=("${extra_prov_args[@]}")
        fi
        if [[ "$DRY_RUN" -eq 1 ]]; then
            prov_args+=("--dry-run")
        fi

        "$PROVISION_SCRIPT" "${prov_args[@]}"
    fi

    # Run any selected sibling setup-scripts/*/install.sh
    local ran_siblings=()
    for entry in "${selected_siblings[@]}"; do
        IFS='|' read -r id script_path <<<"$entry"
        if [[ "$DRY_RUN" -eq 1 ]]; then
            log_info "[dry-run] Would run sibling script: bash $script_path"
        else
            log_info "Running sibling script '${id}' ($script_path)..."
            bash "$script_path"
        fi
        ran_siblings+=("${id} (${script_path})")
    done

    if [[ ${#ran_siblings[@]} -gt 0 ]]; then
        printf '\n================================================================\n'
        printf '  Additional setup scripts summary\n'
        printf '================================================================\n'
        local sib
        for sib in "${ran_siblings[@]}"; do
            printf '  [OK]   %s\n' "$sib"
        done
        printf '\n'
    fi
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
