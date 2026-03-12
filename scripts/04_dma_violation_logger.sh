#!/bin/bash
# ============================================================================
# DMA Violation / IOMMU Fault Logger
# Lab Step 5: Monitor and log IOMMU violations in real-time
# ============================================================================
# When the IOMMU blocks unauthorized DMA, it generates a fault.
# This script monitors kernel logs for these faults and records them.
#
# Usage: sudo ./04_dma_violation_logger.sh [--history]
#   --history : Show past violations from kernel log instead of live monitoring
# ============================================================================

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

LOG_DIR="/home/almamargaret/iommu-isolation-lab/logs"
LOG_FILE="$LOG_DIR/iommu_violations.log"
mkdir -p "$LOG_DIR"

echo -e "${BOLD}========================================${NC}"
echo -e "${BOLD}  IOMMU DMA Violation Logger            ${NC}"
echo -e "${BOLD}========================================${NC}"
echo ""

# Check if we can read kernel logs
if ! dmesg &>/dev/null; then
    echo -e "${RED}Cannot read kernel logs. Run with sudo.${NC}"
    exit 1
fi

# --- Mode: Show history ---
if [ "${1:-}" = "--history" ]; then
    echo -e "${CYAN}Searching kernel log for IOMMU faults...${NC}"
    echo ""

    # AMD IOMMU faults
    AMD_FAULTS=$(dmesg 2>/dev/null | grep -i -E "AMD-Vi.*fault|AMD-Vi.*error|IO_PAGE_FAULT" || true)
    # Intel IOMMU faults
    INTEL_FAULTS=$(dmesg 2>/dev/null | grep -i -E "DMAR.*fault|DMAR.*error|dmar_fault" || true)
    # Generic IOMMU faults
    GENERIC_FAULTS=$(dmesg 2>/dev/null | grep -i -E "iommu.*fault|iommu.*error|DMA.*violation" || true)

    ALL_FAULTS="${AMD_FAULTS}${INTEL_FAULTS}${GENERIC_FAULTS}"

    if [ -z "$ALL_FAULTS" ]; then
        echo -e "${GREEN}No IOMMU faults found in current kernel log.${NC}"
        echo ""
        echo "This means either:"
        echo "  1. No DMA violations have occurred (good!)"
        echo "  2. The kernel log has been rotated"
        echo "  3. IOMMU fault reporting is not enabled"
        echo ""
        echo "To generate a test event, you can:"
        echo "  - Bind a device to vfio-pci and attempt DMA without mapping"
        echo "  - Use a VM with passthrough device and access unmapped memory"
    else
        FAULT_COUNT=$(echo "$ALL_FAULTS" | wc -l)
        echo -e "${RED}Found $FAULT_COUNT IOMMU fault(s):${NC}"
        echo ""
        echo "$ALL_FAULTS" | while IFS= read -r line; do
            echo -e "  ${RED}FAULT${NC} $line"
        done

        # Save to log
        echo "--- IOMMU Fault Report $(date) ---" >> "$LOG_FILE"
        echo "$ALL_FAULTS" >> "$LOG_FILE"
        echo "" >> "$LOG_FILE"
        echo ""
        echo "Faults saved to $LOG_FILE"
    fi

    # Also check for IOMMU warnings
    echo ""
    echo -e "${CYAN}Checking for IOMMU warnings and info...${NC}"
    dmesg 2>/dev/null | grep -i -E "iommu|dmar|AMD-Vi|smmu" | grep -iv "fault\|error" | tail -20 || echo "(none)"

    exit 0
fi

# --- Mode: Live monitoring ---
echo -e "${CYAN}Starting live IOMMU fault monitor...${NC}"
echo -e "Watching for: AMD-Vi faults, DMAR faults, IO_PAGE_FAULT"
echo -e "Log file: ${CYAN}$LOG_FILE${NC}"
echo -e "Press Ctrl+C to stop."
echo ""
echo -e "${YELLOW}NOTE: To see faults, try DMA operations on a VFIO device${NC}"
echo -e "${YELLOW}or intentionally access unmapped IOVA ranges.${NC}"
echo ""

# Header for log file
{
    echo "========================================"
    echo "IOMMU Violation Log - Started $(date)"
    echo "Hostname: $(hostname)"
    echo "Kernel: $(uname -r)"
    echo "========================================"
    echo ""
} >> "$LOG_FILE"

# Monitor kernel log in real-time
# Use dmesg --follow if available, fall back to journalctl
if dmesg --follow &>/dev/null; then
    dmesg --follow 2>/dev/null | while IFS= read -r line; do
        # Check if line is IOMMU-related
        if echo "$line" | grep -qi -E "iommu|dmar|AMD-Vi|smmu|IO_PAGE_FAULT|DMA.*fault|DMA.*error"; then
            TIMESTAMP=$(date '+%Y-%m-%d %H:%M:%S')

            # Classify the event
            if echo "$line" | grep -qi -E "fault|error|violation"; then
                SEVERITY="FAULT"
                COLOR=$RED
            elif echo "$line" | grep -qi -E "warn"; then
                SEVERITY="WARN"
                COLOR=$YELLOW
            else
                SEVERITY="INFO"
                COLOR=$CYAN
            fi

            # Display
            echo -e "${COLOR}[$TIMESTAMP] [$SEVERITY]${NC} $line"

            # Log to file
            echo "[$TIMESTAMP] [$SEVERITY] $line" >> "$LOG_FILE"

            # Parse additional context for faults
            if [ "$SEVERITY" = "FAULT" ]; then
                # Try to extract IOVA and device info from AMD-Vi faults
                IOVA=$(echo "$line" | grep -oP 'address[: ]+0x[0-9a-fA-F]+' || true)
                DEV=$(echo "$line" | grep -oP '[0-9a-fA-F]{2}:[0-9a-fA-F]{2}\.[0-9a-fA-F]' || true)

                if [ -n "$IOVA" ]; then
                    echo -e "  ${RED}→ Faulting address: $IOVA${NC}"
                    echo "    Faulting address: $IOVA" >> "$LOG_FILE"
                fi
                if [ -n "$DEV" ]; then
                    DESC=$(lspci -s "$DEV" 2>/dev/null || echo "unknown")
                    echo -e "  ${RED}→ Faulting device: $DEV ($DESC)${NC}"
                    echo "    Faulting device: $DEV ($DESC)" >> "$LOG_FILE"
                fi
                echo "" >> "$LOG_FILE"
            fi
        fi
    done
else
    # Fallback: use journalctl
    journalctl -kf 2>/dev/null | while IFS= read -r line; do
        if echo "$line" | grep -qi -E "iommu|dmar|AMD-Vi|smmu|IO_PAGE_FAULT|DMA.*fault"; then
            TIMESTAMP=$(date '+%Y-%m-%d %H:%M:%S')
            echo -e "${RED}[$TIMESTAMP] [FAULT]${NC} $line"
            echo "[$TIMESTAMP] [FAULT] $line" >> "$LOG_FILE"
        fi
    done
fi
