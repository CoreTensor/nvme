-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- npp_core.vhd
-- Standard: VHDL-2008
-- NPP (NVMe Policy Processor): RV32I subset + NVMe-specific extensions
-- Pattern: upp_core.vhd (USB Policy Processor)
-- Reference: npp_isa_pkg.vhd for instruction encodings

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.nvme_pkg.all;
use work.npp_isa_pkg.all;
use work.rv32i_base_pkg.all;
use work.npp_ucode_pkg.all;
use work.npp_dmem_pkg.all;
use work.safe_numeric_pkg.all;

entity npp_core is
    generic (
        IMEM_SIZE_WORDS      : positive := 512;   -- Instruction memory (matches ucode size)
        DMEM_SIZE_WORDS      : positive := 16384; -- Data memory (64KB)
        G_LBA_DATA_SIZE_LOG2 : natural := 9;      -- LBADS: 9=512B, 12=4KB
        G_MEDIA_SECTORS      : positive := 2048    -- Total LBA count
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- Controller state
        ctrl_enabled    : in  std_logic;

        -- Microcode loading interface
        imem_wr_en      : in  std_logic;
        imem_wr_addr    : in  std_logic_vector(11 downto 0);
        imem_wr_data    : in  std_logic_vector(31 downto 0);

        -- Run control
        run             : in  std_logic;
        halted          : out std_logic;

        -- Admin command input (from nvme_cmd_exec)
        cmd_valid       : in  std_logic;
        cmd_sqe         : in  nvme_sqe_t;
        cmd_ready       : out std_logic;

        -- Completion output (to nvme_cmd_exec)
        cpl_valid       : out std_logic;
        cpl_status      : out std_logic_vector(14 downto 0);
        cpl_dw0         : out std_logic_vector(31 downto 0);

        -- Deferred completion output (AER: no CQE posted)
        cmd_deferred    : out std_logic;

        -- Queue manager interface
        qmgr_create_sq  : out std_logic;
        qmgr_create_cq  : out std_logic;
        qmgr_delete_sq  : out std_logic;
        qmgr_delete_cq  : out std_logic;
        qmgr_qid        : out std_logic_vector(3 downto 0);
        qmgr_size       : out std_logic_vector(15 downto 0);
        qmgr_base       : out std_logic_vector(63 downto 0);
        qmgr_cqid       : out std_logic_vector(3 downto 0);
        qmgr_iv         : out std_logic_vector(3 downto 0);
        qmgr_ready      : in  std_logic;
        qmgr_error      : in  std_logic;

        -- Identify DMA trigger interface
        ident_dma_valid     : out std_logic;
        ident_dma_addr      : out std_logic_vector(63 downto 0);
        ident_dma_ready     : in  std_logic;
        ident_dma_max_idx   : out std_logic_vector(7 downto 0);
        ident_dma_done      : in  std_logic;
        ident_dma_error     : in  std_logic;  -- '1' if AXI error during DMA

        -- 128-bit DMEM read port (for DMA engine)
        dmem_ext_rd_addr : in  std_logic_vector(13 downto 0);
        dmem_ext_rd_data : out std_logic_vector(127 downto 0);

        -- DMEM DMA base word address output (from CSR 0x26)
        dmem_dma_base    : out std_logic_vector(13 downto 0);

        -- Counter inputs (from nvme_top)
        cnt_read_cmds         : in  std_logic_vector(31 downto 0);
        cnt_write_cmds        : in  std_logic_vector(31 downto 0);
        cnt_data_units_read   : in  std_logic_vector(31 downto 0);
        cnt_data_units_written: in  std_logic_vector(31 downto 0);
        cnt_errors            : in  std_logic_vector(31 downto 0);
        cnt_media_errors      : in  std_logic_vector(31 downto 0);

        -- Error capture ports (from nvme_top)
        err_capture_valid  : in  std_logic;
        err_capture_count  : in  std_logic_vector(63 downto 0);
        err_capture_sqid   : in  std_logic_vector(15 downto 0);
        err_capture_cid    : in  std_logic_vector(15 downto 0);
        err_capture_status : in  std_logic_vector(15 downto 0);
        err_capture_lba    : in  std_logic_vector(63 downto 0);
        err_capture_nsid   : in  std_logic_vector(31 downto 0);

        -- AER event flags (level-sensitive, from nvme_top)
        aer_events       : in  std_logic_vector(7 downto 0);
        -- Temperature threshold export (for comparison in nvme_top)
        feat_temp_thresh : out std_logic_vector(15 downto 0);
        -- AER completion output (bypasses normal admin flow)
        aer_cpl_valid    : out std_logic;
        aer_cpl_cid      : out std_logic_vector(15 downto 0);
        aer_cpl_dw0      : out std_logic_vector(31 downto 0)
    );
end entity npp_core;

