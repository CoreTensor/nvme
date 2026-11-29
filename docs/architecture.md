<!--
SPDX-FileCopyrightText: 2026 CoreTensor Inc.
SPDX-License-Identifier: CERN-OHL-S-2.0
-->

# RTL Group Architecture Inventory: NVMe Controller

> Note: `pci_nvme_cfg` mentioned below was replaced by the generic
> `pci_cfg_msix` (common repository) configured from `pci_nvme_pkg`.

## A) RTL Group Overview

- **Group root:** `rtl/`
- **Top-level entity:** `nvme_top` (`rtl/nvme_top.vhd`)
- **Spec reference:** NVM Express Base Specification 1.3c
- **Included shared RTL:**
  - `rtl/pci_nvme_pkg.vhd` (PCIe device IDs, class code, BAR config) with the generic `pci_cfg_msix` (PCIe Type 0 config space + MSI-X capability) from the common repository.
  - `flash/rtl/` -- `flash_ctrl` entity and `flash_pkg` package. `nvme_top` instantiates `flash_ctrl` (line 774); `nvme_media_adapter` and `nvme_top` both `use work.flash_pkg.all`. Evidence: `sources.mk` line 2 note, `use` clauses.
- **External interfaces:**
  - **Clock/Reset:** Single `clk` + async `rst` (2FF synchronizer inside `nvme_top`)
  - **PCIe Config:** 8-bit addr, 32-bit data, byte-enables (flat signals to `pci_nvme_cfg`)
  - **BAR0 MMIO:** 16-bit addr, 32-bit data, byte-enables (controller regs + doorbells + MSI-X)
  - **AXI4 Master (DMA):** 64-bit address, 128-bit data, full AXI4 burst (SQE fetch, CQE write, data read/write, PRP fetch, Identify DMA)
  - **AXI4-Lite Master (MSI-X):** 64-bit address, 32-bit data (MSI-X interrupt writes)
  - **Legacy INTx:** `intx_irq` output (active when MSI-X disabled)
- **Generics:**
  - `NUM_IO_QUEUES` (default 8) -- number of I/O queues (total queues = N+1 with admin)
  - `MEDIA_SECTORS` (default 2048) -- RAM-backed media size for testing

## B) Group Block Diagram

```
                    +--------------------------------------------------------------+
                    |                      nvme_top                                 |
  cfg_* ---------->|  +---------------+                                             |
                    |  | pci_nvme_cfg  |  [pci]   BAR0 base, bus master, MSI-X en   |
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
                    |  | nvme_ident_dma|    | flash_ctrl    |  [flash]                |
                    |  | (ROM + DMA)   |    | (RAM-backed)  |                         |
                    |  +---------------+    +---------------+                         |
                    |         |                    |                                  |
                    |         v                    v                                  |
                    |  +------------------------------------------------------+      |
                    |  |             nvme_dma_arbiter                          |      |
                    |  |  (6-port mux: cmd_fetch, cpl_writer, data_rd,        |      |
                    |  |   data_wr, ident_dma, prp_walker -> AXI4 master)     |      |
                    |  +------------------------------------------------------+      |
                    |         |                                                      |
  m_axi_* <--------|---------|                                                      |
                    |                                                                |
                    |  +---------------+                                             |
                    |  | nvme_irq_msix |  9 vectors, AXI4-Lite master               |
  msi_axi_* <------|--| (table+PBA)   |                                             |
  intx_irq <-------|--+---------------+                                             |
                    +--------------------------------------------------------------+
```

## C) Major Blocks Table

