-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- npp_ucode_pkg.vhd
-- Standard: VHDL-2008
-- NPP Admin Microcode: RV32I encoded instruction ROM for NVMe admin commands
-- Provides init_npp_ucode() for IMEM initialization at elaboration time

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.nvme_pkg.all;
use work.npp_isa_pkg.all;
use work.rv32i_base_pkg.all;
use work.npp_dmem_pkg.all;

package npp_ucode_pkg is

    constant NPP_UCODE_SIZE : positive := 512;
    type npp_ucode_t is array (0 to NPP_UCODE_SIZE-1) of std_logic_vector(31 downto 0);

    function init_npp_ucode return npp_ucode_t;

end package npp_ucode_pkg;

package body npp_ucode_pkg is

    function init_npp_ucode return npp_ucode_t is
        constant T0 : natural := RV_REG_T0;
        constant T1 : natural := RV_REG_T1;
        constant T2 : natural := RV_REG_T2;
        constant A0 : natural := RV_REG_A0;
        constant A1 : natural := RV_REG_A1;
        constant A2 : natural := RV_REG_A2;
        constant A3 : natural := RV_REG_A3;

        constant CSR_OPCODE  : natural := to_integer(unsigned(NPP_CSR_CMD_OPCODE));
        constant CSR_CID     : natural := to_integer(unsigned(NPP_CSR_CMD_CID));
        constant CSR_CDW10   : natural := to_integer(unsigned(NPP_CSR_CMD_CDW10));
        constant CSR_CDW11   : natural := to_integer(unsigned(NPP_CSR_CMD_CDW11));
        constant CSR_STATUS  : natural := to_integer(unsigned(NPP_CSR_CPL_STATUS));
        constant CSR_DW0     : natural := to_integer(unsigned(NPP_CSR_CPL_DW0));
        constant CSR_QCOUNT  : natural := to_integer(unsigned(NPP_CSR_QUEUE_COUNT));
        constant CSR_FEAT_ARB : natural := to_integer(unsigned(NPP_CSR_FEAT_ARBITRATION));
        constant CSR_FEAT_PM  : natural := to_integer(unsigned(NPP_CSR_FEAT_POWER_MGMT));
        constant CSR_FEAT_IC  : natural := to_integer(unsigned(NPP_CSR_FEAT_INT_COALESCE));
        constant CSR_FEAT_IVC : natural := to_integer(unsigned(NPP_CSR_FEAT_INT_VEC_CFG));
        constant CSR_FEAT_AEC : natural := to_integer(unsigned(NPP_CSR_FEAT_ASYNC_EVT));
        constant CSR_AER_DEPTH : natural := to_integer(unsigned(NPP_CSR_AER_DEPTH));
        constant CSR_AER_CID0 : natural := to_integer(unsigned(NPP_CSR_AER_CID_0));
        constant CSR_AER_CID1 : natural := to_integer(unsigned(NPP_CSR_AER_CID_1));
        constant CSR_AER_CID2 : natural := to_integer(unsigned(NPP_CSR_AER_CID_2));
        constant CSR_AER_CID3 : natural := to_integer(unsigned(NPP_CSR_AER_CID_3));
        constant CSR_DEFERRED : natural := to_integer(unsigned(NPP_CSR_CMD_DEFERRED));
        constant CSR_FEAT_TT  : natural := to_integer(unsigned(NPP_CSR_FEAT_TEMP_THRESH));
        constant CSR_FEAT_ER  : natural := to_integer(unsigned(NPP_CSR_FEAT_ERR_RECOVERY));
        constant CSR_FEAT_WA  : natural := to_integer(unsigned(NPP_CSR_FEAT_WRITE_ATOMICITY));

        -- Extended CSR 5-bit addresses (low 5 bits of 6-bit CSR addr)
        constant XCSR_CNT_RD_CMDS  : natural := 0;   -- full addr 0x20
        constant XCSR_CNT_WR_CMDS  : natural := 1;   -- full addr 0x21
        constant XCSR_CNT_DU_READ  : natural := 2;   -- full addr 0x22
        constant XCSR_CNT_DU_WRITE : natural := 3;   -- full addr 0x23
        constant XCSR_CNT_ERRORS   : natural := 4;   -- full addr 0x24
        constant XCSR_CNT_MEDIA_ERR: natural := 5;   -- full addr 0x25
        constant XCSR_DMEM_BASE    : natural := 6;   -- full addr 0x26

        -- Microcode address labels (word addresses)
        -- Dispatch table
        constant L_DISPATCH              : natural := 0;
        constant L_DEFAULT_ERROR         : natural := 30;
        -- IDENTIFY paths
        constant L_IDENTIFY              : natural := 40;
        constant L_IDENT_CNS0            : natural := 53;
        constant L_IDENT_SUCCESS         : natural := 59;
        constant L_IDENT_CNS1            : natural := 64;
        -- GET_LOG_PAGE
        constant L_GET_LOG_PAGE          : natural := 72;
        -- Queue management
        constant L_CREATE_CQ             : natural := 84;
        constant L_CREATE_SQ             : natural := 90;
        constant L_DELETE_CQ             : natural := 96;
        constant L_DELETE_SQ             : natural := 102;
        -- SET_FEATURES
        constant L_SET_FEATURES          : natural := 108;
        constant L_SET_NUM_QUEUES        : natural := 140;
        constant L_SUCCESS               : natural := 148;
        -- GET_FEATURES
        constant L_GET_FEATURES          : natural := 160;
        constant L_GET_NUM_QUEUES        : natural := 200;
        constant L_GET_NUM_QUEUES_SUCCESS: natural := 202;
        constant L_GET_ZERO              : natural := 208;
        constant L_GET_ZERO_SUCCESS      : natural := 210;
        -- Other commands
        constant L_ABORT                 : natural := 220;
        constant L_AER                   : natural := 224;
        constant L_AER_SLOT0             : natural := 240;
        constant L_AER_SLOT1             : natural := 243;
        constant L_AER_SLOT2             : natural := 246;
        constant L_AER_INC_DEPTH         : natural := 249;
        constant L_AER_LIMIT_ERR         : natural := 256;
        -- Additional IDENTIFY paths
        constant L_IDENT_CNS2            : natural := 260;
        constant L_LOG_ERROR             : natural := 268;
        constant L_LOG_FW_SLOT           : natural := 276;
        constant L_LOG_SUCCESS           : natural := 284;
        -- SET_FEATURES FID handlers
        constant L_SET_FID_IC            : natural := 290;
        constant L_SET_FID_IVC           : natural := 293;
        constant L_SET_FID_AEC           : natural := 296;
        constant L_SET_FID_ARB           : natural := 299;
        constant L_SET_FID_PM            : natural := 302;
        -- GET_FEATURES FID handlers
        constant L_GET_FID_IC            : natural := 305;
        constant L_GET_FID_IVC           : natural := 308;
        constant L_GET_FID_AEC           : natural := 311;
        constant L_GET_FID_ARB           : natural := 314;
        constant L_GET_FID_PM            : natural := 317;
        -- Error handlers
        constant L_ERR_INVALID_LOG       : natural := 320;
        -- CNS=3
        constant L_IDENT_CNS3            : natural := 330;
        -- Extended SET/GET FEATURES
        constant L_SET_FID_TT            : natural := 350;
        constant L_SET_FID_ER            : natural := 354;
        constant L_SET_FID_WA            : natural := 358;
        constant L_SET_REMOTE            : natural := 362;
        constant L_ERR_INVALID_FIELD_SET : natural := 368;
        constant L_GET_FID_TT            : natural := 374;
        constant L_GET_FID_ER            : natural := 378;
        constant L_GET_FID_WA            : natural := 382;
        constant L_GET_REMOTE            : natural := 386;
        constant L_ERR_INVALID_FIELD_GET : natural := 392;
        constant L_ERR_INVALID_CNS       : natural := 396;
        -- SMART build + DMA
        constant L_SMART_BUILD           : natural := 400;
        -- GET_LOG_PAGE remote dispatch
        constant L_LOG_REMOTE            : natural := 420;
        -- CSE log (Commands Supported & Effects)
        constant L_LOG_CSE               : natural := 428;
        -- IDENTIFY remote dispatch (CNS 4+)
        constant L_IDENT_REMOTE          : natural := 436;

        function status_imm(sct : std_logic_vector(2 downto 0);
                            sc  : std_logic_vector(7 downto 0)) return integer is
        begin
            return to_integer(unsigned(sct)) * 256 + to_integer(unsigned(sc));
        end function;

        function woff(word_idx : integer) return integer is
        begin
            return word_idx * 4;
        end function;

        procedure emit_success(variable r : inout npp_ucode_t; base : natural) is
        begin
            r(base)   := rv_li(T0, status_imm(SCT_GENERIC, SC_SUCCESS));
            r(base+1) := nvme_csrw(CSR_STATUS, T0);
            r(base+2) := nvme_ecpl;
            r(base+3) := nvme_halt;
        end procedure;

        procedure emit_error(variable r : inout npp_ucode_t; base : natural;
                             sct : std_logic_vector(2 downto 0);
                             sc  : std_logic_vector(7 downto 0)) is
        begin
            r(base)   := rv_li(T0, status_imm(sct, sc));
            r(base+1) := nvme_csrw(CSR_STATUS, T0);
            r(base+2) := nvme_ecpl;
            r(base+3) := nvme_halt;
        end procedure;

        -- Emit DMA transfer: li T0,op / [li T1,beats] / DMA_S / DMA_W
        -- Returns number of instructions emitted (3 or 4)
        procedure emit_dma_transfer(variable r : inout npp_ucode_t;
                                    base       : natural;
                                    op_idx     : natural;
                                    beat_count : integer := -1) is
        begin
            r(base)   := rv_li(T0, op_idx);
            if beat_count >= 0 then
                r(base+1) := rv_li(T1, beat_count);
                r(base+2) := rv_r_type(RV_OP_CUSTOM_0, 0, NVME_FUNCT3_DMA_S, T0, T1, "0000000");
                r(base+3) := rv_r_type(RV_OP_CUSTOM_0, 0, NVME_FUNCT3_DMA_W, 0, 0, "0000000");
            else
                r(base+1) := rv_r_type(RV_OP_CUSTOM_0, 0, NVME_FUNCT3_DMA_S, T0, 0, "0000000");
                r(base+2) := rv_r_type(RV_OP_CUSTOM_0, 0, NVME_FUNCT3_DMA_W, 0, 0, "0000000");
            end if;
        end procedure;

        variable rom : npp_ucode_t := (others => rv_nop);

        -- Layout: see L_* constants above for address map

    begin
        -----------------------------------------------------------------------
        -- DISPATCH TABLE
        -----------------------------------------------------------------------
        rom(L_DISPATCH) := nvme_csrs(A0, CSR_OPCODE);

        rom(L_DISPATCH + 1)  := rv_li(T0, to_integer(unsigned(ADMIN_IDENTIFY)));
        rom(L_DISPATCH + 2)  := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A0, T0, RV_FUNCT7_ALT);
        rom(L_DISPATCH + 3)  := rv_beqz(T1, woff(L_IDENTIFY - (L_DISPATCH + 3)));

        rom(L_DISPATCH + 4)  := rv_li(T0, to_integer(unsigned(ADMIN_CREATE_CQ)));
        rom(L_DISPATCH + 5)  := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A0, T0, RV_FUNCT7_ALT);
        rom(L_DISPATCH + 6)  := rv_beqz(T1, woff(L_CREATE_CQ - (L_DISPATCH + 6)));

        rom(L_DISPATCH + 7)  := rv_li(T0, to_integer(unsigned(ADMIN_CREATE_SQ)));
        rom(L_DISPATCH + 8)  := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A0, T0, RV_FUNCT7_ALT);
        rom(L_DISPATCH + 9)  := rv_beqz(T1, woff(L_CREATE_SQ - (L_DISPATCH + 9)));

        rom(L_DISPATCH + 10) := rv_li(T0, to_integer(unsigned(ADMIN_DELETE_CQ)));
        rom(L_DISPATCH + 11) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A0, T0, RV_FUNCT7_ALT);
        rom(L_DISPATCH + 12) := rv_beqz(T1, woff(L_DELETE_CQ - (L_DISPATCH + 12)));

        rom(L_DISPATCH + 13) := rv_beqz(A0, woff(L_DELETE_SQ - (L_DISPATCH + 13)));  -- DELETE_SQ (opcode 0x00)

        rom(L_DISPATCH + 14) := rv_li(T0, to_integer(unsigned(ADMIN_SET_FEATURES)));
        rom(L_DISPATCH + 15) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A0, T0, RV_FUNCT7_ALT);
        rom(L_DISPATCH + 16) := rv_beqz(T1, woff(L_SET_FEATURES - (L_DISPATCH + 16)));

        rom(L_DISPATCH + 17) := rv_li(T0, to_integer(unsigned(ADMIN_GET_FEATURES)));
        rom(L_DISPATCH + 18) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A0, T0, RV_FUNCT7_ALT);
        rom(L_DISPATCH + 19) := rv_beqz(T1, woff(L_GET_FEATURES - (L_DISPATCH + 19)));

        rom(L_DISPATCH + 20) := rv_li(T0, to_integer(unsigned(ADMIN_ABORT)));
        rom(L_DISPATCH + 21) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A0, T0, RV_FUNCT7_ALT);
        rom(L_DISPATCH + 22) := rv_beqz(T1, woff(L_ABORT - (L_DISPATCH + 22)));

        rom(L_DISPATCH + 23) := rv_li(T0, to_integer(unsigned(ADMIN_GET_LOG_PAGE)));
        rom(L_DISPATCH + 24) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A0, T0, RV_FUNCT7_ALT);
        rom(L_DISPATCH + 25) := rv_beqz(T1, woff(L_GET_LOG_PAGE - (L_DISPATCH + 25)));

        rom(L_DISPATCH + 26) := rv_li(T0, to_integer(unsigned(ADMIN_ASYNC_EVENT)));
        rom(L_DISPATCH + 27) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A0, T0, RV_FUNCT7_ALT);
        rom(L_DISPATCH + 28) := rv_beqz(T1, woff(L_AER - (L_DISPATCH + 28)));

        -- Default: invalid opcode
        emit_error(rom, L_DEFAULT_ERROR, SCT_GENERIC, SC_INVALID_OPCODE);

        -----------------------------------------------------------------------
        -- IDENTIFY
        -- All paths use DMEM_DMA (DMA_S op=7) reading from pre-populated DMEM
        -----------------------------------------------------------------------
        rom(L_IDENTIFY)     := nvme_csrs(A1, CSR_CDW10);
        rom(L_IDENTIFY + 1) := rv_i_type(RV_OP_OP_IMM, A1, RV_FUNCT3_AND, A1, 255);
        rom(L_IDENTIFY + 2) := rv_beqz(A1, woff(L_IDENT_CNS0 - (L_IDENTIFY + 2)));           -- CNS=0
        rom(L_IDENTIFY + 3) := rv_li(T0, 1);
        rom(L_IDENTIFY + 4) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A1, T0, RV_FUNCT7_ALT);
        rom(L_IDENTIFY + 5) := rv_beqz(T1, woff(L_IDENT_CNS1 - (L_IDENTIFY + 5)));           -- CNS=1
        rom(L_IDENTIFY + 6) := rv_li(T0, 2);
        rom(L_IDENTIFY + 7) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A1, T0, RV_FUNCT7_ALT);
        rom(L_IDENTIFY + 8) := rv_beqz(T1, woff(L_IDENT_CNS2 - (L_IDENTIFY + 8)));           -- CNS=2
        rom(L_IDENTIFY + 9) := rv_li(T0, 3);
        rom(L_IDENTIFY + 10) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A1, T0, RV_FUNCT7_ALT);
        rom(L_IDENTIFY + 11) := rv_beqz(T1, woff(L_IDENT_CNS3 - (L_IDENTIFY + 11)));         -- CNS=3
        rom(L_IDENTIFY + 12) := rv_j(woff(L_IDENT_REMOTE - (L_IDENTIFY + 12)));            -- More CNS values

        -- CNS=0: ident_ns -- DMEM base 0x0400 (1024), 256 beats
        rom(L_IDENT_CNS0)     := rv_li(T2, DMEM_IDENT_NS_BASE);
        rom(L_IDENT_CNS0 + 1) := nvme_csrw_ext(XCSR_DMEM_BASE, T2);
        emit_dma_transfer(rom, L_IDENT_CNS0 + 2, 7, 255);
        -- Shared identify success
        emit_success(rom, L_IDENT_SUCCESS);

        -- CNS=1: ident_ctrl -- DMEM base 0x0000, 256 beats
        rom(L_IDENT_CNS1)     := rv_li(T2, DMEM_IDENT_CTRL_BASE);
        rom(L_IDENT_CNS1 + 1) := nvme_csrw_ext(XCSR_DMEM_BASE, T2);
        emit_dma_transfer(rom, L_IDENT_CNS1 + 2, 7, 255);
        rom(L_IDENT_CNS1 + 6) := rv_j(woff(L_IDENT_SUCCESS - (L_IDENT_CNS1 + 6)));

        -----------------------------------------------------------------------
        -- GET_LOG_PAGE
        -- CDW10[7:0] = Log Page ID
        -----------------------------------------------------------------------
        rom(L_GET_LOG_PAGE)     := nvme_csrs(A1, CSR_CDW10);
        rom(L_GET_LOG_PAGE + 1) := rv_i_type(RV_OP_OP_IMM, A1, RV_FUNCT3_AND, A1, 255);

        rom(L_GET_LOG_PAGE + 2) := rv_li(T0, to_integer(unsigned(LOG_ERROR_INFO)));
        rom(L_GET_LOG_PAGE + 3) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A1, T0, RV_FUNCT7_ALT);
        rom(L_GET_LOG_PAGE + 4) := rv_beqz(T1, woff(L_LOG_ERROR - (L_GET_LOG_PAGE + 4)));

        rom(L_GET_LOG_PAGE + 5) := rv_li(T0, to_integer(unsigned(LOG_SMART_HEALTH)));
        rom(L_GET_LOG_PAGE + 6) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A1, T0, RV_FUNCT7_ALT);
        rom(L_GET_LOG_PAGE + 7) := rv_beqz(T1, woff(L_SMART_BUILD - (L_GET_LOG_PAGE + 7)));

        rom(L_GET_LOG_PAGE + 8) := rv_li(T0, to_integer(unsigned(LOG_FIRMWARE_SLOT)));
        rom(L_GET_LOG_PAGE + 9) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A1, T0, RV_FUNCT7_ALT);
        rom(L_GET_LOG_PAGE + 10) := rv_beqz(T1, woff(L_LOG_FW_SLOT - (L_GET_LOG_PAGE + 10)));

        rom(L_GET_LOG_PAGE + 11) := rv_j(woff(L_LOG_REMOTE - (L_GET_LOG_PAGE + 11)));  -- More LIDs

        -----------------------------------------------------------------------
        -- CREATE_CQ -- DMA_S ops 1-4 unchanged
        -----------------------------------------------------------------------
        emit_dma_transfer(rom, L_CREATE_CQ, 1);
        rom(L_CREATE_CQ + 3) := nvme_ecpl;
        rom(L_CREATE_CQ + 4) := nvme_halt;

        -----------------------------------------------------------------------
        -- CREATE_SQ
        -----------------------------------------------------------------------
        emit_dma_transfer(rom, L_CREATE_SQ, 2);
        rom(L_CREATE_SQ + 3) := nvme_ecpl;
        rom(L_CREATE_SQ + 4) := nvme_halt;

        -----------------------------------------------------------------------
        -- DELETE_CQ
        -----------------------------------------------------------------------
        emit_dma_transfer(rom, L_DELETE_CQ, 3);
        rom(L_DELETE_CQ + 3) := nvme_ecpl;
        rom(L_DELETE_CQ + 4) := nvme_halt;

        -----------------------------------------------------------------------
        -- DELETE_SQ
        -----------------------------------------------------------------------
        emit_dma_transfer(rom, L_DELETE_SQ, 4);
        rom(L_DELETE_SQ + 3) := nvme_ecpl;
        rom(L_DELETE_SQ + 4) := nvme_halt;

        -----------------------------------------------------------------------
        -- SET_FEATURES
        -----------------------------------------------------------------------
        rom(L_SET_FEATURES)     := nvme_csrs(A1, CSR_CDW10);
        rom(L_SET_FEATURES + 1) := rv_i_type(RV_OP_OP_IMM, A1, RV_FUNCT3_AND, A1, 255);

        rom(L_SET_FEATURES + 2) := rv_li(T0, to_integer(unsigned(FID_NUM_QUEUES)));
        rom(L_SET_FEATURES + 3) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A1, T0, RV_FUNCT7_ALT);
        rom(L_SET_FEATURES + 4) := rv_beqz(T1, woff(L_SET_NUM_QUEUES - (L_SET_FEATURES + 4)));

        rom(L_SET_FEATURES + 5) := rv_li(T0, to_integer(unsigned(FID_VOLATILE_WC)));
        rom(L_SET_FEATURES + 6) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A1, T0, RV_FUNCT7_ALT);
        rom(L_SET_FEATURES + 7) := rv_beqz(T1, woff(L_SUCCESS - (L_SET_FEATURES + 7)));

        rom(L_SET_FEATURES + 8) := rv_li(T0, to_integer(unsigned(FID_INT_COALESCING)));
        rom(L_SET_FEATURES + 9) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A1, T0, RV_FUNCT7_ALT);
        rom(L_SET_FEATURES + 10) := rv_beqz(T1, woff(L_SET_FID_IC - (L_SET_FEATURES + 10)));

        rom(L_SET_FEATURES + 11) := rv_li(T0, to_integer(unsigned(FID_INT_VECTOR_CFG)));
        rom(L_SET_FEATURES + 12) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A1, T0, RV_FUNCT7_ALT);
        rom(L_SET_FEATURES + 13) := rv_beqz(T1, woff(L_SET_FID_IVC - (L_SET_FEATURES + 13)));

        rom(L_SET_FEATURES + 14) := rv_li(T0, to_integer(unsigned(FID_ASYNC_EVENT_CFG)));
        rom(L_SET_FEATURES + 15) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A1, T0, RV_FUNCT7_ALT);
        rom(L_SET_FEATURES + 16) := rv_beqz(T1, woff(L_SET_FID_AEC - (L_SET_FEATURES + 16)));

        rom(L_SET_FEATURES + 17) := rv_li(T0, to_integer(unsigned(FID_ARBITRATION)));
        rom(L_SET_FEATURES + 18) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A1, T0, RV_FUNCT7_ALT);
        rom(L_SET_FEATURES + 19) := rv_beqz(T1, woff(L_SET_FID_ARB - (L_SET_FEATURES + 19)));

        rom(L_SET_FEATURES + 20) := rv_li(T0, to_integer(unsigned(FID_POWER_MGMT)));
        rom(L_SET_FEATURES + 21) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A1, T0, RV_FUNCT7_ALT);
        rom(L_SET_FEATURES + 22) := rv_beqz(T1, woff(L_SET_FID_PM - (L_SET_FEATURES + 22)));

        rom(L_SET_FEATURES + 23) := rv_li(T0, to_integer(unsigned(FID_LBA_RANGE)));
        rom(L_SET_FEATURES + 24) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A1, T0, RV_FUNCT7_ALT);
        rom(L_SET_FEATURES + 25) := rv_beqz(T1, woff(L_SUCCESS - (L_SET_FEATURES + 25)));

        rom(L_SET_FEATURES + 26) := rv_li(T0, to_integer(unsigned(FID_TEMP_THRESH)));
        rom(L_SET_FEATURES + 27) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A1, T0, RV_FUNCT7_ALT);
        rom(L_SET_FEATURES + 28) := rv_beqz(T1, woff(L_SET_FID_TT - (L_SET_FEATURES + 28)));

        rom(L_SET_FEATURES + 29) := rv_j(woff(L_SET_REMOTE - (L_SET_FEATURES + 29)));  -- -> SET remote continuation

        -- set_num_queues
        rom(L_SET_NUM_QUEUES)     := nvme_csrs(A2, CSR_CDW11);
        rom(L_SET_NUM_QUEUES + 1) := nvme_csrw(CSR_QCOUNT, A2);
        rom(L_SET_NUM_QUEUES + 2) := nvme_csrw(CSR_DW0, A2);
        rom(L_SET_NUM_QUEUES + 3) := rv_j(woff(L_SUCCESS - (L_SET_NUM_QUEUES + 3)));

        -- Shared simple success
        emit_success(rom, L_SUCCESS);

        -----------------------------------------------------------------------
        -- GET_FEATURES
        -----------------------------------------------------------------------
        rom(L_GET_FEATURES)     := nvme_csrs(A1, CSR_CDW10);
        rom(L_GET_FEATURES + 1) := rv_i_type(RV_OP_OP_IMM, A1, RV_FUNCT3_AND, A1, 255);

        rom(L_GET_FEATURES + 2) := rv_li(T0, to_integer(unsigned(FID_NUM_QUEUES)));
        rom(L_GET_FEATURES + 3) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A1, T0, RV_FUNCT7_ALT);
        rom(L_GET_FEATURES + 4) := rv_beqz(T1, woff(L_GET_NUM_QUEUES - (L_GET_FEATURES + 4)));

        rom(L_GET_FEATURES + 5) := rv_li(T0, to_integer(unsigned(FID_VOLATILE_WC)));
        rom(L_GET_FEATURES + 6) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A1, T0, RV_FUNCT7_ALT);
        rom(L_GET_FEATURES + 7) := rv_beqz(T1, woff(L_GET_ZERO - (L_GET_FEATURES + 7)));

        rom(L_GET_FEATURES + 8) := rv_li(T0, to_integer(unsigned(FID_INT_COALESCING)));
        rom(L_GET_FEATURES + 9) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A1, T0, RV_FUNCT7_ALT);
        rom(L_GET_FEATURES + 10) := rv_beqz(T1, woff(L_GET_FID_IC - (L_GET_FEATURES + 10)));

        rom(L_GET_FEATURES + 11) := rv_li(T0, to_integer(unsigned(FID_INT_VECTOR_CFG)));
        rom(L_GET_FEATURES + 12) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A1, T0, RV_FUNCT7_ALT);
        rom(L_GET_FEATURES + 13) := rv_beqz(T1, woff(L_GET_FID_IVC - (L_GET_FEATURES + 13)));

        rom(L_GET_FEATURES + 14) := rv_li(T0, to_integer(unsigned(FID_ASYNC_EVENT_CFG)));
        rom(L_GET_FEATURES + 15) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A1, T0, RV_FUNCT7_ALT);
        rom(L_GET_FEATURES + 16) := rv_beqz(T1, woff(L_GET_FID_AEC - (L_GET_FEATURES + 16)));

        rom(L_GET_FEATURES + 17) := rv_li(T0, to_integer(unsigned(FID_ARBITRATION)));
        rom(L_GET_FEATURES + 18) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A1, T0, RV_FUNCT7_ALT);
        rom(L_GET_FEATURES + 19) := rv_beqz(T1, woff(L_GET_FID_ARB - (L_GET_FEATURES + 19)));

        rom(L_GET_FEATURES + 20) := rv_li(T0, to_integer(unsigned(FID_POWER_MGMT)));
        rom(L_GET_FEATURES + 21) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A1, T0, RV_FUNCT7_ALT);
        rom(L_GET_FEATURES + 22) := rv_beqz(T1, woff(L_GET_FID_PM - (L_GET_FEATURES + 22)));

        rom(L_GET_FEATURES + 23) := rv_li(T0, to_integer(unsigned(FID_LBA_RANGE)));
        rom(L_GET_FEATURES + 24) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A1, T0, RV_FUNCT7_ALT);
        rom(L_GET_FEATURES + 25) := rv_beqz(T1, woff(L_GET_ZERO - (L_GET_FEATURES + 25)));

        rom(L_GET_FEATURES + 26) := rv_li(T0, to_integer(unsigned(FID_TEMP_THRESH)));
        rom(L_GET_FEATURES + 27) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A1, T0, RV_FUNCT7_ALT);
        rom(L_GET_FEATURES + 28) := rv_beqz(T1, woff(L_GET_FID_TT - (L_GET_FEATURES + 28)));

        rom(L_GET_FEATURES + 29) := rv_j(woff(L_GET_REMOTE - (L_GET_FEATURES + 29)));  -- -> GET remote continuation

        -- get_num_queues
        rom(L_GET_NUM_QUEUES)     := nvme_csrs(A2, CSR_QCOUNT);
        rom(L_GET_NUM_QUEUES + 1) := nvme_csrw(CSR_DW0, A2);
        emit_success(rom, L_GET_NUM_QUEUES_SUCCESS);

        -- get_zero_success: return DW0=0
        rom(L_GET_ZERO)     := rv_li(A2, 0);
        rom(L_GET_ZERO + 1) := nvme_csrw(CSR_DW0, A2);
        emit_success(rom, L_GET_ZERO_SUCCESS);

        -----------------------------------------------------------------------
        -- ABORT
        -----------------------------------------------------------------------
        rom(L_ABORT)     := rv_li(T0, 1);
        rom(L_ABORT + 1) := nvme_csrw(CSR_DW0, T0);
        rom(L_ABORT + 2) := rv_j(woff(L_SUCCESS - (L_ABORT + 2)));

        -----------------------------------------------------------------------
        -- ASYNC_EVENT_REQUEST
        -----------------------------------------------------------------------
        rom(L_AER)     := nvme_csrs(A1, CSR_AER_DEPTH);
        rom(L_AER + 1) := rv_li(T0, 4);
        rom(L_AER + 2) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_SLTU, A1, T0, RV_FUNCT7_NORMAL);
        rom(L_AER + 3) := rv_beqz(T1, woff(L_AER_LIMIT_ERR - (L_AER + 3)));

        rom(L_AER + 4) := nvme_csrs(A2, CSR_CID);

        rom(L_AER + 5) := rv_beqz(A1, woff(L_AER_SLOT0 - (L_AER + 5)));
        rom(L_AER + 6) := rv_li(T1, 1);
        rom(L_AER + 7) := rv_r_type(RV_OP_OP, T0, RV_FUNCT3_ADD_SUB, A1, T1, RV_FUNCT7_ALT);
        rom(L_AER + 8) := rv_beqz(T0, woff(L_AER_SLOT1 - (L_AER + 8)));
        rom(L_AER + 9) := rv_li(T1, 2);
        rom(L_AER + 10) := rv_r_type(RV_OP_OP, T0, RV_FUNCT3_ADD_SUB, A1, T1, RV_FUNCT7_ALT);
        rom(L_AER + 11) := rv_beqz(T0, woff(L_AER_SLOT2 - (L_AER + 11)));
        rom(L_AER + 12) := nvme_csrw(CSR_AER_CID3, A2);
        rom(L_AER + 13) := rv_j(woff(L_AER_INC_DEPTH - (L_AER + 13)));

        rom(L_AER_SLOT0)     := nvme_csrw(CSR_AER_CID0, A2);
        rom(L_AER_SLOT0 + 1) := rv_j(woff(L_AER_INC_DEPTH - (L_AER_SLOT0 + 1)));

        rom(L_AER_SLOT1)     := nvme_csrw(CSR_AER_CID1, A2);
        rom(L_AER_SLOT1 + 1) := rv_j(woff(L_AER_INC_DEPTH - (L_AER_SLOT1 + 1)));

        rom(L_AER_SLOT2)     := nvme_csrw(CSR_AER_CID2, A2);
        rom(L_AER_SLOT2 + 1) := rv_j(woff(L_AER_INC_DEPTH - (L_AER_SLOT2 + 1)));

        rom(L_AER_INC_DEPTH)     := rv_i_type(RV_OP_OP_IMM, A1, RV_FUNCT3_ADD_SUB, A1, 1);
        rom(L_AER_INC_DEPTH + 1) := nvme_csrw(CSR_AER_DEPTH, A1);
        rom(L_AER_INC_DEPTH + 2) := rv_li(T0, 1);
        rom(L_AER_INC_DEPTH + 3) := nvme_csrw(CSR_DEFERRED, T0);
        rom(L_AER_INC_DEPTH + 4) := nvme_halt;

        emit_error(rom, L_AER_LIMIT_ERR, SCT_CMD_SPECIFIC, SC_ASYNC_LIMIT);

        -----------------------------------------------------------------------
        -- CNS=2: Active NSID List
        -- DMEM base 0x0800 = 2048 (needs LUI+ADDI)
        -----------------------------------------------------------------------
        rom(L_IDENT_CNS2)     := rv_lui(T2, 1);                        -- T2 = 4096
        rom(L_IDENT_CNS2 + 1) := rv_i_type(RV_OP_OP_IMM, T2, RV_FUNCT3_ADD_SUB, T2,
                              DMEM_NSID_LIST_BASE - 4096); -- T2 = 0x0800
        rom(L_IDENT_CNS2 + 2) := nvme_csrw_ext(XCSR_DMEM_BASE, T2);
        emit_dma_transfer(rom, L_IDENT_CNS2 + 3, 7, 255);
        rom(L_IDENT_CNS2 + 7) := rv_j(woff(L_IDENT_SUCCESS - (L_IDENT_CNS2 + 7)));   -- -> shared ident success

        -----------------------------------------------------------------------
        -- LOG_ERROR: DMEM base 0x1080, 32 beats
        -----------------------------------------------------------------------
        rom(L_LOG_ERROR)     := rv_lui(T2, 1);                        -- T2 = 4096
        rom(L_LOG_ERROR + 1) := rv_i_type(RV_OP_OP_IMM, T2, RV_FUNCT3_ADD_SUB, T2,
                              DMEM_ERRLOG_BASE - 4096);   -- T2 = 0x1080
        rom(L_LOG_ERROR + 2) := nvme_csrw_ext(XCSR_DMEM_BASE, T2);
        emit_dma_transfer(rom, L_LOG_ERROR + 3, 7, 31);
        rom(L_LOG_ERROR + 7) := rv_j(woff(L_LOG_SUCCESS - (L_LOG_ERROR + 7)));        -- -> shared log success

        -----------------------------------------------------------------------
        -- LOG_FW_SLOT: DMEM base 0x1000, 32 beats
        -----------------------------------------------------------------------
        rom(L_LOG_FW_SLOT)     := rv_lui(T2, 1);                        -- T2 = 0x1000
        rom(L_LOG_FW_SLOT + 1) := nvme_csrw_ext(XCSR_DMEM_BASE, T2);
        emit_dma_transfer(rom, L_LOG_FW_SLOT + 2, 7, 31);
        -- Fall through to shared log success
        rom(L_LOG_FW_SLOT + 6) := rv_j(woff(L_LOG_SUCCESS - (L_LOG_FW_SLOT + 6)));

        -----------------------------------------------------------------------
        -- Shared log page success
        -----------------------------------------------------------------------
        emit_success(rom, L_LOG_SUCCESS);

        -----------------------------------------------------------------------
        -- SET_FEATURES: FID-specific CSR stores
        -----------------------------------------------------------------------
        -- FID 0x08: Interrupt Coalescing
        rom(L_SET_FID_IC)     := nvme_csrs(A2, CSR_CDW11);
        rom(L_SET_FID_IC + 1) := nvme_csrw(CSR_FEAT_IC, A2);
        rom(L_SET_FID_IC + 2) := rv_j(woff(L_SUCCESS - (L_SET_FID_IC + 2)));

        -- FID 0x09: Interrupt Vector Config
        rom(L_SET_FID_IVC)     := nvme_csrs(A2, CSR_CDW11);
        rom(L_SET_FID_IVC + 1) := nvme_csrw(CSR_FEAT_IVC, A2);
        rom(L_SET_FID_IVC + 2) := rv_j(woff(L_SUCCESS - (L_SET_FID_IVC + 2)));

        -- FID 0x0B: Async Event Config
        rom(L_SET_FID_AEC)     := nvme_csrs(A2, CSR_CDW11);
        rom(L_SET_FID_AEC + 1) := nvme_csrw(CSR_FEAT_AEC, A2);
        rom(L_SET_FID_AEC + 2) := rv_j(woff(L_SUCCESS - (L_SET_FID_AEC + 2)));

        -- FID 0x01: Arbitration
        rom(L_SET_FID_ARB)     := nvme_csrs(A2, CSR_CDW11);
        rom(L_SET_FID_ARB + 1) := nvme_csrw(CSR_FEAT_ARB, A2);
        rom(L_SET_FID_ARB + 2) := rv_j(woff(L_SUCCESS - (L_SET_FID_ARB + 2)));

        -- FID 0x02: Power Management
        rom(L_SET_FID_PM)     := nvme_csrs(A2, CSR_CDW11);
        rom(L_SET_FID_PM + 1) := nvme_csrw(CSR_FEAT_PM, A2);
        rom(L_SET_FID_PM + 2) := rv_j(woff(L_SUCCESS - (L_SET_FID_PM + 2)));

        -----------------------------------------------------------------------
        -- GET_FEATURES: FID-specific CSR reads
        -----------------------------------------------------------------------
        -- FID 0x08: Interrupt Coalescing
        rom(L_GET_FID_IC)     := nvme_csrs(A2, CSR_FEAT_IC);
        rom(L_GET_FID_IC + 1) := nvme_csrw(CSR_DW0, A2);
        rom(L_GET_FID_IC + 2) := rv_j(woff(L_SUCCESS - (L_GET_FID_IC + 2)));

        -- FID 0x09: Interrupt Vector Config
        rom(L_GET_FID_IVC)     := nvme_csrs(A2, CSR_FEAT_IVC);
        rom(L_GET_FID_IVC + 1) := nvme_csrw(CSR_DW0, A2);
        rom(L_GET_FID_IVC + 2) := rv_j(woff(L_SUCCESS - (L_GET_FID_IVC + 2)));

        -- FID 0x0B: Async Event Config
        rom(L_GET_FID_AEC)     := nvme_csrs(A2, CSR_FEAT_AEC);
        rom(L_GET_FID_AEC + 1) := nvme_csrw(CSR_DW0, A2);
        rom(L_GET_FID_AEC + 2) := rv_j(woff(L_SUCCESS - (L_GET_FID_AEC + 2)));

        -- FID 0x01: Arbitration
        rom(L_GET_FID_ARB)     := nvme_csrs(A2, CSR_FEAT_ARB);
        rom(L_GET_FID_ARB + 1) := nvme_csrw(CSR_DW0, A2);
        rom(L_GET_FID_ARB + 2) := rv_j(woff(L_SUCCESS - (L_GET_FID_ARB + 2)));

        -- FID 0x02: Power Management
        rom(L_GET_FID_PM)     := nvme_csrs(A2, CSR_FEAT_PM);
        rom(L_GET_FID_PM + 1) := nvme_csrw(CSR_DW0, A2);
        rom(L_GET_FID_PM + 2) := rv_j(woff(L_SUCCESS - (L_GET_FID_PM + 2)));

        -----------------------------------------------------------------------
        -- Invalid log page error
        -----------------------------------------------------------------------
        emit_error(rom, L_ERR_INVALID_LOG, SCT_CMD_SPECIFIC, SC_INVALID_LOG_PAGE);

        -----------------------------------------------------------------------
        -- CNS=3: NS ID Descriptor List
        -- DMEM base 0x0C00 = 3072 (needs LUI+ADDI)
        -----------------------------------------------------------------------
        rom(L_IDENT_CNS3)     := rv_lui(T2, 1);                        -- T2 = 4096
        rom(L_IDENT_CNS3 + 1) := rv_i_type(RV_OP_OP_IMM, T2, RV_FUNCT3_ADD_SUB, T2,
                              DMEM_NS_ID_DESC_BASE - 4096); -- T2 = 0x0C00
        rom(L_IDENT_CNS3 + 2) := nvme_csrw_ext(XCSR_DMEM_BASE, T2);
        emit_dma_transfer(rom, L_IDENT_CNS3 + 3, 7, 255);
        rom(L_IDENT_CNS3 + 7) := rv_j(woff(L_IDENT_SUCCESS - (L_IDENT_CNS3 + 7)));   -- -> shared ident success

        -----------------------------------------------------------------------
        -- SET_FEATURES: FID 0x04 Temperature Threshold
        -----------------------------------------------------------------------
        rom(L_SET_FID_TT)     := nvme_csrs(A2, CSR_CDW11);
        rom(L_SET_FID_TT + 1) := nvme_csrw(CSR_FEAT_TT, A2);
        rom(L_SET_FID_TT + 2) := rv_j(woff(L_SUCCESS - (L_SET_FID_TT + 2)));

        -- SET_FEATURES: FID 0x05 Error Recovery
        rom(L_SET_FID_ER)     := nvme_csrs(A2, CSR_CDW11);
        rom(L_SET_FID_ER + 1) := nvme_csrw(CSR_FEAT_ER, A2);
        rom(L_SET_FID_ER + 2) := rv_j(woff(L_SUCCESS - (L_SET_FID_ER + 2)));

        -- SET_FEATURES: FID 0x0A Write Atomicity Normal
        rom(L_SET_FID_WA)     := nvme_csrs(A2, CSR_CDW11);
        rom(L_SET_FID_WA + 1) := nvme_csrw(CSR_FEAT_WA, A2);
        rom(L_SET_FID_WA + 2) := rv_j(woff(L_SUCCESS - (L_SET_FID_WA + 2)));

        -----------------------------------------------------------------------
        -- SET_FEATURES: remote dispatch
        -- FID 0x05 -> L_SET_FID_ER, FID 0x0A -> L_SET_FID_WA, else error
        -----------------------------------------------------------------------
        rom(L_SET_REMOTE)     := rv_li(T0, to_integer(unsigned(FID_ERROR_RECOVERY)));
        rom(L_SET_REMOTE + 1) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A1, T0, RV_FUNCT7_ALT);
        rom(L_SET_REMOTE + 2) := rv_beqz(T1, woff(L_SET_FID_ER - (L_SET_REMOTE + 2)));

        rom(L_SET_REMOTE + 3) := rv_li(T0, to_integer(unsigned(FID_WRITE_ATOMICITY)));
        rom(L_SET_REMOTE + 4) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A1, T0, RV_FUNCT7_ALT);
        rom(L_SET_REMOTE + 5) := rv_beqz(T1, woff(L_SET_FID_WA - (L_SET_REMOTE + 5)));

        emit_error(rom, L_ERR_INVALID_FIELD_SET, SCT_GENERIC, SC_INVALID_FIELD);

        -----------------------------------------------------------------------
        -- GET_FEATURES: FID 0x04 Temperature Threshold
        -----------------------------------------------------------------------
        rom(L_GET_FID_TT)     := nvme_csrs(A2, CSR_FEAT_TT);
        rom(L_GET_FID_TT + 1) := nvme_csrw(CSR_DW0, A2);
        rom(L_GET_FID_TT + 2) := rv_j(woff(L_SUCCESS - (L_GET_FID_TT + 2)));

        -- GET_FEATURES: FID 0x05 Error Recovery
        rom(L_GET_FID_ER)     := nvme_csrs(A2, CSR_FEAT_ER);
        rom(L_GET_FID_ER + 1) := nvme_csrw(CSR_DW0, A2);
        rom(L_GET_FID_ER + 2) := rv_j(woff(L_SUCCESS - (L_GET_FID_ER + 2)));

        -- GET_FEATURES: FID 0x0A Write Atomicity Normal
        rom(L_GET_FID_WA)     := nvme_csrs(A2, CSR_FEAT_WA);
        rom(L_GET_FID_WA + 1) := nvme_csrw(CSR_DW0, A2);
        rom(L_GET_FID_WA + 2) := rv_j(woff(L_SUCCESS - (L_GET_FID_WA + 2)));

        -----------------------------------------------------------------------
        -- GET_FEATURES: remote dispatch
        -----------------------------------------------------------------------
        rom(L_GET_REMOTE)     := rv_li(T0, to_integer(unsigned(FID_ERROR_RECOVERY)));
        rom(L_GET_REMOTE + 1) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A1, T0, RV_FUNCT7_ALT);
        rom(L_GET_REMOTE + 2) := rv_beqz(T1, woff(L_GET_FID_ER - (L_GET_REMOTE + 2)));

        rom(L_GET_REMOTE + 3) := rv_li(T0, to_integer(unsigned(FID_WRITE_ATOMICITY)));
        rom(L_GET_REMOTE + 4) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A1, T0, RV_FUNCT7_ALT);
        rom(L_GET_REMOTE + 5) := rv_beqz(T1, woff(L_GET_FID_WA - (L_GET_REMOTE + 5)));

        emit_error(rom, L_ERR_INVALID_FIELD_GET, SCT_GENERIC, SC_INVALID_FIELD);

        -----------------------------------------------------------------------
        -- IDENTIFY: Invalid CNS error
        -----------------------------------------------------------------------
        emit_error(rom, L_ERR_INVALID_CNS, SCT_GENERIC, SC_INVALID_FIELD);

        -----------------------------------------------------------------------
        -- SMART BUILD + DMA
        -- Build SMART page in DMEM workspace by writing dynamic counters,
        -- then DMA the 512B page from DMEM to host.
        -- Static fields (temp, spare, threshold) pre-populated at elab time.
        -----------------------------------------------------------------------
        -- Load SMART workspace base address: 0x1100 = 4096 + 256
        rom(L_SMART_BUILD)     := rv_lui(T2, 1);                        -- T2 = 0x1000 = 4096
        rom(L_SMART_BUILD + 1) := rv_i_type(RV_OP_OP_IMM, T2, RV_FUNCT3_ADD_SUB, T2,
                              DMEM_SMART_WS_BASE - 4096); -- T2 = 0x1100

        -- Write dynamic counter fields to DMEM
        rom(L_SMART_BUILD + 2) := nvme_csrs_ext(A3, XCSR_CNT_DU_READ);
        rom(L_SMART_BUILD + 3) := rv_sw(A3, T2, SMART_OFF_DATA_UNITS_READ);

        rom(L_SMART_BUILD + 4) := nvme_csrs_ext(A3, XCSR_CNT_DU_WRITE);
        rom(L_SMART_BUILD + 5) := rv_sw(A3, T2, SMART_OFF_DATA_UNITS_WRITTEN);

        rom(L_SMART_BUILD + 6) := nvme_csrs_ext(A3, XCSR_CNT_RD_CMDS);
        rom(L_SMART_BUILD + 7) := rv_sw(A3, T2, SMART_OFF_HOST_READ_CMDS);

        rom(L_SMART_BUILD + 8) := nvme_csrs_ext(A3, XCSR_CNT_WR_CMDS);
        rom(L_SMART_BUILD + 9) := rv_sw(A3, T2, SMART_OFF_HOST_WRITE_CMDS);

        rom(L_SMART_BUILD + 10) := nvme_csrs_ext(A3, XCSR_CNT_MEDIA_ERR);
        rom(L_SMART_BUILD + 11) := rv_sw(A3, T2, SMART_OFF_MEDIA_ERRORS);

        rom(L_SMART_BUILD + 12) := nvme_csrs_ext(A3, XCSR_CNT_ERRORS);
        rom(L_SMART_BUILD + 13) := rv_sw(A3, T2, SMART_OFF_NUM_ERR_LOG_ENTRIES);

        -- Now issue DMEM DMA from SMART workspace
        rom(L_SMART_BUILD + 14) := nvme_csrw_ext(XCSR_DMEM_BASE, T2);
        emit_dma_transfer(rom, L_SMART_BUILD + 15, 7, 31);  -- 32 beats = 512B
        rom(L_SMART_BUILD + 19) := rv_j(woff(L_LOG_SUCCESS - (L_SMART_BUILD + 19)));  -- -> shared log success

        -----------------------------------------------------------------------
        -- GET_LOG_PAGE: remote dispatch (additional LIDs)
        -- A1 still holds LID from earlier dispatch
        -----------------------------------------------------------------------
        rom(L_LOG_REMOTE)     := rv_li(T0, to_integer(unsigned(LOG_CMD_EFFECTS)));
        rom(L_LOG_REMOTE + 1) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A1, T0, RV_FUNCT7_ALT);
        rom(L_LOG_REMOTE + 2) := rv_beqz(T1, woff(L_LOG_CSE - (L_LOG_REMOTE + 2)));
        -- Invalid log page
        rom(L_LOG_REMOTE + 3) := rv_j(woff(L_ERR_INVALID_LOG - (L_LOG_REMOTE + 3)));

        -----------------------------------------------------------------------
        -- LOG_CSE: Commands Supported & Effects (4KB)
        -- DMEM base 0x1180 = 4480 (needs LUI+ADDI: LUI 1 = 4096, ADDI 384)
        -----------------------------------------------------------------------
        rom(L_LOG_CSE)     := rv_lui(T2, 1);                        -- T2 = 4096
        rom(L_LOG_CSE + 1) := rv_i_type(RV_OP_OP_IMM, T2, RV_FUNCT3_ADD_SUB, T2,
                              DMEM_CSE_LOG_BASE - 4096); -- T2 = 0x1180
        rom(L_LOG_CSE + 2) := nvme_csrw_ext(XCSR_DMEM_BASE, T2);
        emit_dma_transfer(rom, L_LOG_CSE + 3, 7, 255);  -- 256 beats = 4KB
        rom(L_LOG_CSE + 7) := rv_j(woff(L_LOG_SUCCESS - (L_LOG_CSE + 7)));  -- -> shared log success

        -----------------------------------------------------------------------
        -- IDENTIFY: remote dispatch (CNS 4+)
        -- A1 still holds CNS from earlier dispatch
        -----------------------------------------------------------------------
        -- CNS=5: I/O Command Set specific Identify NS -> same as CNS 0 for NVM cmd set
        rom(L_IDENT_REMOTE)     := rv_li(T0, to_integer(unsigned(CNS_IO_CMD_SET_NS)));
        rom(L_IDENT_REMOTE + 1) := rv_r_type(RV_OP_OP, T1, RV_FUNCT3_ADD_SUB, A1, T0, RV_FUNCT7_ALT);
        rom(L_IDENT_REMOTE + 2) := rv_beqz(T1, woff(L_IDENT_CNS0 - (L_IDENT_REMOTE + 2)));
        -- Invalid CNS (includes CNS=4 NVM Set List - not supported)
        rom(L_IDENT_REMOTE + 3) := rv_j(woff(L_ERR_INVALID_CNS - (L_IDENT_REMOTE + 3)));

        return rom;
    end function;

end package body npp_ucode_pkg;
