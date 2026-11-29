-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- nvme_cpl_writer.vhd
-- Standard: VHDL-2008
-- NVMe completion queue entry writer with phase tracking
-- Reference: NVM Express Base Specification 1.3c, Section 4.6

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.nvme_pkg.all;

entity nvme_cpl_writer is
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- Controller state
        ctrl_enabled    : in  std_logic;

        -- Completion request interface
        cpl_req_valid   : in  std_logic;
        cpl_req_cqid    : in  std_logic_vector(15 downto 0);
        cpl_req_sqid    : in  std_logic_vector(15 downto 0);
        cpl_req_cid     : in  std_logic_vector(15 downto 0);
        cpl_req_sqhd    : in  std_logic_vector(15 downto 0);
        cpl_req_status  : in  std_logic_vector(14 downto 0);
        cpl_req_dw0     : in  std_logic_vector(31 downto 0);
        cpl_req_ready   : out std_logic;

        -- Queue context lookup
        cq_lookup_qid   : out std_logic_vector(3 downto 0);
        cq_lookup_valid : in  std_logic;
        cq_lookup_base  : in  std_logic_vector(63 downto 0);
        cq_lookup_size  : in  std_logic_vector(15 downto 0);
        cq_lookup_tail  : in  std_logic_vector(15 downto 0);
        cq_lookup_phase : in  std_logic;
        cq_lookup_iv    : in  std_logic_vector(15 downto 0);
        cq_lookup_ien   : in  std_logic;

        -- Queue tail update
        cq_tail_update_qid  : out std_logic_vector(3 downto 0);
        cq_tail_update_val  : out std_logic_vector(15 downto 0);
        cq_tail_update_en   : out std_logic;

        -- Phase toggle
        cq_phase_toggle_qid : out std_logic_vector(3 downto 0);
        cq_phase_toggle_en  : out std_logic;

        -- DMA write request interface
        dma_req_valid   : out std_logic;
        dma_req_addr    : out std_logic_vector(63 downto 0);
        dma_req_len     : out std_logic_vector(5 downto 0);  -- In 16-byte units
        dma_req_ready   : in  std_logic;

        -- DMA write data interface
        dma_data_valid  : out std_logic;
        dma_data        : out std_logic_vector(127 downto 0);
        dma_data_last   : out std_logic;
        dma_data_ready  : in  std_logic;

        -- Interrupt request output
        irq_req_valid   : out std_logic;
        irq_req_vector  : out std_logic_vector(15 downto 0);
        irq_req_ready   : in  std_logic
    );
end entity nvme_cpl_writer;

architecture rtl of nvme_cpl_writer is

    type writer_state_t is (
        ST_IDLE,
        ST_LOOKUP,
        ST_DMA_REQ,
        ST_DMA_DATA,
        ST_UPDATE,
        ST_IRQ
    );

    signal state        : writer_state_t := ST_IDLE;

    -- Latched completion request
    signal lat_cqid     : std_logic_vector(15 downto 0) := (others => '0');
    signal lat_sqid     : std_logic_vector(15 downto 0) := (others => '0');
    signal lat_cid      : std_logic_vector(15 downto 0) := (others => '0');
    signal lat_sqhd     : std_logic_vector(15 downto 0) := (others => '0');
    signal lat_status   : std_logic_vector(14 downto 0) := (others => '0');
    signal lat_dw0      : std_logic_vector(31 downto 0) := (others => '0');

    -- Queue context
    signal cq_base      : std_logic_vector(63 downto 0) := (others => '0');
    signal cq_size      : std_logic_vector(15 downto 0) := (others => '0');
    signal cq_tail      : std_logic_vector(15 downto 0) := (others => '0');
    signal cq_phase     : std_logic := '1';
    signal cq_iv        : std_logic_vector(15 downto 0) := (others => '0');
    signal cq_ien       : std_logic := '0';

    -- New tail after write
    signal new_tail     : std_logic_vector(15 downto 0) := (others => '0');
    signal need_phase_toggle : std_logic := '0';

    -- CQE to write (128 bits = 16 bytes)
    signal cqe_data     : std_logic_vector(127 downto 0) := (others => '0');

