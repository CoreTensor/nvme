-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- nvme_regs_pkg.vhd
-- Standard: VHDL-2008
-- NVMe 1.3 BAR0 register map: offsets, bitfields, masks
-- Reference: NVM Express Base Specification 1.3c, Section 3

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package nvme_regs_pkg is

    ---------------------------------------------------------------------------
    -- Memory Map Overview (BAR0, 16KB)
    -- 0x0000 - 0x0FFF: Controller Registers (4KB)
    -- 0x1000 - 0x1FFF: Doorbell Registers (4KB, 9 queues * 8 bytes)
    -- 0x2000 - 0x2FFF: MSI-X Table (4KB, 9 entries * 16 bytes)
    -- 0x3000 - 0x3FFF: MSI-X PBA (4KB)
    ---------------------------------------------------------------------------

    constant NVME_BAR0_SIZE      : natural := 16384; -- 16KB

    ---------------------------------------------------------------------------
    -- Controller Register Offsets (0x00 - 0x4F)
    ---------------------------------------------------------------------------
    constant NVME_REG_CAP_LO     : natural := 16#00#;  -- Capabilities Low (RO)
    constant NVME_REG_CAP_HI     : natural := 16#04#;  -- Capabilities High (RO)
    constant NVME_REG_VS         : natural := 16#08#;  -- Version (RO)
    constant NVME_REG_INTMS      : natural := 16#0C#;  -- Interrupt Mask Set (RW1S)
    constant NVME_REG_INTMC      : natural := 16#10#;  -- Interrupt Mask Clear (RW1C)
    constant NVME_REG_CC         : natural := 16#14#;  -- Controller Configuration (RW)
    constant NVME_REG_RESERVED   : natural := 16#18#;  -- Reserved
    constant NVME_REG_CSTS       : natural := 16#1C#;  -- Controller Status (RO)
    constant NVME_REG_NSSR       : natural := 16#20#;  -- NVM Subsystem Reset (RW)
    constant NVME_REG_AQA        : natural := 16#24#;  -- Admin Queue Attributes (RW)
    constant NVME_REG_ASQ_LO     : natural := 16#28#;  -- Admin SQ Base Address Low (RW)
    constant NVME_REG_ASQ_HI     : natural := 16#2C#;  -- Admin SQ Base Address High (RW)
    constant NVME_REG_ACQ_LO     : natural := 16#30#;  -- Admin CQ Base Address Low (RW)
    constant NVME_REG_ACQ_HI     : natural := 16#34#;  -- Admin CQ Base Address High (RW)
    constant NVME_REG_CMBLOC     : natural := 16#38#;  -- Controller Memory Buffer Location (RO)
    constant NVME_REG_CMBSZ      : natural := 16#3C#;  -- Controller Memory Buffer Size (RO)

    ---------------------------------------------------------------------------
    -- Doorbell Register Base and Stride
    ---------------------------------------------------------------------------
    constant NVME_DOORBELL_BASE  : natural := 16#1000#;
    constant NVME_DOORBELL_STRIDE: natural := 8;  -- 4 bytes SQ tail + 4 bytes CQ head

    -- Doorbell offsets for queue n:
    -- SQ n Tail Doorbell: 0x1000 + (2n * 4) = 0x1000 + 8n
    -- CQ n Head Doorbell: 0x1000 + (2n+1) * 4 = 0x1004 + 8n

    ---------------------------------------------------------------------------
    -- MSI-X Table and PBA Offsets
    ---------------------------------------------------------------------------
    constant NVME_MSIX_TABLE_OFF : natural := 16#2000#;
    constant NVME_MSIX_PBA_OFF   : natural := 16#3000#;
    constant NVME_MSIX_VECTORS   : natural := 9;  -- 1 Admin + 8 I/O

    -- MSI-X Table Entry (16 bytes per entry):
    -- [3:0]   Message Address Low
    -- [7:4]   Message Address High
    -- [11:8]  Message Data
    -- [15:12] Vector Control (bit 0 = mask)

    ---------------------------------------------------------------------------
    -- AQA (Admin Queue Attributes) Bit Positions
    ---------------------------------------------------------------------------
    constant AQA_ASQS_LO        : natural := 0;   -- Admin SQ Size (11:0)
    constant AQA_ASQS_HI        : natural := 11;
    constant AQA_ACQS_LO        : natural := 16;  -- Admin CQ Size (27:16)
    constant AQA_ACQS_HI        : natural := 27;

    ---------------------------------------------------------------------------
    -- CC (Controller Configuration) Bit Positions
    ---------------------------------------------------------------------------
    constant CC_EN_BIT          : natural := 0;   -- Enable
    constant CC_CSS_LO          : natural := 4;   -- Command Set Selected
    constant CC_CSS_HI          : natural := 6;
    constant CC_MPS_LO          : natural := 7;   -- Memory Page Size
    constant CC_MPS_HI          : natural := 10;
    constant CC_AMS_LO          : natural := 11;  -- Arbitration Mechanism
    constant CC_AMS_HI          : natural := 13;
    constant CC_SHN_LO          : natural := 14;  -- Shutdown Notification
    constant CC_SHN_HI          : natural := 15;
    constant CC_IOSQES_LO       : natural := 16;  -- I/O SQ Entry Size
    constant CC_IOSQES_HI       : natural := 19;
    constant CC_IOCQES_LO       : natural := 20;  -- I/O CQ Entry Size
    constant CC_IOCQES_HI       : natural := 23;

    -- CC write mask (writable bits)
    constant CC_WRITE_MASK      : std_logic_vector(31 downto 0) := x"00FFFF71";

    ---------------------------------------------------------------------------
    -- CSTS (Controller Status) Bit Positions
    ---------------------------------------------------------------------------
    constant CSTS_RDY_BIT       : natural := 0;   -- Ready
    constant CSTS_CFS_BIT       : natural := 1;   -- Controller Fatal Status
    constant CSTS_SHST_LO       : natural := 2;   -- Shutdown Status
    constant CSTS_SHST_HI       : natural := 3;
    constant CSTS_NSSRO_BIT     : natural := 4;   -- NVM Subsystem Reset Occurred
    constant CSTS_PP_BIT        : natural := 5;   -- Processing Paused

    ---------------------------------------------------------------------------
    -- Utility Functions
    ---------------------------------------------------------------------------
    -- Calculate SQ tail doorbell offset for queue n
    function sq_doorbell_offset(qid : natural) return natural;

    -- Calculate CQ head doorbell offset for queue n
    function cq_doorbell_offset(qid : natural) return natural;

    -- Check if address is a doorbell register
    function is_doorbell_addr(addr : natural) return boolean;

    -- Get queue ID from doorbell address
    function get_doorbell_qid(addr : natural) return natural;

    -- Check if doorbell is SQ tail (vs CQ head)
    function is_sq_doorbell(addr : natural) return boolean;

    -- Check if address is MSI-X table
    function is_msix_table_addr(addr : natural) return boolean;

    -- Check if address is MSI-X PBA
    function is_msix_pba_addr(addr : natural) return boolean;

    -- Get MSI-X vector from table address
    function get_msix_vector(addr : natural) return natural;