| Block | Entity | Location | Domain | Interfaces | Notes |
|-------|--------|----------|--------|------------|-------|
| PCIe Config | `pci_nvme_cfg` | `rtl/pci/pci_nvme_cfg.vhd` | clk/rst_sync | cfg_addr/wdata/rdata, BAR0 base/enable, bus_master_en, msix_enable | Shared with PCIe library |
| MMIO Registers | `nvme_mmio_regs` | `rtl/nvme_mmio_regs.vhd` | clk/rst_sync | 12-bit addr register bus; CC, CSTS, AQA, ASQ, ACQ outputs | CAP/VS read-only; CC write-masked; AQA/ASQ/ACQ only writable when CC.EN=0 |
| Controller FSM | `nvme_ctrl_fsm` | `rtl/nvme_ctrl_fsm.vhd` | clk/rst_sync | CC/CSTS fields, init_admin_queue pulse, drain_queues | 6-state: DISABLED->WAIT_ENABLE->READY->DRAIN/SHUTDOWN/FATAL |
| Doorbells | `nvme_doorbells` | `rtl/nvme_doorbells.vhd` | clk/rst_sync | BAR0 address decode, flat SQ tail / CQ head vectors, update pulses | Edge-detected write; 9 queues |
| Queue Manager | `nvme_queue_mgr` | `rtl/nvme_queue_mgr.vhd` | clk/rst_sync | Create/Delete SQ/CQ, lookup SQ/CQ context, head/tail/phase updates | Array of `queue_ctx_t` records; combinational lookup |
| Command Fetch | `nvme_cmd_fetch` | `rtl/nvme_cmd_fetch.vhd` | clk/rst_sync | sq_has_work vector, DMA read req/data, fetched cmd output | Round-robin SQ arbitration; 4-beat DMA for 64B SQE |
| Command Executor | `nvme_cmd_exec` | `rtl/nvme_cmd_exec.vhd` | clk/rst_sync | Fetched cmd input, admin/media dispatch, completion output | Routes admin (SQ0) to npp_core, I/O to media_adapter |
| Completion Writer | `nvme_cpl_writer` | `rtl/nvme_cpl_writer.vhd` | clk/rst_sync | Completion req, CQ context lookup, DMA write, IRQ request | 1-beat DMA for 16B CQE; phase tracking and toggle |
| PRP Walker | `nvme_prp_walker` | `rtl/nvme_prp_walker.vhd` | clk/rst_sync | PRP1/PRP2/length input, segment output, DMA for PRP list fetch | MPS-aware page alignment; 8-entry PRP list buffer |
| DMA Arbiter | `nvme_dma_arbiter` | `rtl/nvme_dma_arbiter.vhd` | clk/rst_sync | 6 client ports -> AXI4 master (128-bit, 64-bit addr) | Priority: cmd_fetch > cpl_write > data_wr > data_rd > ident > prp |
| MSI-X Handler | `nvme_irq_msix` | `rtl/nvme_irq_msix.vhd` | clk/rst_sync | IRQ req bitmask, MSI-X table R/W, PBA, AXI4-Lite master | 9 vectors; per-vector mask; function mask |
| Media Adapter | `nvme_media_adapter` | `rtl/nvme_media_adapter.vhd` | clk/rst_sync | NVMe cmd/cpl, flash blk_cmd/cpl, DMA rd/wr, PRP walker, data stream | Translates NVMe opcodes to flash opcodes; single-page fast path + PRP walker for multi-page |
| Identify DMA | `nvme_ident_dma` | `rtl/nvme_ident_dma.vhd` | clk/rst_sync | Trigger valid/ready, ROM select, DMA write channel | Self-contained ROM + DMA engine; 7 ROM selects (ctrl/ns/nsid_list/error/smart/fw_slot/ns_id_desc) |
| Admin Processor | `npp_core` | `rtl/npp_core.vhd` | clk/rst_sync | Admin cmd input, completion output, qmgr interface, ident_dma trigger | RV32I + CUSTOM-0 extensions; elaboration-time IMEM init |
| Flash Controller | `flash_ctrl` | `flash/rtl/flash_ctrl.vhd` | clk/rst_sync | blk_cmd/cpl, blk_wr/rd data streams, ONFI NAND pins | Instantiated with PHY_RAM backend in nvme_top for testing |

## D) Per-Block Briefs

### PCIe Configuration (`pci_nvme_cfg`)

PCIe Type 0 configuration space implementation with MSI-X capability structure. Decodes BAR0 (64-bit, 16KB), provides `bar0_base`, `bar0_enabled`, `bus_master_en`, `msix_enable`, and `msix_func_mask` status signals. Uses constants from `pci_nvme_pkg` (vendor/device ID 0x1234/0x0108, class code 0x010802 = NVMe).

### MMIO Registers (`nvme_mmio_regs`)

Implements the NVMe BAR0 register set per spec Section 3: CAP (read-only, MQES=2047, TO=40, MPSMIN=0, MPSMAX=5), VS (1.3.0), CC (write-masked), CSTS (assembled from FSM outputs), AQA/ASQ/ACQ (writable only when CC.EN=0), INTMS (RW1S) / INTMC (RW1C). Read data is registered (1-cycle latency).

### Controller FSM (`nvme_ctrl_fsm`)

Six-state machine implementing the NVMe controller lifecycle (Section 7.6.1): `ST_RESET_DISABLED` -> `ST_WAIT_ENABLE` (validates AQA alignment with MPS-aware mask) -> `ST_READY` -> `ST_DRAIN` or `ST_SHUTDOWN` or `ST_FATAL`. Generates `ctrl_enabled` (high only in `ST_READY`), `init_admin_queue` pulse (deferred by 1 cycle so queue_mgr sees `ctrl_enabled=1`), and `drain_queues` pulse. Enable timeout is 256 cycles (simulation-friendly).

### Doorbells (`nvme_doorbells`)

