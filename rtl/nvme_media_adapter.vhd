-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- nvme_media_adapter.vhd
-- Standard: VHDL-2008
-- Bridges NVMe command interface to generic flash_ctrl block device interface
-- Translates NVMe opcodes and status codes

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.nvme_pkg.all;
use work.flash_pkg.all;

entity nvme_media_adapter is
    generic (
        -- Total sectors (LBAs) available on the media
        G_TOTAL_SECTORS     : positive := 524288;  -- Default: 256MB @ 512B sectors
        -- LBA data size log2 (9=512B, 12=4KB) — must match flash_ctrl sector size
        G_SECTOR_SIZE_LOG2  : natural := 9
    );
    port (
        clk                 : in  std_logic;
        rst                 : in  std_logic;

        -----------------------------------------------------------------------
        -- NVMe Command Interface (from nvme_cmd_exec)
        -----------------------------------------------------------------------
        nvme_cmd_valid      : in  std_logic;
        nvme_cmd_opcode     : in  std_logic_vector(7 downto 0);
        nvme_cmd_lba        : in  std_logic_vector(63 downto 0);
        nvme_cmd_count      : in  std_logic_vector(15 downto 0);  -- 0-based count
        nvme_cmd_prp1       : in  std_logic_vector(63 downto 0);
        nvme_cmd_prp2       : in  std_logic_vector(63 downto 0);
        nvme_cmd_ready      : out std_logic;

        -- NVMe Completion Interface
        nvme_cpl_valid      : out std_logic;
        nvme_cpl_status     : out std_logic_vector(14 downto 0);

        -----------------------------------------------------------------------
        -- Flash Controller Interface (to flash_ctrl)
        -----------------------------------------------------------------------
        blk_cmd_valid       : out std_logic;
        blk_cmd_opcode      : out std_logic_vector(1 downto 0);
        blk_cmd_lba         : out std_logic_vector(47 downto 0);
        blk_cmd_count       : out std_logic_vector(15 downto 0);
        blk_cmd_ready       : in  std_logic;

        blk_cpl_valid       : in  std_logic;
        blk_cpl_status      : in  std_logic_vector(7 downto 0);

        -----------------------------------------------------------------------
        -- Data Streaming (passthrough to/from DMA)
        -----------------------------------------------------------------------
        -- From DMA to flash (for writes)
        dma_rd_req          : out std_logic;
        dma_rd_addr         : out std_logic_vector(63 downto 0);
        dma_rd_len          : out std_logic_vector(8 downto 0);
        dma_rd_ready        : in  std_logic;
        dma_rd_data         : in  std_logic_vector(127 downto 0);
        dma_rd_valid        : in  std_logic;
        dma_rd_last         : in  std_logic;
        dma_rd_data_ready   : out std_logic;

        -- From flash to DMA (for reads)
        dma_wr_req          : out std_logic;
        dma_wr_addr         : out std_logic_vector(63 downto 0);
        dma_wr_len          : out std_logic_vector(8 downto 0);
        dma_wr_ready        : in  std_logic;
        dma_wr_data         : out std_logic_vector(127 downto 0);
        dma_wr_valid        : out std_logic;
        dma_wr_last         : out std_logic;
        dma_wr_data_ready   : in  std_logic;

        -- PRP walker interface
        walk_start          : out std_logic;
        walk_prp1           : out std_logic_vector(63 downto 0);
        walk_prp2           : out std_logic_vector(63 downto 0);
        walk_length         : out std_logic_vector(31 downto 0);
        walk_ready          : in  std_logic;

        seg_valid           : in  std_logic;
        seg_addr            : in  std_logic_vector(63 downto 0);
        seg_len             : in  std_logic_vector(15 downto 0);
        seg_last            : in  std_logic;
        seg_ready           : out std_logic;

        -- Memory page size (from CC.MPS)
        mps                 : in  std_logic_vector(3 downto 0);

        -- To flash_ctrl
        blk_wr_data         : out std_logic_vector(127 downto 0);
        blk_wr_valid        : out std_logic;
        blk_wr_ready        : in  std_logic;

        blk_rd_data         : in  std_logic_vector(127 downto 0);
        blk_rd_valid        : in  std_logic;
        blk_rd_ready        : out std_logic
    );
end entity nvme_media_adapter;

