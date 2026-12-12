#!/usr/bin/env bash
# 02_install_ec_axb35_dkms.sh
# Installs the ec_su_axb35 kernel module via DKMS on Fedora.
# DKMS (>= 3.0) signs the module automatically at build time with its own MOK
# key pair (/var/lib/dkms/mok.key + mok.pub), so this script does NOT need
# the POST_BUILD signing hook the Ubuntu variant uses.
# Must be run from the contrib/fedora/ directory inside the cloned
# ec-su_axb35-linux repo.
# Requires 01_setup_dkms_mok.sh to have been run and the MOK enrolled at boot.
# Key paths and auto-signing behavior verified against Fedora 44 (DKMS 3.4.4).

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

info()  { echo -e "${GREEN}[INFO]${NC} $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC} $*"; }
error() { echo -e "${RED}[ERROR]${NC} $*"; exit 1; }

MOK_CERT="/var/lib/dkms/mok.pub"

[[ $EUID -ne 0 ]] && error "Run as root (sudo $0)"

# Resolve repo root from script location
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && cd .. && pwd)"

# Sanity check we're in the right repo
[[ -f "${REPO_ROOT}/Makefile" && -f "${REPO_ROOT}/Kbuild" ]] \
    || error "Could not find Makefile/Kbuild at ${REPO_ROOT}. Is this script in the repo's contrib/fedora/ dir?"

MODULE_NAME="ec_su_axb35"
MODULE_VERSION="1.0"
DKMS_SRC="/usr/src/${MODULE_NAME}-${MODULE_VERSION}"

command -v mokutil >/dev/null 2>&1 || dnf install -y mokutil

# Verify MOK is enrolled (DKMS-signed modules won't load under Secure Boot without it)
if mokutil --sb-state 2>/dev/null | grep -q "SecureBoot enabled"; then
    if mokutil --test-key "$MOK_CERT" 2>/dev/null | grep -q "is already enrolled"; then
        info "MOK key confirmed enrolled."
    else
        warn "MOK key doesn't appear to be enrolled yet."
        warn "Did you complete the MOK enrollment at the boot screen?"
        warn "Run 01_setup_dkms_mok.sh first, then reboot and enroll."
        read -rp "Continue anyway? [y/N] " confirm
        [[ "$confirm" =~ ^[Yy]$ ]] || exit 0
    fi
fi

# Install build deps
info "Installing build dependencies..."
dnf install -y dkms gcc make perl "kernel-devel-$(uname -r)"

# Remove existing DKMS entry + source if present
if dkms status "${MODULE_NAME}" 2>/dev/null | grep -q "${MODULE_NAME}"; then
    warn "Removing existing DKMS entry for ${MODULE_NAME}..."
    dkms remove "${MODULE_NAME}/${MODULE_VERSION}" --all 2>/dev/null || true
fi
[[ -d "$DKMS_SRC" ]] && rm -rf "$DKMS_SRC"

# Copy repo root into DKMS source tree
info "Copying repo source to ${DKMS_SRC}..."
cp -r "${REPO_ROOT}" "${DKMS_SRC}"
# DKMS doesn't need the git history
rm -rf "${DKMS_SRC}/.git"

# Write dkms.conf into the DKMS source tree
info "Writing dkms.conf..."
cat > "${DKMS_SRC}/dkms.conf" << EOF
PACKAGE_NAME="${MODULE_NAME}"
PACKAGE_VERSION="${MODULE_VERSION}"
BUILT_MODULE_NAME[0]="${MODULE_NAME}"
DEST_MODULE_LOCATION[0]="/updates"
# dkms.conf is a sourced shell file: \${PACKAGE_NAME}/\${PACKAGE_VERSION}
# expand at assignment time from the two lines above, so a version bump only
# touches this file once (the version used to be hardcoded a second time
# inside this MAKE path -- bumping PACKAGE_VERSION alone broke the build).
MAKE[0]="make -C \${kernel_source_dir} M=\${dkms_tree}/\${PACKAGE_NAME}/\${PACKAGE_VERSION}/build modules"
CLEAN="make clean"
AUTOINSTALL="yes"
EOF

# DKMS add / build / install
info "Adding module to DKMS..."
dkms add "${MODULE_NAME}/${MODULE_VERSION}"

info "Building module (DKMS signs it automatically with ${MOK_CERT}'s key pair)..."
dkms build "${MODULE_NAME}/${MODULE_VERSION}"

info "Installing module..."
dkms install "${MODULE_NAME}/${MODULE_VERSION}"

info "DKMS status:"
dkms status "${MODULE_NAME}"

# Load module
info "Loading module..."
if ! modprobe "${MODULE_NAME}"; then
    warn "modprobe failed. If it printed 'Key was rejected by service',"
    warn "Secure Boot is active and the MOK is not enrolled:"
    warn "run 01_setup_dkms_mok.sh, reboot, complete enrollment, then retry."
    error "Module could not be loaded."
fi

if dmesg | grep -q "Sixunited AXB35-02 EC driver loaded"; then
    info "Module loaded successfully."
else
    warn "Module loaded but expected dmesg message not found. Check: dmesg | grep -i axb35"
fi

# Auto-load on boot (Fedora uses /etc/modules-load.d/, not Debian's /etc/modules)
MODULES_LOAD_CONF="/etc/modules-load.d/${MODULE_NAME}.conf"
if [[ -f "$MODULES_LOAD_CONF" ]] && grep -q "^${MODULE_NAME}$" "$MODULES_LOAD_CONF"; then
    info "${MODULE_NAME} already in ${MODULES_LOAD_CONF}, skipping."
else
    info "Adding ${MODULE_NAME} to ${MODULES_LOAD_CONF}..."
    echo "${MODULE_NAME}" > "$MODULES_LOAD_CONF"
fi

echo ""
echo -e "${GREEN}========================================${NC}"
echo -e "${GREEN}  Done!${NC}"
echo -e "${GREEN}========================================${NC}"
echo ""
echo "Read power mode:  cat /sys/class/ec_su_axb35/apu/power_mode"
echo "Set power mode:   echo performance > /sys/class/ec_su_axb35/apu/power_mode"
echo "                  echo balanced   > /sys/class/ec_su_axb35/apu/power_mode"
echo "                  echo quiet      > /sys/class/ec_su_axb35/apu/power_mode"
echo "Live monitor:     su_axb35_monitor"
echo ""
