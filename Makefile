# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-S-2.0
#
# nvme — NVMe 1.3c controller backed by the flash subsystem.  See README.md.
# Project rules: nvme.mk; shared rules: rtl-build/mk.
# Dependencies default to the pinned submodules; override any of them
# with a live checkout, e.g. make check RTL_BUILD=../rtl-build
RTL_BUILD ?= rtl-build
COMMON    ?= common
FLASH     ?= flash
CT_DEPS   := RTL_BUILD COMMON FLASH
ifeq ($(wildcard $(RTL_BUILD)/mk/core.mk),)
.DEFAULT_GOAL := help
setup: ; git submodule update --init
.DEFAULT: ; @echo "rtl-build not found at '$(RTL_BUILD)': run 'make setup' or pass RTL_BUILD=<dir>"; exit 1
else
include $(RTL_BUILD)/mk/core.mk
include nvme.mk
endif
