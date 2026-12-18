#!/usr/bin/env bash
# test_provision.sh - Lint and functional tests for setup-scripts Linux scripts and templates.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROVISION="$ROOT_DIR/scripts/provision.sh"
UPDATE_SCRIPT="$ROOT_DIR/scripts/update.sh"
INSTALL_SCRIPT="$ROOT_DIR/scripts/install-tools.sh"
VERIFY_SCRIPT="$ROOT_DIR/scripts/verify.sh"
MIGRATE_SCRIPT="$ROOT_DIR/scripts/migrate-bash-to-zsh.sh"
AUTO_VENV="$ROOT_DIR/templates/auto-venv.sh"
ZSHRC="$ROOT_DIR/templates/zshrc"
BASHRC_SNIPPET="$ROOT_DIR/templates/bashrc-snippet.sh"
HELPERS="$ROOT_DIR/templates/helpers.sh"

TMP_TEST="$(mktemp -d)"
cleanup() { rm -rf "$TMP_TEST"; }
trap cleanup EXIT

pass() { printf '[PASS] %s\n' "$*"; }
fail() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }

# 1. Syntax checks
bash -n "$PROVISION"
bash -n "$UPDATE_SCRIPT"
bash -n "$INSTALL_SCRIPT"
bash -n "$VERIFY_SCRIPT"
bash -n "$MIGRATE_SCRIPT"
bash -n "$AUTO_VENV"
bash -n "$BASHRC_SNIPPET"
bash -n "$HELPERS"
bash -n "$0"
pass "bash -n syntax checks"

if command -v zsh >/dev/null 2>&1; then
    zsh -n "$ZSHRC"
    zsh -n "$AUTO_VENV"
    zsh -n "$HELPERS"
    pass "zsh -n syntax checks"
fi

# 2. Shellcheck (when installed)
if command -v shellcheck >/dev/null 2>&1; then
    shellcheck -s bash "$PROVISION" "$UPDATE_SCRIPT" "$INSTALL_SCRIPT" "$VERIFY_SCRIPT" "$MIGRATE_SCRIPT" "$BASHRC_SNIPPET" "$HELPERS" "$0"
    shellcheck -s bash "$AUTO_VENV"
    pass "shellcheck passed"
fi

# 3. provision.sh --help & --dry-run tests
"$PROVISION" --help >/dev/null
pass "provision.sh --help"

dry_out="$("$PROVISION" --dry-run --user testuser --shell zsh --with-docker --with-pio --create-ssh-key --go-version 1.24.2 --python-version 3.13 --terraform-version 1.11.4)"
grep -q "docker-ce" <<<"$dry_out" || fail "dry-run missing docker"
grep -q "platformio (latest)" <<<"$dry_out" || fail "dry-run missing platformio"
grep -q "go (1.24.2)" <<<"$dry_out" || fail "dry-run missing pinned Go version"
grep -q "terraform (1.11.4)" <<<"$dry_out" || fail "dry-run missing pinned Terraform version"
grep -q "ssh-key (ed25519" <<<"$dry_out" || fail "dry-run missing ssh-key"
pass "provision.sh --dry-run with flags & version pins"

# 3b. Host/VM tools dry-run (Chrome default, SSH server, Incus, KVM + virt-manager, coexistence)
host_dry="$("$PROVISION" --dry-run --user testuser --with-chrome --set-chrome-default --with-docker --with-incus --incus-channel lts-6.0 --incus-ui-port 1443 --with-kvm --with-ssh-server --ssh-allow-users alice --create-ssh-key --ssh-authorize-key)"
grep -q "default-browser" <<<"$host_dry" || fail "host dry-run missing default-browser"
grep -q "openssh-server (PermitRootLogin=no, AllowUsers=alice, auth=password + SSH key)" <<<"$host_dry" || fail "host dry-run missing openssh-server config"
grep -q "ssh-key (ed25519 + authorized_keys for alice)" <<<"$host_dry" || fail "host dry-run missing authorized ssh-key for alice"
grep -q "incus (lts-6.0 + Web UI on https://127.0.0.1:1443)" <<<"$host_dry" || fail "host dry-run missing incus + local Web UI"
grep -q "127.0.0.1:1443" <<<"$host_dry" || fail "host dry-run missing 127.0.0.1:1443 binding"
grep -q "kvm + libvirt + virt-manager (local-only, pool: /var/lib/libvirt/images)" <<<"$host_dry" || fail "host dry-run missing kvm + virt-manager"
grep -q "container-coexistence (Docker + Incus/KVM DOCKER-USER rules)" <<<"$host_dry" || fail "host dry-run missing Docker + Incus/KVM coexistence"
grep -q "Access & Next Steps:" <<<"$host_dry" || fail "host dry-run missing Access & Next Steps summary section"
grep -q "Incus Web UI (local-only): open https://127.0.0.1:1443" <<<"$host_dry" || fail "host dry-run missing Incus Web UI access URL in summary"
grep -q "KVM / virt-manager (local-only): launch 'virt-manager'" <<<"$host_dry" || fail "host dry-run missing virt-manager access info in summary"
grep -q "SSH Server: connect via 'ssh alice@<host-ip>'" <<<"$host_dry" || fail "host dry-run missing SSH access info in summary"

