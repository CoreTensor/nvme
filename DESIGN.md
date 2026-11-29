<!--
SPDX-FileCopyrightText: 2026 CoreTensor Inc.
SPDX-License-Identifier: CERN-OHL-S-2.0
-->

# NVMe controller design

## A) Overview

- **Source root:** `rtl/` (compile order in `sources.mk`)
- **Top-level entity:** `nvme_top` (`rtl/nvme_top.vhd`)
- **Spec reference:** NVM Express Base Specification 1.3c
- **Shared RTL:**
  - `common` submodule (`$(COMMON_PKGS)`, `$(PCI_PKGS)`, `$(PCI_RTL)`): `pci_cfg_msix` (PCIe Type 0 config space + MSI-X and PM capabilities), `dma_arbiter` (N-channel DMA to AXI4 master), `msix_engine` (MSI-X table/PBA and message writes), `dmem_dma_engine` + `axi_burst_splitter` (used by `nvme_ident_dma`), AXI/DMA packages, `rv32i_base_pkg`, `safe_numeric_pkg`.
  - `flash` submodule (`$(FLASH_PKGS)`, `$(FLASH_SRCS)`): `nvme_top` instantiates `flash_ftl` (when `ENABLE_FTL`) and `flash_ctrl`; `nvme_media_adapter` and `nvme_top` use `flash_pkg`.
- **External interfaces:**
  - **Clock/Reset:** Single `clk` + async `rst` (asynchronous-assert, synchronous-deassert reset synchronizer inside `nvme_top`)
  - **PCIe Config:** 8-bit addr, 32-bit data, byte-enables (flat signals to `pci_cfg_msix`)
  - **BAR0 MMIO:** 16-bit addr, 32-bit data, byte-enables (controller regs + doorbells + MSI-X)
  - **AXI4 Master (DMA):** 64-bit address, 128-bit data, full AXI4 burst (SQE fetch, CQE write, data read/write, PRP fetch, Identify DMA)
  - **AXI4-Lite Master (MSI-X):** 64-bit address port, 32-bit data (MSI-X interrupt writes; `msix_engine` drives 32 address bits, the upper 32 are zero)
  - **Legacy INTx:** `intx_irq` output (active when MSI-X disabled)
  - **SPI NOR:** `spi_sclk`, `spi_cs_n`, `spi_io_*` from `flash_ctrl` (used when `FLASH_PHY_TYPE = PHY_QSPI`; ONFI pins are not brought out)
- **Queues:** 1 admin + `NVME_NUM_IO_QUEUES` (8) I/O queues, fixed in `nvme_pkg`
- **Generics:**
  - `MEDIA_SECTORS` (default 2048) -- namespace size in LBAs; also sizes the flash geometry
  - `FLASH_PHY_TYPE` (default `PHY_RAM`), `ENABLE_FTL` (default true), `FLASH_PAGE_SIZE`, `FLASH_PAGES_PER_BLK`, `FLASH_SECTOR_SIZE`, `QSPI_CLK_DIV`, `FLASH_OFFSET` -- passed to `flash_ftl`/`flash_ctrl`
  - `LBA_DATA_SIZE_LOG2` (default 9 = 512 B LBAs), `NPP_DMEM_SIZE` (NPP data memory in words, default 16384), `SYNTHESIS` (default false; true selects a ~20 s CC.EN timeout at 24 MHz instead of 256 cycles)

## B) Block Diagram

