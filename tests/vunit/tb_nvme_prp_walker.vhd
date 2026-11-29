-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_nvme_prp_walker.vhd
-- Standard: VHDL-2008
-- Unit test for nvme_prp_walker: single-page, two-page, multi-page PRP list

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.nvme_pkg.all;

entity tb_nvme_prp_walker is
end entity;

architecture sim of tb_nvme_prp_walker is

    constant CLK_PERIOD : time := 10 ns;
    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    signal mps : std_logic_vector(3 downto 0) := "0000"; -- 4KB pages

    signal walk_start  : std_logic := '0';
    signal walk_prp1   : std_logic_vector(63 downto 0) := (others => '0');
    signal walk_prp2   : std_logic_vector(63 downto 0) := (others => '0');
    signal walk_length : std_logic_vector(31 downto 0) := (others => '0');
    signal walk_ready  : std_logic;

    signal seg_valid : std_logic;
    signal seg_addr  : std_logic_vector(63 downto 0);
    signal seg_len   : std_logic_vector(15 downto 0);
    signal seg_last  : std_logic;
    signal seg_ready : std_logic := '0';

    signal dma_req_valid : std_logic;
    signal dma_req_addr  : std_logic_vector(63 downto 0);
    signal dma_req_len   : std_logic_vector(5 downto 0);
    signal dma_req_ready : std_logic := '0';

    signal dma_data_valid : std_logic := '0';
    signal dma_data       : std_logic_vector(127 downto 0) := (others => '0');
    signal dma_data_last  : std_logic := '0';
    signal dma_data_ready : std_logic;

    procedure check(cond : boolean; msg : string) is
    begin
        assert cond report "FAIL: " & msg severity failure;
    end procedure;

