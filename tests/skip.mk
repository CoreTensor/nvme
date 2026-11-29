# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-S-2.0
#
# NVMe tests - Skip Lists
#
# BROKEN  = RTL bugs (should be fixed)
# QUIRKS  = Intentionally skipped (tool mismatch, spec ambiguity, etc.)

BROKEN_NVME :=

QUIRKS_NVME :=

# CI_SKIP = too large for a GitHub-hosted runner (16 GB RAM, ~14 GB usable).
# Each of these instantiates nvme_top, whose flash_ctrl RAM backend models
# the full media size; GHDL then needs ~22 GB per testbench (measured).
# Skipped only when CI=true (set by GitHub Actions); local 'make check'
# runs everything.  Remove entries once nvme_top accepts a small-media
# generic for simulation.
CI_SKIP_NVME := nvme_aer nvme_compliance nvme_e2e_driver nvme_features \
                nvme_flash_e2e nvme_flash_overwrite nvme_integration \
                nvme_log_pages nvme_prp_walker_e2e
ifeq ($(CI),true)
QUIRKS_NVME += $(CI_SKIP_NVME)
endif