```
                    +--------------------------------------------------------------+
                    |                      nvme_top                                 |
  cfg_* ---------->|  +---------------+                                             |
                    |  | pci_cfg_msix  | [common] bus master, MSI-X en, func mask  |
                    |  +---------------+                                             |
                    |                                                                |
  reg_* ---------->|  +---------------+  +-------------+  +---------------+          |
                    |  | nvme_mmio_regs|  | nvme_ctrl_  |  | nvme_doorbells|          |
                    |  | (CAP,CC,CSTS, |  | fsm         |  | (SQ tail,    |          |
                    |  |  AQA,ASQ,ACQ) |  | (DISABLED -> |  |  CQ head)    |          |
                    |  +---------------+  |  READY ->   |  +---------------+          |
                    |         |           |  SHUTDOWN)   |        |                   |
                    |         v           +-------------+        v                   |
                    |  +------------------------------------------------------+      |
                    |  |                 nvme_queue_mgr                        |      |
                    |  |  (SQ/CQ context: base, size, head, tail, phase, IV)  |      |
                    |  +------------------------------------------------------+      |
                    |         |                    |                                  |
                    |         v                    v                                  |
                    |  +---------------+    +---------------+                         |
                    |  | nvme_cmd_fetch|    | nvme_cpl_     |                         |
                    |  | (round-robin  |    | writer        |                         |
                    |  |  SQ arbiter)  |    | (phase track) |                         |
                    |  +---------------+    +---------------+                         |
                    |         |                    ^                                  |
                    |         v                    |                                  |
                    |  +--------------------------------------------+                |
                    |  |            nvme_cmd_exec                    |                |
                    |  |  (admin dispatch -> npp_core)               |                |
                    |  |  (I/O dispatch   -> nvme_media_adapter)    |                |
                    |  +--------------------------------------------+                |
                    |         |                    |                                  |
                    |    admin|               I/O  |                                  |
                    |         v                    v                                  |
                    |  +---------------+    +------------------+  +---------------+   |
                    |  | npp_core      |    | nvme_media_      |  | nvme_prp_     |   |
                    |  | (RV32I +      |    | adapter           |  | walker        |   |
                    |  |  CUSTOM-0)    |    | (NVMe <-> flash) |  | (PRP list)    |   |
                    |  +---------------+    +------------------+  +---------------+   |
                    |         |                    |                                  |
                    |         v                    v                                  |
                    |  +---------------+    +---------------+                         |
                    |  | nvme_ident_dma|    | flash_ftl     |  [flash] (ENABLE_FTL)   |
                    |  | (NPP DMEM ->  |    |      |        |                         |
                    |  |  host DMA)    |    | flash_ctrl    |  [flash] RAM/QSPI/ONFI  |
                    |  +---------------+    +---------------+                         |
                    |         |                    |                                  |
                    |         v                    v                                  |
                    |  +------------------------------------------------------+      |
                    |  |             dma_arbiter  [common]                     |      |
                    |  |  (rd: cmd_fetch, media data rd, prp_walker;          |      |
                    |  |   wr: cpl_writer, media data wr, ident_dma)          |      |
                    |  +------------------------------------------------------+      |
                    |         |                                                      |
  m_axi_* <--------|---------|                                                      |
                    |                                                                |
                    |  +---------------+                                             |
                    |  | msix_engine   |  [common] 9 vectors, AXI4-Lite master      |
  msi_axi_* <------|--| (table+PBA)   |                                             |
  intx_irq <-------|--+---------------+                                             |
                    +--------------------------------------------------------------+
```

## C) Major Blocks Table

