-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- nvme_cmd_fetch.vhd
-- Standard: VHDL-2008
-- NVMe SQ fetch engine with round-robin arbitration
-- Reference: NVM Express Base Specification 1.3c, Section 4.6

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.nvme_pkg.all;

entity nvme_cmd_fetch is
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- Controller state
        ctrl_enabled    : in  std_logic;

        -- Queue status (which queues have pending commands)
        sq_has_work     : in  std_logic_vector(NVME_TOTAL_QUEUES-1 downto 0);

        -- Queue context lookup
        sq_lookup_qid   : out std_logic_vector(3 downto 0);
        sq_lookup_valid : in  std_logic;
        sq_lookup_base  : in  std_logic_vector(63 downto 0);
        sq_lookup_size  : in  std_logic_vector(15 downto 0);
        sq_lookup_head  : in  std_logic_vector(15 downto 0);
        sq_lookup_tail  : in  std_logic_vector(15 downto 0);
        sq_lookup_cqid  : in  std_logic_vector(15 downto 0);

        -- Queue head update
        sq_head_update_qid  : out std_logic_vector(3 downto 0);
        sq_head_update_val  : out std_logic_vector(15 downto 0);
        sq_head_update_en   : out std_logic;

        -- DMA read request interface
        dma_req_valid   : out std_logic;
        dma_req_addr    : out std_logic_vector(63 downto 0);
        dma_req_len     : out std_logic_vector(5 downto 0);  -- In 16-byte units (4 = 64 bytes)
        dma_req_ready   : in  std_logic;

        -- DMA read data interface (128-bit, 4 beats for 64-byte SQE)
        dma_data_valid  : in  std_logic;
        dma_data        : in  std_logic_vector(127 downto 0);
        dma_data_last   : in  std_logic;
        dma_data_ready  : out std_logic;

        -- Fetched command output
        cmd_valid       : out std_logic;
        cmd_sqid        : out std_logic_vector(15 downto 0);
        cmd_cqid        : out std_logic_vector(15 downto 0);
        cmd_sqe         : out nvme_sqe_t;
        cmd_ready       : in  std_logic
    );
end entity nvme_cmd_fetch;

architecture rtl of nvme_cmd_fetch is

    type fetch_state_t is (
        ST_IDLE,
        ST_SELECT,
        ST_LOOKUP,
        ST_DMA_REQ,
        ST_DMA_WAIT,
        ST_OUTPUT
    );

    signal state        : fetch_state_t := ST_IDLE;

    -- Round-robin pointer
    signal rr_ptr       : unsigned(3 downto 0) := (others => '0');

    -- Selected queue info
    signal sel_qid      : std_logic_vector(3 downto 0) := (others => '0');
    signal sel_base     : std_logic_vector(63 downto 0) := (others => '0');
    signal sel_size     : std_logic_vector(15 downto 0) := (others => '0');
    signal sel_head     : std_logic_vector(15 downto 0) := (others => '0');
    signal sel_cqid     : std_logic_vector(15 downto 0) := (others => '0');

    -- Fetched SQE data (512 bits = 64 bytes)
    signal sqe_data     : std_logic_vector(511 downto 0) := (others => '0');
    signal sqe_beat     : unsigned(1 downto 0) := (others => '0');

    -- New head pointer after fetch
    signal new_head     : std_logic_vector(15 downto 0) := (others => '0');

    -- Output register
    signal cmd_valid_r  : std_logic := '0';
    signal cmd_sqid_r   : std_logic_vector(15 downto 0) := (others => '0');
    signal cmd_cqid_r   : std_logic_vector(15 downto 0) := (others => '0');
    signal cmd_sqe_r    : nvme_sqe_t := (
        opc => (others => '0'), fuse => (others => '0'), psdt => (others => '0'),
        cid => (others => '0'), nsid => (others => '0'), mptr => (others => '0'),
        prp1 => (others => '0'), prp2 => (others => '0'),
        cdw10 => (others => '0'), cdw11 => (others => '0'), cdw12 => (others => '0'),
        cdw13 => (others => '0'), cdw14 => (others => '0'), cdw15 => (others => '0'));

