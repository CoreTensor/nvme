-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_axi_burst_splitter.vhd
-- Standard: VHDL-2008
-- Tests for axi_burst_splitter: 4KB boundary splitting, error propagation
--
-- Test cases:
--   1. Aligned 4KB transfer (no splitting, 256 beats at 0x1000-aligned)
--   2. Unaligned address crossing 4KB boundary (2 sub-bursts)
--   3. Large transfer >4KB (multiple splits)
--   4. Single-beat transfer
--   5. Backpressure handling
--   6. AXI error injection (downstream bresp error -> up_error)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tb_axi_burst_splitter is
end entity;

architecture sim of tb_axi_burst_splitter is

    constant CLK_PERIOD  : time := 10 ns;
    constant DATA_BYTES  : positive := 16;
    constant DATA_WIDTH  : positive := 128;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    -- Upstream interface
    signal up_req_valid  : std_logic := '0';
    signal up_req_ready  : std_logic;
    signal up_req_addr   : std_logic_vector(63 downto 0) := (others => '0');
    signal up_req_beats  : std_logic_vector(15 downto 0) := (others => '0');
    signal up_data_valid : std_logic := '0';
    signal up_data_ready : std_logic;
    signal up_data       : std_logic_vector(DATA_WIDTH-1 downto 0) := (others => '0');
    signal up_done       : std_logic;
    signal up_error      : std_logic;

    -- Downstream interface
    signal dn_req_valid  : std_logic;
    signal dn_req_ready  : std_logic := '0';
    signal dn_req_addr   : std_logic_vector(63 downto 0);
    signal dn_req_len    : std_logic_vector(8 downto 0);
    signal dn_data_valid : std_logic;
    signal dn_data_ready : std_logic := '0';
    signal dn_data       : std_logic_vector(DATA_WIDTH-1 downto 0);
    signal dn_data_last  : std_logic;
    signal dn_bresp_valid : std_logic := '0';
    signal dn_bresp_error : std_logic := '0';

    -- Test tracking
    signal burst_count    : natural := 0;
    signal total_beats    : natural := 0;

    procedure check(cond : boolean; msg : string) is
    begin
        assert cond report "FAIL: " & msg severity failure;
    end procedure;

