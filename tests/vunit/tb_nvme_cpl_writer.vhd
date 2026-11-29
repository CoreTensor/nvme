-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_nvme_cpl_writer.vhd
-- Standard: VHDL-2008
-- Unit test for nvme_cpl_writer: CQE assembly, phase tracking, tail wrap,
-- IRQ delivery, backpressure, invalid CQ handling

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.nvme_pkg.all;

entity tb_nvme_cpl_writer is
end entity;

architecture sim of tb_nvme_cpl_writer is

    constant CLK_PERIOD : time := 10 ns;
    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    signal ctrl_enabled : std_logic := '1';

    -- Completion request interface
    signal cpl_req_valid  : std_logic := '0';
    signal cpl_req_cqid   : std_logic_vector(15 downto 0) := (others => '0');
    signal cpl_req_sqid   : std_logic_vector(15 downto 0) := (others => '0');
    signal cpl_req_cid    : std_logic_vector(15 downto 0) := (others => '0');
    signal cpl_req_sqhd   : std_logic_vector(15 downto 0) := (others => '0');
    signal cpl_req_status : std_logic_vector(14 downto 0) := (others => '0');
    signal cpl_req_dw0    : std_logic_vector(31 downto 0) := (others => '0');
    signal cpl_req_ready  : std_logic;

    -- Queue context lookup (mock)
    signal cq_lookup_qid    : std_logic_vector(3 downto 0);
    signal cq_lookup_valid  : std_logic := '0';
    signal cq_lookup_base   : std_logic_vector(63 downto 0) := (others => '0');
    signal cq_lookup_size   : std_logic_vector(15 downto 0) := (others => '0');
    signal cq_lookup_tail   : std_logic_vector(15 downto 0) := (others => '0');
    signal cq_lookup_phase  : std_logic := '1';
    signal cq_lookup_iv     : std_logic_vector(15 downto 0) := (others => '0');
    signal cq_lookup_ien    : std_logic := '0';

    -- Queue tail update
    signal cq_tail_update_qid : std_logic_vector(3 downto 0);
    signal cq_tail_update_val : std_logic_vector(15 downto 0);
    signal cq_tail_update_en  : std_logic;

    -- Phase toggle
    signal cq_phase_toggle_qid : std_logic_vector(3 downto 0);
    signal cq_phase_toggle_en  : std_logic;

    -- DMA write request
    signal dma_req_valid : std_logic;
    signal dma_req_addr  : std_logic_vector(63 downto 0);
    signal dma_req_len   : std_logic_vector(5 downto 0);
    signal dma_req_ready : std_logic := '0';

    -- DMA write data
    signal dma_data_valid : std_logic;
    signal dma_data       : std_logic_vector(127 downto 0);
    signal dma_data_last  : std_logic;
    signal dma_data_ready : std_logic := '0';

    -- IRQ request
    signal irq_req_valid  : std_logic;
    signal irq_req_vector : std_logic_vector(15 downto 0);
    signal irq_req_ready  : std_logic := '0';

    -- Mock CQ context state
    signal mock_cq_valid  : std_logic := '1';
    signal mock_cq_base   : std_logic_vector(63 downto 0) := x"0000000000200000";
    signal mock_cq_size   : std_logic_vector(15 downto 0) := x"001F"; -- 32 entries
    signal mock_cq_tail   : std_logic_vector(15 downto 0) := x"0000";
    signal mock_cq_phase  : std_logic := '1';
    signal mock_cq_iv     : std_logic_vector(15 downto 0) := x"0001";
    signal mock_cq_ien    : std_logic := '1';

    procedure check(cond : boolean; msg : string) is
    begin
        assert cond report "FAIL: " & msg severity failure;
    end procedure;