| Block | Entity | Location | Domain | Interfaces | Notes |
|-------|--------|----------|--------|------------|-------|
| PCIe Config | `pci_cfg_msix` | `common/rtl/pci_cfg_msix.vhd` | clk/rst_sync | cfg_addr/wdata/be/rdata, bus_master_en, msix_enable, msix_func_mask | Generic; configured by generics in `nvme_top` |
| MMIO Registers | `nvme_mmio_regs` | `rtl/nvme_mmio_regs.vhd` | clk/rst_sync | 12-bit addr register bus; CC, CSTS, AQA, ASQ, ACQ outputs | CAP/VS read-only; CC write-masked; AQA/ASQ/ACQ only writable when CC.EN=0 |
| Controller FSM | `nvme_ctrl_fsm` | `rtl/nvme_ctrl_fsm.vhd` | clk/rst_sync | CC/CSTS fields, init_admin_queue pulse, drain_queues | 6-state: RESET_DISABLED->WAIT_ENABLE->READY->DRAIN/SHUTDOWN/FATAL |
| Doorbells | `nvme_doorbells` | `rtl/nvme_doorbells.vhd` | clk/rst_sync | BAR0 address decode, flat SQ tail / CQ head vectors, update pulses | Edge-detected write; 9 queues |
| Queue Manager | `nvme_queue_mgr` | `rtl/nvme_queue_mgr.vhd` | clk/rst_sync | Create/Delete SQ/CQ, lookup SQ/CQ context, head/tail/phase updates | Array of `queue_ctx_t` records; combinational lookup |
| Command Fetch | `nvme_cmd_fetch` | `rtl/nvme_cmd_fetch.vhd` | clk/rst_sync | sq_has_work vector, DMA read req/data, fetched cmd output | Round-robin SQ arbitration; 4-beat DMA for 64B SQE |
| Command Executor | `nvme_cmd_exec` | `rtl/nvme_cmd_exec.vhd` | clk/rst_sync | Fetched cmd input, admin/media dispatch, completion output | Routes admin (SQ0) to npp_core, I/O to media_adapter |
| Completion Writer | `nvme_cpl_writer` | `rtl/nvme_cpl_writer.vhd` | clk/rst_sync | Completion req, CQ context lookup, DMA write, IRQ request | 1-beat DMA for 16B CQE; phase tracking and toggle |
| PRP Walker | `nvme_prp_walker` | `rtl/nvme_prp_walker.vhd` | clk/rst_sync | PRP1/PRP2/length input, segment output, DMA for PRP list fetch | MPS-aware page alignment; 8-entry PRP list buffer |
| DMA Arbiter | `dma_arbiter` | `common/rtl/dma_arbiter.vhd` | clk/rst_sync | 3 read + 3 write channels -> AXI4 master (128-bit, 64-bit addr) | `G_ROUND_ROBIN => true` |
| MSI-X Engine | `msix_engine` | `common/rtl/msix_engine.vhd` | clk/rst_sync | IRQ req bitmask, MSI-X table R/W, PBA, AXI4-Lite master | 9 vectors; per-vector mask; function mask |
| Media Adapter | `nvme_media_adapter` | `rtl/nvme_media_adapter.vhd` | clk/rst_sync | NVMe cmd/cpl, flash blk_cmd/cpl, DMA rd/wr, PRP walker, data stream | Translates NVMe opcodes to flash opcodes; PRP1 fast path when transfer <= memory page size, PRP walker otherwise |
| Identify DMA | `nvme_ident_dma` | `rtl/nvme_ident_dma.vhd` | clk/rst_sync | Trigger (host addr, max index), NPP DMEM read port, DMA write channel | Thin wrapper around `common`'s `dmem_dma_engine` (burst-splitter mode) |
| Admin Processor | `npp_core` | `rtl/npp_core.vhd` | clk/rst_sync | Admin cmd input, completion output, qmgr interface, ident_dma trigger, hardware counters | RV32I + CUSTOM-0 extensions; elaboration-time IMEM/DMEM init |
| FTL | `flash_ftl` | `flash/rtl/flash_ftl.vhd` | clk/rst_sync | block interface on both sides | Present when `ENABLE_FTL`; otherwise a pass-through |
| Flash Controller | `flash_ctrl` | `flash/rtl/flash_ctrl.vhd` | clk/rst_sync | blk_cmd/cpl, blk_wr/rd data streams, SPI pins | Back end chosen by `FLASH_PHY_TYPE` (RAM default, QSPI on the FPGA harness) |

## D) Per-Block Briefs

### PCIe Configuration (`pci_cfg_msix`, common)

`common`'s generic PCIe Type 0 configuration space, instantiated with: vendor/device ID 0x1234/0x0108, subsystem 0x1234/0x0001, class code 0x010802 (NVMe), BAR0 64-bit 16 KB, 9 MSI-X vectors (capability at 0x50, table at BAR0+0x2000, PBA at BAR0+0x3000), and a Power Management capability at 0x60. `nvme_top` passes these as literal generics; the same values are defined in `pci_nvme_pkg`, which `npp_dmem_pkg` (Identify VID/SSVID) and the testbenches use. `nvme_top` consumes `bus_master_en` (gates all DMA requests), `msix_enable` and `msix_func_mask`.

### MMIO Registers (`nvme_mmio_regs`)

Implements the NVMe BAR0 register set per spec Section 3: CAP (read-only, MQES=2047, TO=40, MPSMIN=0, MPSMAX=5), VS (1.3.0), CC (write-masked), CSTS (assembled from FSM outputs), AQA/ASQ/ACQ (writable only when CC.EN=0), INTMS (RW1S) / INTMC (RW1C). Read data is registered (1-cycle latency).

### Controller FSM (`nvme_ctrl_fsm`)

Six-state machine implementing the NVMe controller lifecycle (Section 7.6.1): `ST_RESET_DISABLED` -> `ST_WAIT_ENABLE` (requires ASQ/ACQ aligned to the CC.MPS page size, non-zero AQA sizes, and CC.IOSQES=6 / CC.IOCQES=4) -> `ST_READY` -> `ST_DRAIN` or `ST_SHUTDOWN` or `ST_FATAL`. Generates `ctrl_enabled` (high only in `ST_READY`), `init_admin_queue` pulse (deferred by 1 cycle so queue_mgr sees `ctrl_enabled=1`), and `drain_queues` pulse. If the configuration is not valid before the enable timeout, the FSM enters `ST_FATAL` (CSTS.CFS=1); the timeout is the `ENABLE_TIMEOUT_CYCLES` generic, which `nvme_top` sets to 256 cycles, or 480,000,000 (~20 s at 24 MHz) when `SYNTHESIS = true`. `fatal_error` from `nvme_top` (NPP watchdog or AXI error response) also forces `ST_FATAL`.

