#!/usr/bin/env bash
# 01_setup_dkms_mok.sh
# Sets up the DKMS MOK key pair on Fedora and enrolls it for Secure Boot
# module signing.
# Idempotent: safe to re-run any time. In particular it handles the case
# where a BIOS/UEFI firmware update wiped the MOK enrollment: the key pair
# itself lives on disk and survives, only the firmware-side trust is lost,
# so re-enrolling is enough -- no re-signing needed.
# Run this first, then reboot and complete MOK enrollment before running
# script 2.
# Key paths and auto-signing behavior verified against Fedora 44 (DKMS 3.4.4).

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

info()  { echo -e "${GREEN}[INFO]${NC} $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC} $*"; }
error() { echo -e "${RED}[ERROR]${NC} $*"; exit 1; }

# On Fedora, DKMS (>= 3.0) owns the MOK key pair at these paths and signs
# every module it builds with them automatically. This is NOT Ubuntu's
# /var/lib/shim-signed/mok/ location.
MOK_KEY="/var/lib/dkms/mok.key"
MOK_CERT="/var/lib/dkms/mok.pub"

[[ $EUID -ne 0 ]] && error "Run as root (sudo $0)"

command -v mokutil >/dev/null 2>&1 || dnf install -y mokutil

# Check secure boot state
if ! mokutil --sb-state 2>/dev/null | grep -q "SecureBoot enabled"; then
    warn "Secure boot does not appear to be enabled."
    warn "Without Secure Boot you don't need a MOK at all; modules load unsigned."
    read -rp "Continue anyway? [y/N] " confirm
    [[ "$confirm" =~ ^[Yy]$ ]] || exit 0
fi

# Check if the DKMS MOK key pair already exists
if [[ -f "$MOK_KEY" && -f "$MOK_CERT" ]]; then
    info "DKMS MOK key pair already exists at ${MOK_KEY} and ${MOK_CERT}"
    info "Skipping key generation."
else
    info "Installing dkms and openssl..."
    dnf install -y dkms openssl

    info "Generating DKMS MOK key pair..."
    dkms generate_mok
    [[ -f "$MOK_KEY" && -f "$MOK_CERT" ]] \
        || error "dkms generate_mok did not create ${MOK_KEY} / ${MOK_CERT}"
    info "MOK key pair created at ${MOK_KEY} and ${MOK_CERT}"
fi

# Already enrolled? Then there is nothing to do.
if mokutil --test-key "$MOK_CERT" 2>/dev/null | grep -q "is already enrolled"; then
    info "MOK key is already enrolled. Nothing to do."
    echo ""
    info "If a DKMS module still fails to load with 'Key was rejected by service',"
    info "it was probably signed with an older key pair. Check:"
    info "  dkms status"
    info "  modinfo -F signer <module>   # should say 'DKMS module signing key'"
    exit 0
fi
warn "MOK key is NOT enrolled."
warn "This is normal on a fresh install, or after a BIOS/UEFI firmware update"
warn "reset the firmware key store (the enrollment lives in UEFI NVRAM)."

# An import may already be queued but not completed at boot yet.
if mokutil --list-new 2>/dev/null | grep -q "DKMS module signing key"; then
    warn "An enrollment request for this key is already queued."
    warn "Reboot and complete it at the MOK Manager screen; no new import needed."
    echo ""
    read -rp "Reboot now? [y/N] " doreboot
    if [[ "$doreboot" =~ ^[Yy]$ ]]; then
        systemctl reboot
    fi
    exit 0
fi

# Back up the key pair: this is the only copy on the machine. With a backup,
# a future firmware wipe is a 2-minute fix (re-enroll + reboot) instead of a
# re-signing exercise.
read -rp "Back up the key pair first? (recommended) [Y/n] " dobackup
if [[ ! "$dobackup" =~ ^[Nn]$ ]]; then
    read -rp "Backup directory [/root/dkms-mok-backup]: " backupdir
    backupdir="${backupdir:-/root/dkms-mok-backup}"
    mkdir -p "$backupdir"
    cp -a "$MOK_KEY" "$MOK_CERT" "$backupdir/"
    info "Key pair backed up to ${backupdir}"
    warn "Move this directory OFF the machine (USB stick, password manager, etc.)."
fi

# Enroll the key
info "Enrolling MOK public key..."
echo ""
warn "You will be prompted to set a password for MOK enrollment."
warn "Password: 4-8 characters, letters and digits only"
warn "         (you must type it on the pre-boot console with a limited keymap)."
warn "You will need this password at the next boot screen."
echo ""

mokutil --import "$MOK_CERT"

info "MOK enrollment request submitted."
echo ""
echo -e "${YELLOW}========================================${NC}"
echo -e "${YELLOW}  REBOOT REQUIRED${NC}"
echo -e "${YELLOW}========================================${NC}"
echo ""
echo "At the blue MOK Manager screen:"
echo "  1. Press any key"
echo "  2. Select 'Enroll MOK'"
echo "  3. Select 'Continue'"
echo "  4. Select 'Yes'"
echo "  5. Enter the password you just set"
echo "  6. Select 'Reboot'"
echo ""
echo "After reboot, verify with:"
echo "  sudo mokutil --test-key ${MOK_CERT}   # 'is already enrolled'"
echo ""
echo "Then run: sudo bash contrib/fedora/02_install_ec_axb35_dkms.sh"
echo ""
read -rp "Reboot now? [y/N] " doreboot
if [[ "$doreboot" =~ ^[Yy]$ ]]; then
    systemctl reboot
fi
