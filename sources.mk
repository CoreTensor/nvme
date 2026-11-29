# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-S-2.0
#
# NVMe RTL sources
# NOTE: NVMe requires the flash subsystem (flash repository sources.mk)
ifndef NVME_SOURCES_MK
NVME_SOURCES_MK := 1
# Self-locating: paths below are relative to this file's directory,
# so an integration repo can include it from a submodule.
NVME_DIR := $(patsubst %/,%,$(dir $(lastword $(MAKEFILE_LIST))))

NVME_PKGS := $(NVME_DIR)/rtl/nvme_pkg.vhd \
             $(NVME_DIR)/rtl/nvme_regs_pkg.vhd \
             $(NVME_DIR)/rtl/pci_nvme_pkg.vhd \
             $(NVME_DIR)/rtl/npp_isa_pkg.vhd \
             $(NVME_DIR)/rtl/npp_dmem_pkg.vhd \
             $(NVME_DIR)/rtl/npp_ucode_pkg.vhd

NVME_SRCS := $(NVME_DIR)/rtl/nvme_mmio_regs.vhd \
             $(NVME_DIR)/rtl/nvme_ctrl_fsm.vhd \
             $(NVME_DIR)/rtl/nvme_doorbells.vhd \
             $(NVME_DIR)/rtl/nvme_queue_mgr.vhd \
             $(NVME_DIR)/rtl/nvme_cmd_fetch.vhd \
             $(NVME_DIR)/rtl/nvme_cpl_writer.vhd \
             $(NVME_DIR)/rtl/nvme_prp_walker.vhd \
             $(NVME_DIR)/rtl/nvme_ident_dma.vhd \
             $(NVME_DIR)/rtl/nvme_cmd_exec.vhd \
             $(NVME_DIR)/rtl/npp_core.vhd \
             $(NVME_DIR)/rtl/nvme_media_adapter.vhd \
             $(NVME_DIR)/rtl/nvme_top.vhd
endif
