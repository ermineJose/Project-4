/* ============================================================================
 * VFIO DMA Isolation Demo
 * Lab Step 4: Userspace program that interacts with VFIO
 * ============================================================================
 *
 * This program demonstrates:
 *   1. Opening a VFIO group and device
 *   2. Setting up DMA mappings through the IOMMU
 *   3. Reading device configuration space
 *   4. Showing how DMA is constrained to mapped regions only
 *
 * Compile: gcc -o vfio_dma_demo vfio_dma_demo.c -Wall -Wextra
 * Usage:   sudo ./vfio_dma_demo <iommu_group_number>
 *
 * The device must first be bound to vfio-pci using 02_vfio_bind.sh
 * ============================================================================
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <dirent.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <stdint.h>
#include <linux/vfio.h>

#define LOG(fmt, ...) printf("[VFIO-DMA] " fmt "\n", ##__VA_ARGS__)
#define ERR(fmt, ...) fprintf(stderr, "[ERROR]    " fmt ": %s\n", ##__VA_ARGS__, strerror(errno))

/* Size of our DMA buffer — 4 KB (one page) */
#define DMA_BUF_SIZE   (4096)
/* IOVA (I/O Virtual Address) where the device will "see" our buffer */
#define DMA_IOVA_BASE  0x100000

/*
 * find_first_device_in_group - Find the first PCI BDF in an IOMMU group
 */
static int find_first_device_in_group(int group_num, char *bdf_out, size_t bdf_len)
{
    char path[256];
    snprintf(path, sizeof(path), "/sys/kernel/iommu_groups/%d/devices", group_num);

    DIR *dir = opendir(path);
    if (!dir)
        return -1;

    struct dirent *entry;
    while ((entry = readdir(dir)) != NULL) {
        if (entry->d_name[0] != '.') {
            snprintf(bdf_out, bdf_len, "%s", entry->d_name);
            closedir(dir);
            return 0;
        }
    }

    closedir(dir);
    return -1;
}

/*
 * dump_pci_config - Read and display PCI configuration space header
 *
 * This reads through VFIO (which goes through the IOMMU), NOT by
 * directly accessing /sys/bus/pci. This proves the VFIO path works.
 */
static void dump_pci_config(int device_fd)
{
    struct vfio_region_info region_info = {
        .argsz = sizeof(region_info),
        .index = VFIO_PCI_CONFIG_REGION_INDEX,
    };

    if (ioctl(device_fd, VFIO_DEVICE_GET_REGION_INFO, &region_info) < 0) {
        ERR("Failed to get config region info");
        return;
    }

    LOG("PCI Config Space Region:");
    LOG("  Size:   %llu bytes", (unsigned long long)region_info.size);
    LOG("  Offset: 0x%llx", (unsigned long long)region_info.offset);
    LOG("  Flags:  0x%x (read=%d, write=%d)",
        region_info.flags,
        !!(region_info.flags & VFIO_REGION_INFO_FLAG_READ),
        !!(region_info.flags & VFIO_REGION_INFO_FLAG_WRITE));

    /* Read standard PCI header (64 bytes) */
    unsigned char config[64];
    ssize_t n = pread(device_fd, config, sizeof(config), region_info.offset);
    if (n < 0) {
        ERR("Failed to read PCI config");
        return;
    }

    uint16_t vendor = config[0] | (config[1] << 8);
    uint16_t device = config[2] | (config[3] << 8);
    uint16_t command = config[4] | (config[5] << 8);
    uint16_t status  = config[6] | (config[7] << 8);
    uint8_t  rev     = config[8];
    uint8_t  class_code[3] = { config[9], config[10], config[11] };

    LOG("");
    LOG("  Vendor ID:  0x%04x", vendor);
    LOG("  Device ID:  0x%04x", device);
    LOG("  Command:    0x%04x (Bus Master=%d, Memory=%d, IO=%d)",
        command,
        !!(command & 0x04),   /* Bus Master Enable */
        !!(command & 0x02),   /* Memory Space Enable */
        !!(command & 0x01));  /* IO Space Enable */
    LOG("  Status:     0x%04x", status);
    LOG("  Revision:   0x%02x", rev);
    LOG("  Class Code: %02x%02x%02x", class_code[2], class_code[1], class_code[0]);

    /* Highlight Bus Master bit — this is what enables DMA */
    LOG("");
    if (command & 0x04) {
        LOG("  ** Bus Master is ENABLED — device CAN initiate DMA **");
    } else {
        LOG("  ** Bus Master is DISABLED — device CANNOT initiate DMA **");
        LOG("  ** (VFIO keeps it disabled until explicitly enabled) **");
    }
}

