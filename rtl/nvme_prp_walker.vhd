-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- nvme_prp_walker.vhd
-- Standard: VHDL-2008
-- NVMe PRP (Physical Region Page) list walker
-- Reference: NVM Express Base Specification 1.3c, Section 4.4

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.nvme_pkg.all;

entity nvme_prp_walker is
    generic (
        G_ADDR_WIDTH    : positive := 64;
        G_PRP_BUF_DEPTH : positive := 8;    -- PRPs per list fetch
        G_DATA_WIDTH    : positive := 128
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- Memory page size (from CC.MPS)
        mps             : in  std_logic_vector(3 downto 0);  -- Page size = 2^(12+MPS)

        -- PRP walk request
        walk_start      : in  std_logic;
        walk_prp1       : in  std_logic_vector(63 downto 0);  -- First PRP entry
        walk_prp2       : in  std_logic_vector(63 downto 0);  -- Second PRP or PRP list
        walk_length     : in  std_logic_vector(31 downto 0);  -- Total bytes to transfer
        walk_ready      : out std_logic;

        -- Segment output (physical address ranges)
        seg_valid       : out std_logic;
        seg_addr        : out std_logic_vector(63 downto 0);
        seg_len         : out std_logic_vector(15 downto 0);  -- Bytes in this segment
        seg_last        : out std_logic;
        seg_ready       : in  std_logic;

        -- DMA interface for reading PRP lists
        dma_req_valid   : out std_logic;
        dma_req_addr    : out std_logic_vector(63 downto 0);
        dma_req_len     : out std_logic_vector(5 downto 0);  -- In 16-byte units
        dma_req_ready   : in  std_logic;

        dma_data_valid  : in  std_logic;
        dma_data        : in  std_logic_vector(127 downto 0);
        dma_data_last   : in  std_logic;
        dma_data_ready  : out std_logic
    );
end entity nvme_prp_walker;

architecture rtl of nvme_prp_walker is

    type walk_state_t is (
        ST_IDLE,
        ST_EMIT_PRP1,
        ST_EMIT_PRP2,
        ST_LIST_REQ,
        ST_LIST_WAIT,
        ST_LIST_READ,       -- 1-cycle BRAM read latency
        ST_LIST_EMIT
    );

    signal state        : walk_state_t := ST_IDLE;

    -- Page size in bytes (calculated from MPS)
    signal page_size    : unsigned(19 downto 0) := (others => '0');
    signal page_mask    : unsigned(63 downto 0) := (others => '0');

    -- Walk state
    signal prp1_r       : std_logic_vector(63 downto 0) := (others => '0');
    signal prp2_r       : std_logic_vector(63 downto 0) := (others => '0');
    signal remain       : unsigned(31 downto 0) := (others => '0');
    signal prp1_used    : std_logic := '0';

    -- PRP list buffer (holds up to G_PRP_BUF_DEPTH PRPs, 2 per DMA beat)
    type prp_list_t is array (0 to G_PRP_BUF_DEPTH-1) of std_logic_vector(63 downto 0);
    signal prp_list     : prp_list_t := (others => (others => '0'));
    signal list_idx     : unsigned(3 downto 0) := (others => '0');
    signal list_count   : unsigned(3 downto 0) := (others => '0');
    signal list_beat    : unsigned(1 downto 0) := (others => '0');

    -- Registered read from prp_list (enables BRAM inference)
    signal prp_rd_data  : std_logic_vector(63 downto 0) := (others => '0');
    signal prp_rd_valid : std_logic := '0';

    -- Calculated segment length from PRP1 offset
    signal prp1_offset  : unsigned(19 downto 0) := (others => '0');
    signal prp1_seg_len : unsigned(19 downto 0) := (others => '0');