begin

    -- Output assignments
    sq_lookup_qid <= sel_qid;
    cmd_valid     <= cmd_valid_r;
    cmd_sqid      <= cmd_sqid_r;
    cmd_cqid      <= cmd_cqid_r;
    cmd_sqe       <= cmd_sqe_r;

    -- Calculate new head (wraps around queue size)
    new_head <= std_logic_vector(unsigned(sel_head) + 1) when unsigned(sel_head) < unsigned(sel_size)
                else (others => '0');

    -- Main fetch state machine
    process(clk)
        variable found_v : boolean;
        variable check_qid_v : unsigned(3 downto 0);
        variable next_rr_v : unsigned(3 downto 0);
        variable sqe_addr_v : unsigned(63 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' or ctrl_enabled = '0' then
                state <= ST_IDLE;
                rr_ptr <= (others => '0');
                sel_qid <= (others => '0');
                sel_base <= (others => '0');
                sel_size <= (others => '0');
                sel_head <= (others => '0');
                sel_cqid <= (others => '0');
                sqe_data <= (others => '0');
                sqe_beat <= (others => '0');
                cmd_valid_r <= '0';
                dma_req_valid <= '0';
                dma_data_ready <= '0';
                sq_head_update_en <= '0';
            else
                -- Default outputs
                dma_req_valid <= '0';
                dma_data_ready <= '0';
                sq_head_update_en <= '0';

                case state is
                    when ST_IDLE =>
                        -- Wait for output to be consumed
                        if cmd_valid_r = '1' and cmd_ready = '1' then
                            cmd_valid_r <= '0';
                        end if;

                        -- Start fetch if not outputting and queues have work
                        if cmd_valid_r = '0' and sq_has_work /= (sq_has_work'range => '0') then
                            state <= ST_SELECT;
                        end if;

                    when ST_SELECT =>
                        -- Round-robin select a queue with work
                        found_v := false;
                        for i in 0 to NVME_TOTAL_QUEUES-1 loop
                            check_qid_v := rr_ptr + to_unsigned(i, 4);
                            if check_qid_v >= NVME_TOTAL_QUEUES then
                                check_qid_v := check_qid_v - NVME_TOTAL_QUEUES;
                            end if;
                            if sq_has_work(to_integer(check_qid_v)) = '1' and not found_v then
                                sel_qid <= std_logic_vector(check_qid_v);
                                -- Compute next rr_ptr correctly with single assignment
                                next_rr_v := check_qid_v + 1;
                                if next_rr_v >= NVME_TOTAL_QUEUES then
                                    next_rr_v := (others => '0');
                                end if;
                                rr_ptr <= next_rr_v;
                                found_v := true;
                            end if;
                        end loop;

                        if found_v then
                            state <= ST_LOOKUP;
                        else
                            state <= ST_IDLE;
                        end if;

                    when ST_LOOKUP =>
                        -- Read queue context
                        if sq_lookup_valid = '1' then
                            sel_base <= sq_lookup_base;
                            sel_size <= sq_lookup_size;
                            sel_head <= sq_lookup_head;
                            sel_cqid <= sq_lookup_cqid;
                            state <= ST_DMA_REQ;
                        else
                            -- Queue became invalid, go back to idle
                            state <= ST_IDLE;
                        end if;

                    when ST_DMA_REQ =>
                        -- Calculate SQE address: base + head * 64
                        sqe_addr_v := unsigned(sel_base) + (unsigned(sel_head) * NVME_SQE_SIZE);
                        dma_req_addr <= std_logic_vector(sqe_addr_v);
                        dma_req_len <= std_logic_vector(to_unsigned(NVME_SQE_DMA_BEATS, 6));
                        dma_req_valid <= '1';

                        if dma_req_ready = '1' then
                            dma_req_valid <= '0';
                            sqe_beat <= (others => '0');
                            state <= ST_DMA_WAIT;
                        end if;

                    when ST_DMA_WAIT =>
                        -- Receive 4 beats of 128-bit data
                        dma_data_ready <= '1';

                        if dma_data_valid = '1' then
                            case sqe_beat is
                                when "00" =>
                                    sqe_data(127 downto 0) <= dma_data;
                                when "01" =>
                                    sqe_data(255 downto 128) <= dma_data;
                                when "10" =>
                                    sqe_data(383 downto 256) <= dma_data;
                                when others =>
                                    sqe_data(511 downto 384) <= dma_data;
                            end case;

                            if dma_data_last = '1' then
                                dma_data_ready <= '0';
                                state <= ST_OUTPUT;
                            else
                                sqe_beat <= sqe_beat + 1;
                            end if;
                        end if;

                    when ST_OUTPUT =>
                        -- Update SQ head
                        sq_head_update_qid <= sel_qid;
                        sq_head_update_val <= new_head;
                        sq_head_update_en <= '1';

                        -- Output fetched command
                        cmd_sqid_r <= x"000" & sel_qid;
                        cmd_cqid_r <= sel_cqid;
                        cmd_sqe_r <= sqe_from_dwords(sqe_data);
                        cmd_valid_r <= '1';

                        state <= ST_IDLE;

                    when others =>
                        state <= ST_IDLE;

                end case;
            end if;
        end if;
    end process;

end architecture rtl;
