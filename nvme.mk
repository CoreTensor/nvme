# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-S-2.0
#
# NVMe build and test rules

CT_GROUP := nvme

-include $(COMMON)/sources.mk
-include $(FLASH)/sources.mk
include sources.mk
include tests/skip.mk
include tests/tests.mk

NVME_VHDL_ALL := $(COMMON_PKGS) $(PCI_PKGS) $(PCI_RTL) \
                 $(FLASH_PKGS) $(FLASH_SRCS) \
                 $(NVME_PKGS) $(NVME_SRCS)

$(eval $(call GROUP_RULES,nvme,NVME,tests))

include fpga/ecp5/ecp5.mk

check: check-nvme
lint: lint-nvme
analyze: analyze-nvme
unit-tests: unit-tests-nvme

clean: clean-work clean-ecp5-board
	rm -f $(ECP5)/nvme_test.json $(ECP5)/nvme_test.config $(ECP5)/nvme_test.bit
	rm -f $(ECP5)/*.cf $(ECP5)/*.o

help::
	@echo "nvme targets:"
	@echo "  check                         Lint (--warn-error) + unit tests"
	@echo "  lint                          Lint only"
	@echo "  unit-tests                    Unit tests only"
	@echo "  docker-nvme-test-ecp5 NVME_TEST=<harness>   Synthesize an FPGA test harness (Docker)"
	@echo "  program-nvme-test             Program the FPGA"
	@echo "  nvme-test NVME_TEST=<harness> Synthesize + program"
	@echo ""

.PHONY: check lint analyze unit-tests clean
