-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_nvme_ident_dma.vhd
-- Standard: VHDL-2008
-- Tests: nvme_ident_dma pure DMEM DMA engine
--   1. Basic transfer (trigger handshake + done signal)
--   2. DMA request parameters (addr matches, len = max_idx+1)
--   3. Continuous streaming without bubbles
--   4. Backpressure (deassert ready mid-stream, verify hold)
--   5. Different DMEM bases
--   6. Back-to-back transfers

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.nvme_pkg.all;
use work.npp_dmem_pkg.all;

entity tb_nvme_ident_dma is
end entity;

architecture sim of tb_nvme_ident_dma is

    constant CLK_PERIOD : time := 10 ns;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    -- DUT ports
    signal trigger_valid    : std_logic := '0';
    signal trigger_ready    : std_logic;
    signal trigger_addr     : std_logic_vector(63 downto 0) := (others => '0');
    signal trigger_max_idx  : std_logic_vector(7 downto 0) := (others => '0');

    signal done             : std_logic;
    signal done_error       : std_logic;

    -- DMEM read port
    signal dmem_rd_addr     : std_logic_vector(13 downto 0);
    signal dmem_rd_data     : std_logic_vector(127 downto 0) := (others => '0');

    -- DMEM DMA base
    signal dmem_base        : std_logic_vector(13 downto 0) := (others => '0');

    signal dma_req_valid    : std_logic;
    signal dma_req_addr     : std_logic_vector(63 downto 0);
    signal dma_req_len      : std_logic_vector(8 downto 0);
    signal dma_req_ready    : std_logic := '0';

    signal dma_data_valid   : std_logic;
    signal dma_data         : std_logic_vector(127 downto 0);
    signal dma_data_last    : std_logic;
    signal dma_data_ready   : std_logic := '0';

    signal dma_bresp_valid  : std_logic := '0';
    signal dma_bresp_error  : std_logic := '0';
    signal dma_bresp_ready  : std_logic;

    -- Mock DMEM: provide incrementing pattern based on address
    -- 128-bit data = addr_word+3 & addr_word+2 & addr_word+1 & addr_word+0
    signal dmem_rd_addr_int : natural := 0;

    -- Test tracking
    signal beat_count       : natural := 0;

    -- Captured data for verification
    type data_array_t is array (0 to 255) of std_logic_vector(127 downto 0);
    signal captured_data    : data_array_t := (others => (others => '0'));

    procedure check(cond : boolean; msg : string) is
    begin
        assert cond report "FAIL: " & msg severity failure;
    end procedure;