architecture rtl of npp_core is

    ---------------------------------------------------------------------------
    -- Pipeline states
    ---------------------------------------------------------------------------
    type state_t is (
        S_IDLE,         -- Waiting for command
        S_FETCH,        -- Fetch: sync IMEM read started
        S_FETCH_WAIT,   -- Fetch: sync IMEM read data valid
        S_DECODE,       -- Decode instruction
        S_EXECUTE,      -- Execute ALU/branch/custom ops
        S_MEMORY,       -- Memory access: latch address for sync read
        S_MEM_ACCESS,   -- Memory access: sync read data valid
        S_WRITEBACK,    -- Write result to GPRs
        S_WAIT_QMGR,   -- Wait for queue manager response
        S_WAIT_IDENT,   -- Wait for identify DMA completion
        S_ERR_CAPTURE,  -- Write error entry to DMEM
        S_HALT          -- Core halted (ECPL or HALT instruction)
    );

    signal state : state_t := S_IDLE;

    ---------------------------------------------------------------------------
    -- Register file
    ---------------------------------------------------------------------------
    type gpr_array_t is array (0 to 31) of std_logic_vector(31 downto 0);
    signal gprs : gpr_array_t := (others => (others => '0'));

    ---------------------------------------------------------------------------
    -- Instruction and data memory
    ---------------------------------------------------------------------------
    type imem_t is array (0 to IMEM_SIZE_WORDS-1) of std_logic_vector(31 downto 0);

    function init_imem return imem_t is
        constant ucode : npp_ucode_t := init_npp_ucode;
        variable mem : imem_t := (others => rv_nop);
    begin
        for i in ucode'range loop
            mem(i) := ucode(i);
        end loop;
        return mem;
    end function;

    signal imem : imem_t := init_imem;

    -- DMEM split into 4 banks for dual-port BRAM inference.
    -- Bank N holds words N, N+4, N+8, ... (stride-4 interleaving).
    -- External 128-bit read: all 4 banks at same row.
    -- Internal 32-bit access: select bank by addr[1:0], row by addr[13:2].
    constant DMEM_BANK_DEPTH : positive := DMEM_SIZE_WORDS / 4;
    type dmem_bank_t is array (0 to DMEM_BANK_DEPTH-1) of std_logic_vector(31 downto 0);

    function init_dmem_bank(bank_idx : natural) return dmem_bank_t is
        constant full : dmem_t := init_npp_dmem(
            lba_data_size_log2 => G_LBA_DATA_SIZE_LOG2,
            media_sectors      => G_MEDIA_SECTORS);
        variable b : dmem_bank_t;
    begin
        for i in 0 to DMEM_BANK_DEPTH-1 loop
            b(i) := full(4*i + bank_idx);
        end loop;
        return b;
    end function;

    -- Dual copies per bank: _a for ext read + write, _b for int read + write
    -- Each copy is a true dual-port RAM (1 read + 1 write) → infers DP16KD
    signal dmem_bank0_a : dmem_bank_t := init_dmem_bank(0);
    signal dmem_bank0_b : dmem_bank_t := init_dmem_bank(0);
    signal dmem_bank1_a : dmem_bank_t := init_dmem_bank(1);
    signal dmem_bank1_b : dmem_bank_t := init_dmem_bank(1);
    signal dmem_bank2_a : dmem_bank_t := init_dmem_bank(2);
    signal dmem_bank2_b : dmem_bank_t := init_dmem_bank(2);
    signal dmem_bank3_a : dmem_bank_t := init_dmem_bank(3);
    signal dmem_bank3_b : dmem_bank_t := init_dmem_bank(3);

    -- DMEM external (DMA) read outputs per bank
    signal dmem_ext_rd_0, dmem_ext_rd_1 : std_logic_vector(31 downto 0);
    signal dmem_ext_rd_2, dmem_ext_rd_3 : std_logic_vector(31 downto 0);

    -- DMEM internal read outputs per bank
    signal dmem_int_rd_0, dmem_int_rd_1 : std_logic_vector(31 downto 0);
    signal dmem_int_rd_2, dmem_int_rd_3 : std_logic_vector(31 downto 0);

    -- DMEM write interface (driven by FSM, consumed by bank processes)
    signal dmem_wr_en   : std_logic := '0';
    signal dmem_wr_row  : natural range 0 to DMEM_BANK_DEPTH-1 := 0;
    signal dmem_wr_bank : unsigned(1 downto 0) := "00";
    signal dmem_wr_data : std_logic_vector(31 downto 0) := (others => '0');

    -- DMEM address computation
    signal dmem_ext_row : natural range 0 to DMEM_BANK_DEPTH-1 := 0;
    signal dmem_int_row : natural range 0 to DMEM_BANK_DEPTH-1 := 0;

    ---------------------------------------------------------------------------
    -- Program counter
    ---------------------------------------------------------------------------
    signal pc       : unsigned(31 downto 0) := (others => '0');
    signal pc_next  : unsigned(31 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- Current instruction
    ---------------------------------------------------------------------------
    signal instr       : std_logic_vector(31 downto 0) := (others => '0');
    signal imem_rd_data : std_logic_vector(31 downto 0) := (others => '0');

    -- Decoded fields (active after S_DECODE)
    signal opcode   : std_logic_vector(6 downto 0) := (others => '0');
    signal rd_addr  : unsigned(4 downto 0) := (others => '0');
    signal funct3   : std_logic_vector(2 downto 0) := (others => '0');
    signal rs1_addr : unsigned(4 downto 0) := (others => '0');
    signal rs2_addr : unsigned(4 downto 0) := (others => '0');
    signal funct7   : std_logic_vector(6 downto 0) := (others => '0');
    signal rs1_data : std_logic_vector(31 downto 0) := (others => '0');
    signal rs2_data : std_logic_vector(31 downto 0) := (others => '0');

    -- Immediates
    signal imm_i    : signed(31 downto 0) := (others => '0');
    signal imm_s    : signed(31 downto 0) := (others => '0');
    signal imm_b    : signed(31 downto 0) := (others => '0');
    signal imm_u    : signed(31 downto 0) := (others => '0');
    signal imm_j    : signed(31 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- Writeback
    ---------------------------------------------------------------------------
    signal wb_data  : std_logic_vector(31 downto 0) := (others => '0');
    signal wb_en    : std_logic := '0';

    ---------------------------------------------------------------------------
    -- Memory access
    ---------------------------------------------------------------------------
    signal mem_addr : unsigned(31 downto 0) := (others => '0');
    signal mem_we   : std_logic := '0';

    ---------------------------------------------------------------------------
    -- DMEM synchronous internal read (for FSM load/store)
    ---------------------------------------------------------------------------
    signal dmem_rd_word : std_logic_vector(31 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- CSR registers — individual signals (synthesis: no dynamic indexing)
    ---------------------------------------------------------------------------
    -- 0x00-0x0F: Command/completion fields
    signal csr_cmd_opcode_r        : std_logic_vector(31 downto 0) := (others => '0');
    signal csr_cmd_cid_r           : std_logic_vector(31 downto 0) := (others => '0');
    signal csr_cmd_nsid_r          : std_logic_vector(31 downto 0) := (others => '0');
    signal csr_cmd_cdw10_r         : std_logic_vector(31 downto 0) := (others => '0');
    signal csr_cmd_cdw11_r         : std_logic_vector(31 downto 0) := (others => '0');
    signal csr_cmd_cdw12_r         : std_logic_vector(31 downto 0) := (others => '0');
    signal csr_cmd_cdw13_r         : std_logic_vector(31 downto 0) := (others => '0');
    signal csr_cmd_prp1_lo_r       : std_logic_vector(31 downto 0) := (others => '0');
    signal csr_cmd_prp1_hi_r       : std_logic_vector(31 downto 0) := (others => '0');
    signal csr_cmd_prp2_lo_r       : std_logic_vector(31 downto 0) := (others => '0');
    signal csr_cmd_prp2_hi_r       : std_logic_vector(31 downto 0) := (others => '0');
    signal csr_cmd_sqid_r          : std_logic_vector(31 downto 0) := (others => '0');
    signal csr_cmd_cqid_npp_r      : std_logic_vector(31 downto 0) := (others => '0');
    signal csr_cpl_status_npp_r    : std_logic_vector(31 downto 0) := (others => '0');
    signal csr_cpl_dw0_npp_r       : std_logic_vector(31 downto 0) := (others => '0');
    signal csr_feat_err_recovery_r : std_logic_vector(31 downto 0) := (others => '0');
    -- 0x10-0x1F: Identify/features/AER
    signal csr_ident_addr_lo_r     : std_logic_vector(31 downto 0) := (others => '0');
    signal csr_ident_addr_hi_r     : std_logic_vector(31 downto 0) := (others => '0');
    signal csr_queue_count_r       : std_logic_vector(31 downto 0) := (others => '0');
    signal csr_feat_arbitration_r  : std_logic_vector(31 downto 0) := (others => '0');
    signal csr_feat_power_mgmt_r   : std_logic_vector(31 downto 0) := (others => '0');
    signal csr_feat_int_coalesce_r : std_logic_vector(31 downto 0) := (others => '0');
    signal csr_feat_int_vec_cfg_r  : std_logic_vector(31 downto 0) := (others => '0');
    signal csr_feat_async_evt_r    : std_logic_vector(31 downto 0) := (others => '0');
    signal csr_aer_depth_r         : std_logic_vector(31 downto 0) := (others => '0');
    signal csr_aer_cid_0_r         : std_logic_vector(31 downto 0) := (others => '0');
    signal csr_aer_cid_1_r         : std_logic_vector(31 downto 0) := (others => '0');
    signal csr_aer_cid_2_r         : std_logic_vector(31 downto 0) := (others => '0');
    signal csr_aer_cid_3_r         : std_logic_vector(31 downto 0) := (others => '0');
    signal csr_cmd_deferred_npp_r  : std_logic_vector(31 downto 0) := (others => '0');
    signal csr_feat_temp_thresh_r  : std_logic_vector(31 downto 0) := (others => '0');
    signal csr_feat_write_atomicity_r : std_logic_vector(31 downto 0) := (others => '0');
    -- 0x26: Extended CSR
    signal csr_dmem_dma_base_r     : std_logic_vector(31 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- SQE register (64 bytes = 16 x 32-bit words)
    ---------------------------------------------------------------------------
    type sqe_words_t is array (0 to 15) of std_logic_vector(31 downto 0);
    signal sqe_words : sqe_words_t := (others => (others => '0'));

    ---------------------------------------------------------------------------
    -- Feature storage
    ---------------------------------------------------------------------------
    signal num_queues_r : std_logic_vector(31 downto 0) := x"00070007";

    ---------------------------------------------------------------------------
    -- Queue manager output registers
    ---------------------------------------------------------------------------
    signal qmgr_create_sq_r : std_logic := '0';
    signal qmgr_create_cq_r : std_logic := '0';
    signal qmgr_delete_sq_r : std_logic := '0';
    signal qmgr_delete_cq_r : std_logic := '0';
    signal qmgr_qid_r       : std_logic_vector(3 downto 0) := (others => '0');
    signal qmgr_size_r      : std_logic_vector(15 downto 0) := (others => '0');
    signal qmgr_base_r      : std_logic_vector(63 downto 0) := (others => '0');
    signal qmgr_cqid_r      : std_logic_vector(3 downto 0) := (others => '0');
    signal qmgr_iv_r        : std_logic_vector(3 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- Identify DMA trigger registers
    ---------------------------------------------------------------------------
    signal ident_dma_valid_r    : std_logic := '0';
    signal ident_dma_addr_r     : std_logic_vector(63 downto 0) := (others => '0');
    signal ident_max_idx_r      : std_logic_vector(7 downto 0) := (others => '0');
    signal ident_triggered      : std_logic := '0';  -- handshake completed, waiting for done
    signal ident_wait_cnt       : unsigned(15 downto 0) := (others => '0');
    constant IDENT_DMA_TIMEOUT  : unsigned(15 downto 0) := x"FFFF"; -- ~260us at 250MHz

    ---------------------------------------------------------------------------
    -- Completion output registers
    ---------------------------------------------------------------------------
    signal cpl_valid_r  : std_logic := '0';
    signal cpl_status_r : std_logic_vector(14 downto 0) := (others => '0');
    signal cpl_dw0_r    : std_logic_vector(31 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- Deferred completion register (AER)
    ---------------------------------------------------------------------------
    signal cmd_deferred_r : std_logic := '0';

    ---------------------------------------------------------------------------
    -- AER completion output registers
    ---------------------------------------------------------------------------
    signal aer_cpl_valid_r : std_logic := '0';
    signal aer_cpl_cid_r   : std_logic_vector(15 downto 0) := (others => '0');
    signal aer_cpl_dw0_r   : std_logic_vector(31 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- Error capture state
    ---------------------------------------------------------------------------
    signal errlog_head     : unsigned(2 downto 0) := (others => '0');
    signal err_wr_cnt      : unsigned(3 downto 0) := (others => '0');
    signal err_lat_count   : std_logic_vector(63 downto 0) := (others => '0');
    signal err_lat_sqid    : std_logic_vector(15 downto 0) := (others => '0');
    signal err_lat_cid     : std_logic_vector(15 downto 0) := (others => '0');
    signal err_lat_status  : std_logic_vector(15 downto 0) := (others => '0');
    signal err_lat_lba     : std_logic_vector(63 downto 0) := (others => '0');
    signal err_lat_nsid    : std_logic_vector(31 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- Error capture deferral (prevents error capture from starving admin cmds)
    ---------------------------------------------------------------------------
    signal err_defer    : std_logic := '0';

    ---------------------------------------------------------------------------
    -- Halted flag
    ---------------------------------------------------------------------------
    signal halted_r     : std_logic := '1';

    ---------------------------------------------------------------------------
    -- ALU temporaries
    ---------------------------------------------------------------------------
    signal alu_eq       : std_logic := '0';
    signal alu_lt       : std_logic := '0';
    signal alu_ltu      : std_logic := '0';

begin

    ---------------------------------------------------------------------------
    -- Output assignments
    ---------------------------------------------------------------------------
    cpl_valid   <= cpl_valid_r;
    cpl_status  <= cpl_status_r;
    cpl_dw0     <= cpl_dw0_r;
    halted      <= halted_r;
    cmd_deferred <= cmd_deferred_r;

    qmgr_create_sq <= qmgr_create_sq_r;
    qmgr_create_cq <= qmgr_create_cq_r;
    qmgr_delete_sq <= qmgr_delete_sq_r;
    qmgr_delete_cq <= qmgr_delete_cq_r;
    qmgr_qid       <= qmgr_qid_r;
    qmgr_size       <= qmgr_size_r;
    qmgr_base       <= qmgr_base_r;
    qmgr_cqid       <= qmgr_cqid_r;
    qmgr_iv         <= qmgr_iv_r;

    ident_dma_valid      <= ident_dma_valid_r;
    ident_dma_addr       <= ident_dma_addr_r;
    ident_dma_max_idx    <= ident_max_idx_r;

    aer_cpl_valid    <= aer_cpl_valid_r;
    aer_cpl_cid      <= aer_cpl_cid_r;
    aer_cpl_dw0      <= aer_cpl_dw0_r;
    feat_temp_thresh <= csr_feat_temp_thresh_r(15 downto 0);

    -- DMEM DMA base driven from extended CSR 0x26
    dmem_dma_base <= csr_dmem_dma_base_r(13 downto 0);

    ---------------------------------------------------------------------------
    -- DMEM address computation
    ---------------------------------------------------------------------------
    -- External: dmem_ext_rd_addr is a 4-aligned word address → row = addr[13:2]
    dmem_ext_row <= safe_to_int(unsigned(dmem_ext_rd_addr(13 downto 2)));
    -- Internal: use write address during writes, else read address
    dmem_int_row <= dmem_wr_row when dmem_wr_en = '1'
                    else safe_to_int(unsigned(mem_addr(15 downto 4)));

    ---------------------------------------------------------------------------
    -- DMEM banks: dual copies per bank for true dual-port BRAM inference.
    -- Copy _a: Port A = ext read, Port B = write  → 1 DP16KD chain
    -- Copy _b: Port A = int read, Port B = write  → 1 DP16KD chain
    -- Both copies receive identical writes.
    ---------------------------------------------------------------------------
    p_dmem_bank0_a : process(clk)
    begin
        if rising_edge(clk) then
            dmem_ext_rd_0 <= dmem_bank0_a(dmem_ext_row);
            if dmem_wr_en = '1' and dmem_wr_bank = "00" then
                dmem_bank0_a(dmem_wr_row) <= dmem_wr_data;
            end if;
        end if;
    end process;
    p_dmem_bank0_b : process(clk)
    begin
        if rising_edge(clk) then
            dmem_int_rd_0 <= dmem_bank0_b(dmem_int_row);
            if dmem_wr_en = '1' and dmem_wr_bank = "00" then
                dmem_bank0_b(dmem_wr_row) <= dmem_wr_data;
            end if;
        end if;
    end process;

    p_dmem_bank1_a : process(clk)
    begin
        if rising_edge(clk) then
            dmem_ext_rd_1 <= dmem_bank1_a(dmem_ext_row);
            if dmem_wr_en = '1' and dmem_wr_bank = "01" then
                dmem_bank1_a(dmem_wr_row) <= dmem_wr_data;
            end if;
        end if;
    end process;
    p_dmem_bank1_b : process(clk)
    begin
        if rising_edge(clk) then
            dmem_int_rd_1 <= dmem_bank1_b(dmem_int_row);
            if dmem_wr_en = '1' and dmem_wr_bank = "01" then
                dmem_bank1_b(dmem_wr_row) <= dmem_wr_data;
            end if;
        end if;
    end process;

    p_dmem_bank2_a : process(clk)
    begin
        if rising_edge(clk) then
            dmem_ext_rd_2 <= dmem_bank2_a(dmem_ext_row);
            if dmem_wr_en = '1' and dmem_wr_bank = "10" then
                dmem_bank2_a(dmem_wr_row) <= dmem_wr_data;
            end if;
        end if;
    end process;
    p_dmem_bank2_b : process(clk)
    begin
        if rising_edge(clk) then
            dmem_int_rd_2 <= dmem_bank2_b(dmem_int_row);
            if dmem_wr_en = '1' and dmem_wr_bank = "10" then
                dmem_bank2_b(dmem_wr_row) <= dmem_wr_data;
            end if;
        end if;
    end process;

    p_dmem_bank3_a : process(clk)
    begin
        if rising_edge(clk) then
            dmem_ext_rd_3 <= dmem_bank3_a(dmem_ext_row);
            if dmem_wr_en = '1' and dmem_wr_bank = "11" then
                dmem_bank3_a(dmem_wr_row) <= dmem_wr_data;
            end if;
        end if;
    end process;
    p_dmem_bank3_b : process(clk)
    begin
        if rising_edge(clk) then
            dmem_int_rd_3 <= dmem_bank3_b(dmem_int_row);
            if dmem_wr_en = '1' and dmem_wr_bank = "11" then
                dmem_bank3_b(dmem_wr_row) <= dmem_wr_data;
            end if;
        end if;
    end process;

    -- 128-bit external read output (all 4 banks concatenated)
    dmem_ext_rd_data <= dmem_ext_rd_3 & dmem_ext_rd_2 &
                        dmem_ext_rd_1 & dmem_ext_rd_0;

    -- 32-bit internal read mux (select bank by latched address)
    dmem_rd_word <= dmem_int_rd_0 when mem_addr(3 downto 2) = "00" else
                    dmem_int_rd_1 when mem_addr(3 downto 2) = "01" else
                    dmem_int_rd_2 when mem_addr(3 downto 2) = "10" else
                    dmem_int_rd_3;

    ---------------------------------------------------------------------------
    -- Combinational decode
    ---------------------------------------------------------------------------
    opcode   <= instr(RV_OPCODE_HI downto RV_OPCODE_LO);
    rd_addr  <= unsigned(instr(RV_RD_HI downto RV_RD_LO));
    funct3   <= instr(RV_FUNCT3_HI downto RV_FUNCT3_LO);
    rs1_addr <= unsigned(instr(RV_RS1_HI downto RV_RS1_LO));
    rs2_addr <= unsigned(instr(RV_RS2_HI downto RV_RS2_LO));
    funct7   <= instr(RV_FUNCT7_HI downto RV_FUNCT7_LO);

    -- Register read (combinational, x0 = 0)
    rs1_data <= (others => '0') when rs1_addr = 0 else gprs(safe_to_nat(rs1_addr));
    rs2_data <= (others => '0') when rs2_addr = 0 else gprs(safe_to_nat(rs2_addr));

    -- Immediate decode (combinational)
    imm_i <= rv_imm_i(instr);
    imm_s <= rv_imm_s(instr);
    imm_b <= rv_imm_b(instr);
    imm_u <= rv_imm_u(instr);
    imm_j <= rv_imm_j(instr);

    -- ALU comparisons (combinational)
    alu_eq  <= '1' when rs1_data = rs2_data else '0';
    alu_lt  <= '1' when signed(rs1_data) < signed(rs2_data) else '0';
    alu_ltu <= '1' when unsigned(rs1_data) < unsigned(rs2_data) else '0';

    ---------------------------------------------------------------------------
    -- Instruction memory write (microcode loading)
    ---------------------------------------------------------------------------
    p_imem_wr : process(clk)
    begin
        if rising_edge(clk) then
            if imem_wr_en = '1' then
                if safe_to_nat(unsigned(imem_wr_addr)) < IMEM_SIZE_WORDS then
                    imem(safe_to_nat(unsigned(imem_wr_addr))) <= imem_wr_data;
                end if;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Instruction memory sync read (unconditional for BRAM inference)
    ---------------------------------------------------------------------------
    p_imem_rd : process(clk)
    begin
        if rising_edge(clk) then
            imem_rd_data <= imem(safe_to_nat(pc(11 downto 2)));
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Main core FSM
    ---------------------------------------------------------------------------
    p_core : process(clk)
        variable alu_tmp    : signed(32 downto 0);
        variable take_branch: std_logic;
        variable mem_word   : std_logic_vector(31 downto 0);
        variable mem_word_addr : unsigned(13 downto 0);
        variable byte_offset  : unsigned(1 downto 0);
        variable csr_addr_v   : natural;
        variable sqe_word_v   : natural;
        variable err_base_v   : natural;
    begin
        if rising_edge(clk) then
            if rst = '1' or ctrl_enabled = '0' then
                state <= S_IDLE;
                pc <= (others => '0');
                instr <= (others => '0');
                wb_data <= (others => '0');
                wb_en <= '0';
                mem_addr <= (others => '0');
                mem_we <= '0';
                halted_r <= '1';
                cmd_ready <= '0';
                cpl_valid_r <= '0';
                cpl_status_r <= (others => '0');
                cpl_dw0_r <= (others => '0');
                cmd_deferred_r <= '0';
                qmgr_create_sq_r <= '0';
                qmgr_create_cq_r <= '0';
                qmgr_delete_sq_r <= '0';
                qmgr_delete_cq_r <= '0';
                ident_dma_valid_r <= '0';
                ident_dma_addr_r <= (others => '0');
                ident_max_idx_r <= (others => '0');
                ident_triggered <= '0';
                ident_wait_cnt <= (others => '0');
                num_queues_r <= x"00070007";
                aer_cpl_valid_r <= '0';
                aer_cpl_cid_r <= (others => '0');
                aer_cpl_dw0_r <= (others => '0');
                errlog_head <= (others => '0');
                err_wr_cnt <= (others => '0');
                err_defer <= '0';
                dmem_wr_en <= '0';
            else
                -- Defaults
                wb_en <= '0';
                mem_we <= '0';
                cmd_deferred_r <= '0';
                aer_cpl_valid_r <= '0';
                dmem_wr_en <= '0';

                case state is
                    -------------------------------------------------------
                    -- IDLE: check error capture, AER events, then admin command
                    -------------------------------------------------------
                    when S_IDLE =>
                        halted_r <= '1';
                        cmd_ready <= '1';
                        cpl_valid_r <= '0';
                        qmgr_create_sq_r <= '0';
                        qmgr_create_cq_r <= '0';
                        qmgr_delete_sq_r <= '0';
                        qmgr_delete_cq_r <= '0';
                        ident_dma_valid_r <= '0';

                        -- Error capture: high priority, but defer if we just
                        -- captured one and an admin command is waiting
                        if err_capture_valid = '1' and
                           (err_defer = '0' or cmd_valid = '0') then
                            -- Latch error fields
                            err_lat_count  <= err_capture_count;
                            err_lat_sqid   <= err_capture_sqid;
                            err_lat_cid    <= err_capture_cid;
                            err_lat_status <= err_capture_status;
                            err_lat_lba    <= err_capture_lba;
                            err_lat_nsid   <= err_capture_nsid;
                            err_wr_cnt <= (others => '0');
                            err_defer <= '0';
                            cmd_ready <= '0';
                            state <= S_ERR_CAPTURE;

                        -- Hardware AER completion: fire when events pending,
                        -- AER depth > 0, and no admin command waiting
                        elsif aer_events /= x"00" and
                           unsigned(csr_aer_depth_r) > 0 and
                           cmd_valid = '0' then
                            -- Pop CID from AER queue
                            aer_cpl_valid_r <= '1';
                            aer_cpl_cid_r <= csr_aer_cid_0_r(15 downto 0);
                            aer_cpl_dw0_r <= build_aer_dw0(aer_events);
                            -- Shift CID queue
                            csr_aer_cid_0_r <= csr_aer_cid_1_r;
                            csr_aer_cid_1_r <= csr_aer_cid_2_r;
                            csr_aer_cid_2_r <= csr_aer_cid_3_r;
                            csr_aer_cid_3_r <= (others => '0');
                            -- Decrement depth
                            csr_aer_depth_r <=
                                std_logic_vector(unsigned(csr_aer_depth_r) - 1);
                            err_defer <= '0';
                            -- Stay in S_IDLE (single-cycle pulse)

                        elsif cmd_valid = '1' then
                            cmd_ready <= '0';
                            halted_r <= '0';
                            err_defer <= '0';

                            -- Load SQE fields into CSRs
                            csr_cmd_opcode_r <= x"000000" & cmd_sqe.opc;
                            csr_cmd_cid_r    <= x"0000" & cmd_sqe.cid;
                            csr_cmd_nsid_r   <= cmd_sqe.nsid;
                            csr_cmd_cdw10_r  <= cmd_sqe.cdw10;
                            csr_cmd_cdw11_r  <= cmd_sqe.cdw11;
                            csr_cmd_cdw12_r  <= cmd_sqe.cdw12;
                            csr_cmd_cdw13_r  <= cmd_sqe.cdw13;
                            csr_cmd_prp1_lo_r <= cmd_sqe.prp1(31 downto 0);
                            csr_cmd_prp1_hi_r <= cmd_sqe.prp1(63 downto 32);
                            csr_cmd_prp2_lo_r <= cmd_sqe.prp2(31 downto 0);
                            csr_cmd_prp2_hi_r <= cmd_sqe.prp2(63 downto 32);
                            csr_cpl_status_npp_r <= (others => '0');
                            csr_cpl_dw0_npp_r    <= (others => '0');
                            csr_queue_count_r    <= num_queues_r;
                            csr_cmd_deferred_npp_r <= (others => '0');

                            -- Load SQE words for RSQE access
                            sqe_words(0)  <= cmd_sqe.cid & x"00" & cmd_sqe.opc;
                            sqe_words(1)  <= cmd_sqe.nsid;
                            sqe_words(2)  <= (others => '0');
                            sqe_words(3)  <= (others => '0');
                            sqe_words(4)  <= cmd_sqe.mptr(31 downto 0);
                            sqe_words(5)  <= cmd_sqe.mptr(63 downto 32);
                            sqe_words(6)  <= cmd_sqe.prp1(31 downto 0);
                            sqe_words(7)  <= cmd_sqe.prp1(63 downto 32);
                            sqe_words(8)  <= cmd_sqe.prp2(31 downto 0);
                            sqe_words(9)  <= cmd_sqe.prp2(63 downto 32);
                            sqe_words(10) <= cmd_sqe.cdw10;
                            sqe_words(11) <= cmd_sqe.cdw11;
                            sqe_words(12) <= cmd_sqe.cdw12;
                            sqe_words(13) <= cmd_sqe.cdw13;
                            sqe_words(14) <= cmd_sqe.cdw14;
                            sqe_words(15) <= cmd_sqe.cdw15;

                            -- Reset PC and start execution
                            pc <= (others => '0');
                            state <= S_FETCH;
                        end if;

                    -------------------------------------------------------
                    -- FETCH: wait for sync IMEM read (p_imem_rd)
                    -------------------------------------------------------
                    when S_FETCH =>
                        cmd_ready <= '0';
                        state <= S_FETCH_WAIT;

                    -------------------------------------------------------
                    -- FETCH_WAIT: sync IMEM data now valid
                    -------------------------------------------------------
                    when S_FETCH_WAIT =>
                        instr <= imem_rd_data;
                        state <= S_DECODE;

                    -------------------------------------------------------
                    -- DECODE: fields decoded combinationally, advance
                    -------------------------------------------------------
                    when S_DECODE =>
                        pc_next <= pc + 4;
                        state <= S_EXECUTE;

                    -------------------------------------------------------
                    -- EXECUTE: all instruction logic
                    -------------------------------------------------------
                    when S_EXECUTE =>
                        case opcode is

                            -- LUI
                            when RV_OP_LUI =>
                                wb_data <= std_logic_vector(imm_u);
                                wb_en <= '1';
                                state <= S_WRITEBACK;

                            -- AUIPC
                            when RV_OP_AUIPC =>
                                wb_data <= std_logic_vector(signed(pc) + imm_u);
                                wb_en <= '1';
                                state <= S_WRITEBACK;

                            -- JAL
                            when RV_OP_JAL =>
                                wb_data <= std_logic_vector(pc + 4);
                                pc_next <= unsigned(signed(pc) + imm_j);
                                wb_en <= '1';
                                state <= S_WRITEBACK;

                            -- JALR
                            when RV_OP_JALR =>
                                wb_data <= std_logic_vector(pc + 4);
                                pc_next <= unsigned((signed(rs1_data) + imm_i)) and not to_unsigned(1, 32);
                                wb_en <= '1';
                                state <= S_WRITEBACK;

                            -- BRANCH
                            when RV_OP_BRANCH =>
                                take_branch := '0';
                                case funct3 is
                                    when RV_FUNCT3_BEQ  => take_branch := alu_eq;
                                    when RV_FUNCT3_BNE  => take_branch := not alu_eq;
                                    when RV_FUNCT3_BLT  => take_branch := alu_lt;
                                    when RV_FUNCT3_BGE  => take_branch := not alu_lt;
                                    when RV_FUNCT3_BLTU => take_branch := alu_ltu;
                                    when RV_FUNCT3_BGEU => take_branch := not alu_ltu;
                                    when others => null;
                                end case;
                                if take_branch = '1' then
                                    pc_next <= unsigned(signed(pc) + imm_b);
                                end if;
                                state <= S_WRITEBACK;

                            -- LOAD
                            when RV_OP_LOAD =>
                                mem_addr <= unsigned(signed(rs1_data) + imm_i);
                                mem_we <= '0';
                                state <= S_MEMORY;

                            -- STORE
                            when RV_OP_STORE =>
                                mem_addr <= unsigned(signed(rs1_data) + imm_s);
                                mem_we <= '1';
                                state <= S_MEMORY;

                            -- OP-IMM
                            when RV_OP_OP_IMM =>
                                case funct3 is
                                    when RV_FUNCT3_ADD_SUB =>
                                        alu_tmp := resize(signed(rs1_data), 33) + resize(imm_i, 33);
                                        wb_data <= std_logic_vector(alu_tmp(31 downto 0));
                                    when RV_FUNCT3_SLT =>
                                        if signed(rs1_data) < imm_i then
                                            wb_data <= x"00000001";
                                        else
                                            wb_data <= x"00000000";
                                        end if;
                                    when RV_FUNCT3_SLTU =>
                                        if unsigned(rs1_data) < unsigned(std_logic_vector(imm_i)) then
                                            wb_data <= x"00000001";
                                        else
                                            wb_data <= x"00000000";
                                        end if;
                                    when RV_FUNCT3_XOR =>
                                        wb_data <= rs1_data xor std_logic_vector(imm_i);
                                    when RV_FUNCT3_OR =>
                                        wb_data <= rs1_data or std_logic_vector(imm_i);
                                    when RV_FUNCT3_AND =>
                                        wb_data <= rs1_data and std_logic_vector(imm_i);
                                    when RV_FUNCT3_SLL =>
                                        wb_data <= std_logic_vector(
                                            shift_left(unsigned(rs1_data),
                                                       safe_to_nat(instr(24 downto 20))));
                                    when RV_FUNCT3_SRL_SRA =>
                                        if funct7(5) = '1' then
                                            wb_data <= std_logic_vector(
                                                shift_right(signed(rs1_data),
                                                            safe_to_nat(instr(24 downto 20))));
                                        else
                                            wb_data <= std_logic_vector(
                                                shift_right(unsigned(rs1_data),
                                                            safe_to_nat(instr(24 downto 20))));
                                        end if;
                                    when others =>
                                        wb_data <= (others => '0');
                                end case;
                                wb_en <= '1';
                                state <= S_WRITEBACK;

                            -- OP
                            when RV_OP_OP =>
                                case funct3 is
                                    when RV_FUNCT3_ADD_SUB =>
                                        if funct7(5) = '1' then
                                            alu_tmp := resize(signed(rs1_data), 33) - resize(signed(rs2_data), 33);
                                        else
                                            alu_tmp := resize(signed(rs1_data), 33) + resize(signed(rs2_data), 33);
                                        end if;
                                        wb_data <= std_logic_vector(alu_tmp(31 downto 0));
                                    when RV_FUNCT3_SLL =>
                                        wb_data <= std_logic_vector(
                                            shift_left(unsigned(rs1_data),
                                                       safe_to_nat(rs2_data(4 downto 0))));
                                    when RV_FUNCT3_SLT =>
                                        if signed(rs1_data) < signed(rs2_data) then
                                            wb_data <= x"00000001";
                                        else
                                            wb_data <= x"00000000";
                                        end if;
                                    when RV_FUNCT3_SLTU =>
                                        if unsigned(rs1_data) < unsigned(rs2_data) then
                                            wb_data <= x"00000001";
                                        else
                                            wb_data <= x"00000000";
                                        end if;
                                    when RV_FUNCT3_XOR =>
                                        wb_data <= rs1_data xor rs2_data;
                                    when RV_FUNCT3_SRL_SRA =>
                                        if funct7(5) = '1' then
                                            wb_data <= std_logic_vector(
                                                shift_right(signed(rs1_data),
                                                            safe_to_nat(rs2_data(4 downto 0))));
                                        else
                                            wb_data <= std_logic_vector(
                                                shift_right(unsigned(rs1_data),
                                                            safe_to_nat(rs2_data(4 downto 0))));
                                        end if;
                                    when RV_FUNCT3_OR =>
                                        wb_data <= rs1_data or rs2_data;
                                    when RV_FUNCT3_AND =>
                                        wb_data <= rs1_data and rs2_data;
                                    when others =>
                                        wb_data <= (others => '0');
                                end case;
                                wb_en <= '1';
                                state <= S_WRITEBACK;

                            -- SYSTEM (EBREAK = halt)
                            when RV_OP_SYSTEM =>
                                state <= S_HALT;

                            -- FENCE (treated as NOP)
                            when RV_OP_MISC_MEM =>
                                state <= S_WRITEBACK;

                            -----------------------------------------------
                            -- CUSTOM-0: NVMe extensions
                            -----------------------------------------------
                            when RV_OP_CUSTOM_0 =>
                                case funct3 is

                                    -- FSQE: no-op
                                    when NVME_FUNCT3_FSQE =>
                                        state <= S_WRITEBACK;

                                    -- RSQE: rd <- sqe_words[rs2[3:0]]
                                    when NVME_FUNCT3_RSQE =>
                                        sqe_word_v := safe_to_nat(rs2_data(3 downto 0));
                                        wb_data <= sqe_words(sqe_word_v);
                                        wb_en <= '1';
                                        state <= S_WRITEBACK;

                                    -- ECPL: Emit completion
                                    -- CSR_STATUS holds compact format: SCT(10:8) | SC(7:0)
                                    -- Unpack to 15-bit CQE status: SCT(14:12) | SC(11:4) | 0000
                                    when NVME_FUNCT3_ECPL =>
                                        cpl_status_r(14 downto 12) <= csr_cpl_status_npp_r(10 downto 8);
                                        cpl_status_r(11 downto 4)  <= csr_cpl_status_npp_r(7 downto 0);
                                        cpl_status_r(3 downto 0)   <= "0000";
                                        cpl_dw0_r    <= csr_cpl_dw0_npp_r;
                                        cpl_valid_r  <= '1';
                                        state <= S_WRITEBACK;

                                    -- CSRS: rd <- CSR[addr]
                                    -- 6-bit address: funct7[0] & rs1[4:0]
                                    when NVME_FUNCT3_CSRS =>
                                        csr_addr_v := safe_to_nat(funct7(0) & std_logic_vector(rs1_addr));
                                        case csr_addr_v is
                                            when 16#00# => wb_data <= csr_cmd_opcode_r;
                                            when 16#01# => wb_data <= csr_cmd_cid_r;
                                            when 16#02# => wb_data <= csr_cmd_nsid_r;
                                            when 16#03# => wb_data <= csr_cmd_cdw10_r;
                                            when 16#04# => wb_data <= csr_cmd_cdw11_r;
                                            when 16#05# => wb_data <= csr_cmd_cdw12_r;
                                            when 16#06# => wb_data <= csr_cmd_cdw13_r;
                                            when 16#07# => wb_data <= csr_cmd_prp1_lo_r;
                                            when 16#08# => wb_data <= csr_cmd_prp1_hi_r;
                                            when 16#09# => wb_data <= csr_cmd_prp2_lo_r;
                                            when 16#0A# => wb_data <= csr_cmd_prp2_hi_r;
                                            when 16#0B# => wb_data <= csr_cmd_sqid_r;
                                            when 16#0C# => wb_data <= csr_cmd_cqid_npp_r;
                                            when 16#0D# => wb_data <= csr_cpl_status_npp_r;
                                            when 16#0E# => wb_data <= csr_cpl_dw0_npp_r;
                                            when 16#0F# => wb_data <= csr_feat_err_recovery_r;
                                            when 16#10# => wb_data <= csr_ident_addr_lo_r;
                                            when 16#11# => wb_data <= csr_ident_addr_hi_r;
                                            when 16#12# => wb_data <= csr_queue_count_r;
                                            when 16#13# => wb_data <= csr_feat_arbitration_r;
                                            when 16#14# => wb_data <= csr_feat_power_mgmt_r;
                                            when 16#15# => wb_data <= csr_feat_int_coalesce_r;
                                            when 16#16# => wb_data <= csr_feat_int_vec_cfg_r;
                                            when 16#17# => wb_data <= csr_feat_async_evt_r;
                                            when 16#18# => wb_data <= csr_aer_depth_r;
                                            when 16#19# => wb_data <= csr_aer_cid_0_r;
                                            when 16#1A# => wb_data <= csr_aer_cid_1_r;
                                            when 16#1B# => wb_data <= csr_aer_cid_2_r;
                                            when 16#1C# => wb_data <= csr_aer_cid_3_r;
                                            when 16#1D# => wb_data <= csr_cmd_deferred_npp_r;
                                            when 16#1E# => wb_data <= csr_feat_temp_thresh_r;
                                            when 16#1F# => wb_data <= csr_feat_write_atomicity_r;
                                            when 16#20# => wb_data <= cnt_read_cmds;
                                            when 16#21# => wb_data <= cnt_write_cmds;
                                            when 16#22# => wb_data <= cnt_data_units_read;
                                            when 16#23# => wb_data <= cnt_data_units_written;
                                            when 16#24# => wb_data <= cnt_errors;
                                            when 16#25# => wb_data <= cnt_media_errors;
                                            when 16#26# => wb_data <= csr_dmem_dma_base_r;
                                            when others  => wb_data <= (others => '0');
                                        end case;
                                        wb_en <= '1';
                                        state <= S_WRITEBACK;

                                    -- CSRW: CSR[addr] <- rs2
                                    -- 6-bit address: funct7[0] & rs1[4:0]
                                    when NVME_FUNCT3_CSRW =>
                                        csr_addr_v := safe_to_nat(funct7(0) & std_logic_vector(rs1_addr));
                                        case csr_addr_v is
                                            when 16#00# => csr_cmd_opcode_r <= rs2_data;
                                            when 16#01# => csr_cmd_cid_r <= rs2_data;
                                            when 16#02# => csr_cmd_nsid_r <= rs2_data;
                                            when 16#03# => csr_cmd_cdw10_r <= rs2_data;
                                            when 16#04# => csr_cmd_cdw11_r <= rs2_data;
                                            when 16#05# => csr_cmd_cdw12_r <= rs2_data;
                                            when 16#06# => csr_cmd_cdw13_r <= rs2_data;
                                            when 16#07# => csr_cmd_prp1_lo_r <= rs2_data;
                                            when 16#08# => csr_cmd_prp1_hi_r <= rs2_data;
                                            when 16#09# => csr_cmd_prp2_lo_r <= rs2_data;
                                            when 16#0A# => csr_cmd_prp2_hi_r <= rs2_data;
                                            when 16#0B# => csr_cmd_sqid_r <= rs2_data;
                                            when 16#0C# => csr_cmd_cqid_npp_r <= rs2_data;
                                            when 16#0D# => csr_cpl_status_npp_r <= rs2_data;
                                            when 16#0E# => csr_cpl_dw0_npp_r <= rs2_data;
                                            when 16#0F# => csr_feat_err_recovery_r <= rs2_data;
                                            when 16#10# => csr_ident_addr_lo_r <= rs2_data;
                                            when 16#11# => csr_ident_addr_hi_r <= rs2_data;
                                            when 16#12# =>
                                                csr_queue_count_r <= rs2_data;
                                                num_queues_r <= rs2_data;
                                            when 16#13# => csr_feat_arbitration_r <= rs2_data;
                                            when 16#14# => csr_feat_power_mgmt_r <= rs2_data;
                                            when 16#15# => csr_feat_int_coalesce_r <= rs2_data;
                                            when 16#16# => csr_feat_int_vec_cfg_r <= rs2_data;
                                            when 16#17# => csr_feat_async_evt_r <= rs2_data;
                                            when 16#18# => csr_aer_depth_r <= rs2_data;
                                            when 16#19# => csr_aer_cid_0_r <= rs2_data;
                                            when 16#1A# => csr_aer_cid_1_r <= rs2_data;
                                            when 16#1B# => csr_aer_cid_2_r <= rs2_data;
                                            when 16#1C# => csr_aer_cid_3_r <= rs2_data;
                                            when 16#1D# => csr_cmd_deferred_npp_r <= rs2_data;
                                            when 16#1E# => csr_feat_temp_thresh_r <= rs2_data;
                                            when 16#1F# => csr_feat_write_atomicity_r <= rs2_data;
                                            -- 0x20-0x25: read-only counters, ignore writes
                                            when 16#26# => csr_dmem_dma_base_r <= rs2_data;
                                            when others => null;
                                        end case;
                                        state <= S_WRITEBACK;

                                    -- DMA_S: Start DMA
                                    when NVME_FUNCT3_DMA_S =>
                                        case rs1_data(3 downto 0) is
                                            when x"1" =>
                                                qmgr_create_cq_r <= '1';
                                                qmgr_qid_r  <= csr_cmd_cdw10_r(3 downto 0);
                                                qmgr_size_r <= csr_cmd_cdw10_r(31 downto 16);
                                                qmgr_base_r <= csr_cmd_prp1_hi_r
                                                             & csr_cmd_prp1_lo_r;
                                                qmgr_iv_r   <= csr_cmd_cdw11_r(19 downto 16);
                                                state <= S_WAIT_QMGR;

                                            when x"2" =>
                                                qmgr_create_sq_r <= '1';
                                                qmgr_qid_r  <= csr_cmd_cdw10_r(3 downto 0);
                                                qmgr_size_r <= csr_cmd_cdw10_r(31 downto 16);
                                                qmgr_base_r <= csr_cmd_prp1_hi_r
                                                             & csr_cmd_prp1_lo_r;
                                                qmgr_cqid_r <= csr_cmd_cdw11_r(19 downto 16);
                                                state <= S_WAIT_QMGR;

                                            when x"3" =>
                                                qmgr_delete_cq_r <= '1';
                                                qmgr_qid_r <= csr_cmd_cdw10_r(3 downto 0);
                                                state <= S_WAIT_QMGR;

                                            when x"4" =>
                                                qmgr_delete_sq_r <= '1';
                                                qmgr_qid_r <= csr_cmd_cdw10_r(3 downto 0);
                                                state <= S_WAIT_QMGR;

                                            when x"7" =>
                                                -- DMEM_DMA: trigger DMA engine reading from DMEM
                                                ident_dma_valid_r <= '1';
                                                ident_dma_addr_r <= csr_cmd_prp1_hi_r
                                                                  & csr_cmd_prp1_lo_r;
                                                ident_max_idx_r <= rs2_data(7 downto 0);
                                                -- dmem_dma_base driven from CSR 0x26
                                                ident_triggered <= '0';
                                                state <= S_WAIT_IDENT;

                                            when others =>
                                                state <= S_WRITEBACK;
                                        end case;

                                    -- DMA_W: DMA Wait
                                    when NVME_FUNCT3_DMA_W =>
                                        if ident_dma_valid_r = '1' or ident_triggered = '1' then
                                            state <= S_WAIT_IDENT;
                                        else
                                            state <= S_WRITEBACK;
                                        end if;

                                    -- HALT: halt core
                                    when NVME_FUNCT3_HALT =>
                                        state <= S_HALT;

                                    when others =>
                                        state <= S_WRITEBACK;
                                end case;

                            -- Unknown opcode
                            when others =>
                                state <= S_WRITEBACK;

                        end case;

                    -------------------------------------------------------
                    -- MEMORY: latch address for sync read, wait 1 cycle
                    -------------------------------------------------------
                    when S_MEMORY =>
                        -- Address is on mem_addr; p_dmem_int_rd captures
                        -- dmem(mem_addr) this edge. Data valid next cycle.
                        state <= S_MEM_ACCESS;

                    -------------------------------------------------------
                    -- MEM_ACCESS: sync read data valid, perform load/store
                    -------------------------------------------------------
                    when S_MEM_ACCESS =>
                        mem_word_addr := mem_addr(15 downto 2);
                        byte_offset := mem_addr(1 downto 0);

                        if mem_we = '1' then
                            if safe_to_nat(mem_word_addr) < DMEM_SIZE_WORDS then
                                mem_word := dmem_rd_word;
                                case funct3 is
                                    when "000" =>
                                        case byte_offset is
                                            when "00" => mem_word(7 downto 0)   := rs2_data(7 downto 0);
                                            when "01" => mem_word(15 downto 8)  := rs2_data(7 downto 0);
                                            when "10" => mem_word(23 downto 16) := rs2_data(7 downto 0);
                                            when others => mem_word(31 downto 24) := rs2_data(7 downto 0);
                                        end case;
                                    when "001" =>
                                        case byte_offset(1) is
                                            when '0' => mem_word(15 downto 0)  := rs2_data(15 downto 0);
                                            when others => mem_word(31 downto 16) := rs2_data(15 downto 0);
                                        end case;
                                    when others =>
                                        mem_word := rs2_data;
                                end case;
                                dmem_wr_en   <= '1';
                                dmem_wr_row  <= safe_to_nat(mem_word_addr(13 downto 2));
                                dmem_wr_bank <= mem_word_addr(1 downto 0);
                                dmem_wr_data <= mem_word;
                            end if;
                        else
                            mem_word := dmem_rd_word;
                            case funct3 is
                                when "000" =>
                                    case byte_offset is
                                        when "00" => wb_data <= (31 downto 8 => mem_word(7)) & mem_word(7 downto 0);
                                        when "01" => wb_data <= (31 downto 8 => mem_word(15)) & mem_word(15 downto 8);
                                        when "10" => wb_data <= (31 downto 8 => mem_word(23)) & mem_word(23 downto 16);
                                        when others => wb_data <= (31 downto 8 => mem_word(31)) & mem_word(31 downto 24);
                                    end case;
                                when "001" =>
                                    case byte_offset(1) is
                                        when '0' => wb_data <= (31 downto 16 => mem_word(15)) & mem_word(15 downto 0);
                                        when others => wb_data <= (31 downto 16 => mem_word(31)) & mem_word(31 downto 16);
                                    end case;
                                when "010" =>
                                    wb_data <= mem_word;
                                when "100" =>
                                    case byte_offset is
                                        when "00" => wb_data <= x"000000" & mem_word(7 downto 0);
                                        when "01" => wb_data <= x"000000" & mem_word(15 downto 8);
                                        when "10" => wb_data <= x"000000" & mem_word(23 downto 16);
                                        when others => wb_data <= x"000000" & mem_word(31 downto 24);
                                    end case;
                                when "101" =>
                                    case byte_offset(1) is
                                        when '0' => wb_data <= x"0000" & mem_word(15 downto 0);
                                        when others => wb_data <= x"0000" & mem_word(31 downto 16);
                                    end case;
                                when others =>
                                    wb_data <= mem_word;
                            end case;
                            wb_en <= '1';
                        end if;
                        state <= S_WRITEBACK;

                    -------------------------------------------------------
                    -- WRITEBACK: update GPRs and PC
                    -------------------------------------------------------
                    when S_WRITEBACK =>
                        if wb_en = '1' and rd_addr /= 0 then
                            gprs(safe_to_nat(rd_addr)) <= wb_data;
                        end if;
                        pc <= pc_next;
                        state <= S_FETCH;

                    -------------------------------------------------------
                    -- WAIT_QMGR: wait for queue manager response
                    -------------------------------------------------------
                    when S_WAIT_QMGR =>
                        if qmgr_ready = '1' then
                            qmgr_create_sq_r <= '0';
                            qmgr_create_cq_r <= '0';
                            qmgr_delete_sq_r <= '0';
                            qmgr_delete_cq_r <= '0';
                            if qmgr_error = '1' then
                                -- Compact format: SCT(10:8) | SC(7:0) — matches ECPL decode
                                csr_cpl_status_npp_r <=
                                    x"00000" & "0" & SCT_CMD_SPECIFIC & SC_QID_INVALID;
                            else
                                csr_cpl_status_npp_r <=
                                    x"00000" & "0" & SCT_GENERIC & SC_SUCCESS;
                            end if;
                            pc <= pc_next;
                            state <= S_FETCH;
                        end if;

                    -------------------------------------------------------
                    -- WAIT_IDENT: trigger DMA engine, wait for done
                    -------------------------------------------------------
                    when S_WAIT_IDENT =>
                        if ident_triggered = '0' then
                            -- Phase 1: Assert trigger, wait for ready handshake
                            ident_dma_valid_r <= '1';
                            ident_wait_cnt <= (others => '0');
                            if ident_dma_ready = '1' then
                                ident_dma_valid_r <= '0';
                                ident_triggered <= '1';
                            end if;
                        else
                            -- Phase 2: Wait for done pulse from DMA engine
                            ident_dma_valid_r <= '0';
                            if ident_dma_done = '1' then
                                ident_triggered <= '0';
                                ident_wait_cnt <= (others => '0');
                                -- Compact format: SCT(10:8) | SC(7:0) — matches ECPL decode
                                if ident_dma_error = '1' then
                                    csr_cpl_status_npp_r <=
                                        x"00000" & "0" & SCT_GENERIC & SC_INTERNAL_ERROR;
                                else
                                    csr_cpl_status_npp_r <=
                                        x"00000" & "0" & SCT_GENERIC & SC_SUCCESS;
                                end if;
                                pc <= pc_next;
                                state <= S_FETCH;
                            elsif ident_wait_cnt = IDENT_DMA_TIMEOUT then
                                -- Timeout: DMA engine failed to complete
                                ident_triggered <= '0';
                                ident_wait_cnt <= (others => '0');
                                -- Compact format: SCT(10:8) | SC(7:0) — matches ECPL decode
                                csr_cpl_status_npp_r <=
                                    x"00000" & "0" & SCT_GENERIC & SC_INTERNAL_ERROR;
                                pc <= pc_next;
                                state <= S_FETCH;
                            else
                                ident_wait_cnt <= ident_wait_cnt + 1;
                            end if;
                        end if;

                    -------------------------------------------------------
                    -- S_ERR_CAPTURE: Write error entry to DMEM (8 words)
                    -- Each entry = 16 words (64 bytes), 8 entries = 128 words
                    -------------------------------------------------------
                    when S_ERR_CAPTURE =>
                        err_base_v := DMEM_ERRLOG_BASE + safe_to_nat(errlog_head) * DMEM_ERRLOG_ENTRY_WORDS;
                        dmem_wr_en <= '1';
                        dmem_wr_row <= (err_base_v + safe_to_nat(err_wr_cnt)) / 4;
                        dmem_wr_bank <= to_unsigned((err_base_v + safe_to_nat(err_wr_cnt)) mod 4, 2);
                        case safe_to_nat(err_wr_cnt) is
                            when 0 => dmem_wr_data <= err_lat_count(31 downto 0);
                            when 1 => dmem_wr_data <= err_lat_count(63 downto 32);
                            when 2 => dmem_wr_data <= err_lat_cid & err_lat_sqid;
                            when 3 => dmem_wr_data <= x"0000" & err_lat_status;
                            when 4 => dmem_wr_data <= err_lat_lba(31 downto 0);
                            when 5 => dmem_wr_data <= err_lat_lba(63 downto 32);
                            when 6 => dmem_wr_data <= err_lat_nsid;
                            when 7 =>
                                -- Last word write (word 7 stays zero from init)
                                dmem_wr_en <= '0';
                                err_defer <= '1';
                                errlog_head <= errlog_head + 1;
                                state <= S_IDLE;
                            when others =>
                                dmem_wr_en <= '0';
                                state <= S_IDLE;
                        end case;
                        err_wr_cnt <= err_wr_cnt + 1;

                    -------------------------------------------------------
                    -- HALT: core stopped, return to IDLE
                    -------------------------------------------------------
                    when S_HALT =>
                        halted_r <= '1';
                        if csr_cmd_deferred_npp_r(0) = '1' then
                            cmd_deferred_r <= '1';
                            csr_cmd_deferred_npp_r <= (others => '0');
                        end if;
                        state <= S_IDLE;

                    when others =>
                        state <= S_IDLE;

                end case;
            end if;
        end if;
    end process;

end architecture rtl;