ssh_keyonly_dry="$("$PROVISION" --dry-run --user testuser --with-ssh-server --ssh-allow-users bob --ssh-key-only)"
grep -q "auth=SSH key only" <<<"$ssh_keyonly_dry" || fail "ssh-key-only dry-run missing key-only auth mode"

# Custom CA certs dry-run (directory with .crt + .pem, tools-only mode, and missing path failure)
MOCK_CA_DIR="$TMP_TEST/mock-certs"
mkdir -p "$MOCK_CA_DIR"
printf -- '-----BEGIN CERTIFICATE-----\nFAKECERT1\n-----END CERTIFICATE-----\n' > "$MOCK_CA_DIR/homelab-root.crt"
printf -- '-----BEGIN CERTIFICATE-----\nFAKECERT2\n-----END CERTIFICATE-----\n' > "$MOCK_CA_DIR/internal-ca.pem"
ca_dry="$("$PROVISION" --dry-run --user testuser --ca-cert "$MOCK_CA_DIR")"
grep -q "homelab-root.crt" <<<"$ca_dry" || fail "ca-certs dry-run missing homelab-root.crt"
grep -q "internal-ca.crt" <<<"$ca_dry" || fail "ca-certs dry-run did not normalize .pem to .crt"
grep -q "ca-certs (2 custom CA(s) + OS store + Chrome NSS)" <<<"$ca_dry" || fail "ca-certs dry-run summary mismatch"

ca_tools_dry="$("$PROVISION" --dry-run --user testuser --with-ca-certs)"
grep -q "ca-certs (ca-certificates + libnss3-tools)" <<<"$ca_tools_dry" || fail "ca-certs tools-only dry-run mismatch"

if "$PROVISION" --dry-run --user testuser --ca-cert "$TMP_TEST/does-not-exist.crt" >/dev/null 2>&1; then
    fail "provision.sh should fail when --ca-cert path does not exist"
fi
pass "provision.sh --dry-run for host/VM tools (Chrome default, SSH server, Incus, KVM, coexistence, CA certs)"

if "$PROVISION" --dry-run --shell fish >/dev/null 2>&1; then
    fail "provision.sh should reject invalid --shell fish"
fi
if "$PROVISION" --dry-run --go-version "1.24;rm -rf /" >/dev/null 2>&1; then
    fail "provision.sh should reject unsafe version string"
fi
if "$PROVISION" --dry-run --with-ssh-server --ssh-allow-users root >/dev/null 2>&1; then
    fail "provision.sh should reject root in --ssh-allow-users"
fi
if "$PROVISION" --dry-run --with-ssh-server --ssh-allow-users "alice,root" >/dev/null 2>&1; then
    fail "provision.sh should reject root inside comma-separated --ssh-allow-users"
fi
if "$PROVISION" --dry-run --with-ssh-server --ssh-allow-users "alice;rm -rf /" >/dev/null 2>&1; then
    fail "provision.sh should reject unsafe username in --ssh-allow-users"
fi
if "$PROVISION" --dry-run --with-ssh-server --user root >/dev/null 2>&1; then
    fail "provision.sh should reject --with-ssh-server defaulting to root"
fi
if "$PROVISION" --dry-run --with-incus --incus-channel nightly >/dev/null 2>&1; then
    fail "provision.sh should reject invalid --incus-channel"
fi
if "$PROVISION" --dry-run --with-incus --incus-ui-port 0 >/dev/null 2>&1; then
    fail "provision.sh should reject --incus-ui-port 0"
fi
if "$PROVISION" --dry-run --with-incus --incus-ui-port 70000 >/dev/null 2>&1; then
    fail "provision.sh should reject --incus-ui-port 70000"
fi
if "$PROVISION" --dry-run --with-incus --incus-ui-port abc >/dev/null 2>&1; then
    fail "provision.sh should reject non-numeric --incus-ui-port"
fi
pass "provision.sh input validation"