begin

    -- Page size calculation: 2^(12+MPS)
    page_size <= shift_left(to_unsigned(1, 20), 12 + safe_to_int(mps));
    page_mask <= resize(page_size - 1, 64);

    -- PRP1 offset within page
    prp1_offset <= unsigned(prp1_r(19 downto 0)) and page_mask(19 downto 0);

    -- Bytes from PRP1 to end of page
    prp1_seg_len <= page_size - prp1_offset;

    -- Output assignments
    walk_ready <= '1' when state = ST_IDLE else '0';

    -- PRP walker state machine
    process(clk)
        variable seg_bytes_v : unsigned(19 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                state <= ST_IDLE;
                prp1_r <= (others => '0');
                prp2_r <= (others => '0');
                remain <= (others => '0');
                prp1_used <= '0';
                list_idx <= (others => '0');
                list_count <= (others => '0');
                list_beat <= (others => '0');
                seg_valid <= '0';
                seg_addr <= (others => '0');
                seg_len <= (others => '0');
                seg_last <= '0';
                dma_req_valid <= '0';
                dma_data_ready <= '0';
            else
                -- Default outputs
                dma_req_valid <= '0';
                dma_data_ready <= '0';

                -- Synchronous read from prp_list (BRAM inference)
                prp_rd_data <= prp_list(to_integer(list_idx));

                case state is
                    when ST_IDLE =>
                        seg_valid <= '0';

                        if walk_start = '1' then
                            prp1_r <= walk_prp1;
                            prp2_r <= walk_prp2;
                            remain <= unsigned(walk_length);
                            prp1_used <= '0';
                            state <= ST_EMIT_PRP1;
                        end if;

                    when ST_EMIT_PRP1 =>
                        -- Emit segment from PRP1
                        -- Length is min(remaining bytes, bytes to end of page)
                        if remain <= prp1_seg_len then
                            seg_last <= '1';
                        else
                            seg_last <= '0';
                        end if;

                        seg_addr <= prp1_r;
                        if remain <= prp1_seg_len then
                            seg_len <= std_logic_vector(remain(15 downto 0));
                        else
                            seg_len <= std_logic_vector(prp1_seg_len(15 downto 0));
                        end if;
                        seg_valid <= '1';

                        if seg_ready = '1' then
                            seg_valid <= '0';
                            if remain <= prp1_seg_len then
                                remain <= (others => '0');
                                state <= ST_IDLE;
                            else
                                remain <= remain - prp1_seg_len;
                                prp1_used <= '1';
                                state <= ST_EMIT_PRP2;
                            end if;
                        end if;

                    when ST_EMIT_PRP2 =>
                        -- If remaining <= page size, PRP2 is direct address
                        -- Otherwise, PRP2 is PRP list pointer
                        if remain <= page_size then
                            -- PRP2 is final segment
                            seg_addr <= prp2_r;
                            seg_len <= std_logic_vector(remain(15 downto 0));
                            seg_last <= '1';
                            seg_valid <= '1';

                            if seg_ready = '1' then
                                seg_valid <= '0';
                                remain <= (others => '0');
                                state <= ST_IDLE;
                            end if;
                        else
                            -- PRP2 points to PRP list, fetch it
                            state <= ST_LIST_REQ;
                        end if;

                    when ST_LIST_REQ =>
                        -- Request PRP list read (fetch 8 PRPs = 64 bytes = 4 beats)
                        dma_req_addr <= prp2_r;
                        dma_req_len <= "000100";  -- 64 bytes
                        dma_req_valid <= '1';

                        if dma_req_ready = '1' then
                            dma_req_valid <= '0';
                            list_beat <= (others => '0');
                            list_count <= (others => '0');
                            state <= ST_LIST_WAIT;
                        end if;

                    when ST_LIST_WAIT =>
                        -- Receive PRP list data
                        dma_data_ready <= '1';

                        if dma_data_valid = '1' then
                            -- Each beat has 2 PRPs (128 bits = 2 x 64 bits)
                            prp_list(to_integer(list_beat & "0")) <= dma_data(63 downto 0);
                            prp_list(to_integer(list_beat & "1")) <= dma_data(127 downto 64);
                            list_count <= list_count + 2;

                            if dma_data_last = '1' then
                                dma_data_ready <= '0';
                                list_idx <= (others => '0');
                                -- Go to READ state for 1-cycle BRAM latency
                                state <= ST_LIST_READ;
                            else
                                list_beat <= list_beat + 1;
                            end if;
                        end if;

                    when ST_LIST_READ =>
                        -- 1-cycle BRAM read latency: prp_rd_data loads
                        -- from prp_list(list_idx) via the sync read above
                        state <= ST_LIST_EMIT;

                    when ST_LIST_EMIT =>
                        -- Emit segments from registered PRP list read
                        if list_idx < list_count and remain > 0 then
                            -- If this is the last entry in the list and more data
                            -- remains beyond one page, this entry is a chain pointer
                            -- to the next PRP list (NVMe 1.3c Section 4.4), not data.
                            if list_idx = list_count - 1 and remain > page_size then
                                prp2_r <= prp_rd_data;
                                state <= ST_LIST_REQ;
                            else
                                seg_addr <= prp_rd_data;

                                if remain <= page_size then
                                    seg_len <= std_logic_vector(remain(15 downto 0));
                                    seg_last <= '1';
                                else
                                    seg_len <= std_logic_vector(page_size(15 downto 0));
                                    seg_last <= '0';
                                end if;
                                seg_valid <= '1';

                                if seg_ready = '1' then
                                    seg_valid <= '0';
                                    if remain <= page_size then
                                        remain <= (others => '0');
                                        state <= ST_IDLE;
                                    else
                                        remain <= remain - page_size;
                                        list_idx <= list_idx + 1;
                                        -- Re-read next entry
                                        state <= ST_LIST_READ;
                                    end if;
                                end if;
                            end if;
                        else
                            state <= ST_IDLE;
                        end if;

                    when others =>
                        state <= ST_IDLE;

                end case;
            end if;
        end if;
    end process;

end architecture rtl;
