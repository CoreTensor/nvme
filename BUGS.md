<!--
SPDX-FileCopyrightText: 2026 CoreTensor Inc.
SPDX-License-Identifier: CERN-OHL-S-2.0
-->

# Known bugs

Open bugs only. The commit that fixes a bug deletes its entry; git history
records the fix.

## Suspected (found by code reading, not yet confirmed)

- **Dataset Management (TRIM):** `rtl/nvme_cmd_exec.vhd` passes IO_DSM to
  the media adapter with `lba = 0` and `count = NR << 8` without parsing the
  DSM range list; unless the media adapter fetches the ranges from PRP1, a
  deallocate hits the wrong LBAs.
- **Flash sizing:** `G_BLOCKS = MEDIA_SECTORS / FLASH_PAGES_PER_BLK` divides
  sectors by pages per block, so with 4 KB pages and 512 B sectors the
  flash/FTL is 8x larger than `MEDIA_SECTORS`.
- **MSI-X above 4 GB:** `msix_engine` (common) is driven with 32-bit
  addresses; the upper 32 bits of MSI-X message addresses are forced to 0.