/*
 * enumerate_regions - Show all VFIO regions (BARs + config)
 */
static void enumerate_regions(int device_fd)
{
    struct vfio_device_info dev_info = {
        .argsz = sizeof(dev_info),
    };

    if (ioctl(device_fd, VFIO_DEVICE_GET_INFO, &dev_info) < 0) {
        ERR("Failed to get device info");
        return;
    }

    LOG("");
    LOG("Device Info:");
    LOG("  Num regions: %u", dev_info.num_regions);
    LOG("  Num IRQs:    %u", dev_info.num_irqs);
    LOG("  Flags:       0x%x (reset=%d, PCI=%d)",
        dev_info.flags,
        !!(dev_info.flags & VFIO_DEVICE_FLAGS_RESET),
        !!(dev_info.flags & VFIO_DEVICE_FLAGS_PCI));
    LOG("");

    const char *region_names[] = {
        "BAR0", "BAR1", "BAR2", "BAR3", "BAR4", "BAR5",
        "ROM", "Config", "VGA"
    };

    for (uint32_t i = 0; i < dev_info.num_regions && i < 9; i++) {
        struct vfio_region_info reg = {
            .argsz = sizeof(reg),
            .index = i,
        };

        if (ioctl(device_fd, VFIO_DEVICE_GET_REGION_INFO, &reg) < 0)
            continue;

        if (reg.size == 0)
            continue;

        LOG("  Region %u (%s): size=0x%llx offset=0x%llx flags=0x%x",
            i,
            i < 9 ? region_names[i] : "?",
            (unsigned long long)reg.size,
            (unsigned long long)reg.offset,
            reg.flags);
    }
}

/*
 * demo_dma_mapping - Set up a DMA mapping through the IOMMU
 *
 * This creates a mapping in the IOMMU page tables so that:
 *   Device IOVA 0x100000 → Host physical page (our buffer)
 *
 * Without this mapping, any device DMA to 0x100000 would cause
 * an IOMMU fault (which is exactly what the violation logger detects).
 */