architecture rtl of nvme_media_adapter is

    -- State machine
    type state_t is (
        ST_IDLE,
        ST_SEND_CMD,
        ST_READ_SETUP,
        ST_READ_DATA,
        ST_WRITE_SETUP,
        ST_WRITE_DATA,
        ST_WAIT_CPL,
        ST_COMPLETE,
        ST_PRP_START,       -- Trigger PRP walker
        ST_PRP_SEG_WAIT,    -- Wait for next PRP segment
        ST_SEG_READ_SETUP,  -- Issue DMA write for read segment
        ST_SEG_READ_DATA,   -- Stream flash data to host for current segment
        ST_SEG_WRITE_SETUP, -- Issue DMA read for write segment
        ST_SEG_WRITE_DATA   -- Stream host data to flash for current segment
    );
    signal state            : state_t := ST_IDLE;

    -- Latched NVMe command
    signal lat_opcode       : std_logic_vector(7 downto 0);
    signal lat_lba          : std_logic_vector(63 downto 0);
    signal lat_count        : std_logic_vector(15 downto 0);
    signal lat_prp1         : std_logic_vector(63 downto 0);
    signal lat_prp2         : std_logic_vector(63 downto 0);

    -- Transfer state (widened to handle large transfers > 2MB)
    signal xfer_bytes       : unsigned(31 downto 0);  -- Total bytes to transfer (up to 4GB)
    signal words_left       : unsigned(19 downto 0);  -- Words remaining (widened)

    -- Segment transfer state
    signal seg_words_left   : unsigned(15 downto 0);  -- Words remaining in current segment
    signal seg_is_last      : std_logic;               -- Current segment is the last one
    signal lat_seg_addr     : std_logic_vector(63 downto 0);  -- Latched segment address

    -- Page size for single-page check
    signal page_size        : unsigned(19 downto 0) := (others => '0');

    -- Completion status
    signal cpl_status_r     : std_logic_vector(14 downto 0);

    -- LBA range check
    constant TOTAL_SECTORS  : unsigned(63 downto 0) :=
        to_unsigned(G_TOTAL_SECTORS, 64);