begin

    clk <= not clk after CLK_PERIOD / 2;

    dut : entity work.nvme_cpl_writer
        port map (
            clk => clk, rst => rst,
            ctrl_enabled => ctrl_enabled,
            cpl_req_valid => cpl_req_valid, cpl_req_cqid => cpl_req_cqid,
            cpl_req_sqid => cpl_req_sqid, cpl_req_cid => cpl_req_cid,
            cpl_req_sqhd => cpl_req_sqhd, cpl_req_status => cpl_req_status,
            cpl_req_dw0 => cpl_req_dw0, cpl_req_ready => cpl_req_ready,
            cq_lookup_qid => cq_lookup_qid,
            cq_lookup_valid => cq_lookup_valid, cq_lookup_base => cq_lookup_base,
            cq_lookup_size => cq_lookup_size, cq_lookup_tail => cq_lookup_tail,
            cq_lookup_phase => cq_lookup_phase, cq_lookup_iv => cq_lookup_iv,
            cq_lookup_ien => cq_lookup_ien,
            cq_tail_update_qid => cq_tail_update_qid,
            cq_tail_update_val => cq_tail_update_val,
            cq_tail_update_en => cq_tail_update_en,
            cq_phase_toggle_qid => cq_phase_toggle_qid,
            cq_phase_toggle_en => cq_phase_toggle_en,
            dma_req_valid => dma_req_valid, dma_req_addr => dma_req_addr,
            dma_req_len => dma_req_len, dma_req_ready => dma_req_ready,
            dma_data_valid => dma_data_valid, dma_data => dma_data,
            dma_data_last => dma_data_last, dma_data_ready => dma_data_ready,
            irq_req_valid => irq_req_valid, irq_req_vector => irq_req_vector,
            irq_req_ready => irq_req_ready
        );

    -- Mock CQ context lookup: combinational, 1-cycle
    p_mock_cq : process(cq_lookup_qid, mock_cq_valid, mock_cq_base, mock_cq_size,
                        mock_cq_tail, mock_cq_phase, mock_cq_iv, mock_cq_ien)
    begin
        cq_lookup_valid <= mock_cq_valid;
        cq_lookup_base  <= mock_cq_base;
        cq_lookup_size  <= mock_cq_size;
        cq_lookup_tail  <= mock_cq_tail;
        cq_lookup_phase <= mock_cq_phase;
        cq_lookup_iv    <= mock_cq_iv;
        cq_lookup_ien   <= mock_cq_ien;
    end process;

    stim : process
        variable cqe_v : std_logic_vector(127 downto 0);
    begin
        rst <= '1';
        wait for CLK_PERIOD * 3;
        rst <= '0';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------------
        -- Test 1: Basic CQE write (tail=0, phase=1)
        -- Verify DMA address, CQE 128-bit layout, tail update
        -----------------------------------------------------------------------
        report "=== Test 1: Basic CQE write ===" severity note;

        mock_cq_tail  <= x"0000";
        mock_cq_phase <= '1';
        mock_cq_ien   <= '1';

        -- Wait for cpl_req_ready
        for i in 0 to 20 loop
            if cpl_req_ready = '1' then exit; end if;
            wait until rising_edge(clk);
        end loop;
        check(cpl_req_ready = '1', "T1: cpl_req_ready asserted in IDLE");

        -- Submit completion request
        cpl_req_valid  <= '1';
        cpl_req_cqid   <= x"0001";
        cpl_req_sqid   <= x"0001";
        cpl_req_cid    <= x"0042";
        cpl_req_sqhd   <= x"0003";
        cpl_req_status <= build_cqe_status(SCT_GENERIC, SC_SUCCESS, '0', '0');
        cpl_req_dw0    <= x"AABBCCDD";
        wait until rising_edge(clk);
        cpl_req_valid <= '0';

        -- Wait for DMA request (ST_DMA_REQ)
        for i in 0 to 20 loop
            if dma_req_valid = '1' then exit; end if;
            wait until rising_edge(clk);
        end loop;
        check(dma_req_valid = '1', "T1: DMA request valid");
        -- DMA addr = base + tail * 16 = 0x200000 + 0 = 0x200000
        check(dma_req_addr = x"0000000000200000", "T1: DMA addr = base + 0*16");
        check(dma_req_len = "000001", "T1: DMA len = 1 beat");

        -- Accept DMA request
        dma_req_ready <= '1';
        wait until rising_edge(clk);
        dma_req_ready <= '0';

        -- Wait for DMA data (ST_DMA_DATA)
        for i in 0 to 20 loop
            if dma_data_valid = '1' then exit; end if;
            wait until rising_edge(clk);
        end loop;
        check(dma_data_valid = '1', "T1: DMA data valid");
        check(dma_data_last = '1', "T1: DMA data last (single beat)");

        -- Verify CQE layout: [127:113]=status, [112]=phase, [111:96]=CID,
        -- [95:80]=SQID, [79:64]=SQHD, [63:32]=reserved, [31:0]=DW0
        cqe_v := dma_data;
        check(cqe_v(31 downto 0) = x"AABBCCDD", "T1: CQE DW0");
        check(cqe_v(63 downto 32) = x"00000000", "T1: CQE DW1 (reserved)");
        check(cqe_v(79 downto 64) = x"0003", "T1: CQE SQHD");
        check(cqe_v(95 downto 80) = x"0001", "T1: CQE SQID");
        check(cqe_v(111 downto 96) = x"0042", "T1: CQE CID");
        check(cqe_v(112) = '1', "T1: CQE phase = 1");

        -- Accept DMA data
        dma_data_ready <= '1';
        wait until rising_edge(clk);
        dma_data_ready <= '0';

        -- Wait for tail update (ST_UPDATE)
        for i in 0 to 10 loop
            if cq_tail_update_en = '1' then exit; end if;
            wait until rising_edge(clk);
        end loop;
        check(cq_tail_update_en = '1', "T1: tail update fired");
        check(cq_tail_update_val = x"0001", "T1: new tail = 1");
        check(cq_phase_toggle_en = '0', "T1: no phase toggle (not wrapping)");

        -- Wait for IRQ request (ST_IRQ)
        for i in 0 to 10 loop
            if irq_req_valid = '1' then exit; end if;
            wait until rising_edge(clk);
        end loop;
        check(irq_req_valid = '1', "T1: IRQ request valid");
        check(irq_req_vector = x"0001", "T1: IRQ vector = 1");

        -- Accept IRQ
        irq_req_ready <= '1';
        wait until rising_edge(clk);
        irq_req_ready <= '0';
        wait until rising_edge(clk);
        wait until rising_edge(clk);

        -----------------------------------------------------------------------
        -- Test 2: Phase toggle on CQ wrap
        -- tail=size (0x001F), should wrap to 0 and toggle phase
        -----------------------------------------------------------------------
        report "=== Test 2: Phase toggle on CQ wrap ===" severity note;

        mock_cq_tail  <= x"001F"; -- tail = size = 31
        mock_cq_phase <= '1';

        for i in 0 to 20 loop
            if cpl_req_ready = '1' then exit; end if;
            wait until rising_edge(clk);
        end loop;

        cpl_req_valid  <= '1';
        cpl_req_cqid   <= x"0001";
        cpl_req_sqid   <= x"0001";
        cpl_req_cid    <= x"0043";
        cpl_req_sqhd   <= x"0004";
        cpl_req_status <= build_cqe_status(SCT_GENERIC, SC_SUCCESS, '0', '0');
        cpl_req_dw0    <= x"00000000";
        wait until rising_edge(clk);
        cpl_req_valid <= '0';

        -- Accept DMA request
        for i in 0 to 20 loop
            if dma_req_valid = '1' then exit; end if;
            wait until rising_edge(clk);
        end loop;
        -- DMA addr = base + 0x1F * 16 = 0x200000 + 0x1F0 = 0x2001F0
        check(dma_req_addr = x"00000000002001F0", "T2: DMA addr = base + 31*16");
        dma_req_ready <= '1';
        wait until rising_edge(clk);
        dma_req_ready <= '0';

        -- Accept DMA data
        for i in 0 to 20 loop
            if dma_data_valid = '1' then exit; end if;
            wait until rising_edge(clk);
        end loop;
        dma_data_ready <= '1';
        wait until rising_edge(clk);
        dma_data_ready <= '0';

        -- Check tail update
        for i in 0 to 10 loop
            if cq_tail_update_en = '1' then exit; end if;
            wait until rising_edge(clk);
        end loop;
        check(cq_tail_update_en = '1', "T2: tail update fired");
        check(cq_tail_update_val = x"0000", "T2: tail wraps to 0");
        check(cq_phase_toggle_en = '1', "T2: phase toggle fires on wrap");

        -- Accept IRQ
        for i in 0 to 10 loop
            if irq_req_valid = '1' then exit; end if;
            wait until rising_edge(clk);
        end loop;
        irq_req_ready <= '1';
        wait until rising_edge(clk);
        irq_req_ready <= '0';
        wait until rising_edge(clk);
        wait until rising_edge(clk);

        -----------------------------------------------------------------------
        -- Test 3: Sequential CQEs (3x), verify incrementing DMA addresses
        -----------------------------------------------------------------------
        report "=== Test 3: Sequential CQEs ===" severity note;

        for seq in 0 to 2 loop
            mock_cq_tail <= std_logic_vector(to_unsigned(seq, 16));

            for i in 0 to 20 loop
                if cpl_req_ready = '1' then exit; end if;
                wait until rising_edge(clk);
            end loop;

            cpl_req_valid  <= '1';
            cpl_req_cqid   <= x"0001";
            cpl_req_sqid   <= x"0001";
            cpl_req_cid    <= std_logic_vector(to_unsigned(16#50# + seq, 16));
            cpl_req_sqhd   <= std_logic_vector(to_unsigned(seq + 1, 16));
            cpl_req_status <= build_cqe_status(SCT_GENERIC, SC_SUCCESS, '0', '0');
            cpl_req_dw0    <= (others => '0');
            wait until rising_edge(clk);
            cpl_req_valid <= '0';

            -- Accept DMA request
            for i in 0 to 20 loop
                if dma_req_valid = '1' then exit; end if;
                wait until rising_edge(clk);
            end loop;
            check(dma_req_addr = std_logic_vector(
                to_unsigned(16#200000# + seq * 16, 64)),
                "T3: DMA addr seq " & integer'image(seq));
            dma_req_ready <= '1';
            wait until rising_edge(clk);
            dma_req_ready <= '0';

            -- Accept DMA data
            for i in 0 to 20 loop
                if dma_data_valid = '1' then exit; end if;
                wait until rising_edge(clk);
            end loop;
            dma_data_ready <= '1';
            wait until rising_edge(clk);
            dma_data_ready <= '0';

            -- Accept IRQ
            for i in 0 to 10 loop
                if irq_req_valid = '1' then exit; end if;
                wait until rising_edge(clk);
            end loop;
            irq_req_ready <= '1';
            wait until rising_edge(clk);
            irq_req_ready <= '0';
            wait until rising_edge(clk);
        end loop;

        wait until rising_edge(clk);

        -----------------------------------------------------------------------
        -- Test 4: IRQ disabled (cq_ien='0') - verify ST_IRQ skipped
        -----------------------------------------------------------------------
        report "=== Test 4: IRQ disabled ===" severity note;

        mock_cq_tail  <= x"0000";
        mock_cq_ien   <= '0';

        for i in 0 to 20 loop
            if cpl_req_ready = '1' then exit; end if;
            wait until rising_edge(clk);
        end loop;

        cpl_req_valid  <= '1';
        cpl_req_cqid   <= x"0001";
        cpl_req_sqid   <= x"0001";
        cpl_req_cid    <= x"0060";
        cpl_req_sqhd   <= x"0001";
        cpl_req_status <= build_cqe_status(SCT_GENERIC, SC_SUCCESS, '0', '0');
        cpl_req_dw0    <= (others => '0');
        wait until rising_edge(clk);
        cpl_req_valid <= '0';

        -- Accept DMA request
        for i in 0 to 20 loop
            if dma_req_valid = '1' then exit; end if;
            wait until rising_edge(clk);
        end loop;
        dma_req_ready <= '1';
        wait until rising_edge(clk);
        dma_req_ready <= '0';

        -- Accept DMA data
        for i in 0 to 20 loop
            if dma_data_valid = '1' then exit; end if;
            wait until rising_edge(clk);
        end loop;
        dma_data_ready <= '1';
        wait until rising_edge(clk);
        dma_data_ready <= '0';

        -- Wait for tail update
        for i in 0 to 10 loop
            if cq_tail_update_en = '1' then exit; end if;
            wait until rising_edge(clk);
        end loop;

        -- Should return to IDLE quickly without IRQ
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        wait until rising_edge(clk);

        -- Should be back in IDLE (cpl_req_ready = '1')
        for i in 0 to 10 loop
            if cpl_req_ready = '1' then exit; end if;
            wait until rising_edge(clk);
        end loop;
        check(cpl_req_ready = '1', "T4: back to IDLE without IRQ");
        check(irq_req_valid = '0', "T4: no IRQ request when ien=0");

        mock_cq_ien <= '1'; -- restore

        -----------------------------------------------------------------------
        -- Test 5: IRQ backpressure (delay irq_req_ready 20 cycles)
        -----------------------------------------------------------------------
        report "=== Test 5: IRQ backpressure ===" severity note;

        mock_cq_tail  <= x"0000";

        for i in 0 to 20 loop
            if cpl_req_ready = '1' then exit; end if;
            wait until rising_edge(clk);
        end loop;

        cpl_req_valid  <= '1';
        cpl_req_cqid   <= x"0001";
        cpl_req_sqid   <= x"0001";
        cpl_req_cid    <= x"0070";
        cpl_req_sqhd   <= x"0001";
        cpl_req_status <= build_cqe_status(SCT_GENERIC, SC_SUCCESS, '0', '0');
        cpl_req_dw0    <= (others => '0');
        wait until rising_edge(clk);
        cpl_req_valid <= '0';

        -- Accept DMA request and data quickly
        for i in 0 to 20 loop
            if dma_req_valid = '1' then exit; end if;
            wait until rising_edge(clk);
        end loop;
        dma_req_ready <= '1';
        wait until rising_edge(clk);
        dma_req_ready <= '0';

        for i in 0 to 20 loop
            if dma_data_valid = '1' then exit; end if;
            wait until rising_edge(clk);
        end loop;
        dma_data_ready <= '1';
        wait until rising_edge(clk);
        dma_data_ready <= '0';

        -- Wait for IRQ request
        for i in 0 to 10 loop
            if irq_req_valid = '1' then exit; end if;
            wait until rising_edge(clk);
        end loop;
        check(irq_req_valid = '1', "T5: IRQ valid asserted");

        -- Delay ready for 20 cycles
        for i in 0 to 19 loop
            check(irq_req_valid = '1', "T5: IRQ valid held during backpressure cycle " & integer'image(i));
            wait until rising_edge(clk);
        end loop;

        -- Accept
        irq_req_ready <= '1';
        wait until rising_edge(clk);
        irq_req_ready <= '0';
        wait until rising_edge(clk);
        wait until rising_edge(clk);

        -----------------------------------------------------------------------
        -- Test 6: Invalid CQ (lookup returns invalid)
        -----------------------------------------------------------------------
        report "=== Test 6: Invalid CQ ===" severity note;

        mock_cq_valid <= '0';  -- Mark CQ as invalid

        for i in 0 to 20 loop
            if cpl_req_ready = '1' then exit; end if;
            wait until rising_edge(clk);
        end loop;

        cpl_req_valid  <= '1';
        cpl_req_cqid   <= x"0005"; -- non-existent
        cpl_req_sqid   <= x"0001";
        cpl_req_cid    <= x"0080";
        cpl_req_sqhd   <= x"0001";
        cpl_req_status <= build_cqe_status(SCT_GENERIC, SC_SUCCESS, '0', '0');
        cpl_req_dw0    <= (others => '0');
        wait until rising_edge(clk);
        cpl_req_valid <= '0';
        -- Wait one cycle for FSM to leave IDLE (avoids seeing stale cpl_req_ready)
        wait until rising_edge(clk);

        -- Should return to IDLE without DMA (invalid CQ drops completion)
        for i in 0 to 20 loop
            if cpl_req_ready = '1' then exit; end if;
            wait until rising_edge(clk);
        end loop;
        check(cpl_req_ready = '1', "T6: returned to IDLE after invalid CQ");

        mock_cq_valid <= '1';  -- restore

        -----------------------------------------------------------------------
        -- Test 7: DMA write backpressure (stall dma_data_ready)
        -----------------------------------------------------------------------
        report "=== Test 7: DMA write backpressure ===" severity note;

        mock_cq_tail <= x"0000";

        for i in 0 to 20 loop
            if cpl_req_ready = '1' then exit; end if;
            wait until rising_edge(clk);
        end loop;

        cpl_req_valid  <= '1';
        cpl_req_cqid   <= x"0001";
        cpl_req_sqid   <= x"0001";
        cpl_req_cid    <= x"0090";
        cpl_req_sqhd   <= x"0001";
        cpl_req_status <= build_cqe_status(SCT_GENERIC, SC_SUCCESS, '0', '0');
        cpl_req_dw0    <= x"12345678";
        wait until rising_edge(clk);
        cpl_req_valid <= '0';

        -- Accept DMA request
        for i in 0 to 20 loop
            if dma_req_valid = '1' then exit; end if;
            wait until rising_edge(clk);
        end loop;
        dma_req_ready <= '1';
        wait until rising_edge(clk);
        dma_req_ready <= '0';

        -- Wait for DMA data valid, but don't accept for 15 cycles
        for i in 0 to 20 loop
            if dma_data_valid = '1' then exit; end if;
            wait until rising_edge(clk);
        end loop;
        check(dma_data_valid = '1', "T7: DMA data valid asserted");

        -- Stall for 15 cycles: data must remain valid and stable
        for i in 0 to 14 loop
            check(dma_data_valid = '1', "T7: data valid held cycle " & integer'image(i));
            check(dma_data(31 downto 0) = x"12345678", "T7: data stable cycle " & integer'image(i));
            wait until rising_edge(clk);
        end loop;

        -- Accept
        dma_data_ready <= '1';
        wait until rising_edge(clk);
        dma_data_ready <= '0';

        -- Accept IRQ
        for i in 0 to 10 loop
            if irq_req_valid = '1' then exit; end if;
            wait until rising_edge(clk);
        end loop;
        irq_req_ready <= '1';
        wait until rising_edge(clk);
        irq_req_ready <= '0';
        wait until rising_edge(clk);
        wait until rising_edge(clk);

        report "=== ALL NVME CPL WRITER TESTS PASSED ===" severity note;
        wait for CLK_PERIOD * 2;
        std.env.stop(0);
    end process;

end architecture sim;
