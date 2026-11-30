<!--
SPDX-FileCopyrightText: 2026 CoreTensor Inc.
SPDX-License-Identifier: CERN-OHL-S-2.0
-->

# NVMe controller design

The controller sits between host-resident NVMe queues and a logical
block device. Hardware owns queue fetching, payload DMA and completion
writes. A small firmware processor implements admin policy. The shared
flash subsystem owns physical media operations and, when enabled, logical
to physical page mapping. This division lets the same host-side design run
against RAM in simulation and SPI NOR in the ECP5 harness.

```mermaid
flowchart TB
    accTitle: NVMe controller command, DMA and media paths
    subgraph CTRL["nvme_top"]
        CFG["PCI config and BAR0"]
        STATE["Controller lifecycle"]
        CTX["Submission and completion contexts"]
        FETCH["Round-robin command fetch"]
        EXEC["Command dispatcher"]
        ADMIN["NVMe Policy Processor"]
        IDENT["Identify and log DMA"]
        IO["Media adapter"]
        PRP["PRP walker"]
        CPL["Completion writer"]
        IRQ["MSI-X and INTx"]
        DMA["Shared DMA arbiter"]
        FTL["Optional flash translation layer"]
        FLASH["Block controller"]
        CFG --> STATE --> CTX
        CFG -->|Doorbells| CTX
        CTX <--> FETCH & CPL
        FETCH --> EXEC
        EXEC <--> ADMIN & IO
        ADMIN -->|Create and delete queues| CTX
        ADMIN --> IDENT
        IO <--> PRP
        IO <-->|Logical blocks| FTL
        FTL <-->|Physical blocks| FLASH
        EXEC --> CPL --> IRQ
        FETCH & PRP & CPL & IO & IDENT <--> DMA
    end
    DMA <-->|128-bit AXI4| MEM["Host memory"]
    IRQ --> MSI["Interrupt message port or INTx"]
    FLASH <--> MEDIA["RAM model or external SPI NOR"]
```

The top level exposes transaction-side PCI function interfaces. A PCIe
integration supplies packet transport and link logic. The intended host
contract follows NVMe 1.3c and the version register reports 1.3.0. See
[BUGS.md](BUGS.md) for known departures from the host contract.

## Integration boundary

| Interface | Contract |
| --- | --- |
| Clock and reset | Single system `clk`. Active-high reset asserts asynchronously and releases synchronously through an internal reset synchronizer. |
| PCI configuration | Type 0 with 32-bit data and byte enables. The function advertises class `0x010802`, test VID/DID `0x1234/0x0108`, a 64-bit 16 KiB BAR0, MSI-X and power management. |
| BAR0 | 16-bit offset and 32-bit data with byte enables. Controller registers occupy `0x0000`, SQ tail and CQ head doorbells start at `0x1000`, the MSI-X table at `0x2000`, and the pending bit array at `0x3000`. |
| Host-memory DMA | One AXI4 master with 64-bit addresses, 128-bit data and INCR bursts. PCI Command.Bus Master Enable gates all six DMA request channels. |
| Interrupt delivery | Separate AXI4-Lite message master and legacy `intx_irq`. The MSI-X engine uses only the lower 32 bits of the programmed message address. |
| Flash | RAM backend by default. `FLASH_PHY_TYPE` selects the back end, and the top level brings out SPI NOR pins. The shared flash controller has an ONFI NAND backend whose pins are left unconnected here. |

The PCI identifiers are set in [PCI config constants](rtl/pci_nvme_pkg.vhd)
and the instance in [nvme_top](rtl/nvme_top.vhd). Identify data and placeholder
identity strings live in [NPP data memory](rtl/npp_dmem_pkg.vhd).

## Bring-up, enable and shutdown

While `CC.EN` is clear, host software configures the admin queue sizes and
the two queue bases through AQA, ASQ and ACQ. It selects the memory page size
and queue entry sizes in CC before enabling. The hardware requires both
queue bases to be page-aligned, both AQA size fields to be nonzero, and
`CC.IOSQES=6` and `CC.IOCQES=4`. It enters READY, asserts `CSTS.RDY`
and initializes queue 0 in the context store. The enable timeout is 256
cycles by default and 480,000,000 with `SYNTHESIS=true` (20 s at 24 MHz).