# 3c. Verify non-root ensure_sudo dry-run detection when sudo is absent
if [[ "$(id -u)" -ne 0 ]]; then
    NO_SUDO_BIN="$TMP_TEST/no-sudo-bin"
    mkdir -p "$NO_SUDO_BIN"
    for cmd in bash dirname basename id uname getent hostname mktemp grep rm cut sed awk cat printf tr mkdir chmod cp mv ln touch find env; do
        cmd_path="$(command -v "$cmd" 2>/dev/null || true)"
        [[ -n "$cmd_path" ]] && ln -sf "$cmd_path" "$NO_SUDO_BIN/$cmd"
    done
    nosudo_out="$(env -i HOME="$TMP_TEST" PATH="$NO_SUDO_BIN" "$PROVISION" --dry-run --no-update --no-shell-config --without-chrome --without-go --without-python-uv --without-node --without-terraform --without-aws --without-claude --without-kiro --without-antigravity --without-codex --without-code --without-setup-scripts)"
    grep -q "without sudo; would install sudo via su" <<<"$nosudo_out" || fail "ensure_sudo dry-run did not detect missing sudo: $nosudo_out"
    pass "provision.sh non-root missing-sudo bootstrap detection test"
fi

# 4. Functional test of auto-venv.sh in bash (default ~/.venv + project .venv + manual override)
FAKE_HOME="$TMP_TEST/home"
mkdir -p "$FAKE_HOME/.venv/bin" "$FAKE_HOME/projA/.venv/bin" "$FAKE_HOME/projA/sub/dir" "$FAKE_HOME/other_venv/bin" "$FAKE_HOME/plain"

make_mock_activate() {
    local venv_dir="$1"
    cat > "$venv_dir/bin/activate" <<EOF
VIRTUAL_ENV="$venv_dir"
export VIRTUAL_ENV
deactivate() {
    unset VIRTUAL_ENV
    unset -f deactivate
}
EOF
}
make_mock_activate "$FAKE_HOME/.venv"
make_mock_activate "$FAKE_HOME/projA/.venv"
make_mock_activate "$FAKE_HOME/other_venv"

