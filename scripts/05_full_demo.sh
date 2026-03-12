#!/bin/bash
# ============================================================================
# Full IOMMU Isolation Lab Demo (Non-Destructive)
# ============================================================================
# This script demonstrates the entire lab workflow without requiring
# you to unbind any real device. It:
#   1. Shows your IOMMU topology
#   2. Explains what would happen at each step
#   3. Reads IOMMU status and capabilities
#   4. Checks for any existing violations
#
# Run without sudo for read-only exploration.
# Run with sudo for full VFIO interaction.
# ============================================================================

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
DIM='\033[2m'
NC='\033[0m'

pause() {
    echo ""
    echo -e "${DIM}Press Enter to continue...${NC}"
    read -r
}

clear
echo -e "${BOLD}╔══════════════════════════════════════════════════╗${NC}"
echo -e "${BOLD}║   IOMMU / SMMU Isolation Lab — Full Walkthrough ║${NC}"
echo -e "${BOLD}╚══════════════════════════════════════════════════╝${NC}"
echo ""
echo "This walkthrough will teach you about DMA security by"
echo "exploring your actual hardware's IOMMU configuration."
echo ""

# ============================================================================
echo -e "${BOLD}═══════════════════════════════════════════${NC}"
echo -e "${BOLD}  PART 1: The DMA Problem (Theory)        ${NC}"
echo -e "${BOLD}═══════════════════════════════════════════${NC}"
echo ""
echo -e "${CYAN}What is DMA?${NC}"
echo "  Direct Memory Access allows hardware devices (NICs, GPUs, NVMe)"
echo "  to read/write system RAM without CPU involvement."
echo ""
echo -e "${CYAN}Why is DMA dangerous?${NC}"
echo "  Without protection, any PCI device can access ANY physical address:"
echo ""
echo "  ┌─────────┐     DMA Read      ┌──────────────────┐"
echo "  │ Rogue   │ ──────────────────→│ Kernel Memory    │"
echo "  │ Device  │     (no check!)    │ Passwords, Keys  │"
echo "  │ (PCIe)  │ ←──────────────────│ Page Tables      │"
echo "  └─────────┘     DMA Write      └──────────────────┘"
echo ""
echo -e "${RED}  Attack examples:${NC}"
echo "  • Thunderbolt/PCIe device reads encryption keys from RAM"
echo "  • Malicious NIC writes shellcode into kernel memory"
echo "  • Evil DMA device modifies page tables to escalate privileges"
echo ""
echo -e "${GREEN}  The fix: IOMMU (Input/Output Memory Management Unit)${NC}"
echo ""
echo "  ┌─────────┐     DMA      ┌─────────┐     Translate    ┌──────────┐"
echo "  │ Device  │ ────────────→│  IOMMU  │ ────────────────→│ Allowed  │"
echo "  │         │  IOVA 0x100  │         │  PA 0x7F000      │ Memory   │"
echo "  └─────────┘              │         │                   └──────────┘"
echo "                           │  ┌──────┤"
echo "                           │  │BLOCK!│←── IOVA 0x999"
echo "                           │  └──────┤    (unmapped → FAULT)"
echo "                           └─────────┘"
echo ""
echo "  The IOMMU sits between devices and memory, translating"
echo "  I/O Virtual Addresses (IOVAs) to physical addresses."
echo "  Only explicitly mapped regions are accessible."

pause

# ============================================================================
echo ""
echo -e "${BOLD}═══════════════════════════════════════════${NC}"
echo -e "${BOLD}  PART 2: Your System's IOMMU             ${NC}"
echo -e "${BOLD}═══════════════════════════════════════════${NC}"
echo ""

# Detect IOMMU type
echo -e "${CYAN}IOMMU Hardware Detection:${NC}"
if lspci -nn 2>/dev/null | grep -q "IOMMU.*AMD"; then
    echo -e "  ${GREEN}AMD-Vi (AMD Virtualization for I/O)${NC}"
    echo "  AMD's IOMMU implementation. Conceptually identical to:"
    echo "  - Intel VT-d (Intel's version)"
    echo "  - ARM SMMU (System Memory Management Unit)"
    echo "  All do the same thing: translate and restrict device DMA."