The top level uses dispatcher idleness to determine when queues have
drained during disable or shutdown. It has no aggregate idle check for
the fetch engine, completion writer or DMA arbiter. Shutdown also has no
media flush handshake. An enable timeout, admin watchdog timeout or DMA
AXI error can set `CSTS.CFS`. Clearing `CC.EN` takes the lifecycle
state machine out of the fatal state. See [controller state
machine](rtl/nvme_ctrl_fsm.vhd).

## Queue ownership and command lifetime

Submission and completion entries reside in host memory. The controller
stores context for queue 0 and up to eight I/O queues of each type. The
context records contain valid, base, depth, head and tail, plus the CQ
association for an SQ and phase, interrupt enable and vector for a CQ.
The reported maximum queue depth is 2,048 entries.

1. **Publish.** The host writes a 64-byte submission entry (SQE) before
   updating the SQ tail doorbell. The queue manager selects valid SQs with
   unequal head and tail as eligible for fetch.
2. **Fetch.** The round-robin fetch engine reads four 128-bit beats at
   `sq_base + sq_head * 64` and advances the SQ head. One dispatcher
   serializes execution across queues. The host queue count increases the
   number of submission contexts that can wait for service.
3. **Execute.** SQ0 goes to the NVMe Policy Processor (NPP). Hardware
   handles I/O; normal Read and Write target namespace 1. The dispatcher
   holds the SQID, CID and SQ head for completion. An asynchronous event
   request can defer its admin completion while the dispatcher serves
   other commands.
4. **Complete.** The writer sends a 16-byte CQE at
   `cq_base + cq_tail * 16`, advances the tail and toggles the phase on
   wrap. The host polls the phase and advances the CQ head doorbell after
   consumption. The hardware records the host head, but the writer has
   no CQ-full input or stall based on the consumer head.
5. **Notify.** If the CQ has interrupts enabled, the writer requests its
   configured vector after handing off the CQE data beat. The request is
   independent of the AXI write response. The MSI-X block handles nine
   vectors and their masks. The top level exposes legacy INTx when MSI-X
   is disabled.

The shared [DMA arbiter](common/rtl/dma_arbiter.vhd) arbitrates three read
clients (SQE fetch, host-to-media payload and PRP list reads) and three
write clients (CQE, media-to-host payload and Identify/log pages) in
round-robin order. Interrupt message writes travel on the separate
AXI4-Lite port. An integration must account for completion visibility
across the two masters. See [completion writer](rtl/nvme_cpl_writer.vhd)
and [known bugs](BUGS.md).

## Admin firmware

The NPP is a multicycle RV32I-subset core with NVMe-specific instructions
for accessing SQE words and CSRs, emitting completions, and starting or
waiting for DMA. Its fixed 512-word instruction ROM and default 64 KiB
of data memory are initialized at elaboration. The firmware implements
Identify, Create/Delete I/O SQ/CQ, Set/Get Features (FIDs `0x01`–`0x0B`),
selected log pages, and up to four deferred asynchronous event requests.
Abort reports that no command was aborted.

Identify data and log pages live in the data memory. A dedicated DMA
client moves up to 4 KiB per trigger, with burst splitting in the common
DMA engine. The firmware populates the SMART/Health work area from hardware
counters and records command errors in an eight-entry error log. See
[firmware ROM](rtl/npp_ucode_pkg.vhd), [data memory](rtl/npp_dmem_pkg.vhd)
and [custom instruction definitions](rtl/npp_isa_pkg.vhd).

## Payload DMA and physical region pages

For an NVMe Write, the adapter reads host memory and supplies the flash
write stream. For an NVMe Read it drains flash read data into host-memory
writes. A ready/valid handshake on each 128-bit stream propagates
backpressure between host DMA and media. The adapter checks Read and
Write ranges against `MEDIA_SECTORS`, translates media status into NVMe
status, and returns that status to the dispatcher.

Host pages and flash pages are independent. The host page is
`2^(12 + CC.MPS)` bytes. For a transfer crossing a host page boundary, PRP1
covers bytes up to the end of its page. PRP2 names the next data page if
one suffices, or a host-resident PRP list for longer transfers.

