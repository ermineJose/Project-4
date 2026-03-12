# IOMMU / SMMU Isolation Lab

## Overview

This lab teaches DMA security by working with real IOMMU hardware on your AMD Ryzen system. You'll learn how the IOMMU prevents malicious devices from accessing arbitrary memory, how VFIO enables secure device passthrough, and how DMA violations are detected.

## System Info

- CPU: AMD Ryzen 5 7530U (AMD-Vi IOMMU)
- Kernel: 6.14.0-37-generic
- IOMMU Groups: 20 active
- VFIO: modules available

## Lab Structure

```
iommu-isolation-lab/
├── README.md                          # This file
├── scripts/
│   ├── 01_explore_iommu.sh           # Enumerate IOMMU topology
│   ├── 02_vfio_bind.sh               # Bind device to vfio-pci
│   ├── 03_vfio_unbind.sh             # Restore device to original driver
│   ├── 04_dma_violation_logger.sh    # Monitor IOMMU faults
│   └── 05_full_demo.sh               # Interactive theory + practice walkthrough
├── src/
│   ├── vfio_dma_demo.c               # Userspace VFIO DMA program
│   └── Makefile
└── logs/                              # Violation logs and state files
```

## Quick Start

```bash
# Step 0: Make scripts executable
chmod +x scripts/*.sh

# Step 1: Explore your IOMMU topology (no sudo needed for basic info)
sudo ./scripts/01_explore_iommu.sh

# Step 2: Run the full interactive walkthrough
sudo ./scripts/05_full_demo.sh

# Step 3: (Hands-on) Bind Ethernet controller to VFIO
sudo ./scripts/02_vfio_bind.sh 0000:02:00.0

# Step 4: Build and run the DMA demo
cd src && make && sudo ./vfio_dma_demo 11

# Step 5: In another terminal, watch for violations
sudo ./scripts/04_dma_violation_logger.sh

# Step 6: Restore the device when done
sudo ./scripts/03_vfio_unbind.sh 0000:02:00.0
```

## Concepts Covered

### DMA Attacks
- Devices on PCIe can directly read/write system RAM
- Without IOMMU: any device can access any physical address
- Attack vectors: Thunderbolt, malicious PCIe cards, FireWire, compromised firmware

### IOMMU (AMD-Vi / Intel VT-d)
- Hardware unit sitting between devices and memory
- Maintains per-device page tables (IOVA → Physical Address)
- Blocks unmapped accesses, generating faults
- Enables safe device assignment to VMs and userspace

### ARM SMMU Equivalent
- StreamID identifies devices (like PCI BDF)
- Stage 1 translation: VA → IPA (guest's view)
- Stage 2 translation: IPA → PA (hypervisor's view)
- Event queue captures faults (like AMD-Vi's fault log)

### VFIO Framework
- Linux subsystem for safe userspace device drivers
- Container → Group → Device hierarchy
- Enforces IOMMU isolation at every level
- Used by QEMU/KVM, DPDK, SPDK for device passthrough

### IOMMU Groups
- Smallest unit of isolation the hardware can enforce
- Devices behind the same PCIe bridge share a group
- For passthrough, all devices in a group must be assigned together

## Safe Device Recommendation

The Realtek Ethernet controller (`0000:02:00.0`, IOMMU Group 11) is the safest device to experiment with — it's in its own IOMMU group and temporarily losing Ethernet won't brick your system (you still have WiFi).

## What Each Script Teaches

| Script | Teaches |
|--------|---------|
| `01_explore_iommu.sh` | How IOMMU groups map to physical devices; which devices share isolation domains |
| `02_vfio_bind.sh` | How to take a device from kernel control and give it to VFIO; the driver_override mechanism |
| `03_vfio_unbind.sh` | How to safely return a device; why state management matters |
| `04_dma_violation_logger.sh` | How IOMMU faults appear in kernel logs; real-time security monitoring |
| `05_full_demo.sh` | Complete theory walkthrough with your actual hardware |
| `vfio_dma_demo.c` | VFIO API: opening containers/groups, mapping DMA buffers, reading PCI config through IOMMU |
