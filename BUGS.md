<!--
SPDX-FileCopyrightText: 2026 CoreTensor Inc.
SPDX-License-Identifier: CERN-OHL-S-2.0
-->

# Known bugs

Open bugs only. The commit that fixes a bug deletes its entry; git history
records the fix.

- **Dataset Management (TRIM) deallocates the wrong LBAs:**
  `rtl/nvme_cmd_exec.vhd:210-217` passes IO_DSM to the media adapter with
  `lba = 0` (line 214) and `count = CDW10.NR << 8` (line 215) and never reads
  the range list. `rtl/nvme_media_adapter.vhd` does not fetch it either: it
  issues `BLK_OP_ERASE` with that LBA/count (lines 233-234, 241) and waits for
  completion (line 258). Any DSM therefore erases/unmaps from LBA 0 instead of
  the host's ranges, whatever the Deallocate attribute (CDW11) says. DSM is
  advertised (ONCS bit 2, `rtl/nvme_pkg.vhd:53`; Commands Supported and
  Effects entry, `rtl/npp_dmem_pkg.vhd:258`), so hosts will send it.
- **Flash/FTL sized 8x larger than the namespace:** `rtl/nvme_top.vhd:957`
  and `:985` set `G_BLOCKS = MEDIA_SECTORS / FLASH_PAGES_PER_BLK`, dividing
  sectors by pages per block. Capacity is
  `G_BLOCKS * G_PAGES_PER_BLOCK * (G_PAGE_SIZE / G_SECTOR_SIZE)` sectors
  (`flash/rtl/flash_ctrl.vhd:90`), so with the default 4 KB pages and 512 B
  sectors the flash/FTL (and the RAM back end) is 8x `MEDIA_SECTORS`. The
  formula is exact only when page size equals sector size (as in
  `fpga/ecp5/nvme_megatest.vhd`).
- **A full completion queue can be overwritten:** `rtl/nvme_queue_mgr.vhd:262–264`
  records the host's CQ head doorbell, but `rtl/nvme_cpl_writer.vhd:36–41` only
  receives the device tail and phase. In `ST_LOOKUP` and `ST_DMA_REQ` it
  proceeds without checking for space, so a stalled host can lose unread
  CQEs when the producer wraps.
- **Interrupt can precede visibility of its CQE:** `rtl/nvme_cpl_writer.vhd:207–245`
  advances through `ST_UPDATE` to `ST_IRQ` after handing off CQE data.
  It has no DMA write-response input. The shared DMA arbiter can still have
  the CQE write pending while `rtl/nvme_top.vhd:1384–1444` sends the interrupt on a
  separate AXI4-Lite master, so delivery order depends on the fabric.
- **MSI-X above 4 GB:** `rtl/nvme_top.vhd:1433-1434` drives
  `msi_axi_awaddr(63 downto 32)` to zero; `msix_engine` (common) has a 32-bit
  AXI4-Lite address, so the Message Upper Address that the host writes to the
  MSI-X table is stored but never used.
- **PRP fast path ignores the PRP1 page offset:**
  `rtl/nvme_media_adapter.vhd:264` and `:299` take the single-DMA path
  whenever the transfer is no larger than one memory page, and DMA the whole
  transfer contiguously from PRP1 (lines 269, 304). If PRP1 has a non-zero
  offset the transfer crosses into the next page, whose address is in PRP2;
  that part goes to/from the wrong host memory. (`nvme_prp_walker` handles
  the offset correctly but is not used on this path.)
- **PRP list chain pointer misdetected:** `rtl/nvme_prp_walker.vhd:242`
  treats the last entry of each 8-entry (64-byte, line 201) list fetch as the
  pointer to the next PRP list whenever more than one page remains. Per the
  spec only the last entry of a list *page* is a chain pointer, so a transfer
  needing more than 8 list entries (e.g. above 36 KB with 4 KB pages; MDTS
  allows 128 KB) uses a data page address as a list pointer.