Two departures matter for integration. The fast path selects a single
DMA at PRP1 whenever byte count fits in a page, even when the PRP1 offset
would make it cross a page boundary. The walker fetches lists in
eight-entry chunks and can take the last entry of a fetch chunk as a
chain pointer instead of continuing within the list page. The advertised
128 KiB maximum transfer at 4 KiB minimum page size includes layouts
affected by that defect. See [media adapter](rtl/nvme_media_adapter.vhd),
[PRP walker](rtl/nvme_prp_walker.vhd) and [BUGS.md](BUGS.md).

## Media translation and persistence

The media adapter works in LBAs and converts NVMe I/O to commands on the
shared flash block interface. An optional FTL converts logical flash
pages to physical pages. It allocates an out-of-place page for a write,
invalidates the previous mapping and uses garbage collection to move live
pages and erase victim blocks. The instance configures four reserve
blocks for the collection threshold. With `ENABLE_FTL=false`, commands
and streams pass directly to the block controller.

| Unit | Default in `nvme_top` | Meaning |
| --- | --- | --- |
| Namespace capacity | 2,048 LBAs | `MEDIA_SECTORS` sets the host-visible block count and the adapter's Read/Write range check. |
| LBA size | 512 bytes | `LBA_DATA_SIZE_LOG2=9` controls reported format and payload transfer size. |
| Flash interface sector | 512 bytes | `FLASH_SECTOR_SIZE` sets flash-side addressing and stream geometry. |
| Flash page and erase block | 4 KiB and 64 pages | `FLASH_PAGE_SIZE` and `FLASH_PAGES_PER_BLK` set the page mapping and erase geometry. |

The current top level divides `MEDIA_SECTORS` by pages per block to
derive the physical block count. The flash controller multiplies that
count by pages per block and sectors per page, so with the default
geometry the flash capacity is eight times the namespace. The ECP5
harness uses one 4 KiB LBA per 4 KiB flash page and sector. The shared
flash back end performs whole-page media transfers, so validation at
that geometry gives no coverage for partial-page NOR I/O with 512-byte
sectors. See [flash design](flash/DESIGN.md) and [BUGS.md](BUGS.md).

Write Zeroes and Dataset Management currently translate to
`BLK_OP_ERASE`. With the FTL enabled, erase invalidates logical
page mappings, and an unmapped page reads as zeros. Dataset Management
is advertised, but hardware never fetches the host's range list and
instead issues an erase starting at LBA 0. NVMe Flush reports success
in the dispatcher without sending a media request. The FTL's page maps
live in RTL memory and have no on-media recovery path for power loss.
The FPGA overwrite test exercises remapping during a single session.
See [flash translation layer](flash/rtl/flash_ftl.vhd) and [BUGS.md](BUGS.md).

## Verification

`make check` runs warning-as-error analysis and 24 self-checking GHDL
testbenches. [Driver-style integration](tests/vunit/tb_nvme_e2e_driver.vhd)
covers enable, queue setup and I/O. [Flash end to end](tests/vunit/tb_nvme_flash_e2e.vhd)
and [FTL overwrite](tests/vunit/tb_nvme_flash_overwrite.vhd) cover the path
from NVMe commands through the block interface to the modeled media.

The [ECP5-5G EVN harness](fpga/ecp5/nvme_megatest.vhd) uses 16 KiB of BRAM
as host memory, with QSPI NOR, the FTL enabled, 16 LBAs, 4 KiB per LBA,
sector and page, and one page per erase block. Its 24 MHz self-test
checks Identify, queue creation, Set Features, patterned reads and
writes, overwrite/remap and an out-of-range request. The LEDs show the
test index and indicate pass with a scanning pattern. PCIe transport,
interoperability with a production host driver, persistence across
power loss and silicon operation remain open validation areas.

```sh
make docker-nvme-test-ecp5 NVME_TEST=nvme_megatest
make program-nvme-test
```

## RTL entry points

Start with [nvme_top](rtl/nvme_top.vhd) for wiring and generics.
[nvme_pkg](rtl/nvme_pkg.vhd) and [nvme_regs_pkg](rtl/nvme_regs_pkg.vhd)
define the command structures and register map. [sources.mk](sources.mk)
exports `NVME_PKGS` and `NVME_SRCS` in dependency order. The pinned
[common](common) and [flash](flash) submodules supply host-interface
components and media RTL respectively.
