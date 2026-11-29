# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-S-2.0
#
# NVMe test discovery
# Auto-discover NVMe tests from tests/vunit/

NVME_TESTS_ALL := $(patsubst tests/vunit/tb_%.vhd,%,$(wildcard tests/vunit/tb_*.vhd))
NVME_TESTS_ENABLED := $(filter-out $(BROKEN_NVME) $(QUIRKS_NVME),$(NVME_TESTS_ALL))
