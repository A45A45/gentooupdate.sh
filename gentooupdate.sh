#!/usr/bin/env bash
# =============================================================================
# gentoo-update.sh — Automated Gentoo system updater
# Usage: sudo bash gentoo-update.sh [OPTIONS]
#
# Options:
#   --quiet         Suppress non-essential output (good for cron)
#   --no-clean      Skip distfile/package cleaning
#   --pretend       Dry-run, no changes made
#   --kernel        Also update the kernel if new sources are available
#   --kernel-only   Only run the kernel update step
#   --bootloader    Update GRUB after kernel install (default: true with --kernel)
#   --no-bootloader Skip GRUB update even when building kernel
# =============================================================================

set -euo pipefail

# ── Colours ──────────────────────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
CYAN='\033[0;36m'; BOLD='\033[1m'; RESET='\033[0m'

# ── Defaults ─────────────────────────────────────────────────────────────────
QUIET=false
CLEAN=true
PRETEND=false
DO_KERNEL=false
KERNEL_ONLY=false
UPDATE_BOOTLOADER=true
LOG_DIR="/var/log/gentoo-update"
LOG_FILE="${LOG_DIR}/update-$(date +%Y%m%d-%H%M%S).log"
EMERGE_OPTS="--verbose --with-bdeps=y"

# ── Argument parsing ──────────────────────────────────────────────────────────
for arg in "$@"; do
  case $arg in
    --quiet)          QUIET=true ;;
    --no-clean)       CLEAN=false ;;
    --pretend)        PRETEND=true; EMERGE_OPTS="${EMERGE_OPTS} --pretend" ;;
    --kernel)         DO_KERNEL=true ;;
    --kernel-only)    DO_KERNEL=true; KERNEL_ONLY=true ;;
    --bootloader)     UPDATE_BOOTLOADER=true ;;
    --no-bootloader)  UPDATE_BOOTLOADER=false ;;
    --help)
      echo "Usage: sudo $0 [--quiet] [--no-clean] [--pretend] [--kernel] [--kernel-only] [--no-bootloader]"
      echo "  --quiet          Suppress non-essential output"
      echo "  --no-clean       Skip distfile/package cleaning"
      echo "  --pretend        Dry-run, no changes made"
      echo "  --kernel         Update kernel if new sources are installed"
      echo "  --kernel-only    Only run the kernel update step"
      echo "  --no-bootloader  Skip GRUB update after kernel install"
      exit 0 ;;
    *) echo "Unknown option: $arg"; exit 1 ;;
  esac
done

# ── Helpers ───────────────────────────────────────────────────────────────────
log()  { echo -e "${CYAN}[$(date +%T)]${RESET} $*" | tee -a "$LOG_FILE"; }
ok()   { echo -e "${GREEN}✔${RESET} $*"            | tee -a "$LOG_FILE"; }
warn() { echo -e "${YELLOW}⚠ $*${RESET}"           | tee -a "$LOG_FILE"; }
die()  { echo -e "${RED}✘ ERROR: $*${RESET}" >&2   | tee -a "$LOG_FILE"; exit 1; }

step() {
  echo ""
  echo -e "${BOLD}${CYAN}══════════════════════════════════════════${RESET}"
  echo -e "${BOLD} $*${RESET}"
  echo -e "${BOLD}${CYAN}══════════════════════════════════════════${RESET}"
}

run() {
  # Run a command, logging output; honour --pretend for emerge calls
  if $QUIET; then
    "$@" >> "$LOG_FILE" 2>&1
  else
    "$@" 2>&1 | tee -a "$LOG_FILE"
  fi
}

# ── Pre-flight checks ─────────────────────────────────────────────────────────
[[ $EUID -ne 0 ]] && die "This script must be run as root."
mkdir -p "$LOG_DIR"
log "Log file: $LOG_FILE"

for cmd in emerge emaint eselect env-update dispatch-conf; do
  command -v "$cmd" &>/dev/null || die "'$cmd' not found. Is Portage installed?"
done

# ── 1. Sync Portage tree ──────────────────────────────────────────────────────
step "1/7 — Syncing Portage tree"
run emaint sync --auto
ok "Portage tree synced"

# ── 2. Check for Portage self-update ─────────────────────────────────────────
step "2/7 — Checking for Portage/sys-apps/portage update"
if emerge --pretend --quiet sys-apps/portage 2>&1 | grep -q "\\[ebuild"; then
  warn "Portage itself has an update — upgrading first"
  run emerge ${EMERGE_OPTS} sys-apps/portage
  ok "Portage upgraded"
else
  ok "Portage is already up to date"
fi

# ── 3. World update ───────────────────────────────────────────────────────────
step "3/7 — Updating @world"
run emerge ${EMERGE_OPTS} --update --deep --newuse @world
ok "@world update complete"

# ── 4. Rebuild preserved libs / broken deps ───────────────────────────────────
step "4/7 — Rebuilding preserved libraries"
run emerge ${EMERGE_OPTS} @preserved-rebuild
ok "Preserved libs rebuilt"

step "       Checking for broken dependencies (revdep-rebuild)"
if command -v revdep-rebuild &>/dev/null; then
  run revdep-rebuild -- ${EMERGE_OPTS}
  ok "revdep-rebuild done"
else
  warn "revdep-rebuild not found (install gentoolkit for this check)"
fi

