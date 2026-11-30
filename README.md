<!--
SPDX-FileCopyrightText: 2026 CoreTensor Inc.
SPDX-License-Identifier: CERN-OHL-S-2.0
-->

# NVMe storage controller

This VHDL-2008 core implements the storage controller for an NVMe SSD in the
CoreTensor open-source PC effort. It targets the NVMe 1.3c host programming
model. The host posts commands in memory, rings a doorbell, and receives
completions written by the controller. An embedded RV32I-subset processor
handles administration, and a hardware datapath moves data between host
memory and the shared flash subsystem.

```mermaid
flowchart TB
    accTitle: NVMe controller block diagram
    accDescr: BAR0 doorbells drive queue processing in host memory. Commands go to the admin processor or to the media adapter. The adapter moves data between host memory and the flash subsystem.
    BAR["Host config and BAR0"] --> Q["Queue fetch and completion"]
    HOST["Host memory"] <-->|Queue DMA| Q
    Q <-->|Admin| NPP["NVMe policy processor"]
    Q <-->|I/O| IO["Media adapter"]
    Q --> IRQ["MSI-X or INTx"]
    HOST <-->|Payload DMA| IO
    IO <-->|Logical blocks| FLASH["Flash controller and optional FTL"]
```

| Feature | Current RTL |
| --- | --- |
| Host interface | PCI Type 0 configuration, BAR0 controller registers and doorbells, AXI4 DMA and MSI-X or legacy INTx. A system integration supplies the PCIe link and transaction transport. |
| Queues and namespace | One admin and up to eight I/O submission and completion queues. One namespace, with 2,048 × 512-byte LBAs by default. |
| Command processing | Firmware handles Identify, queue setup, features, logs and asynchronous events. Hardware dispatches ordinary I/O serially and uses physical region pages (PRPs) for host payload addresses. |
| Media | RAM by default. The ECP5 harness exercises QSPI NOR with the flash translation layer (FTL). The shared flash controller also has an ONFI NAND backend. The NVMe top level exposes QSPI pins. |

The current RTL has known data-integrity gaps. Dataset Management can
deallocate the wrong LBAs, and some PRP layouts can transfer to or from the
wrong host addresses. Flush reports success immediately. See [BUGS.md](BUGS.md)
and the [media design](DESIGN.md#media-translation-and-persistence) for the
affected paths.

## Build and verify

```sh
git clone https://github.com/CoreTensor/nvme.git
cd nvme
make setup
make check
make unit-test MODULE=nvme_io
```

The GHDL suite includes 24 self-checking testbenches, including the
driver-style command path and flash overwrite through the FTL. The
[verification scope](DESIGN.md#verification) describes what the internal ECP5
harness exercises. See [DESIGN.md](DESIGN.md) for controller bring-up, queue
ownership, DMA and flash geometry, and [CONTRIBUTING.md](CONTRIBUTING.md) for the
development workflow.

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
