#!/bin/bash
# ============================================================================
# IOMMU Topology Explorer
# Lab Step 1: Understand your system's IOMMU layout
# ============================================================================
# This script enumerates all IOMMU groups and shows which PCI devices
# belong to each group. Devices in the same IOMMU group share a DMA
# isolation domain — they can see each other's memory.
# ============================================================================

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

echo -e "${BOLD}========================================${NC}"
echo -e "${BOLD}  IOMMU / DMA Isolation Topology Report ${NC}"
echo -e "${BOLD}========================================${NC}"
echo ""

# --- Check 1: Is IOMMU enabled? ---
echo -e "${CYAN}[1] IOMMU Status${NC}"
echo "-------------------------------------------"

CMDLINE=$(cat /proc/cmdline)
echo "Kernel cmdline: $CMDLINE"

if [ -d /sys/kernel/iommu_groups ] && [ "$(ls /sys/kernel/iommu_groups/ 2>/dev/null | wc -l)" -gt 0 ]; then
    GROUP_COUNT=$(ls /sys/kernel/iommu_groups/ | wc -l)
    echo -e "${GREEN}IOMMU is ACTIVE — $GROUP_COUNT groups found${NC}"
else
    echo -e "${RED}IOMMU is NOT active!${NC}"
    echo "For AMD: Add 'amd_iommu=on iommu=pt' to GRUB_CMDLINE_LINUX in /etc/default/grub"
    echo "For Intel: Add 'intel_iommu=on iommu=pt' to GRUB_CMDLINE_LINUX in /etc/default/grub"
    echo "Then run: sudo update-grub && sudo reboot"
    exit 1
fi

# --- Check 2: IOMMU hardware ---
echo ""
echo -e "${CYAN}[2] IOMMU Hardware${NC}"
echo "-------------------------------------------"
lspci -nn 2>/dev/null | grep -i "iommu\|dmar" || echo "(No dedicated IOMMU device in lspci — may be integrated)"

# --- Check 3: IOMMU driver in use ---
echo ""
echo -e "${CYAN}[3] IOMMU Driver${NC}"
echo "-------------------------------------------"
if dmesg 2>/dev/null | grep -qi "AMD-Vi"; then
    echo -e "${GREEN}AMD-Vi (AMD IOMMU) detected${NC}"
elif dmesg 2>/dev/null | grep -qi "DMAR"; then
    echo -e "${GREEN}Intel VT-d (DMAR) detected${NC}"
elif dmesg 2>/dev/null | grep -qi "arm-smmu\|SMMUv3"; then
    echo -e "${GREEN}ARM SMMU detected${NC}"
else
    echo "Could not detect IOMMU driver from dmesg (may need sudo)"
    # Fallback: check sysfs
    if ls /sys/class/iommu/ 2>/dev/null | head -1 | grep -q .; then
        echo "IOMMU instances found in /sys/class/iommu/:"
        ls /sys/class/iommu/
    fi
fi

# --- Check 4: Enumerate all IOMMU groups ---
echo ""
echo -e "${CYAN}[4] IOMMU Group → Device Mapping${NC}"
echo "-------------------------------------------"
echo ""
echo "Each IOMMU group is a DMA isolation boundary."
echo "Devices in the SAME group can access each other's DMA memory."
echo "Devices in DIFFERENT groups are isolated from each other."
echo ""

for group_path in /sys/kernel/iommu_groups/*/; do
    group_num=$(basename "$group_path")
    device_count=$(ls "$group_path/devices/" 2>/dev/null | wc -l)

    if [ "$device_count" -gt 1 ]; then
        color=$YELLOW  # Multiple devices — shared isolation domain
        warning=" ⚠ SHARED"
    else
        color=$GREEN   # Single device — fully isolated
        warning=""
    fi

    echo -e "${color}${BOLD}IOMMU Group $group_num${NC} ($device_count device(s))${warning}"

    for dev_path in "$group_path"/devices/*; do
        dev=$(basename "$dev_path")
        desc=$(lspci -nns "$dev" 2>/dev/null || echo "$dev")

        # Show current driver
        driver_link="$dev_path/driver"
        if [ -L "$driver_link" ]; then
            driver=$(basename "$(readlink "$driver_link")")
        else
            driver="(no driver)"
        fi

        echo -e "  └─ ${desc}"
        echo -e "     Driver: ${driver}"
    done
    echo ""
done

# --- Check 5: VFIO status ---
echo -e "${CYAN}[5] VFIO Module Status${NC}"
echo "-------------------------------------------"
for mod in vfio vfio_pci vfio_iommu_type1 vfio_virqfd; do
    if lsmod | grep -qw "$mod" 2>/dev/null; then
        echo -e "  ${GREEN}[loaded]${NC}  $mod"
    elif modinfo "$mod" &>/dev/null; then
        echo -e "  ${YELLOW}[available]${NC} $mod"
    else
        echo -e "  ${RED}[missing]${NC}  $mod"
    fi
done

echo ""
echo -e "${CYAN}[6] Candidate Devices for VFIO Passthrough${NC}"
echo "-------------------------------------------"
echo "Good candidates are devices in their OWN IOMMU group"
echo "that are NOT critical to system operation:"
echo ""

for group_path in /sys/kernel/iommu_groups/*/; do
    group_num=$(basename "$group_path")
    device_count=$(ls "$group_path/devices/" 2>/dev/null | wc -l)

    # Only suggest groups with exactly 1 device
    [ "$device_count" -ne 1 ] && continue

    for dev_path in "$group_path"/devices/*; do
        dev=$(basename "$dev_path")
        class_file="$dev_path/class"
        if [ -f "$class_file" ]; then
            class=$(cat "$class_file")
        else
            continue
        fi

        desc=$(lspci -nns "$dev" 2>/dev/null)

        # Skip host bridges, PCI bridges, ISA bridges — not useful for passthrough
        case "$class" in
            0x0600*|0x0604*|0x0601*) continue ;;
        esac

        echo -e "  ${GREEN}Group $group_num:${NC} $desc"
    done
done

echo ""
echo -e "${BOLD}========================================${NC}"
echo -e "${BOLD}  Report Complete                       ${NC}"
echo -e "${BOLD}========================================${NC}"