### Doorbells (`nvme_doorbells`)

Implements SQ Tail and CQ Head doorbell registers for 9 queues (1 admin + 8 I/O). Address decoding uses functions from `nvme_regs_pkg`. Writes are edge-detected (rising edge of `db_wen`) and gated by `ctrl_enabled`. Produces per-queue update pulse vectors consumed by the queue manager.

### Queue Manager (`nvme_queue_mgr`)

Central queue context storage: arrays of `queue_ctx_t` records (valid, base, size, head, tail, phase, cqid, iv, ien) for 9 SQ and 9 CQ slots. Provides combinational lookup ports for cmd_fetch (SQ) and cpl_writer (CQ). Accepts doorbell-driven tail/head updates, internal head/tail/phase updates from fetch/completion engines, and Create/Delete SQ/CQ operations from the admin processor. `sq_has_work` is generated combinationally: `valid AND (head != tail)`.

### Command Fetch (`nvme_cmd_fetch`)

Round-robin arbiter that scans `sq_has_work` to select the next SQ with pending commands. Looks up queue context, computes SQE address (`base + head * 64`), issues a 4-beat DMA read through the arbiter, reassembles the 512-bit SQE, advances the SQ head pointer, and presents the command to `nvme_cmd_exec`.

### Command Executor (`nvme_cmd_exec`)

Dispatcher that routes fetched commands based on SQID: admin commands (SQID=0) go to `npp_core`, I/O commands go to `nvme_media_adapter`. I/O Read/Write/WriteZeroes/DSM are dispatched to media; Flush completes immediately with success; unknown opcodes return `SC_INVALID_OPCODE`. Supports deferred completion (`admin_cmd_deferred`) for Async Event Requests; AER completions from `npp_core` are posted on the admin CQ ahead of new commands. Read/Write/Write Zeroes/DSM addressed to an NSID other than 1 or 0xFFFFFFFF complete with Invalid Namespace. For DSM it passes `lba = 0` and `count = CDW10.NR << 8` without reading the range list (see BUGS.md).

### Completion Writer (`nvme_cpl_writer`)

Takes completion requests, looks up CQ context (base, tail, phase, IV, IEN), computes CQE address (`base + tail * 16`), issues 1-beat DMA write with the 128-bit CQE, advances the CQ tail, toggles phase on wrap, and fires an IRQ request if interrupts are enabled for that CQ.

### PRP Walker (`nvme_prp_walker`)

Translates NVMe PRP (Physical Region Page) pairs into physical address segments. The PRP1 segment runs from PRP1 to the end of its page (offset-aware). If the remainder fits in one page, PRP2 is emitted as the final segment; otherwise PRP2 is a PRP list pointer, and the walker reads the list from host memory via DMA 8 entries (64 bytes) at a time, emitting one page-sized segment per entry. When more than one page remains at the last entry of an 8-entry fetch, that entry is taken as the pointer to the next list. Page size is MPS-aware (`2^(12+MPS)`).

### DMA Arbiter (`dma_arbiter`, common)

`common`'s N-channel DMA arbiter, instantiated with 3 read and 3 write channels and round-robin arbitration, driving one AXI4 master (128-bit data, 64-bit address, INCR bursts). Read channels: 0 command fetch, 1 media data read (NVMe Write), 2 PRP walker list fetch. Write channels: 0 completion writer, 1 media data write (NVMe Read), 2 identify DMA. Every request is gated by `bus_master_en`.

### MSI-X Engine (`msix_engine`, common)

`common`'s MSI-X engine with `NUM_VECTORS => 9` (1 admin + 8 I/O): table (address, data, mask per entry) and PBA in registers, read/written through BAR0 at 0x2000/0x3000. An IRQ bridge in `nvme_top` converts the completion writer's vector into the `irq_req` bitmask. Messages are delivered as AXI4-Lite writes with a 32-bit address; `nvme_top` zero-extends it onto the 64-bit `msi_axi_awaddr` port.

### Media Adapter (`nvme_media_adapter`)

