-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- nvme_pkg.vhd
-- Standard: VHDL-2008
-- NVMe 1.3 constants, types, and definitions
-- Reference: NVM Express Base Specification 1.3c

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.safe_numeric_pkg.all;

package nvme_pkg is

    ---------------------------------------------------------------------------
    -- NVMe Controller Configuration
    ---------------------------------------------------------------------------
    constant NVME_NUM_IO_QUEUES     : natural := 8;    -- 8 I/O queues
    constant NVME_TOTAL_QUEUES      : natural := 9;    -- 1 Admin + 8 I/O
    constant NVME_MAX_QUEUE_ENTRIES : natural := 2048; -- MQES = 2047 (0-based)
    constant NVME_QUEUE_ENTRY_SIZE  : natural := 64;   -- 64 bytes per SQE/CQE
    constant NVME_SQE_SIZE          : natural := 64;   -- Submission Queue Entry
    constant NVME_CQE_SIZE          : natural := 16;   -- Completion Queue Entry
    constant NVME_MAX_NAMESPACES    : natural := 1;    -- Single namespace
    constant NVME_DMA_TAGS          : natural := 32;   -- 32-tag DMA pool

    -- Memory page sizes
    constant NVME_MIN_PAGE_SIZE     : natural := 4096;   -- 4KB minimum
    constant NVME_MAX_PAGE_SIZE     : natural := 131072; -- 128KB maximum

    -- NAND configuration (8Gb SLC)
    constant NVME_NAND_PAGE_SIZE    : natural := 4096;   -- 4KB page
    constant NVME_NAND_BLOCK_SIZE   : natural := 262144; -- 256KB block (64 pages)
    constant NVME_NAND_TOTAL_SIZE   : natural := 1073741824; -- 1GB (8Gb)
    constant NVME_LBA_SIZE          : natural := 512;    -- 512 byte LBAs

    -- DMA transfer sizes (in 16-byte units)
    constant NVME_SQE_DMA_BEATS     : natural := 4;   -- 64 bytes / 16 = 4 beats
    constant NVME_CQE_DMA_BEATS     : natural := 1;   -- 16 bytes / 16 = 1 beat

    -- Initial feature values
    constant NVME_INIT_NUM_QUEUES   : std_logic_vector(31 downto 0) := x"00070007"; -- 8 I/O (0-based: 7)

    -- Identify Controller ROM field values
    constant IDENT_CTRL_RAB         : std_logic_vector(7 downto 0) := x"06";
    constant IDENT_CTRL_MDTS        : std_logic_vector(7 downto 0) := x"05";
    constant IDENT_CTRL_CNTLID      : std_logic_vector(15 downto 0) := x"0001";
    constant IDENT_CTRL_OACS        : std_logic_vector(15 downto 0) := x"0006";
    constant IDENT_CTRL_ACL         : std_logic_vector(7 downto 0) := x"03";
    constant IDENT_CTRL_AERL        : std_logic_vector(7 downto 0) := x"03";
    constant IDENT_CTRL_FRMW        : std_logic_vector(7 downto 0) := x"02";
    constant IDENT_CTRL_ONCS        : std_logic_vector(15 downto 0) := x"0004";
    constant IDENT_CTRL_SQES        : std_logic_vector(7 downto 0) := x"66";  -- min=6, max=6
    constant IDENT_CTRL_CQES        : std_logic_vector(7 downto 0) := x"44";  -- min=4, max=4
    constant IDENT_CTRL_NN          : std_logic_vector(31 downto 0) := x"00000001";
    constant IDENT_CTRL_PSD0_MP     : std_logic_vector(15 downto 0) := x"09C4";  -- 2500 mW

    -- SMART log fixed values
    constant SMART_TEMPERATURE      : std_logic_vector(15 downto 0) := x"0131";  -- 305K (~32C)
    constant SMART_AVAIL_SPARE      : std_logic_vector(7 downto 0) := x"64";     -- 100%
    constant SMART_SPARE_THRESH     : std_logic_vector(7 downto 0) := x"0A";     -- 10%

    -- SMART log byte offsets (NVMe 1.3c Figure 94)
    constant SMART_OFF_DATA_UNITS_READ    : natural := 32;   -- bytes 32-47
    constant SMART_OFF_DATA_UNITS_WRITTEN : natural := 48;   -- bytes 48-63
    constant SMART_OFF_HOST_READ_CMDS     : natural := 64;   -- bytes 64-79
    constant SMART_OFF_HOST_WRITE_CMDS    : natural := 80;   -- bytes 80-95
    constant SMART_OFF_MEDIA_ERRORS       : natural := 160;  -- bytes 160-175
    constant SMART_OFF_NUM_ERR_LOG_ENTRIES : natural := 176;  -- bytes 176-191

    ---------------------------------------------------------------------------
    -- NVMe Version (1.3c)
    ---------------------------------------------------------------------------
    constant NVME_VERSION           : std_logic_vector(31 downto 0) := x"00010300";

    ---------------------------------------------------------------------------
    -- Controller Capabilities (CAP)
    ---------------------------------------------------------------------------
    -- CAP[15:0]   MQES = 2047 (Max Queue Entries Supported, 0-based)
    -- CAP[16]     CQR = 1 (Contiguous Queues Required)
    -- CAP[19:17]  AMS = 0 (Arbitration Mechanism Supported: Round Robin only)
    -- CAP[23:20]  Reserved
    -- CAP[31:24]  TO = 40 (Timeout: 40 * 500ms = 20 seconds)
    -- CAP[36:32]  DSTRD = 0 (Doorbell Stride: 4 bytes)
    -- CAP[37]     NSSRS = 0 (NVM Subsystem Reset Not Supported)
    -- CAP[44:38]  CSS = 1 (Command Sets Supported: NVM command set)
    -- CAP[45]     BPS = 0 (Boot Partition Support: No)
    -- CAP[47:46]  Reserved
    -- CAP[51:48]  MPSMIN = 0 (Memory Page Size Minimum: 2^(12+0) = 4KB)
    -- CAP[55:52]  MPSMAX = 5 (Memory Page Size Maximum: 2^(12+5) = 128KB)
    -- CAP[63:56]  Reserved

    constant NVME_CAP_LO : std_logic_vector(31 downto 0) :=
        x"28" &           -- TO = 40
        "0000" &          -- Reserved
        "000" &           -- AMS = 0 (Round Robin)
        '1' &             -- CQR = 1
        "0000011111111111"; -- MQES = 2047

    constant NVME_CAP_HI : std_logic_vector(31 downto 0) :=
        x"00" &           -- Reserved
        "0101" &          -- MPSMAX = 5 (128KB)
        "0000" &          -- MPSMIN = 0 (4KB)
        "00" &            -- Reserved
        '0' &             -- BPS = 0
        "0000001" &       -- CSS = 1 (NVM command set)
        '0' &             -- NSSRS = 0
        "00000";          -- DSTRD = 0 (4 bytes)

    ---------------------------------------------------------------------------
    -- CC.SHN values (Shutdown Notification)
    ---------------------------------------------------------------------------
    constant SHN_NONE       : std_logic_vector(1 downto 0) := "00";
    constant SHN_NORMAL     : std_logic_vector(1 downto 0) := "01";
    constant SHN_ABRUPT     : std_logic_vector(1 downto 0) := "10";

    ---------------------------------------------------------------------------
    -- CSTS.SHST values (Shutdown Status)
    ---------------------------------------------------------------------------
    constant SHST_NORMAL    : std_logic_vector(1 downto 0) := "00";
    constant SHST_OCCURRING : std_logic_vector(1 downto 0) := "01";
    constant SHST_COMPLETE  : std_logic_vector(1 downto 0) := "10";

    ---------------------------------------------------------------------------
    -- Admin Command Opcodes
    ---------------------------------------------------------------------------
    constant ADMIN_DELETE_SQ     : std_logic_vector(7 downto 0) := x"00";
    constant ADMIN_CREATE_SQ     : std_logic_vector(7 downto 0) := x"01";
    constant ADMIN_GET_LOG_PAGE  : std_logic_vector(7 downto 0) := x"02";
    constant ADMIN_DELETE_CQ     : std_logic_vector(7 downto 0) := x"04";
    constant ADMIN_CREATE_CQ     : std_logic_vector(7 downto 0) := x"05";
    constant ADMIN_IDENTIFY      : std_logic_vector(7 downto 0) := x"06";
    constant ADMIN_ABORT         : std_logic_vector(7 downto 0) := x"08";
    constant ADMIN_SET_FEATURES  : std_logic_vector(7 downto 0) := x"09";
    constant ADMIN_GET_FEATURES  : std_logic_vector(7 downto 0) := x"0A";
    constant ADMIN_ASYNC_EVENT   : std_logic_vector(7 downto 0) := x"0C";

    ---------------------------------------------------------------------------
    -- I/O Command Opcodes (NVM Command Set)
    ---------------------------------------------------------------------------
    constant IO_FLUSH            : std_logic_vector(7 downto 0) := x"00";
    constant IO_WRITE            : std_logic_vector(7 downto 0) := x"01";
    constant IO_READ             : std_logic_vector(7 downto 0) := x"02";
    constant IO_WRITE_ZEROES     : std_logic_vector(7 downto 0) := x"08";
    constant IO_DSM              : std_logic_vector(7 downto 0) := x"09";

    ---------------------------------------------------------------------------
    -- Identify CNS Values
    ---------------------------------------------------------------------------
    constant CNS_NAMESPACE       : std_logic_vector(7 downto 0) := x"00";
    constant CNS_CONTROLLER      : std_logic_vector(7 downto 0) := x"01";
    constant CNS_ACTIVE_NSID     : std_logic_vector(7 downto 0) := x"02";
    constant CNS_NS_ID_DESC      : std_logic_vector(7 downto 0) := x"03";
    constant CNS_IO_CMD_SET_NS   : std_logic_vector(7 downto 0) := x"05";

    ---------------------------------------------------------------------------
    -- Feature Identifiers
    ---------------------------------------------------------------------------
    constant FID_ARBITRATION     : std_logic_vector(7 downto 0) := x"01";
    constant FID_POWER_MGMT      : std_logic_vector(7 downto 0) := x"02";
    constant FID_LBA_RANGE       : std_logic_vector(7 downto 0) := x"03";
    constant FID_TEMP_THRESH     : std_logic_vector(7 downto 0) := x"04";
    constant FID_ERROR_RECOVERY  : std_logic_vector(7 downto 0) := x"05";
    constant FID_VOLATILE_WC     : std_logic_vector(7 downto 0) := x"06";
    constant FID_NUM_QUEUES      : std_logic_vector(7 downto 0) := x"07";
    constant FID_INT_COALESCING  : std_logic_vector(7 downto 0) := x"08";
    constant FID_INT_VECTOR_CFG  : std_logic_vector(7 downto 0) := x"09";
    constant FID_WRITE_ATOMICITY : std_logic_vector(7 downto 0) := x"0A";
    constant FID_ASYNC_EVENT_CFG : std_logic_vector(7 downto 0) := x"0B";

    ---------------------------------------------------------------------------
    -- Log Page Identifiers
    ---------------------------------------------------------------------------
    constant LOG_ERROR_INFO      : std_logic_vector(7 downto 0) := x"01";
    constant LOG_SMART_HEALTH    : std_logic_vector(7 downto 0) := x"02";
    constant LOG_FIRMWARE_SLOT   : std_logic_vector(7 downto 0) := x"03";
    constant LOG_CMD_EFFECTS     : std_logic_vector(7 downto 0) := x"05";

    ---------------------------------------------------------------------------
    -- Status Code Types
    ---------------------------------------------------------------------------
    constant SCT_GENERIC         : std_logic_vector(2 downto 0) := "000";
    constant SCT_CMD_SPECIFIC    : std_logic_vector(2 downto 0) := "001";
    constant SCT_MEDIA_ERROR     : std_logic_vector(2 downto 0) := "010";
    constant SCT_VENDOR          : std_logic_vector(2 downto 0) := "111";

    ---------------------------------------------------------------------------
    -- Generic Status Codes
    ---------------------------------------------------------------------------
    constant SC_SUCCESS          : std_logic_vector(7 downto 0) := x"00";
    constant SC_INVALID_OPCODE   : std_logic_vector(7 downto 0) := x"01";
    constant SC_INVALID_FIELD    : std_logic_vector(7 downto 0) := x"02";
    constant SC_CMD_ID_CONFLICT  : std_logic_vector(7 downto 0) := x"03";
    constant SC_DATA_XFER_ERROR  : std_logic_vector(7 downto 0) := x"04";
    constant SC_ABORTED_POWER    : std_logic_vector(7 downto 0) := x"05";
    constant SC_INTERNAL_ERROR   : std_logic_vector(7 downto 0) := x"06";
    constant SC_CMD_ABORT_REQ    : std_logic_vector(7 downto 0) := x"07";
    constant SC_CMD_ABORT_SQ_DEL : std_logic_vector(7 downto 0) := x"08";
    constant SC_INVALID_NS       : std_logic_vector(7 downto 0) := x"0B";
    constant SC_LBA_OUT_OF_RANGE : std_logic_vector(7 downto 0) := x"80";

    ---------------------------------------------------------------------------
    -- Command-Specific Status Codes
    ---------------------------------------------------------------------------
    constant SC_CQ_INVALID       : std_logic_vector(7 downto 0) := x"00";
    constant SC_QID_INVALID      : std_logic_vector(7 downto 0) := x"01";
    constant SC_QUEUE_SIZE       : std_logic_vector(7 downto 0) := x"02";
    constant SC_ABORT_LIMIT      : std_logic_vector(7 downto 0) := x"03";
    constant SC_ABORT_MISSING    : std_logic_vector(7 downto 0) := x"04";
    constant SC_ASYNC_LIMIT      : std_logic_vector(7 downto 0) := x"05";
    constant SC_INVALID_FIRMWARE : std_logic_vector(7 downto 0) := x"06";
    constant SC_INVALID_INT_VEC  : std_logic_vector(7 downto 0) := x"08";
    constant SC_INVALID_LOG_PAGE : std_logic_vector(7 downto 0) := x"09";
    constant SC_INVALID_FORMAT   : std_logic_vector(7 downto 0) := x"0A";
    constant SC_FW_NEEDS_RESET   : std_logic_vector(7 downto 0) := x"0B";
    constant SC_INVALID_QUEUE_DEL: std_logic_vector(7 downto 0) := x"0C";

    ---------------------------------------------------------------------------
    -- Submission Queue Entry (64 bytes)
    ---------------------------------------------------------------------------
    type nvme_sqe_t is record
        opc      : std_logic_vector(7 downto 0);   -- Opcode
        fuse     : std_logic_vector(1 downto 0);   -- Fused Operation
        psdt     : std_logic_vector(1 downto 0);   -- PRP/SGL Data Transfer
        cid      : std_logic_vector(15 downto 0);  -- Command ID
        nsid     : std_logic_vector(31 downto 0);  -- Namespace ID
        mptr     : std_logic_vector(63 downto 0);  -- Metadata Pointer
        prp1     : std_logic_vector(63 downto 0);  -- PRP Entry 1
        prp2     : std_logic_vector(63 downto 0);  -- PRP Entry 2
        cdw10    : std_logic_vector(31 downto 0);  -- Command DWord 10
        cdw11    : std_logic_vector(31 downto 0);  -- Command DWord 11
        cdw12    : std_logic_vector(31 downto 0);  -- Command DWord 12
        cdw13    : std_logic_vector(31 downto 0);  -- Command DWord 13
        cdw14    : std_logic_vector(31 downto 0);  -- Command DWord 14
        cdw15    : std_logic_vector(31 downto 0);  -- Command DWord 15
    end record nvme_sqe_t;

    ---------------------------------------------------------------------------
    -- Completion Queue Entry (16 bytes)
    ---------------------------------------------------------------------------
    type nvme_cqe_t is record
        dw0      : std_logic_vector(31 downto 0);  -- Command Specific
        dw1      : std_logic_vector(31 downto 0);  -- Reserved
        sqhd     : std_logic_vector(15 downto 0);  -- SQ Head Pointer
        sqid     : std_logic_vector(15 downto 0);  -- SQ Identifier
        cid      : std_logic_vector(15 downto 0);  -- Command Identifier
        phase    : std_logic;                       -- Phase Tag
        status   : std_logic_vector(14 downto 0);  -- Status Field
    end record nvme_cqe_t;

    -- CQE Status Field breakdown:
    -- status[0]     = DNR (Do Not Retry)
    -- status[1]     = M (More)
    -- status[10:2]  = Reserved
    -- status[11:3]  = SC (Status Code) -- Note: overlapping bit positions
    -- Actual layout: [14:12]=SCT, [11:4]=SC, [3:2]=Reserved, [1]=M, [0]=DNR

    ---------------------------------------------------------------------------
    -- Queue Context
    ---------------------------------------------------------------------------
    type queue_ctx_t is record
        valid    : std_logic;                       -- Queue is allocated
        base     : std_logic_vector(63 downto 0);  -- Base address
        size     : std_logic_vector(15 downto 0);  -- Queue size (entries)
        head     : std_logic_vector(15 downto 0);  -- Head pointer
        tail     : std_logic_vector(15 downto 0);  -- Tail pointer
        phase    : std_logic;                       -- Phase bit (CQ only)
        cqid     : std_logic_vector(15 downto 0);  -- Associated CQ ID (SQ only)
        iv       : std_logic_vector(15 downto 0);  -- Interrupt vector (CQ only)
        ien      : std_logic;                       -- Interrupt enable (CQ only)
    end record queue_ctx_t;

    type sq_ctx_array_t is array (0 to NVME_TOTAL_QUEUES-1) of queue_ctx_t;
    type cq_ctx_array_t is array (0 to NVME_TOTAL_QUEUES-1) of queue_ctx_t;

    ---------------------------------------------------------------------------
    -- DMA Request
    ---------------------------------------------------------------------------
    type dma_req_t is record
        valid    : std_logic;
        addr     : std_logic_vector(63 downto 0);
        len      : std_logic_vector(15 downto 0);  -- Length in bytes
        tag      : std_logic_vector(4 downto 0);   -- DMA tag (32 tags)
        is_write : std_logic;                       -- 1=write to host, 0=read
    end record dma_req_t;

    ---------------------------------------------------------------------------
    -- Utility Functions
    ---------------------------------------------------------------------------
    function build_cqe_status(sct : std_logic_vector(2 downto 0);
                              sc  : std_logic_vector(7 downto 0);
                              dnr : std_logic;
                              m   : std_logic) return std_logic_vector;

    function sqe_from_dwords(dw : std_logic_vector(511 downto 0)) return nvme_sqe_t;
    function cqe_to_dwords(cqe : nvme_cqe_t) return std_logic_vector;

    -- Safe to_integer: returns 0 for metavalues (avoids GHDL delta-0 warnings)
    function safe_to_int(v : unsigned) return natural;
    function safe_to_int(v : std_logic_vector) return natural;

    -- AER DW0 builder: encodes event type, info, and log page ID
    -- NVMe 1.3c Figure 42: Async Event Request Completion DW0
    -- Bits [2:0] = Async Event Type, [7:3] = Reserved
    -- Bits [15:8] = Async Event Info, [23:16] = Associated Log Page ID
    -- Bits [31:24] = Reserved
    function build_aer_dw0(events : std_logic_vector(7 downto 0)) return std_logic_vector;