elif dmesg 2>/dev/null | grep -qi "DMAR"; then
    echo -e "  ${GREEN}Intel VT-d (Directed I/O)${NC}"
else
    echo -e "  ${YELLOW}Could not detect type (may need sudo for dmesg)${NC}"
fi

echo ""
echo -e "${CYAN}IOMMU Groups on your system:${NC}"
echo ""

TOTAL_GROUPS=$(ls /sys/kernel/iommu_groups/ 2>/dev/null | wc -l)
echo "  Total IOMMU groups: $TOTAL_GROUPS"
echo ""
echo "  An IOMMU group is the smallest unit of isolation."
echo "  Think of it as a 'security boundary' — all devices in"
echo "  one group share the same DMA permissions."
echo ""

# Count isolation quality
SINGLE=0
SHARED=0
for g in /sys/kernel/iommu_groups/*/; do
    count=$(ls "$g/devices/" 2>/dev/null | wc -l)
    if [ "$count" -eq 1 ]; then
        SINGLE=$((SINGLE + 1))
    elif [ "$count" -gt 1 ]; then
        SHARED=$((SHARED + 1))
    fi
done

echo -e "  ${GREEN}$SINGLE groups with 1 device${NC} (fully isolated)"
echo -e "  ${YELLOW}$SHARED groups with 2+ devices${NC} (shared isolation)"
echo ""
if [ "$SHARED" -gt 0 ]; then
    echo "  Shared groups exist because some devices are behind the same"
    echo "  PCIe bridge and the IOMMU cannot separate them further."
    echo "  For VFIO passthrough, ALL devices in a group must be assigned together."
fi

pause

# ============================================================================
echo ""
echo -e "${BOLD}═══════════════════════════════════════════${NC}"
echo -e "${BOLD}  PART 3: Device-to-Group Mapping          ${NC}"
echo -e "${BOLD}═══════════════════════════════════════════${NC}"
echo ""
echo "Your PCI devices and their IOMMU isolation groups:"
echo ""

for group_path in /sys/kernel/iommu_groups/*/; do
    group_num=$(basename "$group_path")
    devices=()
    for dev_path in "$group_path"/devices/*; do
        dev=$(basename "$dev_path")
        # Skip non-interesting classes
        class_file="$dev_path/class"
        [ -f "$class_file" ] || continue
        class=$(cat "$class_file")
        case "$class" in
            0x0600*) type="Host Bridge" ;;
            0x0604*) type="PCI Bridge" ;;
            0x0601*) type="ISA Bridge" ;;
            0x0108*) type="NVMe SSD" ;;
            0x0200*) type="Ethernet" ;;
            0x0280*) type="WiFi" ;;
            0x0300*) type="GPU/Display" ;;
            0x0403*) type="Audio" ;;
            0x0480*) type="Multimedia" ;;
            0x0c03*) type="USB Controller" ;;
            0x0c05*) type="SMBus" ;;
            0x1080*) type="Crypto/Security" ;;
            *) type="Other" ;;
        esac

        # Get driver
        driver="(none)"
        [ -L "$dev_path/driver" ] && driver=$(basename "$(readlink "$dev_path/driver")")

        desc=$(lspci -s "$dev" 2>/dev/null | cut -d: -f3- || echo "unknown")
        echo -e "  Group ${BOLD}$group_num${NC} │ $dev │ $type │ driver: $driver"
        echo -e "         │${DIM}$desc${NC}"
    done
done

pause

# ============================================================================
echo ""
echo -e "${BOLD}═══════════════════════════════════════════${NC}"
echo -e "${BOLD}  PART 4: VFIO — Userspace Device Control  ${NC}"
echo -e "${BOLD}═══════════════════════════════════════════${NC}"
echo ""
echo "VFIO (Virtual Function I/O) is the Linux framework that:"
echo ""
echo "  1. Takes a device away from its kernel driver"
echo "  2. Gives userspace a file descriptor to control it"
echo "  3. Uses the IOMMU to enforce DMA isolation"
echo ""
echo "This is how QEMU/KVM does GPU passthrough, SR-IOV, etc."
echo ""
echo "VFIO Architecture:"
echo ""
echo "  ┌──────────────────────────────────────────────────┐"
echo "  │  Userspace (your program or QEMU)                │"
echo "  │                                                  │"
echo "  │  open(/dev/vfio/N) → ioctl(MAP_DMA) → ioctl()   │"
echo "  └────────────────┬─────────────────────────────────┘"
echo "                   │"
echo "  ╔════════════════╧═════════════════════════════════╗"
echo "  ║  Kernel: VFIO Driver                            ║"
echo "  ║                                                  ║"
echo "  ║  Container ──→ Group ──→ Device                  ║"
echo "  ║      │                      │                    ║"
echo "  ║      ▼                      ▼                    ║"
echo "  ║  IOMMU Setup         Config/BAR Access           ║"
echo "  ╚════════════════╤═════════════════════════════════╝"
echo "                   │"
echo "  ┌────────────────┴─────────────────────────────────┐"
echo "  │  Hardware IOMMU (AMD-Vi / VT-d / SMMU)          │"
echo "  │                                                  │"
echo "  │  IOVA Page Tables: IOVA → Physical Address       │"
echo "  │  Faults on unmapped access                       │"
echo "  └─────────────────────────────────────────────────┘"
echo ""

echo -e "${CYAN}VFIO module status on your system:${NC}"
for mod in vfio vfio_pci vfio_iommu_type1; do
    if lsmod 2>/dev/null | grep -qw "$mod"; then
        echo -e "  ${GREEN}[loaded]${NC}    $mod"
    elif modinfo "$mod" &>/dev/null; then
        echo -e "  ${YELLOW}[available]${NC} $mod"
    else
        echo -e "  ${RED}[missing]${NC}   $mod"
    fi
done

pause

# ============================================================================
echo ""
echo -e "${BOLD}═══════════════════════════════════════════${NC}"
echo -e "${BOLD}  PART 5: How to Run the Full Lab          ${NC}"
echo -e "${BOLD}═══════════════════════════════════════════${NC}"
echo ""
echo "Now that you understand the concepts, here's how to run"
echo "the hands-on exercises. The safest target on your system:"
echo ""

# Find best candidate
BEST_DEV=""
BEST_GROUP=""
BEST_DESC=""
for group_path in /sys/kernel/iommu_groups/*/; do
    group_num=$(basename "$group_path")
    count=$(ls "$group_path/devices/" 2>/dev/null | wc -l)
    [ "$count" -ne 1 ] && continue

    for dev_path in "$group_path"/devices/*; do
        dev=$(basename "$dev_path")
        class=$(cat "$dev_path/class" 2>/dev/null || echo "")
        # Prefer Ethernet (0x0200) as it's safest to temporarily unbind
        case "$class" in
            0x0200*)
                BEST_DEV="$dev"
                BEST_GROUP="$group_num"
                BEST_DESC=$(lspci -s "$dev" 2>/dev/null)
                break 2
                ;;
        esac
    done
done

# Fallback to audio or other non-critical device
if [ -z "$BEST_DEV" ]; then
    for group_path in /sys/kernel/iommu_groups/*/; do
        group_num=$(basename "$group_path")
        count=$(ls "$group_path/devices/" 2>/dev/null | wc -l)
        [ "$count" -ne 1 ] && continue

        for dev_path in "$group_path"/devices/*; do
            dev=$(basename "$dev_path")
            class=$(cat "$dev_path/class" 2>/dev/null || echo "")
            case "$class" in
                0x0403*|0x0480*)
                    BEST_DEV="$dev"
                    BEST_GROUP="$group_num"
                    BEST_DESC=$(lspci -s "$dev" 2>/dev/null)
                    break 2
                    ;;
            esac
        done
    done
fi

if [ -n "$BEST_DEV" ]; then
    echo -e "  ${GREEN}Recommended device:${NC} $BEST_DEV (Group $BEST_GROUP)"
    echo -e "  $BEST_DESC"
    echo ""
    echo "  Steps to run:"
    echo ""
    echo -e "  ${BOLD}1.${NC} Bind device to VFIO:"
    echo "     sudo ./scripts/02_vfio_bind.sh $BEST_DEV"
    echo ""
    echo -e "  ${BOLD}2.${NC} Build and run the DMA demo:"
    echo "     cd src && make && sudo ./vfio_dma_demo $BEST_GROUP"
    echo ""
    echo -e "  ${BOLD}3.${NC} In another terminal, start the violation logger:"
    echo "     sudo ./scripts/04_dma_violation_logger.sh"
    echo ""
    echo -e "  ${BOLD}4.${NC} When done, restore the device:"
    echo "     sudo ./scripts/03_vfio_unbind.sh $BEST_DEV"
else
    echo -e "  ${YELLOW}No ideal standalone device found for safe passthrough.${NC}"
    echo "  You can still explore with the topology scripts and violation logger."
fi

pause

# ============================================================================
echo ""
echo -e "${BOLD}═══════════════════════════════════════════${NC}"
echo -e "${BOLD}  PART 6: IOMMU Fault Check                ${NC}"
echo -e "${BOLD}═══════════════════════════════════════════${NC}"
echo ""
echo -e "${CYAN}Checking kernel log for any IOMMU faults...${NC}"
echo ""

FAULTS=$(dmesg 2>/dev/null | grep -i -E "AMD-Vi.*fault|DMAR.*fault|IO_PAGE_FAULT|iommu.*fault" || true)
if [ -n "$FAULTS" ]; then
    echo -e "${RED}IOMMU faults found!${NC}"
    echo "$FAULTS" | tail -10
else
    echo -e "${GREEN}No IOMMU faults detected.${NC}"
    echo "This means all DMA is currently operating within bounds."
fi

echo ""
echo -e "${BOLD}═══════════════════════════════════════════${NC}"
echo -e "${BOLD}  PART 7: SMMU — The ARM Equivalent         ${NC}"
echo -e "${BOLD}═══════════════════════════════════════════${NC}"
echo ""
echo "Your system uses AMD-Vi, but the concepts map directly to ARM SMMU:"
echo ""
echo "  ┌──────────────┬──────────────┬──────────────┐"
echo "  │   AMD-Vi     │   Intel VT-d │   ARM SMMU   │"
echo "  ├──────────────┼──────────────┼──────────────┤"
echo "  │ IOMMU Group  │ IOMMU Group  │ Stream Group │"
echo "  │ Device Table │ Root Entry   │ Stream Table │"
echo "  │ IO Page Table│ Context Entry│ Stage 1/2    │"
echo "  │ PPR Log      │ Fault Log    │ Event Queue  │"
echo "  │ IVHD (ACPI)  │ DMAR (ACPI)  │ DT/IORT      │"
echo "  └──────────────┴──────────────┴──────────────┘"
echo ""
echo "  Key SMMU concepts (ARM):"
echo "  • StreamID: Identifies a device (like PCI BDF)"
echo "  • Stage 1: Translates VA → IPA (for a VM's view)"
echo "  • Stage 2: Translates IPA → PA (hypervisor control)"
echo "  • Two-stage translation enables nested virtualization"

echo ""
echo -e "${BOLD}╔══════════════════════════════════════════════════╗${NC}"
echo -e "${BOLD}║   Lab Complete! You've learned about:            ║${NC}"
echo -e "${BOLD}║                                                  ║${NC}"
echo -e "${BOLD}║   • DMA attacks and why they're dangerous        ║${NC}"
echo -e "${BOLD}║   • IOMMU/SMMU architecture and isolation        ║${NC}"
echo -e "${BOLD}║   • IOMMU groups and device assignment           ║${NC}"
echo -e "${BOLD}║   • VFIO for userspace device control            ║${NC}"
echo -e "${BOLD}║   • How DMA violations are detected              ║${NC}"
echo -e "${BOLD}║   • Cross-platform comparison (AMD/Intel/ARM)    ║${NC}"
echo -e "${BOLD}╚══════════════════════════════════════════════════╝${NC}"