begin

    clk <= not clk after CLK_PERIOD / 2;

    u_dut : entity work.axi_burst_splitter
        generic map (
            G_ADDR_WIDTH => 64,
            G_DATA_BYTES => DATA_BYTES,
            G_MAX_BURST  => 256
        )
        port map (
            clk            => clk,
            rst            => rst,
            up_req_valid   => up_req_valid,
            up_req_ready   => up_req_ready,
            up_req_addr    => up_req_addr,
            up_req_beats   => up_req_beats,
            up_data_valid  => up_data_valid,
            up_data_ready  => up_data_ready,
            up_data        => up_data,
            up_done        => up_done,
            up_error       => up_error,
            dn_req_valid   => dn_req_valid,
            dn_req_ready   => dn_req_ready,
            dn_req_addr    => dn_req_addr,
            dn_req_len     => dn_req_len,
            dn_data_valid  => dn_data_valid,
            dn_data_ready  => dn_data_ready,
            dn_data        => dn_data,
            dn_data_last   => dn_data_last,
            dn_bresp_valid => dn_bresp_valid,
            dn_bresp_error => dn_bresp_error
        );

    stim : process

        -- Helper: accept downstream request, stream data, provide bresp
        procedure serve_burst(
            exp_addr   : std_logic_vector(63 downto 0);
            exp_beats  : natural;
            inject_err : boolean := false
        ) is
        begin
            -- Wait for downstream request
            for i in 0 to 100 loop
                if dn_req_valid = '1' then exit; end if;
                wait until rising_edge(clk);
            end loop;
            check(dn_req_valid = '1', "Downstream request valid");
            check(dn_req_addr = exp_addr, "Downstream addr = " &
                  integer'image(to_integer(unsigned(exp_addr(31 downto 0)))));
            check(unsigned(dn_req_len) = to_unsigned(exp_beats, 9),
                  "Downstream len = " & integer'image(exp_beats));

            -- Accept request
            dn_req_ready <= '1';
            wait until rising_edge(clk);
            dn_req_ready <= '0';

            -- Stream data beats
            dn_data_ready <= '1';
            for beat in 0 to exp_beats - 1 loop
                up_data_valid <= '1';
                up_data <= std_logic_vector(to_unsigned(total_beats + beat + 1, DATA_WIDTH));
                for j in 0 to 100 loop
                    if up_data_ready = '1' and dn_data_valid = '1' and dn_data_ready = '1' then
                        exit;
                    end if;
                    wait until rising_edge(clk);
                end loop;
                check(dn_data_valid = '1', "Data valid on beat " & integer'image(beat));
                if beat = exp_beats - 1 then
                    check(dn_data_last = '1', "Data last on final beat");
                else
                    check(dn_data_last = '0', "Data last=0 on beat " & integer'image(beat));
                end if;
                wait until rising_edge(clk);
            end loop;
            up_data_valid <= '0';
            dn_data_ready <= '0';

            total_beats <= total_beats + exp_beats;
            burst_count <= burst_count + 1;

            -- Provide bresp
            wait until rising_edge(clk);
            dn_bresp_valid <= '1';
            if inject_err then
                dn_bresp_error <= '1';
            else
                dn_bresp_error <= '0';
            end if;
            wait until rising_edge(clk);
            dn_bresp_valid <= '0';
            dn_bresp_error <= '0';
        end procedure;

        -- Helper: start a transfer
        procedure start_transfer(
            addr  : std_logic_vector(63 downto 0);
            beats : natural
        ) is
        begin
            wait until rising_edge(clk);
            up_req_valid <= '1';
            up_req_addr <= addr;
            up_req_beats <= std_logic_vector(to_unsigned(beats, 16));

            for i in 0 to 50 loop
                wait until rising_edge(clk);
                if up_req_ready = '1' and up_req_valid = '1' then exit; end if;
            end loop;
            check(up_req_ready = '1', "Upstream request accepted");
            up_req_valid <= '0';
        end procedure;

        -- Helper: wait for done
        procedure wait_done is
        begin
            for i in 0 to 100 loop
                if up_done = '1' then exit; end if;
                wait until rising_edge(clk);
            end loop;
            check(up_done = '1', "Transfer done asserted");
        end procedure;

    begin
        report "=== AXI Burst Splitter Test ===" severity note;

        rst <= '1'; wait for CLK_PERIOD * 5;
        rst <= '0'; wait for CLK_PERIOD * 3;

        -----------------------------------------------------------------------
        -- Test 1: Aligned 4KB transfer (256 beats * 16B = 4096B, no split)
        -----------------------------------------------------------------------
        report "Test 1: Aligned 4KB (no split)" severity note;
        burst_count <= 0;
        total_beats <= 0;

        start_transfer(x"0000000000001000", 256);  -- 4KB-aligned
        serve_burst(x"0000000000001000", 256);
        wait_done;
        check(up_error = '0', "No error");
        check(burst_count = 1, "Single burst (no split)");
        report "  Aligned 4KB: PASSED" severity note;

        wait for CLK_PERIOD * 5;

        -----------------------------------------------------------------------
        -- Test 2: Unaligned crossing 4KB boundary (2 sub-bursts)
        -- Start at 0xFF0 (offset 0xFF0 in page), 32 beats = 512B
        -- Boundary at 0x1000. Beats to boundary = (4096-0xFF0)/16 = 1 beat
        -- So: burst1 = 1 beat at 0xFF0, burst2 = 31 beats at 0x1000
        -----------------------------------------------------------------------
        report "Test 2: Unaligned crossing 4KB boundary" severity note;
        burst_count <= 0;
        total_beats <= 0;

        start_transfer(x"0000000000000FF0", 32);
        serve_burst(x"0000000000000FF0", 1);     -- 1 beat before boundary
        serve_burst(x"0000000000001000", 31);     -- 31 beats after boundary
        wait_done;
        check(up_error = '0', "No error");
        check(burst_count = 2, "Two bursts (split at 4KB boundary)");
        report "  Unaligned crossing: PASSED" severity note;

        wait for CLK_PERIOD * 5;

        -----------------------------------------------------------------------
        -- Test 3: Large transfer >4KB (multiple 4KB pages)
        -- Start at 0x2000 (aligned), 512 beats = 8KB -> 2 bursts of 256
        -----------------------------------------------------------------------
        report "Test 3: Large transfer >4KB" severity note;
        burst_count <= 0;
        total_beats <= 0;

        start_transfer(x"0000000000002000", 512);
        serve_burst(x"0000000000002000", 256);    -- First 4KB page
        serve_burst(x"0000000000003000", 256);    -- Second 4KB page
        wait_done;
        check(up_error = '0', "No error");
        check(burst_count = 2, "Two bursts (two 4KB pages)");
        report "  Large transfer: PASSED" severity note;

        wait for CLK_PERIOD * 5;

        -----------------------------------------------------------------------
        -- Test 4: Single-beat transfer (no split needed)
        -----------------------------------------------------------------------
        report "Test 4: Single-beat transfer" severity note;
        burst_count <= 0;
        total_beats <= 0;

        start_transfer(x"0000000000000800", 1);
        serve_burst(x"0000000000000800", 1);
        wait_done;
        check(up_error = '0', "No error");
        check(burst_count = 1, "Single burst");
        report "  Single-beat: PASSED" severity note;

        wait for CLK_PERIOD * 5;

        -----------------------------------------------------------------------
        -- Test 5: Backpressure (downstream stalls mid-burst)
        -----------------------------------------------------------------------
        report "Test 5: Backpressure" severity note;
        burst_count <= 0;
        total_beats <= 0;

        start_transfer(x"0000000000004000", 4);

        -- Wait for downstream request
        for i in 0 to 100 loop
            if dn_req_valid = '1' then exit; end if;
            wait until rising_edge(clk);
        end loop;
        dn_req_ready <= '1';
        wait until rising_edge(clk);
        dn_req_ready <= '0';

        -- Stream 2 beats, then stall, then resume
        dn_data_ready <= '1';
        for beat in 0 to 1 loop
            up_data_valid <= '1';
            up_data <= std_logic_vector(to_unsigned(beat + 1, DATA_WIDTH));
            for j in 0 to 100 loop
                if up_data_ready = '1' and dn_data_valid = '1' then exit; end if;
                wait until rising_edge(clk);
            end loop;
            wait until rising_edge(clk);
        end loop;

        -- Stall: deassert ready
        dn_data_ready <= '0';
        wait for CLK_PERIOD * 10;

        -- Resume
        dn_data_ready <= '1';
        for beat in 2 to 3 loop
            up_data_valid <= '1';
            up_data <= std_logic_vector(to_unsigned(beat + 1, DATA_WIDTH));
            for j in 0 to 100 loop
                if up_data_ready = '1' and dn_data_valid = '1' then exit; end if;
                wait until rising_edge(clk);
            end loop;
            if beat = 3 then
                check(dn_data_last = '1', "BP: last on final beat");
            end if;
            wait until rising_edge(clk);
        end loop;
        up_data_valid <= '0';
        dn_data_ready <= '0';

        -- Provide bresp
        wait until rising_edge(clk);
        dn_bresp_valid <= '1';
        dn_bresp_error <= '0';
        wait until rising_edge(clk);
        dn_bresp_valid <= '0';

        wait_done;
        check(up_error = '0', "No error after backpressure");
        report "  Backpressure: PASSED" severity note;

        wait for CLK_PERIOD * 5;

        -----------------------------------------------------------------------
        -- Test 6: Error injection (bresp error -> up_error)
        -----------------------------------------------------------------------
        report "Test 6: AXI error injection" severity note;
        burst_count <= 0;
        total_beats <= 0;

        start_transfer(x"0000000000005000", 4);
        serve_burst(x"0000000000005000", 4, inject_err => true);
        wait_done;
        check(up_error = '1', "Error propagated from bresp");
        report "  Error injection: PASSED" severity note;

        report "=== ALL AXI BURST SPLITTER TESTS PASSED ===" severity note;
        wait for CLK_PERIOD * 10;
        std.env.stop(0);
    end process;

end architecture sim;