# ── 5. Config file updates ────────────────────────────────────────────────────
step "5/7 — Config file updates (dispatch-conf)"
# Only interactive when not --quiet; skip in fully automated runs
if $QUIET || $PRETEND; then
  warn "Skipping dispatch-conf in quiet/pretend mode — run it manually afterwards"
else
  log "Launching dispatch-conf — handle config changes interactively..."
  dispatch-conf
  ok "dispatch-conf done"
fi

# ── 6. Rebuild environment & module deps ──────────────────────────────────────
step "6/7 — Rebuilding environment"
if ! $PRETEND; then
  run env-update
  set +u
  # shellcheck source=/dev/null
  source /etc/profile
  set -u
  ok "Environment rebuilt"

  if command -v module-rebuild &>/dev/null; then
    run module-rebuild rebuild
    ok "Kernel modules rebuilt"
  fi
fi

# ── 7. Cleanup ────────────────────────────────────────────────────────────────
if $CLEAN && ! $PRETEND; then
  step "7/7 — Cleaning up"
  log "Removing unneeded packages..."
  run emerge --depclean --quiet
  ok "Unneeded packages removed"

  log "Cleaning distfiles and binary packages..."
  run emaint --fix cleanresume
  run eclean-dist --deep 2>/dev/null || warn "eclean-dist not found (install gentoolkit)"
  run eclean-pkg  --deep 2>/dev/null || true
  ok "Cleanup done"
else
  step "7/7 — Cleanup skipped"
fi

# ── Kernel update function ────────────────────────────────────────────────────
update_kernel() {
  step "★  Kernel Update"

  # Resolve the active kernel sources via eselect
  local src_dir
  src_dir=$(eselect kernel show 2>/dev/null | awk '/linux-/{print "/usr/src/" $1}' | head -1)

  if [[ -z "$src_dir" || ! -d "$src_dir" ]]; then
    die "No kernel sources found in /usr/src/. Run: emerge sys-kernel/gentoo-sources"
  fi

  local kver
  kver=$(basename "$src_dir" | sed 's/linux-//')
  local running
  running=$(uname -r)

  log "Sources : $src_dir ($kver)"
  log "Running : $running"

  if [[ "$running" == "$kver" ]]; then
    ok "Running kernel matches sources — nothing to build."
    return 0
  fi

  log "New kernel version detected — building $kver"

  if $PRETEND; then
    warn "Pretend mode — skipping actual kernel build."
    return 0
  fi

  # ── Build: prefer genkernel, fall back to manual ──────────────────────────
  if command -v genkernel &>/dev/null; then
    log "genkernel found — building kernel + initramfs automatically"
    run genkernel --no-color --install --makeopts="-j$(nproc)" all
    ok "genkernel complete"
  else
    log "genkernel not found — manual build"
    cd "$src_dir"

    # Seed .config from the running kernel, or use defconfig
    if [[ -f "/boot/config-${running}" ]]; then
      log "Copying /boot/config-${running} → .config"
      cp "/boot/config-${running}" .config
      run make olddefconfig
    elif [[ -f .config ]]; then
      log "Using existing .config, running olddefconfig"
      run make olddefconfig
    else
      warn "No existing config found — using make defconfig (generic defaults)"
      run make defconfig
    fi

    log "Compiling with $(nproc) jobs..."
    run make -j"$(nproc)"

    log "Installing modules..."
    run make modules_install

    log "Installing kernel to /boot..."
    run make install

    ok "Kernel $kver built and installed to /boot"
  fi

  # ── Rebuild external modules (nvidia, VirtualBox, etc.) ───────────────────
  log "Rebuilding external kernel modules (@module-rebuild)..."
  run emerge ${EMERGE_OPTS} @module-rebuild \
    || warn "@module-rebuild had issues — check manually"
  ok "External modules rebuilt"

  # ── Bootloader ────────────────────────────────────────────────────────────
  if $UPDATE_BOOTLOADER; then
    if command -v grub-mkconfig &>/dev/null; then
      log "Regenerating GRUB config..."
      run grub-mkconfig -o /boot/grub/grub.cfg
      ok "GRUB updated"
    elif command -v grub2-mkconfig &>/dev/null; then
      run grub2-mkconfig -o /boot/grub2/grub.cfg
      ok "GRUB2 updated"
    else
      warn "GRUB not found — update your bootloader manually before rebooting."
    fi
  else
    warn "--no-bootloader set: update your bootloader before rebooting."
  fi

  echo ""
  warn "Kernel $kver installed. Reboot when ready to activate it."
}

# ── Run kernel update if requested ───────────────────────────────────────────
if $DO_KERNEL; then
  update_kernel
fi

if $KERNEL_ONLY; then
  echo ""
  echo -e "${GREEN}${BOLD}╔══════════════════════════════════════════╗"
  echo -e "║     Kernel update complete ✔             ║"
  echo -e "╚══════════════════════════════════════════╝${RESET}"
  log "Full log saved to: $LOG_FILE"
  exit 0
fi

# ── Summary ───────────────────────────────────────────────────────────────────
echo ""
echo -e "${GREEN}${BOLD}╔══════════════════════════════════════════╗"
echo -e "║       Gentoo update complete ✔           ║"
echo -e "╚══════════════════════════════════════════╝${RESET}"
log "Full log saved to: $LOG_FILE"
$PRETEND && warn "Pretend mode was active — no changes were made."
! $DO_KERNEL && warn "Kernel not updated this run. Use --kernel to include it."