Implements SQ Tail and CQ Head doorbell registers for 9 queues (1 admin + 8 I/O). Address decoding uses functions from `nvme_regs_pkg`. Writes are edge-detected (rising edge of `db_wen`) and gated by `ctrl_enabled`. Produces per-queue update pulse vectors consumed by the queue manager.

### Queue Manager (`nvme_queue_mgr`)

Central queue context storage: arrays of `queue_ctx_t` records (valid, base, size, head, tail, phase, cqid, iv, ien) for 9 SQ and 9 CQ slots. Provides combinational lookup ports for cmd_fetch (SQ) and cpl_writer (CQ). Accepts doorbell-driven tail/head updates, internal head/tail/phase updates from fetch/completion engines, and Create/Delete SQ/CQ operations from the admin processor. `sq_has_work` is generated combinationally: `valid AND (head != tail)`.

### Command Fetch (`nvme_cmd_fetch`)

Round-robin arbiter that scans `sq_has_work` to select the next SQ with pending commands. Looks up queue context, computes SQE address (`base + head * 64`), issues a 4-beat DMA read through the arbiter, reassembles the 512-bit SQE, advances the SQ head pointer, and presents the command to `nvme_cmd_exec`.

### Command Executor (`nvme_cmd_exec`)

Dispatcher that routes fetched commands based on SQID: admin commands (SQID=0) go to `npp_core`, I/O commands go to `nvme_media_adapter`. I/O Read/Write/WriteZeroes/DSM are dispatched to media; Flush completes immediately with success; unknown opcodes return `SC_INVALID_OPCODE`. Supports deferred completion (`cmd_deferred`) for Async Event Requests.

### Completion Writer (`nvme_cpl_writer`)

Takes completion requests, looks up CQ context (base, tail, phase, IV, IEN), computes CQE address (`base + tail * 16`), issues 1-beat DMA write with the 128-bit CQE, advances the CQ tail, toggles phase on wrap, and fires an IRQ request if interrupts are enabled for that CQ.

### PRP Walker (`nvme_prp_walker`)

Translates NVMe PRP (Physical Region Page) pairs into physical address segments. For transfers within a single page, emits PRP1 directly. For two-page transfers, emits PRP1 then PRP2. For larger transfers, reads PRP lists from host memory via DMA (8 PRPs per fetch), emitting one segment per PRP entry. Page size is MPS-aware (`2^(12+MPS)`).

### DMA Arbiter (`nvme_dma_arbiter`)

Six-port DMA multiplexer connecting internal requesters to a single AXI4 master interface (128-bit data, 64-bit address, INCR burst). Fixed priority: command fetch (read) > completion write > data write (NVMe Read) > data read (NVMe Write) > identify DMA > PRP walker (read). Supports burst lengths up to 256 beats (9-bit length for data and identify channels).

### MSI-X Handler (`nvme_irq_msix`)

9-vector MSI-X implementation (1 admin + 8 I/O) with internal table (addr_lo, addr_hi, data, mask per entry) and PBA (Pending Bit Array). Table is read/written through BAR0 MMIO. On IRQ request, finds lowest-numbered unmasked pending vector, issues an AXI4-Lite write to the programmed message address with the message data, then clears the pending bit.

### Media Adapter (`nvme_media_adapter`)

Bridges NVMe command/completion interface to the generic `flash_ctrl` block device interface. Translates opcodes: `IO_READ` -> `BLK_OP_READ`, `IO_WRITE` -> `BLK_OP_WRITE`, `IO_WRITE_ZEROES`/`IO_DSM` -> `BLK_OP_ERASE`. For single-page transfers, uses PRP1 directly (fast path). For multi-page, invokes the PRP walker and processes segments iteratively. Data streaming is 128-bit with valid/ready handshake. Flash status codes are translated back to NVMe status (success, LBA out of range, media error, abort).

### Identify DMA Engine (`nvme_ident_dma`)

Self-contained ROM + DMA writer triggered by `npp_core`. Contains 7 ROM banks: Identify Controller (4KB), Identify Namespace (4KB), Active NSID List (4KB), NS ID Descriptor List (4KB), Error Info Log (zeros), SMART/Health Log (dynamic from hardware counters), Firmware Slot Info (512B). On trigger, issues a DMA write request to the arbiter and streams ROM data beat-by-beat. SMART log fields (temperature, spare, read/write counts, errors) are combinationally derived from hardware counters in `nvme_top`.

### Admin Processor (`npp_core`)