begin

    -- Page size = 2^(12+MPS)
    page_size <= shift_left(to_unsigned(1, 20), 12 + safe_to_int(mps));

    ---------------------------------------------------------------------------
    -- Main State Machine
    ---------------------------------------------------------------------------
    process(clk)
        variable sector_count : unsigned(16 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                state <= ST_IDLE;
                nvme_cmd_ready <= '0';
                nvme_cpl_valid <= '0';
                nvme_cpl_status <= (others => '0');
                blk_cmd_valid <= '0';
                blk_cmd_opcode <= (others => '0');
                blk_cmd_lba <= (others => '0');
                blk_cmd_count <= (others => '0');
                blk_wr_data <= (others => '0');
                blk_wr_valid <= '0';
                blk_rd_ready <= '0';
                dma_rd_req <= '0';
                dma_rd_data_ready <= '0';
                dma_wr_req <= '0';
                dma_wr_data <= (others => '0');
                dma_wr_valid <= '0';
                dma_wr_last <= '0';
                walk_start <= '0';
                walk_prp1 <= (others => '0');
                walk_prp2 <= (others => '0');
                walk_length <= (others => '0');
                seg_ready <= '0';
                seg_words_left <= (others => '0');
                seg_is_last <= '0';
                cpl_status_r <= (others => '0');
            else
                -- Defaults
                nvme_cpl_valid <= '0';
                blk_cmd_valid <= '0';
                blk_wr_valid <= '0';
                dma_wr_valid <= '0';
                dma_wr_last <= '0';
                walk_start <= '0';
                seg_ready <= '0';
                dma_rd_data_ready <= '0';

                case state is
                    when ST_IDLE =>
                        nvme_cmd_ready <= '1';
                        blk_rd_ready <= '0';
                        dma_rd_req <= '0';
                        dma_wr_req <= '0';

                        if nvme_cmd_valid = '1' then
                            nvme_cmd_ready <= '0';
                            lat_opcode <= nvme_cmd_opcode;
                            lat_lba <= nvme_cmd_lba;
                            lat_count <= nvme_cmd_count;
                            lat_prp1 <= nvme_cmd_prp1;
                            lat_prp2 <= nvme_cmd_prp2;

                            -- Calculate transfer size: (count+1) * 2^G_SECTOR_SIZE_LOG2 bytes
                            sector_count := unsigned('0' & nvme_cmd_count) + 1;
                            xfer_bytes <= shift_left(resize(sector_count, 32), G_SECTOR_SIZE_LOG2);
                            words_left <= resize(shift_left(resize(sector_count, 20), G_SECTOR_SIZE_LOG2 - 4), 20);

                            -- LBA range validation (Read/Write only)
                            if (nvme_cmd_opcode = IO_READ or nvme_cmd_opcode = IO_WRITE) and
                               unsigned(nvme_cmd_lba) + resize(sector_count, 64) > TOTAL_SECTORS then
                                cpl_status_r <= build_cqe_status(
                                    SCT_GENERIC, SC_LBA_OUT_OF_RANGE, '0', '0');
                                state <= ST_COMPLETE;
                            else
                                state <= ST_SEND_CMD;
                            end if;
                        end if;

                    when ST_SEND_CMD =>
                        blk_cmd_valid <= '1';
                        blk_cmd_lba <= lat_lba(47 downto 0);
                        blk_cmd_count <= lat_count;

                        -- Translate NVMe opcode to flash opcode
                        if lat_opcode = IO_READ then
                            blk_cmd_opcode <= BLK_OP_READ;
                        elsif lat_opcode = IO_WRITE then
                            blk_cmd_opcode <= BLK_OP_WRITE;
                        elsif lat_opcode = IO_WRITE_ZEROES or lat_opcode = IO_DSM then
                            blk_cmd_opcode <= BLK_OP_ERASE;
                        elsif lat_opcode = IO_FLUSH then
                            blk_cmd_opcode <= BLK_OP_FLUSH;
                        else
                            blk_cmd_opcode <= BLK_OP_READ;  -- Default
                        end if;

                        if blk_cmd_valid = '1' and blk_cmd_ready = '1' then
                            blk_cmd_valid <= '0';

                            if lat_opcode = IO_READ then
                                state <= ST_READ_SETUP;
                            elsif lat_opcode = IO_WRITE then
                                state <= ST_WRITE_SETUP;
                            else
                                -- Flush, Write Zeroes, TRIM, other - wait for completion
                                state <= ST_WAIT_CPL;
                            end if;
                        end if;

                    when ST_READ_SETUP =>
                        -- For multi-page transfers, use PRP walker
                        if xfer_bytes > page_size then
                            state <= ST_PRP_START;
                        else
                            -- Single page: use PRP1 directly
                            dma_wr_req <= '1';
                            dma_wr_addr <= lat_prp1;
                            dma_wr_len <= std_logic_vector(xfer_bytes(12 downto 4));

                            if dma_wr_ready = '1' then
                                dma_wr_req <= '0';
                                state <= ST_READ_DATA;
                            end if;
                        end if;

                    when ST_READ_DATA =>
                        -- Stream data from flash to DMA (single-page fast path)
                        -- Drive ready from arbiter's current signal
                        blk_rd_ready <= dma_wr_data_ready;

                        -- Consume based on blk_rd_ready (previous-cycle value) so
                        -- adapter and flash_ctrl count the same handshakes
                        if blk_rd_valid = '1' and blk_rd_ready = '1' then
                            dma_wr_valid <= '1';
                            dma_wr_data <= blk_rd_data;
                            words_left <= words_left - 1;

                            if words_left = 1 then
                                dma_wr_last <= '1';
                                blk_rd_ready <= '0';
                                state <= ST_WAIT_CPL;
                            end if;
                        end if;

                    when ST_WRITE_SETUP =>
                        -- For multi-page transfers, use PRP walker
                        if xfer_bytes > page_size then
                            state <= ST_PRP_START;
                        else
                            -- Single page: use PRP1 directly
                            dma_rd_req <= '1';
                            dma_rd_addr <= lat_prp1;
                            dma_rd_len <= std_logic_vector(xfer_bytes(12 downto 4));

                            if dma_rd_ready = '1' then
                                dma_rd_req <= '0';
                                state <= ST_WRITE_DATA;
                            end if;
                        end if;

                    when ST_WRITE_DATA =>
                        -- Stream data from DMA to flash (single-page fast path)
                        dma_rd_data_ready <= blk_wr_ready;

                        if dma_rd_valid = '1' and blk_wr_ready = '1' then
                            blk_wr_valid <= '1';
                            blk_wr_data <= dma_rd_data;
                            words_left <= words_left - 1;

                            if dma_rd_last = '1' or words_left = 1 then
                                dma_rd_data_ready <= '0';
                                state <= ST_WAIT_CPL;
                            end if;
                        end if;

                    when ST_WAIT_CPL =>
                        blk_rd_ready <= '0';

                        if blk_cpl_valid = '1' then
                            -- Translate flash status to NVMe status
                            case blk_cpl_status is
                                when BLK_STATUS_OK =>
                                    cpl_status_r <= build_cqe_status(SCT_GENERIC, SC_SUCCESS, '0', '0');

                                when BLK_STATUS_ERR_LBA =>
                                    cpl_status_r <= build_cqe_status(SCT_GENERIC, SC_LBA_OUT_OF_RANGE, '0', '0');

                                when BLK_STATUS_ERR_MEDIA | BLK_STATUS_ERR_PROG |
                                     BLK_STATUS_ERR_ERASE | BLK_STATUS_ERR_BAD =>
                                    cpl_status_r <= build_cqe_status(SCT_MEDIA_ERROR, x"80", '0', '0');

                                when BLK_STATUS_ERR_ABORT =>
                                    cpl_status_r <= build_cqe_status(SCT_GENERIC, SC_CMD_ABORT_REQ, '0', '0');

                                when others =>
                                    cpl_status_r <= build_cqe_status(SCT_GENERIC, SC_INTERNAL_ERROR, '0', '0');
                            end case;

                            state <= ST_COMPLETE;
                        end if;

                    when ST_PRP_START =>
                        -- Trigger PRP walker with PRP1/PRP2/length
                        walk_start <= '1';
                        walk_prp1 <= lat_prp1;
                        walk_prp2 <= lat_prp2;
                        walk_length <= std_logic_vector(xfer_bytes);
                        state <= ST_PRP_SEG_WAIT;

                    when ST_PRP_SEG_WAIT =>
                        -- Wait for next segment from PRP walker
                        if seg_valid = '1' then
                            seg_ready <= '1';
                            -- Latch segment info before acknowledging
                            lat_seg_addr <= seg_addr;
                            -- Calculate words in this segment: seg_len / 16
                            seg_words_left <= resize(unsigned(seg_len(15 downto 4)), 16);
                            seg_is_last <= seg_last;

                            if lat_opcode = IO_READ then
                                state <= ST_SEG_READ_SETUP;
                            else
                                state <= ST_SEG_WRITE_SETUP;
                            end if;
                        end if;

                    when ST_SEG_READ_SETUP =>
                        -- Issue DMA write for this segment (flash read -> host write)
                        dma_wr_req <= '1';
                        dma_wr_addr <= lat_seg_addr;
                        dma_wr_len <= std_logic_vector(resize(seg_words_left, 9));

                        if dma_wr_ready = '1' then
                            dma_wr_req <= '0';
                            state <= ST_SEG_READ_DATA;
                        end if;

                    when ST_SEG_READ_DATA =>
                        -- Stream flash data to host for current segment
                        blk_rd_ready <= dma_wr_data_ready;

                        -- Use blk_rd_ready (previous-cycle) to match flash_ctrl handshake
                        if blk_rd_valid = '1' and blk_rd_ready = '1' then
                            dma_wr_valid <= '1';
                            dma_wr_data <= blk_rd_data;
                            seg_words_left <= seg_words_left - 1;
                            words_left <= words_left - 1;

                            if seg_words_left = 1 then
                                dma_wr_last <= '1';
                                blk_rd_ready <= '0';
                                if seg_is_last = '1' then
                                    state <= ST_WAIT_CPL;
                                else
                                    state <= ST_PRP_SEG_WAIT;
                                end if;
                            end if;
                        end if;

                    when ST_SEG_WRITE_SETUP =>
                        -- Issue DMA read for this segment (host read -> flash write)
                        dma_rd_req <= '1';
                        dma_rd_addr <= lat_seg_addr;
                        dma_rd_len <= std_logic_vector(resize(seg_words_left, 9));

                        if dma_rd_ready = '1' then
                            dma_rd_req <= '0';
                            state <= ST_SEG_WRITE_DATA;
                        end if;

                    when ST_SEG_WRITE_DATA =>
                        -- Stream host data to flash for current segment
                        dma_rd_data_ready <= blk_wr_ready;

                        if dma_rd_valid = '1' and blk_wr_ready = '1' then
                            blk_wr_valid <= '1';
                            blk_wr_data <= dma_rd_data;
                            seg_words_left <= seg_words_left - 1;
                            words_left <= words_left - 1;

                            if dma_rd_last = '1' or seg_words_left = 1 then
                                dma_rd_data_ready <= '0';
                                if seg_is_last = '1' then
                                    state <= ST_WAIT_CPL;
                                else
                                    state <= ST_PRP_SEG_WAIT;
                                end if;
                            end if;
                        end if;

                    when ST_COMPLETE =>
                        nvme_cpl_valid <= '1';
                        nvme_cpl_status <= cpl_status_r;
                        state <= ST_IDLE;

                    when others =>
                        state <= ST_IDLE;

                end case;
            end if;
        end if;
    end process;

end architecture rtl;
