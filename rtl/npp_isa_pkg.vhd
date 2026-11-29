-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- npp_isa_pkg.vhd
-- Standard: VHDL-2008
-- NPP (NVMe Policy Processor) ISA: RV32I subset + NVMe-specific extensions
-- Pattern: upp_isa_pkg.vhd

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.rv32i_base_pkg.all;

package npp_isa_pkg is
    -- Instruction type
    subtype npp_instr_t is std_logic_vector(31 downto 0);

    ---------------------------------------------------------------------------
    -- NVMe Extension opcodes (custom-0 space)
    ---------------------------------------------------------------------------
    constant NVME_FUNCT3_FSQE   : std_logic_vector(2 downto 0) := "000"; -- Fetch SQE: SQE_REG <- MEM[rs1]
    constant NVME_FUNCT3_RSQE   : std_logic_vector(2 downto 0) := "001"; -- Read SQE word: rd <- SQE_REG[word_idx]
    constant NVME_FUNCT3_ECPL   : std_logic_vector(2 downto 0) := "010"; -- Emit Completion
    constant NVME_FUNCT3_CSRS   : std_logic_vector(2 downto 0) := "011"; -- CSR Read: rd <- CSR[addr]
    constant NVME_FUNCT3_CSRW   : std_logic_vector(2 downto 0) := "100"; -- CSR Write: CSR[addr] <- rs2
    constant NVME_FUNCT3_DMA_S  : std_logic_vector(2 downto 0) := "101"; -- DMA Start
    constant NVME_FUNCT3_DMA_W  : std_logic_vector(2 downto 0) := "110"; -- DMA Wait
    constant NVME_FUNCT3_HALT   : std_logic_vector(2 downto 0) := "111"; -- Halt core

    ---------------------------------------------------------------------------
    -- NPP CSR addresses (6-bit: funct7[0] & rs1[4:0])
    ---------------------------------------------------------------------------
    constant NPP_CSR_CMD_OPCODE     : std_logic_vector(4 downto 0) := "00000";
    constant NPP_CSR_CMD_CID        : std_logic_vector(4 downto 0) := "00001";
    constant NPP_CSR_CMD_NSID       : std_logic_vector(4 downto 0) := "00010";
    constant NPP_CSR_CMD_CDW10      : std_logic_vector(4 downto 0) := "00011";
    constant NPP_CSR_CMD_CDW11      : std_logic_vector(4 downto 0) := "00100";
    constant NPP_CSR_CMD_CDW12      : std_logic_vector(4 downto 0) := "00101";
    constant NPP_CSR_CMD_CDW13      : std_logic_vector(4 downto 0) := "00110";
    constant NPP_CSR_CMD_PRP1_LO    : std_logic_vector(4 downto 0) := "00111";
    constant NPP_CSR_CMD_PRP1_HI    : std_logic_vector(4 downto 0) := "01000";
    constant NPP_CSR_CMD_PRP2_LO    : std_logic_vector(4 downto 0) := "01001";
    constant NPP_CSR_CMD_PRP2_HI    : std_logic_vector(4 downto 0) := "01010";
    constant NPP_CSR_CMD_SQID       : std_logic_vector(4 downto 0) := "01011";
    constant NPP_CSR_CMD_CQID       : std_logic_vector(4 downto 0) := "01100";
    constant NPP_CSR_CPL_STATUS     : std_logic_vector(4 downto 0) := "01101";
    constant NPP_CSR_CPL_DW0        : std_logic_vector(4 downto 0) := "01110";
    constant NPP_CSR_FEAT_ERR_RECOVERY : std_logic_vector(4 downto 0) := "01111"; -- 0x0F
    constant NPP_CSR_IDENT_ADDR_LO  : std_logic_vector(4 downto 0) := "10000";
    constant NPP_CSR_IDENT_ADDR_HI  : std_logic_vector(4 downto 0) := "10001";
    constant NPP_CSR_QUEUE_COUNT    : std_logic_vector(4 downto 0) := "10010";
    constant NPP_CSR_FEAT_ARBITRATION  : std_logic_vector(4 downto 0) := "10011"; -- 0x13
    constant NPP_CSR_FEAT_POWER_MGMT   : std_logic_vector(4 downto 0) := "10100"; -- 0x14
    constant NPP_CSR_FEAT_INT_COALESCE : std_logic_vector(4 downto 0) := "10101"; -- 0x15
    constant NPP_CSR_FEAT_INT_VEC_CFG  : std_logic_vector(4 downto 0) := "10110"; -- 0x16
    constant NPP_CSR_FEAT_ASYNC_EVT    : std_logic_vector(4 downto 0) := "10111"; -- 0x17
    constant NPP_CSR_AER_DEPTH         : std_logic_vector(4 downto 0) := "11000"; -- 0x18
    constant NPP_CSR_AER_CID_0         : std_logic_vector(4 downto 0) := "11001"; -- 0x19
    constant NPP_CSR_AER_CID_1         : std_logic_vector(4 downto 0) := "11010"; -- 0x1A
    constant NPP_CSR_AER_CID_2         : std_logic_vector(4 downto 0) := "11011"; -- 0x1B
    constant NPP_CSR_AER_CID_3         : std_logic_vector(4 downto 0) := "11100"; -- 0x1C
    constant NPP_CSR_CMD_DEFERRED      : std_logic_vector(4 downto 0) := "11101"; -- 0x1D
    constant NPP_CSR_FEAT_TEMP_THRESH   : std_logic_vector(4 downto 0) := "11110"; -- 0x1E
    constant NPP_CSR_FEAT_WRITE_ATOMICITY : std_logic_vector(4 downto 0) := "11111"; -- 0x1F

    ---------------------------------------------------------------------------
    -- Extended CSR addresses (slots 32-63, 6-bit: funct7[0]=1)
    ---------------------------------------------------------------------------
    constant NPP_CSR_CNT_READ_CMDS          : std_logic_vector(5 downto 0) := "100000"; -- 0x20
    constant NPP_CSR_CNT_WRITE_CMDS         : std_logic_vector(5 downto 0) := "100001"; -- 0x21
    constant NPP_CSR_CNT_DATA_UNITS_READ    : std_logic_vector(5 downto 0) := "100010"; -- 0x22
    constant NPP_CSR_CNT_DATA_UNITS_WRITTEN : std_logic_vector(5 downto 0) := "100011"; -- 0x23
    constant NPP_CSR_CNT_ERRORS             : std_logic_vector(5 downto 0) := "100100"; -- 0x24
    constant NPP_CSR_CNT_MEDIA_ERRORS       : std_logic_vector(5 downto 0) := "100101"; -- 0x25
    constant NPP_CSR_DMEM_DMA_BASE          : std_logic_vector(5 downto 0) := "100110"; -- 0x26

    -- NVMe extension instructions
    function nvme_csrs(rd : natural; csr_addr : natural) return std_logic_vector;
    function nvme_csrw(csr_addr : natural; rs : natural) return std_logic_vector;
    function nvme_csrs_ext(rd : natural; csr_5bit : natural) return std_logic_vector;
    function nvme_csrw_ext(csr_5bit : natural; rs : natural) return std_logic_vector;
    function nvme_ecpl return std_logic_vector;
    function nvme_halt return std_logic_vector;

end package npp_isa_pkg;

package body npp_isa_pkg is

    function nvme_csrs(rd : natural; csr_addr : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_0, rd, NVME_FUNCT3_CSRS, csr_addr, 0, "0000000");
    end function;

    function nvme_csrw(csr_addr : natural; rs : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_0, 0, NVME_FUNCT3_CSRW, csr_addr, rs, "0000000");
    end function;

    function nvme_csrs_ext(rd : natural; csr_5bit : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_0, rd, NVME_FUNCT3_CSRS, csr_5bit, 0, "0000001");
    end function;

    function nvme_csrw_ext(csr_5bit : natural; rs : natural) return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_0, 0, NVME_FUNCT3_CSRW, csr_5bit, rs, "0000001");
    end function;

    function nvme_ecpl return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_0, 0, NVME_FUNCT3_ECPL, 0, 0, "0000000");
    end function;

    function nvme_halt return std_logic_vector is
    begin
        return rv_r_type(RV_OP_CUSTOM_0, 0, NVME_FUNCT3_HALT, 0, 0, "0000000");
    end function;

end package body npp_isa_pkg;
