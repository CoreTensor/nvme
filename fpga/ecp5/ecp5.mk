# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-S-2.0
#
# nvme FPGA targets for the Lattice ECP5-5G Evaluation Board.
# Extracted from g6 boards/ecp5/Makefile.inc.  Shared board files
# (constraints, common PLL wrappers, scripts) come from
# $(ECP5_BOARD) = rtl-build/boards/ecp5; this core's tops,
# firmware and PLLs live in $(ECP5) = fpga/ecp5.

ECP5 := fpga/ecp5
include $(RTL_BUILD_DIR)/mk/ecp5.mk

# ---------------------------------------------------------------------------
# NVMe QSPI FPGA test harnesses (progressive validation)
# Usage:
#   make docker-nvme-test-ecp5 NVME_TEST=nvme_qspi_jedec_test  — Phase 1: JEDEC ID
#   make docker-nvme-test-ecp5 NVME_TEST=nvme_qspi_write_test  — Phase 2: Write path
#   make docker-nvme-test-ecp5 NVME_TEST=nvme_qspi_backend_test — Phase 3: Backend
#   make docker-nvme-test-ecp5 NVME_TEST=nvme_flash_ctrl_test  — Phase 4: flash_ctrl
#   make program-nvme-test                                      — Program FPGA
# ---------------------------------------------------------------------------
NVME_TEST ?= nvme_qspi_jedec_test

# Phase 1-2: QSPI PHY only
NVME_TEST_SRCS_nvme_qspi_jedec_test := $(FLASH_DIR)/rtl/qspi_pkg.vhd $(FLASH_DIR)/rtl/qspi_phy.vhd
NVME_TEST_SRCS_nvme_qspi_write_test := $(FLASH_DIR)/rtl/qspi_pkg.vhd $(FLASH_DIR)/rtl/qspi_phy.vhd

# Phase 3: QSPI Backend
NVME_TEST_SRCS_nvme_qspi_backend_test := $(FLASH_DIR)/rtl/flash_pkg.vhd \
    $(FLASH_DIR)/rtl/flash_ftl_pkg.vhd $(FLASH_DIR)/rtl/qspi_pkg.vhd \
    $(FLASH_DIR)/rtl/qspi_phy.vhd $(FLASH_DIR)/rtl/qspi_backend.vhd

# Phase 4: flash_ctrl + QSPI
NVME_TEST_SRCS_nvme_flash_ctrl_test := $(FLASH_DIR)/rtl/flash_pkg.vhd \
    $(FLASH_DIR)/rtl/flash_ftl_pkg.vhd $(FLASH_DIR)/rtl/qspi_pkg.vhd \
    $(FLASH_DIR)/rtl/onfi/onfi_pkg.vhd $(FLASH_DIR)/rtl/onfi/onfi_phy.vhd \
    $(FLASH_DIR)/rtl/onfi/onfi_backend.vhd \
    $(FLASH_DIR)/rtl/qspi_phy.vhd $(FLASH_DIR)/rtl/qspi_backend.vhd \
    $(FLASH_DIR)/rtl/flash_ctrl.vhd

# Phase 5+: Full NVMe stack
NVME_FULL_SRCS := $(COMMON_DIR)/rtl/safe_numeric_pkg.vhd $(COMMON_DIR)/rtl/axi4_pkg.vhd $(COMMON_DIR)/rtl/axi4lite_pkg.vhd \
    $(COMMON_DIR)/rtl/axi_dma_pkg.vhd $(COMMON_DIR)/rtl/rv32i_base_pkg.vhd \
    $(COMMON_DIR)/rtl/axi_burst_splitter.vhd $(COMMON_DIR)/rtl/dmem_dma_engine.vhd \
    $(COMMON_DIR)/rtl/dma_arbiter.vhd $(COMMON_DIR)/rtl/msix_engine.vhd \
    $(COMMON_DIR)/rtl/axil_to_regbus.vhd \
    $(FLASH_PKGS) $(FLASH_SRCS) \
    rtl/nvme_pkg.vhd rtl/nvme_regs_pkg.vhd \
    rtl/pci_nvme_pkg.vhd $(COMMON_DIR)/rtl/pci_cfg_msix.vhd \
    rtl/npp_isa_pkg.vhd rtl/npp_dmem_pkg.vhd \
    rtl/npp_ucode_pkg.vhd \
    rtl/nvme_mmio_regs.vhd rtl/nvme_ctrl_fsm.vhd \
    rtl/nvme_doorbells.vhd rtl/nvme_queue_mgr.vhd \
    rtl/nvme_cmd_fetch.vhd rtl/nvme_cpl_writer.vhd \
    rtl/nvme_prp_walker.vhd rtl/nvme_ident_dma.vhd \
    rtl/nvme_cmd_exec.vhd rtl/npp_core.vhd \
    rtl/nvme_media_adapter.vhd rtl/nvme_top.vhd \
    $(COMMON_DIR)/rtl/eth_bram_axi_slave.vhd