begin

    clk <= not clk after CLK_PERIOD / 2;

    dut : entity work.nvme_prp_walker
        port map (
            clk => clk, rst => rst,
            mps => mps,
            walk_start => walk_start, walk_prp1 => walk_prp1,
            walk_prp2 => walk_prp2, walk_length => walk_length,
            walk_ready => walk_ready,
            seg_valid => seg_valid, seg_addr => seg_addr,
            seg_len => seg_len, seg_last => seg_last,
            seg_ready => seg_ready,
            dma_req_valid => dma_req_valid, dma_req_addr => dma_req_addr,
            dma_req_len => dma_req_len, dma_req_ready => dma_req_ready,
            dma_data_valid => dma_data_valid, dma_data => dma_data,
            dma_data_last => dma_data_last, dma_data_ready => dma_data_ready
        );

    stim : process
    begin
        rst <= '1';
        wait for CLK_PERIOD * 3;
        rst <= '0';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------------
        -- Test 1: Single-page transfer (fits in PRP1 only)
        -- PRP1=0x1000, length=512 bytes -> one segment
        -----------------------------------------------------------------------
        report "=== Test 1: Single-page (PRP1 only) ===" severity note;
        check(walk_ready = '1', "Walker ready initially");

        walk_prp1 <= x"0000000000001000";
        walk_prp2 <= (others => '0');
        walk_length <= x"00000200";  -- 512 bytes
        walk_start <= '1';
        wait for CLK_PERIOD;
        walk_start <= '0';

        -- Wait for segment output
        for i in 0 to 20 loop
            if seg_valid = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(seg_valid = '1', "T1: segment valid");
        check(seg_addr = x"0000000000001000", "T1: segment address = PRP1");
        check(seg_len = x"0200", "T1: segment length = 512");
        check(seg_last = '1', "T1: segment is last");

        -- Accept segment
        seg_ready <= '1';
        wait for CLK_PERIOD;
        seg_ready <= '0';
        wait for CLK_PERIOD * 2;

        check(walk_ready = '1', "T1: walker back to ready");

        -----------------------------------------------------------------------
        -- Test 2: Two-page transfer (PRP1 + PRP2 direct)
        -- PRP1=0x1000 (page-aligned, 4KB from PRP1), PRP2=0x5000, length=8192
        -- -> segment1: 0x1000, 4096 bytes
        -- -> segment2: 0x5000, 4096 bytes (PRP2 direct, <= page_size)
        -----------------------------------------------------------------------
        report "=== Test 2: Two-page (PRP1+PRP2 direct) ===" severity note;
        walk_prp1 <= x"0000000000001000";
        walk_prp2 <= x"0000000000005000";
        walk_length <= x"00002000";  -- 8192 bytes
        walk_start <= '1';
        wait for CLK_PERIOD;
        walk_start <= '0';

        -- First segment: PRP1, 4096 bytes
        for i in 0 to 20 loop
            if seg_valid = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(seg_valid = '1', "T2: seg1 valid");
        check(seg_addr = x"0000000000001000", "T2: seg1 addr = PRP1");
        check(seg_len = x"1000", "T2: seg1 len = 4096");
        check(seg_last = '0', "T2: seg1 not last");
        seg_ready <= '1';
        wait for CLK_PERIOD;
        seg_ready <= '0';

        -- Second segment: PRP2, 4096 bytes
        for i in 0 to 20 loop
            if seg_valid = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(seg_valid = '1', "T2: seg2 valid");
        check(seg_addr = x"0000000000005000", "T2: seg2 addr = PRP2");
        check(seg_len = x"1000", "T2: seg2 len = 4096");
        check(seg_last = '1', "T2: seg2 is last");
        seg_ready <= '1';
        wait for CLK_PERIOD;
        seg_ready <= '0';
        wait for CLK_PERIOD * 2;

        check(walk_ready = '1', "T2: walker back to ready");

        -----------------------------------------------------------------------
        -- Test 3: Multi-page with PRP list fetch
        -- PRP1=0x1000, PRP2=0xA000 (PRP list pointer), length=16384 (4 pages)
        -- PRP list at 0xA000 contains 3 PRPs: 0x2000, 0x3000, 0x4000
        -----------------------------------------------------------------------
        report "=== Test 3: Multi-page with PRP list ===" severity note;
        walk_prp1 <= x"0000000000001000";
        walk_prp2 <= x"000000000000A000";
        walk_length <= x"00004000";  -- 16384 bytes (4 pages)
        walk_start <= '1';
        wait for CLK_PERIOD;
        walk_start <= '0';

        -- First segment from PRP1: 0x1000, 4096 bytes
        for i in 0 to 20 loop
            if seg_valid = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(seg_valid = '1', "T3: seg1 valid");
        check(seg_addr = x"0000000000001000", "T3: seg1 addr = PRP1");
        check(seg_last = '0', "T3: seg1 not last");
        seg_ready <= '1';
        wait for CLK_PERIOD;
        seg_ready <= '0';

        -- Walker should request DMA to fetch PRP list at PRP2
        for i in 0 to 20 loop
            if dma_req_valid = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(dma_req_valid = '1', "T3: DMA request for PRP list");
        check(dma_req_addr = x"000000000000A000", "T3: DMA addr = PRP2");

        -- Accept DMA request
        dma_req_ready <= '1';
        wait for CLK_PERIOD;
        dma_req_ready <= '0';

        -- Wait for DUT to assert dma_data_ready
        for i in 0 to 20 loop
            if dma_data_ready = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;

        -- Provide PRP list data (4 beats of 128 bits = 8 PRPs)
        -- Beat 0: PRP[0]=0x2000, PRP[1]=0x3000
        dma_data <= x"0000000000003000" & x"0000000000002000";
        dma_data_valid <= '1';
        dma_data_last <= '0';
        wait for CLK_PERIOD;

        -- Beat 1: PRP[2]=0x4000, PRP[3]=0x0 (unused)
        dma_data <= x"0000000000000000" & x"0000000000004000";
        dma_data_last <= '0';
        wait for CLK_PERIOD;

        -- Beat 2: zeros
        dma_data <= (others => '0');
        dma_data_last <= '0';
        wait for CLK_PERIOD;

        -- Beat 3: zeros, last
        dma_data <= (others => '0');
        dma_data_last <= '1';
        wait for CLK_PERIOD;
        dma_data_valid <= '0';
        dma_data_last <= '0';

        -- Segments from PRP list
        -- Seg 2: 0x2000, 4096 bytes
        for i in 0 to 50 loop
            if seg_valid = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(seg_valid = '1', "T3: seg2 valid");
        check(seg_addr = x"0000000000002000", "T3: seg2 addr");
        check(seg_last = '0', "T3: seg2 not last");
        seg_ready <= '1';
        wait for CLK_PERIOD;
        seg_ready <= '0';

        -- Seg 3: 0x3000, 4096 bytes
        for i in 0 to 50 loop
            if seg_valid = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(seg_valid = '1', "T3: seg3 valid");
        check(seg_addr = x"0000000000003000", "T3: seg3 addr");
        check(seg_last = '0', "T3: seg3 not last");
        seg_ready <= '1';
        wait for CLK_PERIOD;
        seg_ready <= '0';

        -- Seg 4: 0x4000, 4096 bytes, last
        for i in 0 to 50 loop
            if seg_valid = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(seg_valid = '1', "T3: seg4 valid");
        check(seg_addr = x"0000000000004000", "T3: seg4 addr");
        check(seg_last = '1', "T3: seg4 is last");
        seg_ready <= '1';
        wait for CLK_PERIOD;
        seg_ready <= '0';
        wait for CLK_PERIOD * 2;

        check(walk_ready = '1', "T3: walker back to ready");

        -----------------------------------------------------------------------
        -- Test 4: Non-aligned PRP1 (offset within page)
        -- PRP1=0x1800 (offset 0x800 within 4KB page)
        -- First segment should be 2048B (remainder of page), second 4096B
        -- length=6144 (2048 + 4096)
        -----------------------------------------------------------------------
        report "=== Test 4: Non-aligned PRP1 ===" severity note;

        walk_prp1 <= x"0000000000001800"; -- 0x800 offset within page
        walk_prp2 <= x"0000000000005000"; -- PRP2 direct (second page)
        walk_length <= x"00001800"; -- 6144 bytes
        walk_start <= '1';
        wait for CLK_PERIOD;
        walk_start <= '0';

        -- First segment: PRP1=0x1800, length = 4096 - 0x800 = 2048
        for i in 0 to 20 loop
            if seg_valid = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(seg_valid = '1', "T4: seg1 valid");
        check(seg_addr = x"0000000000001800", "T4: seg1 addr");
        check(seg_len = x"0800", "T4: seg1 len = 2048 (page remainder)");
        check(seg_last = '0', "T4: seg1 not last");
        seg_ready <= '1';
        wait for CLK_PERIOD;
        seg_ready <= '0';

        -- Second segment: PRP2=0x5000, length = 4096
        for i in 0 to 20 loop
            if seg_valid = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(seg_valid = '1', "T4: seg2 valid");
        check(seg_addr = x"0000000000005000", "T4: seg2 addr");
        check(seg_len = x"1000", "T4: seg2 len = 4096");
        check(seg_last = '1', "T4: seg2 is last");
        seg_ready <= '1';
        wait for CLK_PERIOD;
        seg_ready <= '0';
        wait for CLK_PERIOD * 2;

        check(walk_ready = '1', "T4: walker back to ready");

        -----------------------------------------------------------------------
        -- Test 5: MPS=1 (8KB pages)
        -- PRP1=0x2000 (8KB aligned), PRP2=0x6000, length=16384 (2 * 8KB)
        -----------------------------------------------------------------------
        report "=== Test 5: MPS=1 (8KB pages) ===" severity note;

        mps <= "0001"; -- 8KB pages

        walk_prp1 <= x"0000000000002000"; -- 8KB aligned
        walk_prp2 <= x"0000000000006000"; -- direct PRP2
        walk_length <= x"00004000"; -- 16384 bytes (2 * 8KB)
        walk_start <= '1';
        wait for CLK_PERIOD;
        walk_start <= '0';

        -- First segment: PRP1, 8192 bytes
        for i in 0 to 20 loop
            if seg_valid = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(seg_valid = '1', "T5: seg1 valid");
        check(seg_addr = x"0000000000002000", "T5: seg1 addr");
        check(seg_len = x"2000", "T5: seg1 len = 8192");
        check(seg_last = '0', "T5: seg1 not last");
        seg_ready <= '1';
        wait for CLK_PERIOD;
        seg_ready <= '0';

        -- Second segment: PRP2, 8192 bytes
        for i in 0 to 20 loop
            if seg_valid = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(seg_valid = '1', "T5: seg2 valid");
        check(seg_addr = x"0000000000006000", "T5: seg2 addr");
        check(seg_len = x"2000", "T5: seg2 len = 8192");
        check(seg_last = '1', "T5: seg2 is last");
        seg_ready <= '1';
        wait for CLK_PERIOD;
        seg_ready <= '0';
        wait for CLK_PERIOD * 2;

        check(walk_ready = '1', "T5: walker back to ready");
        mps <= "0000"; -- restore to 4KB

        -----------------------------------------------------------------------
        -- Test 6: PRP list chain (2 list fetches)
        -- PRP1=0x1000, PRP2=0xA000 (PRP list), length=49152 (12 * 4KB)
        -- First PRP list at 0xA000: 7 data PRPs + 1 chain pointer to 0xB000
        -- Second PRP list at 0xB000: 4 data PRPs
        -- Total: PRP1 (1 page) + 7 data PRPs + 4 data PRPs = 12 pages
        -----------------------------------------------------------------------
        report "=== Test 6: PRP list chain ===" severity note;

        walk_prp1 <= x"0000000000001000";
        walk_prp2 <= x"000000000000A000";
        walk_length <= x"0000C000"; -- 49152 bytes (12 pages)
        walk_start <= '1';
        wait for CLK_PERIOD;
        walk_start <= '0';

        -- First segment from PRP1: 0x1000, 4096 bytes
        for i in 0 to 20 loop
            if seg_valid = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(seg_valid = '1', "T6: seg1 valid (PRP1)");
        check(seg_addr = x"0000000000001000", "T6: seg1 addr");
        check(seg_last = '0', "T6: seg1 not last");
        seg_ready <= '1';
        wait for CLK_PERIOD;
        seg_ready <= '0';

        -- Walker fetches first PRP list at 0xA000
        for i in 0 to 20 loop
            if dma_req_valid = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(dma_req_valid = '1', "T6: DMA req for PRP list 1");
        check(dma_req_addr = x"000000000000A000", "T6: DMA addr = PRP2");

        dma_req_ready <= '1';
        wait for CLK_PERIOD;
        dma_req_ready <= '0';

        for i in 0 to 20 loop
            if dma_data_ready = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;

        -- First PRP list: 7 data PRPs + chain pointer to 0xB000
        -- Beat 0: PRP[0]=0x2000, PRP[1]=0x3000
        dma_data <= x"0000000000003000" & x"0000000000002000";
        dma_data_valid <= '1';
        dma_data_last <= '0';
        wait for CLK_PERIOD;
        -- Beat 1: PRP[2]=0x4000, PRP[3]=0x5000
        dma_data <= x"0000000000005000" & x"0000000000004000";
        wait for CLK_PERIOD;
        -- Beat 2: PRP[4]=0x6000, PRP[5]=0x7000
        dma_data <= x"0000000000007000" & x"0000000000006000";
        wait for CLK_PERIOD;
        -- Beat 3: PRP[6]=0x8000, PRP[7]=0xB000 (chain pointer!)
        dma_data <= x"000000000000B000" & x"0000000000008000";
        dma_data_last <= '1';
        wait for CLK_PERIOD;
        dma_data_valid <= '0';
        dma_data_last <= '0';

        -- Consume 7 data segments from first PRP list: 0x2000..0x8000
        for seg_idx in 0 to 6 loop
            for i in 0 to 50 loop
                if seg_valid = '1' then exit; end if;
                wait for CLK_PERIOD;
            end loop;
            check(seg_valid = '1', "T6: list1 seg " & integer'image(seg_idx) & " valid");
            check(seg_addr = std_logic_vector(to_unsigned(16#2000# + seg_idx * 16#1000#, 64)),
                  "T6: list1 seg " & integer'image(seg_idx) & " addr");
            check(seg_last = '0', "T6: list1 seg " & integer'image(seg_idx) & " not last");
            seg_ready <= '1';
            wait for CLK_PERIOD;
            seg_ready <= '0';
        end loop;

        -- Walker should chain: fetch second PRP list at 0xB000
        for i in 0 to 20 loop
            if dma_req_valid = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(dma_req_valid = '1', "T6: DMA req for PRP list 2 (chain)");
        check(dma_req_addr = x"000000000000B000", "T6: chain addr = 0xB000");

        dma_req_ready <= '1';
        wait for CLK_PERIOD;
        dma_req_ready <= '0';

        for i in 0 to 20 loop
            if dma_data_ready = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;

        -- Second PRP list: 4 data PRPs
        -- Beat 0: PRP[0]=0x9000, PRP[1]=0xC000
        dma_data <= x"000000000000C000" & x"0000000000009000";
        dma_data_valid <= '1';
        dma_data_last <= '0';
        wait for CLK_PERIOD;
        -- Beat 1: PRP[2]=0xD000, PRP[3]=0xE000
        dma_data <= x"000000000000E000" & x"000000000000D000";
        wait for CLK_PERIOD;
        -- Beat 2: zeros
        dma_data <= (others => '0');
        wait for CLK_PERIOD;
        -- Beat 3: zeros, last
        dma_data_last <= '1';
        wait for CLK_PERIOD;
        dma_data_valid <= '0';
        dma_data_last <= '0';

        -- Consume 4 data segments from second PRP list
        for seg_idx in 0 to 3 loop
            for i in 0 to 50 loop
                if seg_valid = '1' then exit; end if;
                wait for CLK_PERIOD;
            end loop;
            check(seg_valid = '1', "T6: list2 seg " & integer'image(seg_idx) & " valid");
            if seg_idx = 0 then
                check(seg_addr = x"0000000000009000", "T6: list2 seg 0 addr");
            elsif seg_idx = 1 then
                check(seg_addr = x"000000000000C000", "T6: list2 seg 1 addr");
            elsif seg_idx = 2 then
                check(seg_addr = x"000000000000D000", "T6: list2 seg 2 addr");
            else
                check(seg_addr = x"000000000000E000", "T6: list2 seg 3 addr");
            end if;
            if seg_idx = 3 then
                check(seg_last = '1', "T6: last segment");
            else
                check(seg_last = '0', "T6: list2 seg not last");
            end if;
            seg_ready <= '1';
            wait for CLK_PERIOD;
            seg_ready <= '0';
        end loop;
        wait for CLK_PERIOD * 2;

        check(walk_ready = '1', "T6: walker back to ready");

        report "=== ALL NVME PRP WALKER TESTS PASSED ===" severity note;
        wait for CLK_PERIOD * 2;
        std.env.stop(0);
    end process;

end architecture sim;
