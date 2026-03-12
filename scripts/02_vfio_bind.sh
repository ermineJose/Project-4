#!/bin/bash
# ============================================================================
# VFIO Device Bind Script
# Lab Step 2: Bind a PCI device to the vfio-pci driver
# ============================================================================
# This detaches a device from its normal kernel driver and hands it to
# the VFIO framework, which enforces IOMMU isolation and allows
# userspace-controlled DMA.
#
# Usage: sudo ./02_vfio_bind.sh <PCI_BDF>
# Example: sudo ./02_vfio_bind.sh 0000:02:00.0
# ============================================================================

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

if [ "$EUID" -ne 0 ]; then
    echo -e "${RED}Error: This script must be run as root (sudo)${NC}"
    exit 1
fi

if [ $# -ne 1 ]; then
    echo "Usage: $0 <PCI_BDF>"
    echo "Example: $0 0000:02:00.0"
    echo ""
    echo "Run ./01_explore_iommu.sh first to find candidate devices."
    exit 1
fi

PCI_BDF="$1"
SYSFS_DEV="/sys/bus/pci/devices/$PCI_BDF"

# Validate device exists
if [ ! -d "$SYSFS_DEV" ]; then
    echo -e "${RED}Error: Device $PCI_BDF not found in sysfs${NC}"
    exit 1
fi

# Get device info
VENDOR_ID=$(cat "$SYSFS_DEV/vendor" | sed 's/0x//')
DEVICE_ID=$(cat "$SYSFS_DEV/device" | sed 's/0x//')
DEVICE_DESC=$(lspci -s "$PCI_BDF" 2>/dev/null || echo "Unknown")
IOMMU_GROUP=$(basename "$(readlink "$SYSFS_DEV/iommu_group")" 2>/dev/null || echo "none")

echo -e "${BOLD}========================================${NC}"
echo -e "${BOLD}  VFIO Device Bind                      ${NC}"
echo -e "${BOLD}========================================${NC}"
echo ""
echo -e "Device:      ${CYAN}$PCI_BDF${NC}"
echo -e "Description: $DEVICE_DESC"
echo -e "Vendor:Device ID: ${VENDOR_ID}:${DEVICE_ID}"
echo -e "IOMMU Group: $IOMMU_GROUP"
echo ""

# Check current driver
CURRENT_DRIVER=""
if [ -L "$SYSFS_DEV/driver" ]; then
    CURRENT_DRIVER=$(basename "$(readlink "$SYSFS_DEV/driver")")
    echo -e "Current driver: ${YELLOW}$CURRENT_DRIVER${NC}"
else
    echo -e "Current driver: ${YELLOW}(none)${NC}"
fi

if [ "$CURRENT_DRIVER" = "vfio-pci" ]; then
    echo -e "${GREEN}Device is already bound to vfio-pci!${NC}"
    exit 0
fi

# Safety check — warn about critical devices
CLASS=$(cat "$SYSFS_DEV/class" 2>/dev/null || echo "")
case "$CLASS" in
    0x0108*)  # NVMe
        echo -e "${RED}WARNING: This is an NVMe storage controller!${NC}"
        echo -e "${RED}Unbinding it will make your disk inaccessible!${NC}"
        echo -n "Are you SURE? (type 'YES' to confirm): "
        read -r confirm
        [ "$confirm" != "YES" ] && exit 1
        ;;
    0x0300*)  # VGA
        echo -e "${YELLOW}WARNING: This is a display adapter.${NC}"
        echo -e "${YELLOW}Unbinding may cause your display to go blank.${NC}"
        echo -n "Continue? (y/N): "
        read -r confirm
        [ "$confirm" != "y" ] && exit 1
        ;;
esac

# Save original driver for later unbind
STATE_DIR="/home/almamargaret/iommu-isolation-lab/logs"
mkdir -p "$STATE_DIR"
echo "$CURRENT_DRIVER" > "$STATE_DIR/original_driver_${PCI_BDF//[:.]/_}"
echo "Saved original driver ($CURRENT_DRIVER) for later restore."

# Step 1: Load VFIO modules
echo ""
echo -e "${CYAN}[Step 1] Loading VFIO modules...${NC}"
modprobe vfio
modprobe vfio_pci
modprobe vfio_iommu_type1
echo -e "${GREEN}  Modules loaded.${NC}"

# Step 2: Unbind from current driver
if [ -n "$CURRENT_DRIVER" ]; then
    echo -e "${CYAN}[Step 2] Unbinding from $CURRENT_DRIVER...${NC}"
    echo "$PCI_BDF" > "$SYSFS_DEV/driver/unbind"
    echo -e "${GREEN}  Unbound.${NC}"
else
    echo -e "${CYAN}[Step 2] No current driver to unbind.${NC}"
fi

# Step 3: Set driver_override to vfio-pci
echo -e "${CYAN}[Step 3] Setting driver_override to vfio-pci...${NC}"
echo "vfio-pci" > "$SYSFS_DEV/driver_override"
echo -e "${GREEN}  Override set.${NC}"

# Step 4: Trigger driver probe
echo -e "${CYAN}[Step 4] Probing vfio-pci driver...${NC}"
echo "$PCI_BDF" > /sys/bus/pci/drivers_probe
echo -e "${GREEN}  Probe complete.${NC}"

# Verify
echo ""
NEW_DRIVER=""
if [ -L "$SYSFS_DEV/driver" ]; then
    NEW_DRIVER=$(basename "$(readlink "$SYSFS_DEV/driver")")
fi

if [ "$NEW_DRIVER" = "vfio-pci" ]; then
    echo -e "${GREEN}${BOLD}SUCCESS: $PCI_BDF is now bound to vfio-pci${NC}"

    # Show the VFIO group device node
    VFIO_GROUP="/dev/vfio/$IOMMU_GROUP"
    if [ -e "$VFIO_GROUP" ]; then
        echo -e "VFIO group device: ${CYAN}$VFIO_GROUP${NC}"
        ls -la "$VFIO_GROUP"
    fi
else
    echo -e "${RED}FAILED: Device driver is '$NEW_DRIVER' (expected 'vfio-pci')${NC}"
    exit 1
fi

echo ""
echo "To restore the original driver, run:"
echo "  sudo ./03_vfio_unbind.sh $PCI_BDF"
