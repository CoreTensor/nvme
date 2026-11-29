<!--
SPDX-FileCopyrightText: 2026 CoreTensor Inc.
SPDX-License-Identifier: CERN-OHL-S-2.0
-->

# CLAUDE.md

## Project Overview

nvme: NVMe 1.3c controller (registers, queues, PRP walker, NPP RV32I admin processor, media adapter) on the flash subsystem. See README.md and DESIGN.md.

**Language constraint:** VHDL-2008 only (Verilog only for ECP5 PLL wrappers).

## Layout

```
rtl/            synthesizable sources
tests/vunit/    tb_<module>.vhd testbenches (auto-discovered), skip lists in tests/skip.mk
fpga/ecp5/      ECP5 test harnesses and ecp5.mk targets
sources.mk      compile-order manifest (NVME_PKGS, NVME_SRCS)
nvme.mk       project rules; Makefile: thin entry point
rtl-build/ common/ flash/   pinned submodules
```

## Build

```bash
make check                              # lint (--warn-error) + unit tests
make unit-test MODULE=nvme_io       # one testbench
make check RTL_BUILD=../rtl-build COMMON=../common FLASH=../flash   # live dependency checkouts
```

## ECP5 FPGA

Always synthesize in Docker (`make docker-nvme-test-ecp5 ...`, see `fpga/ecp5/ecp5.mk`);
run long synthesis in the background and poll every 60s
(`docker logs --tail 5 <id>`). After synthesis report Fmax/LUTs/FFs/BRAMs,
the bitstream path and its SHA256.

## Policies

- Known bugs are listed in BUGS.md. Record a bug you find but do not fix
  there; the commit that fixes a bug deletes its entry.
- If the test is correct, fix the RTL. Run `make check` before committing.
- Generic build changes go to rtl-build; shared packages to common.
- New files carry the SPDX header (copyright CoreTensor Inc.,
  license CERN-OHL-S-2.0).
