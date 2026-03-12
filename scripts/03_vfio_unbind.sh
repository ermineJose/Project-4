#!/bin/bash
# ============================================================================
# VFIO Device Unbind / Restore Script
# Lab Step 3: Return a device to its original kernel driver
# ============================================================================
# Usage: sudo ./03_vfio_unbind.sh <PCI_BDF>
# Example: sudo ./03_vfio_unbind.sh 0000:02:00.0
# ============================================================================

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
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
    exit 1
fi

PCI_BDF="$1"
SYSFS_DEV="/sys/bus/pci/devices/$PCI_BDF"
STATE_DIR="/home/almamargaret/iommu-isolation-lab/logs"

if [ ! -d "$SYSFS_DEV" ]; then
    echo -e "${RED}Error: Device $PCI_BDF not found${NC}"
    exit 1
fi

echo -e "${BOLD}========================================${NC}"
echo -e "${BOLD}  VFIO Device Restore                   ${NC}"
echo -e "${BOLD}========================================${NC}"
echo ""

# Check current driver
CURRENT_DRIVER=""
if [ -L "$SYSFS_DEV/driver" ]; then
    CURRENT_DRIVER=$(basename "$(readlink "$SYSFS_DEV/driver")")
fi
echo -e "Current driver: ${CYAN}$CURRENT_DRIVER${NC}"

# Find saved original driver
SAVED_FILE="$STATE_DIR/original_driver_${PCI_BDF//[:.]/_}"
if [ -f "$SAVED_FILE" ]; then
    ORIGINAL_DRIVER=$(cat "$SAVED_FILE")
    echo -e "Original driver: ${CYAN}$ORIGINAL_DRIVER${NC}"
else
    echo -e "${RED}No saved driver info found at $SAVED_FILE${NC}"
    echo "You'll need to manually specify the driver."
    echo "Check lspci -k -s $PCI_BDF for hints."
    exit 1
fi

# Step 1: Unbind from vfio-pci
if [ "$CURRENT_DRIVER" = "vfio-pci" ]; then
    echo ""
    echo -e "${CYAN}[Step 1] Unbinding from vfio-pci...${NC}"
    echo "$PCI_BDF" > "$SYSFS_DEV/driver/unbind"
    echo -e "${GREEN}  Unbound.${NC}"
fi

# Step 2: Clear driver_override
echo -e "${CYAN}[Step 2] Clearing driver_override...${NC}"
echo "" > "$SYSFS_DEV/driver_override"
echo -e "${GREEN}  Cleared.${NC}"

# Step 3: Re-probe to bind back to original driver
echo -e "${CYAN}[Step 3] Re-probing for original driver ($ORIGINAL_DRIVER)...${NC}"
echo "$PCI_BDF" > /sys/bus/pci/drivers_probe
echo -e "${GREEN}  Probe complete.${NC}"

# Verify
echo ""
NEW_DRIVER=""
if [ -L "$SYSFS_DEV/driver" ]; then
    NEW_DRIVER=$(basename "$(readlink "$SYSFS_DEV/driver")")
fi

if [ "$NEW_DRIVER" = "$ORIGINAL_DRIVER" ]; then
    echo -e "${GREEN}${BOLD}SUCCESS: $PCI_BDF restored to $ORIGINAL_DRIVER${NC}"
    rm -f "$SAVED_FILE"
else
    echo -e "Device is now using: $NEW_DRIVER (wanted: $ORIGINAL_DRIVER)"
    echo "The kernel may have chosen a different compatible driver."
fi