Bridges NVMe command/completion interface to the generic `flash_ctrl` block device interface. Translates opcodes: `IO_READ` -> `BLK_OP_READ`, `IO_WRITE` -> `BLK_OP_WRITE`, `IO_WRITE_ZEROES`/`IO_DSM` -> `BLK_OP_ERASE`, using the LBA and count passed by `nvme_cmd_exec` (the adapter does not fetch a DSM range list). Read/Write are range-checked against `G_TOTAL_SECTORS` (`MEDIA_SECTORS`) before reaching flash. When the transfer is no larger than one memory page, it does a single DMA at PRP1 (fast path); otherwise it invokes the PRP walker and processes segments iteratively. Data streaming is 128-bit with valid/ready handshake. Flash status codes are translated back to NVMe status (success, LBA out of range, media error, abort, otherwise internal error).

### Identify DMA Engine (`nvme_ident_dma`)

Thin wrapper around `common`'s `dmem_dma_engine` (burst-splitter mode, no WSTRB). `npp_core` triggers it with a host address and the last beat index (`trigger_max_idx`, 8 bits: beats = max_idx + 1, at most 4 KB per trigger); the DMEM base word address comes from NPP CSR 0x26. The engine reads 128-bit words from the NPP data memory and writes them to the host through DMA write channel 2, then pulses `done`/`done_error` back to `npp_core`.

Identify and log data live in NPP DMEM, pre-populated at elaboration by `npp_dmem_pkg`: Identify Controller (4 KB), Identify Namespace (4 KB), Active NSID List (4 KB), NS ID Descriptor List (4 KB), Firmware Slot log (512 B), Error Information log (8 × 64 B entries, written by `npp_core` on errors), a SMART work area (512 B, filled by firmware from hardware counters such as data units read/written), and the Commands Supported and Effects log (4 KB). Device identity strings are set in `npp_dmem_pkg`.

### Admin Processor (`npp_core`)

RV32I microcode-driven admin command processor (NVMe Policy Processor). Multi-cycle FSM: IDLE -> FETCH -> FETCH_WAIT -> DECODE -> EXECUTE -> MEMORY -> MEM_ACCESS -> WRITEBACK, plus wait states for the queue manager and identify DMA, error-log capture, and HALT. IMEM (512 words) is initialized at elaboration time from `npp_ucode_pkg`; DMEM (16384 words = 64 KB) from `npp_dmem_pkg`. Extends RV32I with CUSTOM-0 instructions (`npp_isa_pkg`): FSQE/RSQE (fetch/read SQE words), ECPL (emit completion), CSRS/CSRW (CSR read/write), DMA_S/DMA_W (trigger/wait DMA), HALT. CSRs hold command fields, completion status, feature values, hardware counters and AER state. Handles: Identify (CNS 0/1/2/3, and CNS 5 answered as CNS 0), Create/Delete SQ/CQ, Set/Get Features (FIDs 0x01-0x0B), Get Log Page (Error Information, SMART/Health, Firmware Slot, Commands Supported and Effects), Abort (completes successfully with DW0 bit 0 = 1, command not aborted), Async Event Request (4 outstanding CIDs). A watchdog in `nvme_top` raises a fatal controller error if an admin command never completes.

### Flash Path (`flash_ftl`, `flash_ctrl`, flash submodule)

`nvme_media_adapter` drives the logical side of `flash_ftl` (page-level mapping, out-of-place writes, garbage collection, 4 reserve blocks); its physical side drives `flash_ctrl`. With `ENABLE_FTL = false` the two block interfaces are connected directly. `flash_ctrl`'s back end is selected by `FLASH_PHY_TYPE`: RAM for simulation, QSPI NOR for the ECP5 harness (pins on the `spi_*` ports); the ONFI pins are left unconnected. Both are sized with `G_BLOCKS = MEDIA_SECTORS / FLASH_PAGES_PER_BLK`.

## E) Navigation Appendix

### Start Here

| Purpose | File |
|---------|------|
| Top-level integrator | `rtl/nvme_top.vhd` |
| NVMe types/constants | `rtl/nvme_pkg.vhd` |
| BAR0 register map | `rtl/nvme_regs_pkg.vhd` |
| PCIe IDs / BAR config | `rtl/pci_nvme_pkg.vhd` (+ `pci_cfg_msix` generics in `nvme_top`) |
| NPP data memory image | `rtl/npp_dmem_pkg.vhd` |
| Admin microcode ROM | `rtl/npp_ucode_pkg.vhd` |
| Admin ISA definition | `rtl/npp_isa_pkg.vhd` |
| Flash backend (shared) | `flash/rtl/flash_ctrl.vhd` |
| Build manifest | `sources.mk` |