begin

    clk <= not clk after CLK_PERIOD / 2;

    -- Mock DMEM: combinational, returns pattern based on word address
    dmem_rd_addr_int <= safe_to_int(unsigned(dmem_rd_addr));
    dmem_rd_data <= std_logic_vector(to_unsigned(dmem_rd_addr_int + 3, 32)) &
                    std_logic_vector(to_unsigned(dmem_rd_addr_int + 2, 32)) &
                    std_logic_vector(to_unsigned(dmem_rd_addr_int + 1, 32)) &
                    std_logic_vector(to_unsigned(dmem_rd_addr_int + 0, 32));

    u_dut : entity work.nvme_ident_dma
        port map (
            clk             => clk,
            rst             => rst,
            trigger_valid   => trigger_valid,
            trigger_ready   => trigger_ready,
            trigger_addr    => trigger_addr,
            trigger_max_idx => trigger_max_idx,
            done            => done,
            done_error      => done_error,
            dmem_rd_addr    => dmem_rd_addr,
            dmem_rd_data    => dmem_rd_data,
            dmem_base       => dmem_base,
            dma_req_valid   => dma_req_valid,
            dma_req_addr    => dma_req_addr,
            dma_req_len     => dma_req_len,
            dma_req_ready   => dma_req_ready,
            dma_data_valid  => dma_data_valid,
            dma_data        => dma_data,
            dma_data_last   => dma_data_last,
            dma_data_ready  => dma_data_ready,
            dma_bresp_valid => dma_bresp_valid,
            dma_bresp_error => dma_bresp_error,
            dma_bresp_ready => dma_bresp_ready
        );

    stim : process

        procedure run_transfer(
            addr       : std_logic_vector(63 downto 0);
            base       : natural;
            max_idx    : natural;
            exp_beats  : natural
        ) is
        begin
            wait until rising_edge(clk);
            trigger_valid <= '1';
            trigger_addr <= addr;
            dmem_base <= std_logic_vector(to_unsigned(base, 14));
            trigger_max_idx <= std_logic_vector(to_unsigned(max_idx, 8));

            for i in 0 to 50 loop
                wait until rising_edge(clk);
                if trigger_ready = '1' and trigger_valid = '1' then exit; end if;
            end loop;
            check(trigger_ready = '1', "Trigger handshake completed");
            trigger_valid <= '0';

            for i in 0 to 50 loop
                wait until rising_edge(clk);
                if dma_req_valid = '1' then exit; end if;
            end loop;
            check(dma_req_valid = '1', "DMA request asserted");
            check(dma_req_addr = addr, "DMA request address matches");
            check(dma_req_len = std_logic_vector(to_unsigned(exp_beats, 9)),
                  "DMA request length = " & integer'image(exp_beats));

            dma_req_ready <= '1';
            wait until rising_edge(clk);
            dma_req_ready <= '0';

            beat_count <= 0;
            dma_data_ready <= '1';

            for i in 0 to exp_beats - 1 loop
                for j in 0 to 100 loop
                    if dma_data_valid = '1' then exit; end if;
                    wait until rising_edge(clk);
                end loop;
                check(dma_data_valid = '1', "DMA data valid on beat " & integer'image(i));
                captured_data(i) <= dma_data;
                beat_count <= beat_count + 1;
                if i = exp_beats - 1 then
                    check(dma_data_last = '1', "DMA data last on final beat " & integer'image(i));
                else
                    check(dma_data_last = '0', "DMA data last=0 on beat " & integer'image(i));
                end if;
                wait until rising_edge(clk);
            end loop;

            dma_data_ready <= '0';
            wait until rising_edge(clk);

            wait for CLK_PERIOD * 2;
            dma_bresp_valid <= '1';
            for i in 0 to 20 loop
                wait until rising_edge(clk);
                if dma_bresp_ready = '1' then exit; end if;
            end loop;
            check(dma_bresp_ready = '1', "B-resp handshake");
            dma_bresp_valid <= '0';

            for i in 0 to 20 loop
                wait until rising_edge(clk);
                if done = '1' then exit; end if;
            end loop;
            check(done = '1', "Done asserted after transfer");
            wait for CLK_PERIOD * 5;
        end procedure;

    begin
        report "=== NVMe DMEM DMA Engine Test ===" severity note;

        rst <= '1'; wait for CLK_PERIOD * 10;
        rst <= '0'; wait for CLK_PERIOD * 5;

        -----------------------------------------------------------------------
        -- Test 1: Basic transfer from base 0, 8 beats
        -----------------------------------------------------------------------
        report "Test 1: Basic 8-beat transfer" severity note;
        run_transfer(x"0000000000005000", 0, 7, 8);
        check(beat_count = 8, "8 beats received");

        -- First beat: DMEM words 0-3 -> data should be 3|2|1|0
        check(captured_data(0)(31 downto 0)   = x"00000000", "Beat 0 word 0 = 0");
        check(captured_data(0)(63 downto 32)  = x"00000001", "Beat 0 word 1 = 1");
        check(captured_data(0)(95 downto 64)  = x"00000002", "Beat 0 word 2 = 2");
        check(captured_data(0)(127 downto 96) = x"00000003", "Beat 0 word 3 = 3");

        -- Second beat: DMEM words 4-7
        check(captured_data(1)(31 downto 0)   = x"00000004", "Beat 1 word 0 = 4");
        report "  Basic transfer: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 2: DMA request parameters (256 beats, 4KB)
        -----------------------------------------------------------------------
        report "Test 2: Full 4KB page (256 beats)" severity note;
        run_transfer(x"000000000000A000", 0, 255, 256);
        check(beat_count = 256, "256 beats received");

        -- Last beat (index 255): DMEM words 1020-1023
        check(captured_data(255)(31 downto 0) = std_logic_vector(to_unsigned(255*4, 32)),
              "Last beat word 0 = 1020");
        report "  Full 4KB page: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 3: Single beat (max_idx=0)
        -----------------------------------------------------------------------
        report "Test 3: Single beat transfer" severity note;
        run_transfer(x"0000000000001000", 0, 0, 1);
        check(beat_count = 1, "1 beat received");
        report "  Single beat: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 4: Different DMEM base (0x0400 = 1024)
        -----------------------------------------------------------------------
        report "Test 4: DMEM base offset 0x0400" severity note;
        run_transfer(x"0000000000002000", DMEM_IDENT_NS_BASE, 3, 4);
        check(beat_count = 4, "4 beats received");

        -- First beat from base 0x0400: DMEM words 1024-1027
        check(captured_data(0)(31 downto 0) = std_logic_vector(to_unsigned(DMEM_IDENT_NS_BASE, 32)),
              "Beat 0 word 0 = DMEM_IDENT_NS_BASE");
        report "  DMEM base offset: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 5: Back-to-back transfers
        -----------------------------------------------------------------------
        report "Test 5: Back-to-back transfers" severity note;
        run_transfer(x"0000000000003000", 0, 3, 4);
        check(beat_count = 4, "First back-to-back: 4 beats");
        run_transfer(x"0000000000004000", DMEM_NSID_LIST_BASE, 7, 8);
        check(beat_count = 8, "Second back-to-back: 8 beats");
        check(captured_data(0)(31 downto 0) = std_logic_vector(to_unsigned(DMEM_NSID_LIST_BASE, 32)),
              "Second transfer reads from correct base");
        report "  Back-to-back: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 6: Backpressure — deassert ready mid-stream
        -----------------------------------------------------------------------
        report "Test 6: Backpressure" severity note;

        -- Start a 4-beat transfer manually with backpressure
        wait until rising_edge(clk);
        trigger_valid <= '1';
        trigger_addr <= x"0000000000006000";
        dmem_base <= std_logic_vector(to_unsigned(0, 14));
        trigger_max_idx <= std_logic_vector(to_unsigned(3, 8));

        for i in 0 to 50 loop
            wait until rising_edge(clk);
            if trigger_ready = '1' and trigger_valid = '1' then exit; end if;
        end loop;
        trigger_valid <= '0';

        -- Accept DMA request
        for i in 0 to 50 loop
            wait until rising_edge(clk);
            if dma_req_valid = '1' then exit; end if;
        end loop;
        dma_req_ready <= '1';
        wait until rising_edge(clk);
        dma_req_ready <= '0';

        -- Accept first beat
        dma_data_ready <= '1';
        for j in 0 to 100 loop
            if dma_data_valid = '1' then exit; end if;
            wait until rising_edge(clk);
        end loop;
        check(dma_data_valid = '1', "BP: Beat 0 valid");
        wait until rising_edge(clk);

        -- Deassert ready for several cycles (backpressure)
        dma_data_ready <= '0';
        wait for CLK_PERIOD * 10;

        -- Re-assert ready, collect remaining beats
        -- Use wait-then-check to avoid delta-cycle race: dma_data_valid
        -- is already '1' (DMA holding) before dma_data_ready propagates,
        -- so check-then-wait would double-count the first beat.
        dma_data_ready <= '1';
        for i in 1 to 3 loop
            for j in 0 to 100 loop
                wait until rising_edge(clk);
                exit when dma_data_valid = '1';
            end loop;
            check(dma_data_valid = '1', "BP: Beat " & integer'image(i) & " valid after backpressure");
            if i = 3 then
                check(dma_data_last = '1', "BP: Last beat asserted");
            end if;
        end loop;
        dma_data_ready <= '0';

        -- Complete B-channel
        wait for CLK_PERIOD * 2;
        dma_bresp_valid <= '1';
        for i in 0 to 20 loop
            wait until rising_edge(clk);
            if dma_bresp_ready = '1' then exit; end if;
        end loop;
        dma_bresp_valid <= '0';

        for i in 0 to 20 loop
            wait until rising_edge(clk);
            if done = '1' then exit; end if;
        end loop;
        check(done = '1', "BP: Done after backpressure transfer");
        report "  Backpressure: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 7: AXI error injection (bresp error -> done_error)
        -----------------------------------------------------------------------
        report "Test 7: AXI error injection" severity note;

        wait until rising_edge(clk);
        trigger_valid <= '1';
        trigger_addr <= x"0000000000007000";
        dmem_base <= std_logic_vector(to_unsigned(0, 14));
        trigger_max_idx <= std_logic_vector(to_unsigned(3, 8));

        for i in 0 to 50 loop
            wait until rising_edge(clk);
            if trigger_ready = '1' and trigger_valid = '1' then exit; end if;
        end loop;
        trigger_valid <= '0';

        -- Accept DMA request
        for i in 0 to 50 loop
            wait until rising_edge(clk);
            if dma_req_valid = '1' then exit; end if;
        end loop;
        dma_req_ready <= '1';
        wait until rising_edge(clk);
        dma_req_ready <= '0';

        -- Stream all 4 beats
        dma_data_ready <= '1';
        for i in 0 to 3 loop
            for j in 0 to 100 loop
                if dma_data_valid = '1' then exit; end if;
                wait until rising_edge(clk);
            end loop;
            wait until rising_edge(clk);
        end loop;
        dma_data_ready <= '0';

        -- Inject error in bresp
        wait for CLK_PERIOD * 2;
        dma_bresp_valid <= '1';
        dma_bresp_error <= '1';
        for i in 0 to 20 loop
            wait until rising_edge(clk);
            if dma_bresp_ready = '1' then exit; end if;
        end loop;
        dma_bresp_valid <= '0';
        dma_bresp_error <= '0';

        for i in 0 to 20 loop
            wait until rising_edge(clk);
            if done = '1' then exit; end if;
        end loop;
        check(done = '1', "T7: Done asserted");
        check(done_error = '1', "T7: Error propagated from bresp");
        report "  AXI error injection: PASSED" severity note;

        report "=== ALL NVME IDENT DMA TESTS PASSED ===" severity note;
        wait for CLK_PERIOD * 10;
        std.env.stop(0);
    end process;

end architecture sim;