begin

    -- Output assignments
    cq_lookup_qid <= lat_cqid(3 downto 0);

    -- Calculate new tail (wraps around queue size)
    -- Note: cq_size is 0-based (entries = size + 1), so wrap when tail = size
    -- Fix: Correct comparison - wrap when tail reaches size (last valid index)
    new_tail <= (others => '0') when unsigned(cq_tail) = unsigned(cq_size)
                else std_logic_vector(unsigned(cq_tail) + 1);
    need_phase_toggle <= '1' when unsigned(cq_tail) = unsigned(cq_size) else '0';

    -- Build CQE data
    -- DW0: Command Specific (dw0)
    -- DW1: Reserved
    -- DW2: SQHD[15:0], SQID[15:0]
    -- DW3: CID[15:0], Phase[0], Status[14:0]
    cqe_data <= lat_status & cq_phase & lat_cid &
                lat_sqid & lat_sqhd &
                x"00000000" &
                lat_dw0;

    -- Main completion writer state machine
    process(clk)
        variable cqe_addr_v : unsigned(63 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' or ctrl_enabled = '0' then
                state <= ST_IDLE;
                lat_cqid <= (others => '0');
                lat_sqid <= (others => '0');
                lat_cid <= (others => '0');
                lat_sqhd <= (others => '0');
                lat_status <= (others => '0');
                lat_dw0 <= (others => '0');
                cq_base <= (others => '0');
                cq_size <= (others => '0');
                cq_tail <= (others => '0');
                cq_phase <= '1';
                cq_iv <= (others => '0');
                cq_ien <= '0';
                cpl_req_ready <= '0';
                dma_req_valid <= '0';
                dma_data_valid <= '0';
                dma_data_last <= '0';
                cq_tail_update_en <= '0';
                cq_phase_toggle_en <= '0';
                irq_req_valid <= '0';
            else
                -- Default outputs
                cpl_req_ready <= '0';
                dma_req_valid <= '0';
                dma_data_valid <= '0';
                dma_data_last <= '0';
                cq_tail_update_en <= '0';
                cq_phase_toggle_en <= '0';

                case state is
                    when ST_IDLE =>
                        cpl_req_ready <= '1';

                        if cpl_req_valid = '1' then
                            -- Latch request
                            lat_cqid <= cpl_req_cqid;
                            lat_sqid <= cpl_req_sqid;
                            lat_cid <= cpl_req_cid;
                            lat_sqhd <= cpl_req_sqhd;
                            lat_status <= cpl_req_status;
                            lat_dw0 <= cpl_req_dw0;
                            cpl_req_ready <= '0';
                            state <= ST_LOOKUP;
                        end if;

                    when ST_LOOKUP =>
                        -- Read CQ context
                        if cq_lookup_valid = '1' then
                            cq_base <= cq_lookup_base;
                            cq_size <= cq_lookup_size;
                            cq_tail <= cq_lookup_tail;
                            cq_phase <= cq_lookup_phase;
                            cq_iv <= cq_lookup_iv;
                            cq_ien <= cq_lookup_ien;
                            state <= ST_DMA_REQ;
                        else
                            -- CQ invalid, drop completion (error)
                            state <= ST_IDLE;
                        end if;

                    when ST_DMA_REQ =>
                        -- Calculate CQE address: base + tail * 16
                        cqe_addr_v := unsigned(cq_base) + (unsigned(cq_tail) * NVME_CQE_SIZE);
                        dma_req_addr <= std_logic_vector(cqe_addr_v);
                        dma_req_len <= std_logic_vector(to_unsigned(NVME_CQE_DMA_BEATS, 6));
                        dma_req_valid <= '1';

                        if dma_req_ready = '1' then
                            dma_req_valid <= '0';
                            state <= ST_DMA_DATA;
                        end if;

                    when ST_DMA_DATA =>
                        -- Send CQE data (single beat)
                        dma_data <= cqe_data;
                        dma_data_valid <= '1';
                        dma_data_last <= '1';

                        if dma_data_ready = '1' then
                            dma_data_valid <= '0';
                            dma_data_last <= '0';
                            state <= ST_UPDATE;
                        end if;

                    when ST_UPDATE =>
                        -- Update CQ tail
                        cq_tail_update_qid <= lat_cqid(3 downto 0);
                        cq_tail_update_val <= new_tail;
                        cq_tail_update_en <= '1';

                        -- Toggle phase if wrapped
                        if need_phase_toggle = '1' then
                            cq_phase_toggle_qid <= lat_cqid(3 downto 0);
                            cq_phase_toggle_en <= '1';
                        end if;

                        -- Move to interrupt if enabled
                        if cq_ien = '1' then
                            state <= ST_IRQ;
                        else
                            state <= ST_IDLE;
                        end if;

                    when ST_IRQ =>
                        -- Request interrupt (hold valid until handshake)
                        irq_req_valid <= '1';
                        irq_req_vector <= cq_iv;

                        if irq_req_valid = '1' and irq_req_ready = '1' then
                            irq_req_valid <= '0';
                            state <= ST_IDLE;
                        end if;

                    when others =>
                        state <= ST_IDLE;

                end case;
            end if;
        end if;
    end process;

end architecture rtl;