### Package Dependencies

| Package | File | Used By |
|---------|------|---------|
| `nvme_pkg` | `rtl/nvme_pkg.vhd` | NVMe entities |
| `nvme_regs_pkg` | `rtl/nvme_regs_pkg.vhd` | `nvme_mmio_regs`, `nvme_doorbells`, `nvme_top` |
| `npp_isa_pkg` | `rtl/npp_isa_pkg.vhd` | `npp_core`, `npp_ucode_pkg` |
| `npp_dmem_pkg` | `rtl/npp_dmem_pkg.vhd` | `npp_core`, `npp_ucode_pkg` |
| `npp_ucode_pkg` | `rtl/npp_ucode_pkg.vhd` | `npp_core` |
| `flash_pkg` | `flash/rtl/flash_pkg.vhd` | `nvme_top`, `nvme_media_adapter` |
| `flash_ftl_pkg` | `flash/rtl/flash_ftl_pkg.vhd` | `nvme_top` |
| `pci_nvme_pkg` | `rtl/pci_nvme_pkg.vhd` | `npp_dmem_pkg`, testbenches |

### Testbenches (`tests/vunit/`)

| Test | Coverage |
|------|----------|
| `tb_nvme_regs` | MMIO registers and PCIe configuration |
| `tb_nvme_ctrl_fsm` | Controller state machine transitions |
| `tb_nvme_doorbells` | Doorbell decode, SQ tail / CQ head, update pulses |
| `tb_nvme_queue_ops` | Queue manager: admin init, create/delete SQ/CQ, lookup, `sq_has_work` |
| `tb_nvme_queue_validation` | Queue size validation |
| `tb_nvme_cmd_fetch` | SQE fetch, head advance, round-robin |
| `tb_nvme_io` | `nvme_cmd_exec`: I/O dispatch, Flush, invalid opcode, admin dispatch |
| `tb_nvme_nsid` | NSID validation in `nvme_cmd_exec` |
| `tb_nvme_cpl_writer` | CQE assembly, phase, tail wrap, IRQ, backpressure |
| `tb_nvme_msix` | `msix_engine` in NVMe configuration |
| `tb_nvme_prp_walker` | Single-page, two-page, PRP list |
| `tb_nvme_prp_walker_e2e` | PRP walker through `nvme_top` |
| `tb_nvme_ident_dma` | DMEM-to-host DMA |
| `tb_axi_burst_splitter` | `common`'s burst splitter: 4 KB boundary splitting, errors |
| `tb_nvme_integration` | `nvme_top`: enable, admin queue, fetch, completion |
| `tb_nvme_e2e_driver` | Driver-style init-through-I/O sequence |
| `tb_nvme_flash_e2e` | NVMe I/O through to `flash_ctrl` |
| `tb_nvme_flash_overwrite` | FTL out-of-place overwrite correctness |
| `tb_nvme_lba_range` | LBA range validation in `nvme_media_adapter` |
| `tb_nvme_features` | Set/Get Features |
| `tb_nvme_log_pages` | Get Log Page (Error, SMART, FW slot, invalid LID) |
| `tb_nvme_error_log` | `npp_core` error log capture into DMEM |
| `tb_nvme_aer` | Async Event Request (deferred completion, 4-outstanding limit), Abort |
| `tb_nvme_compliance` | NVMe 1.3 mandatory checks (CNS=3, FIDs, Identify Controller) |

### FPGA Harness (`fpga/ecp5/`)

`nvme_megatest` runs `nvme_top` (PHY_QSPI, `ENABLE_FTL = true`, `MEDIA_SECTORS = 16`, 4 KB LBAs/pages/sectors, 1 page per block, `NPP_DMEM_SIZE = 8192`) against a 16 KB BRAM host memory (`common`'s `eth_bram_axi_slave`) on the ECP5-5G-EVN at 24 MHz: Identify, queue creation, Set Features, I/O writes/reads with pattern checks, an FTL overwrite/remap check, and an out-of-range LBA error (12 tests). LED protocol: LED7 heartbeat, LED6:0 current test number while running, knight rider on pass.

### Build Commands

```bash
make lint                            # lint (--warn-error), NVMe + common + flash sources
make check                           # lint + all testbenches
make unit-test MODULE=nvme_io        # one testbench
make docker-nvme-test-ecp5 NVME_TEST=nvme_megatest   # ECP5 bitstream (Docker)
make program-nvme-test
```