end package nvme_regs_pkg;

package body nvme_regs_pkg is

    function sq_doorbell_offset(qid : natural) return natural is
    begin
        return NVME_DOORBELL_BASE + (qid * NVME_DOORBELL_STRIDE);
    end function;

    function cq_doorbell_offset(qid : natural) return natural is
    begin
        return NVME_DOORBELL_BASE + (qid * NVME_DOORBELL_STRIDE) + 4;
    end function;

    function is_doorbell_addr(addr : natural) return boolean is
    begin
        return addr >= NVME_DOORBELL_BASE and
               addr < (NVME_DOORBELL_BASE + NVME_MSIX_VECTORS * NVME_DOORBELL_STRIDE);
    end function;

    function get_doorbell_qid(addr : natural) return natural is
    begin
        return (addr - NVME_DOORBELL_BASE) / NVME_DOORBELL_STRIDE;
    end function;

    function is_sq_doorbell(addr : natural) return boolean is
    begin
        return ((addr - NVME_DOORBELL_BASE) mod NVME_DOORBELL_STRIDE) = 0;
    end function;

    function is_msix_table_addr(addr : natural) return boolean is
    begin
        return addr >= NVME_MSIX_TABLE_OFF and
               addr < (NVME_MSIX_TABLE_OFF + NVME_MSIX_VECTORS * 16);
    end function;

    function is_msix_pba_addr(addr : natural) return boolean is
    begin
        return addr >= NVME_MSIX_PBA_OFF and
               addr < (NVME_MSIX_PBA_OFF + 4); -- 9 vectors fit in 32 bits
    end function;

    function get_msix_vector(addr : natural) return natural is
    begin
        return (addr - NVME_MSIX_TABLE_OFF) / 16;
    end function;

end package body nvme_regs_pkg;
