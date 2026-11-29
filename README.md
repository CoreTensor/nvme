<!--
SPDX-FileCopyrightText: 2026 CoreTensor Inc.
SPDX-License-Identifier: CERN-OHL-S-2.0
-->

# nvme

NVMe 1.3c storage controller in VHDL-2008. Implements the NVMe register
set, admin and I/O submission/completion queues, PRP data transfer and
MSI-X interrupts behind a PCIe function. Admin commands run as microcode on
an embedded RV32I policy processor (NPP); the I/O path goes through a media
adapter to the generic flash subsystem (`flash` repository: block-device
controller, FTL, QSPI NOR / ONFI NAND / RAM back ends).

Design notes: [DESIGN.md](DESIGN.md).

## Blocks

| File | Entity / package | Purpose |
|---|---|---|
| `rtl/nvme_top.vhd` | `nvme_top` | Controller top level; instantiates everything below plus `flash_ctrl`, the DMA arbiter and MSI-X engine |
| `rtl/nvme_pkg.vhd`, `nvme_regs_pkg.vhd` | packages | NVMe 1.3 constants/types; BAR0 register map |
| `rtl/pci_nvme_pkg.vhd` | `pci_nvme_pkg` | PCIe IDs, class code, BAR configuration for `pci_cfg_msix` |
| `rtl/nvme_mmio_regs.vhd` | `nvme_mmio_regs` | BAR0 controller registers (CAP, VS, CC, CSTS, AQA, ASQ, ACQ) |
| `rtl/nvme_doorbells.vhd` | `nvme_doorbells` | SQ tail / CQ head doorbell registers |
| `rtl/nvme_ctrl_fsm.vhd` | `nvme_ctrl_fsm` | Controller state machine: disabled, ready, shutdown |
| `rtl/nvme_queue_mgr.vhd` | `nvme_queue_mgr` | Queue contexts: base, size, head/tail, phase |
| `rtl/nvme_cmd_fetch.vhd` | `nvme_cmd_fetch` | Submission-queue fetch with round-robin arbitration |
| `rtl/nvme_cmd_exec.vhd` | `nvme_cmd_exec` | Dispatches commands to the admin processor or the I/O path |
| `rtl/nvme_prp_walker.vhd` | `nvme_prp_walker` | PRP list walker for data transfers |
| `rtl/nvme_cpl_writer.vhd` | `nvme_cpl_writer` | Completion-queue entry writer with phase tracking |
| `rtl/nvme_ident_dma.vhd` | `nvme_ident_dma` | Wrapper around common's `dmem_dma_engine` for identify/log-page data |
| `rtl/nvme_media_adapter.vhd` | `nvme_media_adapter` | Bridges NVMe I/O commands to the `flash_ctrl` block-device interface |
| `rtl/npp_core.vhd` | `npp_core` | NPP: RV32I subset + NVMe extensions |
| `rtl/npp_isa_pkg.vhd`, `npp_dmem_pkg.vhd`, `npp_ucode_pkg.vhd` | packages | NPP ISA, data memory layout, admin-command microcode ROM |
| `fpga/ecp5/nvme_megatest.vhd` | FPGA harness | ECP5 full NVMe end-to-end test with FTL (phase 12) |

`sources.mk` exports `NVME_PKGS` and `NVME_SRCS` (compile order, prefixed
with `$(NVME_DIR)`). Dependencies: `common` (AXI, DMA, MSI-X,
`pci_cfg_msix`, `rv32i_base_pkg`) and `flash` (`FLASH_PKGS`, `FLASH_SRCS`).

### Device identity

Identify Controller reports VID/SSVID 0x1234 (the QEMU/test placeholder,
same as the PCI config space in `pci_nvme_pkg`; replace with a PCI-SIG
vendor ID for products), SN `CT-NVMe-Ctrl`, MN `CoreTensor NVMe`, FR
`1.0.0` and SUBNQN `nqn.2026-11.com.coretensor:nvme:1`; the namespace
EUI-64 is 0x4354000000000001. Values are set in `rtl/npp_dmem_pkg.vhd`.

## Quick start

```sh
git clone https://github.com/CoreTensor/nvme.git
cd nvme
make setup        # pinned rtl-build, common and flash submodules
make check        # lint (--warn-error) + 24 unit/integration testbenches
make unit-test MODULE=nvme_io
```

Live dependency checkouts:
`make check RTL_BUILD=../rtl-build COMMON=../common FLASH=../flash`.

FPGA (ECP5-5G EVN, Docker): `make docker-nvme-test-ecp5`,
then `make program-nvme-test` (harness: `nvme_megatest`, full NVMe stack with
FTL on the board's SPI NOR flash).

## Tests

24 testbenches in `tests/vunit/`: per-block tests (registers, doorbells,
FSM, fetch, completion writer, PRP walker, identify DMA, burst splitter),
feature tests (AER, features, log pages, error log, NSID, LBA range, queue
operations and validation, MSI-X) and end-to-end runs through the flash
subsystem (driver model, flash E2E, overwrite, compliance). Skip lists:
`tests/skip.mk`.

## Validation status

- Simulation (GHDL): 24/24 pass.
- FPGA: ECP5-5G EVN harnesses with the board's SPI NOR flash as media.
- Not silicon-validated.
- Known bugs: [BUGS.md](BUGS.md).

## License

Copyright 2026 CoreTensor Inc.

This source describes Open Hardware and is licensed under the CERN-OHL-S v2
(CERN Open Hardware Licence Version 2 - Strongly Reciprocal). You may
redistribute and modify this source and make products using it under the
terms of the CERN-OHL-S v2 (https://cern.ch/cern-ohl). This source is
distributed WITHOUT ANY EXPRESS OR IMPLIED WARRANTY, INCLUDING OF
MERCHANTABILITY, SATISFACTORY QUALITY AND FITNESS FOR A PARTICULAR PURPOSE.
Please see the CERN-OHL-S v2 for applicable conditions.

Source location: https://github.com/CoreTensor/nvme

CoreTensor Inc. also offers alternative commercial licensing for
proprietary integration.

See [LICENSE](LICENSE).