RV32I microcode-driven admin command processor. Implements a multi-cycle pipeline: IDLE -> FETCH -> DECODE -> EXECUTE -> MEMORY -> WRITEBACK. IMEM (1024 words) is initialized at elaboration time from `npp_ucode_pkg.init_npp_ucode`. Extends RV32I with CUSTOM-0 instructions: RSQE (read SQE word), ECPL (emit completion), CSRS/CSRW (CSR read/write), DMA_S/DMA_W (trigger/wait DMA), HALT. 32-entry CSR file holds command fields, completion status, feature values, and AER state. Handles: Identify (CNS 0/1/2/3), Create/Delete SQ/CQ, Set/Get Features (12 FIDs), Get Log Page (error/SMART/FW slot), Abort, Async Event Request (4-deep queue).

## E) Navigation Appendix

### Start Here

| Purpose | File |
|---------|------|
| Top-level integrator | `rtl/nvme_top.vhd` |
| NVMe types/constants | `rtl/nvme_pkg.vhd` |
| BAR0 register map | `rtl/nvme_regs_pkg.vhd` |
| PCIe config space | `rtl/pci/pci_nvme_cfg.vhd` |
| Admin microcode ROM | `rtl/npp_ucode_pkg.vhd` |
| Admin ISA definition | `rtl/npp_isa_pkg.vhd` |
| Flash backend (shared) | `flash/rtl/flash_ctrl.vhd` |
| Build manifest | `sources.mk` |

### Package Dependencies

| Package | File | Used By |
|---------|------|---------|
| `nvme_pkg` | `rtl/nvme_pkg.vhd` | All NVMe entities except `nvme_dma_arbiter` |
| `nvme_regs_pkg` | `rtl/nvme_regs_pkg.vhd` | `nvme_mmio_regs`, `nvme_doorbells`, `nvme_irq_msix`, `nvme_top` |
| `npp_isa_pkg` | `rtl/npp_isa_pkg.vhd` | `npp_core`, `npp_ucode_pkg` |
| `npp_ucode_pkg` | `rtl/npp_ucode_pkg.vhd` | `npp_core` |
| `flash_pkg` | `flash/rtl/flash_pkg.vhd` | `nvme_top`, `nvme_media_adapter` |
| `pci_nvme_pkg` | `rtl/pci_nvme_pkg.vhd` | `pci_nvme_cfg` |

### Testbench Entrypoints

| Test | File | Coverage |
|------|------|----------|
| `tb_nvme_regs` | `tests/vunit/tb_nvme_regs.vhd` | MMIO register read/write |
| `tb_nvme_ctrl_fsm` | `tests/vunit/tb_nvme_ctrl_fsm.vhd` | Controller state machine transitions |
| `tb_nvme_cmd_fetch` | `tests/vunit/tb_nvme_cmd_fetch.vhd` | SQ fetch with round-robin |
| `tb_nvme_admin` | `tests/vunit/tb_nvme_admin.vhd` | Admin command processing |
| `tb_nvme_io` | `tests/vunit/tb_nvme_io.vhd` | I/O read/write commands |
| `tb_nvme_queue_ops` | `tests/vunit/tb_nvme_queue_ops.vhd` | Create/Delete SQ/CQ |
| `tb_nvme_msix` | `tests/vunit/tb_nvme_msix.vhd` | MSI-X interrupt delivery |
| `tb_nvme_dma` | `tests/vunit/tb_nvme_dma.vhd` | DMA arbiter |
| `tb_nvme_prp_walker` | `tests/vunit/tb_nvme_prp_walker.vhd` | PRP list traversal |
| `tb_nvme_prp_walker_e2e` | `tests/vunit/tb_nvme_prp_walker_e2e.vhd` | PRP walker end-to-end |
| `tb_nvme_ident_dma` | `tests/vunit/tb_nvme_ident_dma.vhd` | Identify DMA engine |
| `tb_nvme_integration` | `tests/vunit/tb_nvme_integration.vhd` | Full nvme_top integration |
| `tb_nvme_flash_e2e` | `tests/vunit/tb_nvme_flash_e2e.vhd` | NVMe + flash end-to-end |
| `tb_nvme_io_e2e` | `tests/vunit/tb_nvme_io_e2e.vhd` | I/O with flash backend |
| `tb_nvme_features` | `tests/vunit/tb_nvme_features.vhd` | Set/Get Features |
| `tb_nvme_log_pages` | `tests/vunit/tb_nvme_log_pages.vhd` | Get Log Page |
| `tb_nvme_aer` | `tests/vunit/tb_nvme_aer.vhd` | Async Event Request |
| `tb_nvme_compliance` | `tests/vunit/tb_nvme_compliance.vhd` | NVMe 1.3 compliance (CNS=3, FID 0x04/0x05/0x0A, Ident Ctrl ROM) |

### Build Commands

```bash
make lint-nvme          # Syntax check NVMe + flash sources
make check-nvme         # Full NVMe test suite (lint + all 18 testbenches)
```
