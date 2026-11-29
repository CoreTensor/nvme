-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- pci_nvme_pkg.vhd
-- Standard: VHDL-2008
-- PCIe configuration constants for NVMe controller
-- Reference: PCI Express Base Spec, PCI Code and ID Assignment Spec

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package pci_nvme_pkg is

    ---------------------------------------------------------------------------
    -- Device Identification
    ---------------------------------------------------------------------------
    constant NVME_VENDOR_ID      : std_logic_vector(15 downto 0) := x"1234";
    constant NVME_DEVICE_ID      : std_logic_vector(15 downto 0) := x"0108";
    constant NVME_REVISION_ID    : std_logic_vector(7 downto 0)  := x"01";
    constant NVME_SUBSYS_VENDOR  : std_logic_vector(15 downto 0) := x"1234";
    constant NVME_SUBSYS_ID      : std_logic_vector(15 downto 0) := x"0001";

    ---------------------------------------------------------------------------
    -- Class Code: Mass Storage Controller / NVM / NVMe
    ---------------------------------------------------------------------------
    constant NVME_CLASS_CODE     : std_logic_vector(23 downto 0) := x"010802";
    -- 01 = Mass Storage Controller
    -- 08 = Non-Volatile Memory Controller
    -- 02 = NVM Express

    ---------------------------------------------------------------------------
    -- BAR Configuration
    ---------------------------------------------------------------------------
    -- BAR0: Memory, 64-bit, Non-prefetchable, 16KB
    constant NVME_BAR0_TYPE      : std_logic_vector(3 downto 0) := "0100"; -- 64-bit memory
    constant NVME_BAR0_SIZE      : natural := 16384; -- 16KB
    constant NVME_BAR0_MASK      : std_logic_vector(31 downto 0) := x"FFFFC000"; -- 16KB alignment

    ---------------------------------------------------------------------------
    -- Configuration Space Register Offsets (Type 0 Header)
    ---------------------------------------------------------------------------
    constant PCI_CFG_VENDOR_ID   : natural := 16#00#;  -- Vendor ID (16-bit)
    constant PCI_CFG_DEVICE_ID   : natural := 16#02#;  -- Device ID (16-bit)
    constant PCI_CFG_COMMAND     : natural := 16#04#;  -- Command (16-bit)
    constant PCI_CFG_STATUS      : natural := 16#06#;  -- Status (16-bit)
    constant PCI_CFG_REV_ID      : natural := 16#08#;  -- Revision ID (8-bit)
    constant PCI_CFG_PROG_IF     : natural := 16#09#;  -- Programming Interface (8-bit)
    constant PCI_CFG_SUBCLASS    : natural := 16#0A#;  -- Subclass (8-bit)
    constant PCI_CFG_CLASS       : natural := 16#0B#;  -- Class Code (8-bit)
    constant PCI_CFG_CACHE_LINE  : natural := 16#0C#;  -- Cache Line Size (8-bit)
    constant PCI_CFG_LAT_TIMER   : natural := 16#0D#;  -- Latency Timer (8-bit)
    constant PCI_CFG_HEADER_TYPE : natural := 16#0E#;  -- Header Type (8-bit)
    constant PCI_CFG_BIST        : natural := 16#0F#;  -- BIST (8-bit)
    constant PCI_CFG_BAR0        : natural := 16#10#;  -- BAR0 (32-bit)
    constant PCI_CFG_BAR1        : natural := 16#14#;  -- BAR1 (32-bit, upper 32 of BAR0)
    constant PCI_CFG_BAR2        : natural := 16#18#;  -- BAR2 (32-bit)
    constant PCI_CFG_BAR3        : natural := 16#1C#;  -- BAR3 (32-bit)
    constant PCI_CFG_BAR4        : natural := 16#20#;  -- BAR4 (32-bit)
    constant PCI_CFG_BAR5        : natural := 16#24#;  -- BAR5 (32-bit)
    constant PCI_CFG_CARDBUS_CIS : natural := 16#28#;  -- CardBus CIS Pointer
    constant PCI_CFG_SUBSYS_VID  : natural := 16#2C#;  -- Subsystem Vendor ID (16-bit)
    constant PCI_CFG_SUBSYS_ID   : natural := 16#2E#;  -- Subsystem ID (16-bit)
    constant PCI_CFG_EXP_ROM     : natural := 16#30#;  -- Expansion ROM Base
    constant PCI_CFG_CAP_PTR     : natural := 16#34#;  -- Capabilities Pointer (8-bit)
    constant PCI_CFG_INT_LINE    : natural := 16#3C#;  -- Interrupt Line (8-bit)
    constant PCI_CFG_INT_PIN     : natural := 16#3D#;  -- Interrupt Pin (8-bit)
    constant PCI_CFG_MIN_GNT     : natural := 16#3E#;  -- Min Grant (8-bit)
    constant PCI_CFG_MAX_LAT     : natural := 16#3F#;  -- Max Latency (8-bit)

    ---------------------------------------------------------------------------
    -- Capability Offsets
    ---------------------------------------------------------------------------
    constant NVME_PM_CAP_OFFSET  : natural := 16#60#;  -- Power Management Capability
    constant NVME_MSIX_CAP_OFFSET: natural := 16#50#;  -- MSI-X Capability

    ---------------------------------------------------------------------------
    -- Command Register Bits
    ---------------------------------------------------------------------------
    constant PCI_CMD_IO_SPACE    : natural := 0;   -- I/O Space Enable
    constant PCI_CMD_MEM_SPACE   : natural := 1;   -- Memory Space Enable
    constant PCI_CMD_BUS_MASTER  : natural := 2;   -- Bus Master Enable
    constant PCI_CMD_SPECIAL     : natural := 3;   -- Special Cycles
    constant PCI_CMD_MWI         : natural := 4;   -- Memory Write and Invalidate
    constant PCI_CMD_VGA_SNOOP   : natural := 5;   -- VGA Palette Snoop
    constant PCI_CMD_PARITY_ERR  : natural := 6;   -- Parity Error Response
    constant PCI_CMD_STEPPING    : natural := 7;   -- Reserved (Stepping)
    constant PCI_CMD_SERR        : natural := 8;   -- SERR# Enable
    constant PCI_CMD_FAST_B2B    : natural := 9;   -- Fast Back-to-Back Enable
    constant PCI_CMD_INT_DISABLE : natural := 10;  -- Interrupt Disable

    ---------------------------------------------------------------------------
    -- Status Register Bits
    ---------------------------------------------------------------------------
    constant PCI_STS_INT_STATUS  : natural := 3;   -- Interrupt Status
    constant PCI_STS_CAP_LIST    : natural := 4;   -- Capabilities List
    constant PCI_STS_66MHZ       : natural := 5;   -- 66 MHz Capable
    constant PCI_STS_FAST_B2B    : natural := 7;   -- Fast Back-to-Back Capable
    constant PCI_STS_PARITY_ERR  : natural := 8;   -- Master Data Parity Error
    constant PCI_STS_DEVSEL_LO   : natural := 9;   -- DEVSEL Timing
    constant PCI_STS_DEVSEL_HI   : natural := 10;
    constant PCI_STS_SIG_ABORT   : natural := 11;  -- Signaled Target Abort
    constant PCI_STS_RCV_ABORT   : natural := 12;  -- Received Target Abort
    constant PCI_STS_RCV_MABORT  : natural := 13;  -- Received Master Abort
    constant PCI_STS_SIG_SERR    : natural := 14;  -- Signaled System Error
    constant PCI_STS_DET_PARITY  : natural := 15;  -- Detected Parity Error

    -- Status register RW1C mask
    constant PCI_STS_RW1C_MASK   : std_logic_vector(15 downto 0) := x"F900";

    ---------------------------------------------------------------------------
    -- MSI-X Capability Structure
    ---------------------------------------------------------------------------
    -- Offset 0x50: MSI-X Capability
    -- [15:0]  Capability ID (0x11) + Next Pointer
    -- [31:16] Message Control
    --         [26:16] Table Size (N-1)
    --         [30]    Function Mask
    --         [31]    MSI-X Enable

    constant MSIX_CAP_ID        : std_logic_vector(7 downto 0) := x"11";
    constant MSIX_TABLE_SIZE    : natural := 9;  -- 9 vectors (0-8)

    -- MSI-X Table BIR (BAR Indicator Register) = 0 (BAR0)
    -- MSI-X Table Offset = 0x2000
    -- MSI-X PBA BIR = 0 (BAR0)
    -- MSI-X PBA Offset = 0x3000

    ---------------------------------------------------------------------------
    -- Power Management Capability
    ---------------------------------------------------------------------------
    constant PM_CAP_ID          : std_logic_vector(7 downto 0) := x"01";

end package pci_nvme_pkg;
