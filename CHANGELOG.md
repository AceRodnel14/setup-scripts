# Changelog

## 0.3.0 - 2026-12-19
- Added a verification tool (`scripts/verify.sh` and `verify-setup` shell helper) that checks whether managed tools are installed and properly configured, highlights installed tools that still need configuration (such as preinstalled SSH servers without hardening or missing group/network setup), and prompts to fix only those items.
- Updated the interactive tool installer to still offer OpenSSH server hardening when `openssh-server` was preinstalled by the OS without setup-scripts hardening, and added a `--force` option to reconfigure already-installed tools.

## 0.2.0 - 2026-12-19
- Extended Linux provisioning and the interactive tool installer to run directly on standalone Linux hosts, VMs, and miniPCs, automatically handling root vs. non-root execution (installing `sudo` first when needed) and configuring per-user Python (`uv`) automatically.
- Added optional installation of Incus with its local-only Web UI (default `https://127.0.0.1:1443`) and KVM with `virt-manager` (local-only, preconfigured with `/var/lib/libvirt/images`), alongside automatic networking coexistence with Docker and Docker Compose.
- Added an optional hardened OpenSSH server setup that disables root login, restricts access to chosen non-root users, supports password or SSH key login, and can generate and authorize user SSH keys.
- Added an option to set Google Chrome (or Chromium on ARM64) as the default web browser, an installer for trusting custom CA certificates for self-hosted HTTPS services in both the OS store and Chrome, and a final Access & Next Steps summary printed after setup.

## 0.1.0 - 2026-12-07
- Merge requests make code-check reports available to reviewers.
- Initial release of the WSL2 setup wizard and Linux provisioning scripts for creating and configuring ready-to-use development distributions on Windows. (MR !1)
- Includes interactive configuration for distro name, storage path, optional CPU/RAM limits, user account and SSH keys, zsh shell migration, Python (`uv`), Node.js, Go, Chrome, cloud/IaC tools, AI coding CLIs, and automated repository checks. (MR !1)