NVME_TEST_SRCS_nvme_regs_test := $(NVME_FULL_SRCS)
NVME_TEST_SRCS_nvme_admin_test := $(NVME_FULL_SRCS)
NVME_TEST_SRCS_nvme_io_test := $(NVME_FULL_SRCS)
NVME_TEST_SRCS_nvme_prp_test := $(NVME_FULL_SRCS)
NVME_TEST_SRCS_nvme_msix_test := $(NVME_FULL_SRCS)
NVME_TEST_SRCS_nvme_error_test := $(NVME_FULL_SRCS)
NVME_TEST_SRCS_nvme_megatest := $(NVME_FULL_SRCS)

NVME_TEST_SRCS = $(NVME_TEST_SRCS_$(NVME_TEST)) $(ECP5)/$(NVME_TEST).vhd
NVME_TEST_ABS  = $(abspath $(NVME_TEST_SRCS))

nvme-test-ecp5: $(ECP5)/nvme_test.bit

$(ECP5)/nvme_test.json: $(NVME_TEST_SRCS) $(ECP5_BOARD)/pll_top.v
	cd $(ECP5) && $(ECP5_GHDL_PFX) yosys -m ghdl -p \
	  "ghdl --std=08 $(NVME_TEST_ABS) -e $(NVME_TEST); \
	   rename $(NVME_TEST) spirit_ecp5_core; \
	   read_verilog $(ECP5_BOARD)/pll_top.v; \
	   hierarchy -top spirit_ecp5_top; \
	   synth_ecp5 -top spirit_ecp5_top -run begin:coarse; \
	   proc; flatten; tribuf -logic; deminout; \
	   opt_expr; opt_clean; check; opt; \
	   fsm; opt; wreduce; peepopt; opt_clean; \
	   techmap -map +/cmp2lut.v -D LUT_WIDTH=4; \
	   opt_expr; opt_clean; \
	   alumacc; opt; memory -nomap; opt_clean; \
	   synth_ecp5 -top spirit_ecp5_top -run map_ram:check; \
	   hierarchy -check; stat; check -noinit; blackbox =A:whitebox; \
	   delete t:\$$assert; \
	   write_json nvme_test.json"

$(ECP5)/nvme_test.config: $(ECP5)/nvme_test.json $(ECP5_BOARD)/spirit_ecp5.lpf
	python3 $(ECP5_BOARD)/fix_bram_initval.py $<
	nextpnr-ecp5 $(ECP5_DEV) --package $(ECP5_PKG) \
	  --json $< --lpf $(ECP5_BOARD)/spirit_ecp5.lpf --textcfg $@

$(ECP5)/nvme_test.bit: $(ECP5)/nvme_test.config
	ecppack $< $@

program-nvme-test: $(ECP5)/nvme_test.bit
	openFPGALoader -b $(ECP5_BRD) $<

docker-nvme-test-ecp5:
	$(ECP5_DOCKER_RUN) make nvme-test-ecp5 $(ECP5_DOCKER_VARS) NVME_TEST=$(NVME_TEST)

# Convenience: synth + program
nvme-test:
	$(MAKE) docker-nvme-test-ecp5 NVME_TEST=$(NVME_TEST)
	$(MAKE) program-nvme-test