bash_venv_test=$(env -i HOME="$FAKE_HOME" PATH="$PATH" bash --noprofile --norc -c "
set -euo pipefail
cd \"\$HOME\"
source '$AUTO_VENV'
[[ \"\${VIRTUAL_ENV:-}\" == \"\$HOME/.venv\" ]] || { echo \"expected default venv, got '\${VIRTUAL_ENV:-}'\"; exit 1; }
[[ \"\${AUTO_VENV_LABEL:-}\" == \"\" ]] || { echo \"expected empty label for default venv, got '\${AUTO_VENV_LABEL:-}'\"; exit 1; }

cd \"\$HOME/projA/sub/dir\"
_auto_venv_sync
[[ \"\${VIRTUAL_ENV:-}\" == \"\$HOME/projA/.venv\" ]] || { echo \"expected projA venv, got '\${VIRTUAL_ENV:-}'\"; exit 1; }
[[ \"\${AUTO_VENV_LABEL:-}\" == \"projA\" ]] || { echo \"expected projA label, got '\${AUTO_VENV_LABEL:-}'\"; exit 1; }

cd \"\$HOME/plain\"
_auto_venv_sync
[[ \"\${VIRTUAL_ENV:-}\" == \"\$HOME/.venv\" ]] || { echo \"expected fallback to default venv, got '\${VIRTUAL_ENV:-}'\"; exit 1; }
[[ \"\${AUTO_VENV_LABEL:-}\" == \"\" ]] || { echo \"expected empty label after leaving projA, got '\${AUTO_VENV_LABEL:-}'\"; exit 1; }

# Manual override should be respected
deactivate
source \"\$HOME/other_venv/bin/activate\"
cd \"\$HOME/projA\"
_auto_venv_sync
[[ \"\${VIRTUAL_ENV:-}\" == \"\$HOME/other_venv\" ]] || { echo \"manual override was clobbered: '\${VIRTUAL_ENV:-}'\"; exit 1; }
[[ \"\${AUTO_VENV_LABEL:-}\" == \"other_venv\" ]] || { echo \"expected other_venv label, got '\${AUTO_VENV_LABEL:-}'\"; exit 1; }
echo OK
")
[[ "$bash_venv_test" == "OK" ]] || fail "bash auto-venv test failed: $bash_venv_test"
pass "auto-venv.sh functional test in bash"

# 5. Functional test of auto-venv.sh + zshrc tab title in zsh
if command -v zsh >/dev/null 2>&1; then
    zsh_test=$(env -i HOME="$FAKE_HOME" PATH="$PATH" TERM="xterm-256color" WSL_DISTRO_NAME="kali-custom" zsh -f -c "
set -euo pipefail
cd \"\$HOME\"
source '$AUTO_VENV'
[[ \"\${VIRTUAL_ENV:-}\" == \"\$HOME/.venv\" ]] || { echo \"zsh expected default venv, got '\${VIRTUAL_ENV:-}'\"; exit 1; }
cd \"\$HOME/projA/sub\"
[[ \"\${VIRTUAL_ENV:-}\" == \"\$HOME/projA/.venv\" ]] || { echo \"zsh chpwd did not switch to projA venv: '\${VIRTUAL_ENV:-}'\"; exit 1; }
[[ \"\${AUTO_VENV_LABEL:-}\" == \"projA\" ]] || { echo \"zsh expected projA label, got '\${AUTO_VENV_LABEL:-}'\"; exit 1; }
cd \"\$HOME\"
[[ \"\${VIRTUAL_ENV:-}\" == \"\$HOME/.venv\" ]] || { echo \"zsh chpwd did not switch back to default venv\"; exit 1; }
echo OK
")
    [[ "$zsh_test" == "OK" ]] || fail "zsh auto-venv test failed: $zsh_test"
    pass "auto-venv.sh functional test in zsh (including automatic chpwd hook)"

    # Verify zshrc precmd emits OSC 0 title with WSL_DISTRO_NAME
    zsh_title=$(env -i HOME="$FAKE_HOME" PATH="$PATH" TERM="xterm-256color" WSL_DISTRO_NAME="kali-custom" zsh -f -c "
source '$ZSHRC'
_prompt_precmd
" | cat -v)
    grep -Fq '^[]0;kali-custom^G' <<<"$zsh_title" || fail "zshrc did not emit expected OSC 0 WSL tab title: $zsh_title"
    pass "zshrc dynamic WSL tab title test"
fi

# 6. Verify bashrc-snippet.sh emits OSC 0 title with WSL_DISTRO_NAME
bash_title=$(env -i HOME="$FAKE_HOME" PATH="$PATH" TERM="xterm-256color" WSL_DISTRO_NAME="debian-legacy" bash --noprofile --norc -c "
source '$BASHRC_SNIPPET'
_create_wsl_set_title
" | cat -v)
grep -Fq '^[]0;debian-legacy^G' <<<"$bash_title" || fail "bashrc-snippet did not emit expected OSC 0 WSL tab title: $bash_title"
pass "bashrc-snippet.sh dynamic WSL tab title test"

# 7. Functional test of install_setup_scripts (git bundle + remote + overlay zip, zip-with-.git + live git pull, and plain zip fallback)
UPSTREAM_BARE="$TMP_TEST/upstream.git"
git init -q --bare "$UPSTREAM_BARE"

REPO_SIM="$TMP_TEST/sim-repo"
mkdir -p "$REPO_SIM/other-tool"
printf '#!/usr/bin/env bash\necho hello\n' > "$REPO_SIM/other-tool/run.sh"
chmod +x "$REPO_SIM/other-tool/run.sh"
git -C "$REPO_SIM" init -q -b main
git -C "$REPO_SIM" config user.email "test@example.com"
git -C "$REPO_SIM" config user.name "Test User"
git -C "$REPO_SIM" remote add origin "$UPSTREAM_BARE"
git -C "$REPO_SIM" add .
git -C "$REPO_SIM" commit -q -m "initial"
git -C "$REPO_SIM" push -q -u origin main
git -C "$REPO_SIM" bundle create "$TMP_TEST/repo.bundle" --all >/dev/null 2>&1

# Create an overlay zip simulating an uncommitted/untracked local script with CRLF
OVERLAY_DIR="$TMP_TEST/overlay-src"
mkdir -p "$OVERLAY_DIR/local-tool"
printf '#!/usr/bin/env bash\r\necho local-untracked\r\n' > "$OVERLAY_DIR/local-tool/extra.sh"
(cd "$OVERLAY_DIR" && python3 -m zipfile -c "$TMP_TEST/overlay.zip" local-tool)

BUNDLE_HOME="$TMP_TEST/bundle-home"
mkdir -p "$BUNDLE_HOME"
bash -c "
set -euo pipefail
source '$PROVISION'
TMP_DIR='$TMP_TEST/prov-tmp-1'
mkdir -p \"\$TMP_DIR\"
TARGET_USER=\"\$(id -un)\"
USER_HOME='$BUNDLE_HOME'
INSTALL_SETUP_SCRIPTS=1
SETUP_SCRIPTS_BUNDLE='$TMP_TEST/repo.bundle'
SETUP_SCRIPTS_REMOTE='$UPSTREAM_BARE'
SETUP_SCRIPTS_BRANCH='main'
SETUP_SCRIPTS_ZIP='$TMP_TEST/overlay.zip'
install_setup_scripts
"
[[ -d "$BUNDLE_HOME/setup-scripts/.git" ]] || fail "bundle restore missing .git"
[[ "$(git -C "$BUNDLE_HOME/setup-scripts" remote get-url origin)" == "$UPSTREAM_BARE" ]] || fail "bundle restore did not restore origin remote"
[[ -x "$BUNDLE_HOME/setup-scripts/other-tool/run.sh" ]] || fail "run.sh not executable"
[[ -x "$BUNDLE_HOME/setup-scripts/local-tool/extra.sh" ]] || fail "overlay extra.sh missing or not executable"
! grep -q $'\r' "$BUNDLE_HOME/setup-scripts/local-tool/extra.sh" || fail "CRLF not normalized in overlay extra.sh"
[[ "$("$BUNDLE_HOME/setup-scripts/local-tool/extra.sh")" == "local-untracked" ]] || fail "overlay extra.sh output mismatch"

# Push a new commit upstream and verify plain `git pull` works inside ~/setup-scripts!
printf '#!/usr/bin/env bash\necho pulled-update\n' > "$REPO_SIM/other-tool/pulled.sh"
chmod +x "$REPO_SIM/other-tool/pulled.sh"
git -C "$REPO_SIM" add other-tool/pulled.sh
git -C "$REPO_SIM" commit -q -m "add pulled.sh"
git -C "$REPO_SIM" push -q origin main

git -C "$BUNDLE_HOME/setup-scripts" pull -q
[[ "$("$BUNDLE_HOME/setup-scripts/other-tool/pulled.sh")" == "pulled-update" ]] || fail "git pull after bundle restore did not fetch new commit"
pass "install_setup_scripts git bundle + remote + overlay + live git pull test"

# Zip-with-.git fallback (simulating Windows without git.exe; .git included in zip)
GIT_ZIP="$TMP_TEST/repo-with-git.zip"
(cd "$REPO_SIM" && python3 -m zipfile -c "$GIT_ZIP" .git other-tool)
GITZIP_HOME="$TMP_TEST/gitzip-home"
mkdir -p "$GITZIP_HOME"
bash -c "
set -euo pipefail
source '$PROVISION'
TMP_DIR='$TMP_TEST/prov-tmp-2'
mkdir -p \"\$TMP_DIR\"
TARGET_USER=\"\$(id -un)\"
USER_HOME='$GITZIP_HOME'
INSTALL_SETUP_SCRIPTS=1
SETUP_SCRIPTS_ZIP='$GIT_ZIP'
install_setup_scripts
"
[[ -d "$GITZIP_HOME/setup-scripts/.git" ]] || fail "zip-with-.git restore missing .git"
[[ "$(git -C "$GITZIP_HOME/setup-scripts" remote get-url origin)" == "$UPSTREAM_BARE" ]] || fail "zip-with-.git did not preserve origin remote"
# Push another commit and verify plain `git pull` works here too
printf 'v3\n' > "$REPO_SIM/other-tool/v3.txt"
git -C "$REPO_SIM" add other-tool/v3.txt
git -C "$REPO_SIM" commit -q -m "add v3.txt"
git -C "$REPO_SIM" push -q origin main
git -C "$GITZIP_HOME/setup-scripts" pull -q
[[ "$(cat "$GITZIP_HOME/setup-scripts/other-tool/v3.txt")" == "v3" ]] || fail "git pull after zip-with-.git restore failed"
pass "install_setup_scripts zip-with-.git + live git pull test"

# Plain zip fallback (no .git directory at all)
PLAIN_ZIP="$TMP_TEST/plain-repo.zip"
(cd "$OVERLAY_DIR" && python3 -m zipfile -c "$PLAIN_ZIP" local-tool)
ZIP_HOME="$TMP_TEST/zip-home"
mkdir -p "$ZIP_HOME"
bash -c "
set -euo pipefail
source '$PROVISION'
TMP_DIR='$TMP_TEST/prov-tmp-3'
mkdir -p \"\$TMP_DIR\"
TARGET_USER=\"\$(id -un)\"
USER_HOME='$ZIP_HOME'
INSTALL_SETUP_SCRIPTS=1
SETUP_SCRIPTS_ZIP='$PLAIN_ZIP'
install_setup_scripts
"
[[ -x "$ZIP_HOME/setup-scripts/local-tool/extra.sh" ]] || fail "plain zip fallback extra.sh missing or not executable"
! grep -q $'\r' "$ZIP_HOME/setup-scripts/local-tool/extra.sh" || fail "CRLF not normalized in plain zip fallback"
[[ "$("$ZIP_HOME/setup-scripts/local-tool/extra.sh")" == "local-untracked" ]] || fail "plain zip fallback extra.sh output mismatch"
pass "install_setup_scripts plain zip fallback test"

# 8. Tests for update.sh (help, dry-run for apt/python/go/node, invalid target)
"$UPDATE_SCRIPT" --help >/dev/null
upd_sys="$("$UPDATE_SCRIPT" --dry-run)"
grep -q "apt-get update" <<<"$upd_sys" || fail "update --dry-run missing apt-get update"
grep -q "apt-get -y upgrade" <<<"$upd_sys" || fail "update --dry-run missing apt-get -y upgrade"

upd_go="$("$UPDATE_SCRIPT" go 1.24.2 --dry-run)"
grep -q "/usr/local/go-versions/go1.24.2" <<<"$upd_go" || fail "update go --dry-run missing target dir"

upd_node="$("$UPDATE_SCRIPT" node 24 --dry-run)"
grep -q "fnm install 24" <<<"$upd_node" || fail "update node --dry-run missing fnm install"

if command -v uv >/dev/null 2>&1; then
    upd_py="$("$UPDATE_SCRIPT" python 3.13 --dry-run)"
    grep -q "uv python install 3.13" <<<"$upd_py" || fail "update python --dry-run missing uv python install"
fi

if "$UPDATE_SCRIPT" ruby --dry-run >/dev/null 2>&1; then
    fail "update.sh should reject unsupported tool 'ruby'"
fi
pass "update.sh dry-run and validation tests"

# 9. Tests for install-tools.sh (hides installed tools, discovers missing tools & custom scripts)
MOCK_BIN="$TMP_TEST/mock-bin"
MOCK_HOME="$TMP_TEST/mock-install-home"
mkdir -p "$MOCK_BIN" "$MOCK_HOME/setup-scripts/scripts" "$MOCK_HOME/setup-scripts/extras/my-extra-script" "$MOCK_HOME/setup-scripts/already-done-script"
# Mock 'go' and 'terraform' as installed in MOCK_BIN
printf '#!/usr/bin/env bash\nexit 0\n' > "$MOCK_BIN/go"
printf '#!/usr/bin/env bash\nexit 0\n' > "$MOCK_BIN/terraform"
chmod +x "$MOCK_BIN/go" "$MOCK_BIN/terraform"

# Custom script 1 (under extras/): not yet installed
printf '#!/usr/bin/env bash\necho installed-extra\n' > "$MOCK_HOME/setup-scripts/extras/my-extra-script/install.sh"
chmod +x "$MOCK_HOME/setup-scripts/extras/my-extra-script/install.sh"
# Custom script 2 (top-level): has is-installed.sh returning 0 -> must be hidden!
printf '#!/usr/bin/env bash\necho should-not-show\n' > "$MOCK_HOME/setup-scripts/already-done-script/install.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$MOCK_HOME/setup-scripts/already-done-script/is-installed.sh"
chmod +x "$MOCK_HOME/setup-scripts/already-done-script/install.sh" "$MOCK_HOME/setup-scripts/already-done-script/is-installed.sh"

# Restrict PATH to MOCK_BIN + coreutils location so we control what is "installed"
MIN_PATH="$MOCK_BIN:/usr/bin:/bin"
list_out="$(env -i HOME="$MOCK_HOME" PATH="$MIN_PATH" "$INSTALL_SCRIPT" --list)"
if grep -qE '^\s+terraform\s' <<<"$list_out"; then
    fail "install-tools --list should hide already-installed terraform"
fi
if grep -qE '^\s+go\s' <<<"$list_out"; then
    fail "install-tools --list should hide already-installed go"
fi
grep -q "my-extra-script" <<<"$list_out" || fail "install-tools --list did not discover extras/my-extra-script"
grep -qE '^\s+incus\s' <<<"$list_out" || fail "install-tools --list missing incus"
grep -qE '^\s+kvm\s' <<<"$list_out" || fail "install-tools --list missing kvm"
grep -qE '^\s+ca-certs\s' <<<"$list_out" || fail "install-tools --list missing ca-certs"
if grep -q "already-done-script" <<<"$list_out"; then
    fail "install-tools --list should hide script whose is-installed.sh exits 0"
fi

# Verify dry-run of installing a missing custom script and host stack (docker + incus + kvm)
dry_sib="$(env -i HOME="$MOCK_HOME" PATH="$MIN_PATH" "$INSTALL_SCRIPT" --dry-run my-extra-script)"
grep -q "extras/my-extra-script/install.sh" <<<"$dry_sib" || fail "install-tools --dry-run missing custom script invocation"
grep -q "Additional setup scripts summary" <<<"$dry_sib" || fail "install-tools --dry-run missing sibling summary banner"

# Use an isolated PATH with only base commands so host-installed docker/incus/kvm don't mask this test.
ISOLATED_BIN="$TMP_TEST/isolated-bin"
mkdir -p "$ISOLATED_BIN"
for cmd in bash dirname basename id uname getent hostname mktemp grep rm cut sed awk cat printf tr mkdir chmod cp mv ln touch find env sudo; do
    cmd_path="$(command -v "$cmd" 2>/dev/null || true)"
    [[ -n "$cmd_path" ]] && ln -sf "$cmd_path" "$ISOLATED_BIN/$cmd"
done
dry_stack="$(env -i HOME="$MOCK_HOME" PATH="$ISOLATED_BIN" "$INSTALL_SCRIPT" --dry-run docker incus kvm)"
grep -q "docker-ce" <<<"$dry_stack" || fail "install-tools --dry-run docker incus kvm missing docker"
grep -q "incus (stable + Web UI on https://127.0.0.1:1443)" <<<"$dry_stack" || fail "install-tools --dry-run docker incus kvm missing incus + local Web UI"
grep -q "kvm + libvirt + virt-manager" <<<"$dry_stack" || fail "install-tools --dry-run docker incus kvm missing kvm"
grep -q "container-coexistence" <<<"$dry_stack" || fail "install-tools --dry-run docker incus kvm missing coexistence"

# Verify --force reconfigures an already-installed tool (mocked 'go' in MOCK_BIN)
force_go="$(env -i HOME="$MOCK_HOME" PATH="$MIN_PATH" "$INSTALL_SCRIPT" --force --dry-run go)"
grep -q "go (latest)" <<<"$force_go" || fail "install-tools --force --dry-run go did not run provision for installed go"
pass "install-tools.sh missing-tool filtering, --force, host stack, and custom-script discovery tests"

# 9b. Tests for verify.sh (help, unhardened ssh-server detection + --fix-all --dry-run, unknown tool rejection)
"$VERIFY_SCRIPT" --help >/dev/null
if [[ ! -f /etc/ssh/sshd_config.d/99-setup-scripts.conf ]]; then
    # Mock sshd in isolated PATH to simulate preinstalled openssh-server without setup-scripts hardening
    printf '#!/usr/bin/env bash\nexit 0\n' > "$ISOLATED_BIN/sshd"
    chmod +x "$ISOLATED_BIN/sshd"

    # install-tools --list must STILL offer ssh-server when 99-setup-scripts.conf is missing
    ssh_list="$(env -i HOME="$MOCK_HOME" PATH="$ISOLATED_BIN" "$INSTALL_SCRIPT" --list)"
    grep -qE '^\s+ssh-server\s' <<<"$ssh_list" || fail "install-tools --list should still offer unhardened ssh-server"

    # verify.sh --check-only must flag unhardened ssh-server as [WARN] and exit non-zero
    ver_rc=0
    ver_out="$(env -i HOME="$MOCK_HOME" PATH="$ISOLATED_BIN" "$VERIFY_SCRIPT" --check-only ssh-server)" || ver_rc=$?
    [[ "$ver_rc" -ne 0 ]] || fail "verify.sh --check-only should exit non-zero for unhardened ssh-server"
    grep -q "WARN" <<<"$ver_out" || fail "verify.sh missing [WARN] for unhardened ssh-server: $ver_out"
    grep -q "not hardened" <<<"$ver_out" || fail "verify.sh missing hardening details: $ver_out"

    # verify.sh --fix-all --dry-run should invoke install-tools --force --dry-run ssh-server
    if [[ "$(id -u)" -ne 0 ]]; then
        fix_out="$(env -i HOME="$MOCK_HOME" PATH="$ISOLATED_BIN" "$VERIFY_SCRIPT" --fix-all --dry-run ssh-server)"
        grep -q "openssh-server (PermitRootLogin=no" <<<"$fix_out" || fail "verify.sh --fix-all --dry-run did not trigger ssh-server hardening: $fix_out"
    fi
fi

if "$VERIFY_SCRIPT" --check-only nonexistent-tool >/dev/null 2>&1; then
    fail "verify.sh should reject unknown tool"
fi
pass "verify.sh inspection, unhardened ssh-server fix prompt, and validation tests"

# 10. Verify helpers.sh `install <args>` safely passes through to GNU /usr/bin/install
HELPER_HOME="$TMP_TEST/helper-home"
mkdir -p "$HELPER_HOME/.config/setup-scripts/scripts"
cp "$UPDATE_SCRIPT" "$INSTALL_SCRIPT" "$PROVISION" "$HELPER_HOME/.config/setup-scripts/scripts/"
printf 'hello-gnu-install\n' > "$TMP_TEST/src.txt"
bash --noprofile --norc -c "
set -euo pipefail
export HOME='$HELPER_HOME'
source '$HELPERS'
install -m 0644 '$TMP_TEST/src.txt' '$TMP_TEST/dst.txt'
[[ \"\$(cat '$TMP_TEST/dst.txt')\" == 'hello-gnu-install' ]]
upd_out=\"\$(update --dry-run)\"
grep -q 'apt-get update' <<<\"\$upd_out\"
"
pass "helpers.sh safe GNU install passthrough and update wrapper test"

# 11. Tests for migrate-bash-to-zsh.sh (dry-run, zshrc backup, deduplicated bash history import + zsh verification)
"$MIGRATE_SCRIPT" --help >/dev/null
mig_dry="$("$MIGRATE_SCRIPT" --dry-run --no-chsh)"
grep -q "Would back up existing" <<<"$mig_dry" || fail "migrate --dry-run missing zshrc backup step"

MIG_HOME="$TMP_TEST/mig-home"
mkdir -p "$MIG_HOME"
printf '# old custom zshrc\n' > "$MIG_HOME/.zshrc"
# Pre-existing zsh history with one command already present
printf ': 1690000000:0;git status\n' > "$MIG_HOME/.zsh_history"
# Bash history with timestamps, duplicate command, NUL byte, and plain commands
{
    printf '#1700000001\n'
    printf 'ls -la /var/log\n'
    printf '#1700000002\n'
    printf 'git status\n'
    printf 'echo "clean\0nul"\n'
    printf 'ls -la /var/log\n'
    printf 'docker ps\n'
} > "$MIG_HOME/.bash_history"

HOME="$MIG_HOME" bash -c "
set -euo pipefail
source '$MIGRATE_SCRIPT'
BASH_HIST='$MIG_HOME/.bash_history'
ZSH_HIST='$MIG_HOME/.zsh_history'
TARGET_ZSHRC='$MIG_HOME/.zshrc'
install_zshrc
import_bash_history
"
ls "$MIG_HOME"/.zshrc.pre-migrate.*.bak >/dev/null 2>&1 || fail "migrate did not back up existing ~/.zshrc"
grep -Fq ': 1700000001:0;ls -la /var/log' "$MIG_HOME/.zsh_history" || fail "migrate did not preserve bash timestamp"
grep -Fq 'echo "cleannul"' "$MIG_HOME/.zsh_history" || fail "migrate did not strip NUL byte"
grep -Fq ';docker ps' "$MIG_HOME/.zsh_history" || fail "migrate missing plain bash command"
# Should have 4 total entries (1 pre-existing + 3 unique new), no duplicates
[[ "$(wc -l < "$MIG_HOME/.zsh_history")" -eq 4 ]] || fail "expected 4 deduplicated history lines, got $(wc -l < "$MIG_HOME/.zsh_history")"

# Re-running import must be idempotent (0 new lines added)
HOME="$MIG_HOME" bash -c "
set -euo pipefail
source '$MIGRATE_SCRIPT'
BASH_HIST='$MIG_HOME/.bash_history'
ZSH_HIST='$MIG_HOME/.zsh_history'
import_bash_history
"
[[ "$(wc -l < "$MIG_HOME/.zsh_history")" -eq 4 ]] || fail "re-running import_bash_history added duplicate lines"

# Verify real zsh reads the imported history cleanly
if command -v zsh >/dev/null 2>&1; then
    zsh_hist_out="$(env -i HOME="$MIG_HOME" PATH="$PATH" zsh -f -c "
HISTFILE='$MIG_HOME/.zsh_history'
HISTSIZE=1000
SAVEHIST=1000
setopt extended_history
fc -R
fc -l 1
")"
    grep -Fq 'ls -la /var/log' <<<"$zsh_hist_out" || fail "zsh failed to read imported bash history"
    grep -Fq 'docker ps' <<<"$zsh_hist_out" || fail "zsh failed to read docker ps from imported history"
fi
pass "migrate-bash-to-zsh.sh backup, history import, idempotency, and zsh read test"

printf '\nAll tests passed!\n'