static int demo_dma_mapping(int container_fd)
{
    LOG("");
    LOG("========================================");
    LOG("  DMA Mapping Demo");
    LOG("========================================");

    /* Allocate a page-aligned buffer */
    void *dma_buf = mmap(NULL, DMA_BUF_SIZE,
                         PROT_READ | PROT_WRITE,
                         MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (dma_buf == MAP_FAILED) {
        ERR("Failed to allocate DMA buffer");
        return -1;
    }

    /* Write a known pattern into the buffer */
    memset(dma_buf, 0xAA, DMA_BUF_SIZE);
    LOG("Allocated DMA buffer at host VA %p (size %d)", dma_buf, DMA_BUF_SIZE);

    /* Create IOMMU mapping: IOVA → host physical address */
    struct vfio_iommu_type1_dma_map dma_map = {
        .argsz = sizeof(dma_map),
        .flags = VFIO_DMA_MAP_FLAG_READ | VFIO_DMA_MAP_FLAG_WRITE,
        .vaddr = (unsigned long)dma_buf,
        .iova  = DMA_IOVA_BASE,
        .size  = DMA_BUF_SIZE,
    };

    LOG("Requesting DMA mapping:");
    LOG("  IOVA:   0x%llx (address the device sees)",
        (unsigned long long)dma_map.iova);
    LOG("  VA:     %p (host virtual address)",
        (void *)(unsigned long)dma_map.vaddr);
    LOG("  Size:   %llu bytes", (unsigned long long)dma_map.size);
    LOG("  Access: Read + Write");

    if (ioctl(container_fd, VFIO_IOMMU_MAP_DMA, &dma_map) < 0) {
        ERR("VFIO_IOMMU_MAP_DMA failed");
        munmap(dma_buf, DMA_BUF_SIZE);
        return -1;
    }

    LOG("");
    LOG("  SUCCESS: DMA mapping established!");
    LOG("");
    LOG("  What this means:");
    LOG("  ┌──────────────────────────────────────┐");
    LOG("  │  Device DMA to IOVA 0x%06llx        │",
        (unsigned long long)DMA_IOVA_BASE);
    LOG("  │         ↓ (IOMMU translates)         │");
    LOG("  │  Host physical page (our buffer)      │");
    LOG("  │         ↓                             │");
    LOG("  │  Buffer contains: 0xAA pattern        │");
    LOG("  └──────────────────────────────────────┘");
    LOG("");
    LOG("  If the device tried to DMA to any OTHER IOVA");
    LOG("  (e.g., 0x200000), the IOMMU would BLOCK it");
    LOG("  and generate a fault — this is DMA isolation!");

    /* Now unmap to demonstrate cleanup */
    struct vfio_iommu_type1_dma_unmap dma_unmap = {
        .argsz = sizeof(dma_unmap),
        .iova  = DMA_IOVA_BASE,
        .size  = DMA_BUF_SIZE,
    };

    LOG("");
    LOG("Unmapping DMA region...");
    if (ioctl(container_fd, VFIO_IOMMU_UNMAP_DMA, &dma_unmap) < 0) {
        ERR("VFIO_IOMMU_UNMAP_DMA failed");
    } else {
        LOG("  DMA mapping removed.");
        LOG("  Now ANY DMA from this device would fault!");
    }

    munmap(dma_buf, DMA_BUF_SIZE);
    return 0;
}

/*
 * demo_iommu_info - Show IOMMU capabilities
 */
static void demo_iommu_info(int container_fd)
{
    /* Query IOVA ranges that the IOMMU supports */
    size_t info_size = sizeof(struct vfio_iommu_type1_info) + 256;
    struct vfio_iommu_type1_info *info = calloc(1, info_size);
    if (!info) return;

    info->argsz = info_size;

    if (ioctl(container_fd, VFIO_IOMMU_GET_INFO, info) < 0) {
        ERR("VFIO_IOMMU_GET_INFO failed");
        free(info);
        return;
    }

    LOG("");
    LOG("IOMMU Info:");
    LOG("  Flags: 0x%x", info->flags);
    LOG("  IOVA page granularity determined by IOMMU hardware");

    free(info);
}

int main(int argc, char *argv[])
{
    if (argc != 2) {
        fprintf(stderr, "Usage: %s <iommu_group_number>\n", argv[0]);
        fprintf(stderr, "Example: %s 11\n", argv[0]);
        fprintf(stderr, "\nFirst bind a device: sudo ./02_vfio_bind.sh 0000:02:00.0\n");
        return 1;
    }

    int group_num = atoi(argv[1]);

    LOG("========================================");
    LOG("  VFIO DMA Isolation Demo");
    LOG("========================================");
    LOG("");

    /* Step 1: Open the VFIO container */
    LOG("[Step 1] Opening VFIO container (/dev/vfio/vfio)...");
    int container_fd = open("/dev/vfio/vfio", O_RDWR);
    if (container_fd < 0) {
        ERR("Cannot open /dev/vfio/vfio (need root)");
        return 1;
    }

    int api_ver = ioctl(container_fd, VFIO_GET_API_VERSION);
    LOG("  VFIO API version: %d", api_ver);
    if (api_ver != VFIO_API_VERSION) {
        LOG("  WARNING: Expected API version %d", VFIO_API_VERSION);
    }

    /* Check IOMMU type support */
    if (ioctl(container_fd, VFIO_CHECK_EXTENSION, VFIO_TYPE1_IOMMU) != 1) {
        LOG("  ERROR: Type1 IOMMU not supported");
        close(container_fd);
        return 1;
    }
    LOG("  Type1 IOMMU: supported");

    /* Step 2: Open the VFIO group */
    char group_path[64];
    snprintf(group_path, sizeof(group_path), "/dev/vfio/%d", group_num);
    LOG("");
    LOG("[Step 2] Opening VFIO group %d (%s)...", group_num, group_path);

    int group_fd = open(group_path, O_RDWR);
    if (group_fd < 0) {
        ERR("Cannot open VFIO group %s", group_path);
        close(container_fd);
        return 1;
    }

    /* Check group viability */
    struct vfio_group_status group_status = {
        .argsz = sizeof(group_status),
    };
    if (ioctl(group_fd, VFIO_GROUP_GET_STATUS, &group_status) < 0) {
        ERR("Cannot get group status");
        close(group_fd);
        close(container_fd);
        return 1;
    }

    LOG("  Group viable: %s",
        (group_status.flags & VFIO_GROUP_FLAGS_VIABLE) ? "YES" : "NO");

    if (!(group_status.flags & VFIO_GROUP_FLAGS_VIABLE)) {
        LOG("  ERROR: Group is not viable. All devices in the group must be");
        LOG("  bound to vfio-pci or have no driver bound.");
        close(group_fd);
        close(container_fd);
        return 1;
    }

    /* Step 3: Set the IOMMU type on the container */
    LOG("");
    LOG("[Step 3] Attaching group to container with Type1 IOMMU...");

    if (ioctl(group_fd, VFIO_GROUP_SET_CONTAINER, &container_fd) < 0) {
        ERR("VFIO_GROUP_SET_CONTAINER failed");
        close(group_fd);
        close(container_fd);
        return 1;
    }

    if (ioctl(container_fd, VFIO_SET_IOMMU, VFIO_TYPE1_IOMMU) < 0) {
        ERR("VFIO_SET_IOMMU failed");
        close(group_fd);
        close(container_fd);
        return 1;
    }
    LOG("  IOMMU type set to Type1. DMA translations are now active.");

    /* Step 4: Get device fd */
    char bdf[32];
    if (find_first_device_in_group(group_num, bdf, sizeof(bdf)) < 0) {
        LOG("  ERROR: No device found in group %d", group_num);
        close(group_fd);
        close(container_fd);
        return 1;
    }

    LOG("");
    LOG("[Step 4] Getting device handle for %s...", bdf);

    int device_fd = ioctl(group_fd, VFIO_GROUP_GET_DEVICE_FD, bdf);
    if (device_fd < 0) {
        ERR("VFIO_GROUP_GET_DEVICE_FD failed for %s", bdf);
        close(group_fd);
        close(container_fd);
        return 1;
    }
    LOG("  Device FD: %d", device_fd);

    /* Step 5: Enumerate and display device info */
    LOG("");
    LOG("[Step 5] Reading device info through VFIO...");
    enumerate_regions(device_fd);
    dump_pci_config(device_fd);

    /* Step 6: Show IOMMU info */
    LOG("");
    LOG("[Step 6] Querying IOMMU capabilities...");
    demo_iommu_info(container_fd);

    /* Step 7: DMA mapping demo */
    LOG("");
    LOG("[Step 7] DMA mapping demonstration...");
    demo_dma_mapping(container_fd);

    /* Summary */
    LOG("");
    LOG("========================================");
    LOG("  Summary: What Happened");
    LOG("========================================");
    LOG("");
    LOG("  1. We opened device %s via VFIO (not direct HW access)", bdf);
    LOG("  2. VFIO set up IOMMU page tables for this device");
    LOG("  3. We read PCI config through the IOMMU-controlled path");
    LOG("  4. We mapped a DMA buffer: IOVA 0x%x → our userspace page", DMA_IOVA_BASE);
    LOG("  5. We unmapped it, leaving the device with NO valid DMA targets");
    LOG("");
    LOG("  KEY INSIGHT: Without IOMMU, a malicious device could DMA to");
    LOG("  ANY physical address (reading kernel memory, injecting code).");
    LOG("  With IOMMU, the device can ONLY access addresses we explicitly");
    LOG("  mapped — everything else causes a fault.");

    /* Cleanup */
    close(device_fd);
    close(group_fd);
    close(container_fd);

    return 0;
}