end package nvme_pkg;

package body nvme_pkg is

    function build_cqe_status(sct : std_logic_vector(2 downto 0);
                              sc  : std_logic_vector(7 downto 0);
                              dnr : std_logic;
                              m   : std_logic) return std_logic_vector is
        variable result : std_logic_vector(14 downto 0);
    begin
        result := (others => '0');
        result(0) := dnr;
        result(1) := m;
        -- result[3:2] reserved
        result(11 downto 4) := sc;
        result(14 downto 12) := sct;
        return result;
    end function;

    function sqe_from_dwords(dw : std_logic_vector(511 downto 0)) return nvme_sqe_t is
        variable sqe : nvme_sqe_t;
    begin
        sqe.opc   := dw(7 downto 0);
        sqe.fuse  := dw(9 downto 8);
        sqe.psdt  := dw(15 downto 14);
        sqe.cid   := dw(31 downto 16);
        sqe.nsid  := dw(63 downto 32);
        -- DW2-3 reserved in common
        sqe.mptr  := dw(191 downto 128);
        sqe.prp1  := dw(255 downto 192);
        sqe.prp2  := dw(319 downto 256);
        sqe.cdw10 := dw(351 downto 320);
        sqe.cdw11 := dw(383 downto 352);
        sqe.cdw12 := dw(415 downto 384);
        sqe.cdw13 := dw(447 downto 416);
        sqe.cdw14 := dw(479 downto 448);
        sqe.cdw15 := dw(511 downto 480);
        return sqe;
    end function;

    function cqe_to_dwords(cqe : nvme_cqe_t) return std_logic_vector is
        variable result : std_logic_vector(127 downto 0);
    begin
        result(31 downto 0)   := cqe.dw0;
        result(63 downto 32)  := cqe.dw1;
        result(79 downto 64)  := cqe.sqhd;
        result(95 downto 80)  := cqe.sqid;
        result(111 downto 96) := cqe.cid;
        result(112)           := cqe.phase;
        result(127 downto 113) := cqe.status;
        return result;
    end function;

    function safe_to_int(v : unsigned) return natural is
    begin
        return safe_to_nat(v);
    end function;

    function safe_to_int(v : std_logic_vector) return natural is
    begin
        return safe_to_nat(v);
    end function;

    function build_aer_dw0(events : std_logic_vector(7 downto 0)) return std_logic_vector is
        variable result : std_logic_vector(31 downto 0) := (others => '0');
    begin
        -- Priority: temperature threshold (bit 0) > error event (bit 1)
        if events(0) = '1' then
            -- SMART/Health: Type=1, Info=0x01 (temp above threshold), LID=0x02
            result(2 downto 0) := "001";   -- Async Event Type = SMART/Health
            result(15 downto 8) := x"01";  -- Temperature above threshold
            result(23 downto 16) := x"02"; -- SMART/Health Log Page
        elsif events(1) = '1' then
            -- Error: Type=0, Info=0x00, LID=0x01
            result(2 downto 0) := "000";   -- Async Event Type = Error
            result(15 downto 8) := x"00";  -- Info
            result(23 downto 16) := x"01"; -- Error Information Log Page
        end if;
        return result;
    end function;

end package body nvme_pkg;
