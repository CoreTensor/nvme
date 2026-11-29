-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_nvme_doorbells.vhd
-- Standard: VHDL-2008
-- Unit test for nvme_doorbells: address decode, SQ tail / CQ head registers,
-- update pulse generation, disabled writes, invalid addresses

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.nvme_pkg.all;
use work.nvme_regs_pkg.all;

entity tb_nvme_doorbells is
end entity;

architecture sim of tb_nvme_doorbells is

    constant CLK_PERIOD : time := 10 ns;
    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    signal ctrl_enabled : std_logic := '1';

    signal db_addr  : std_logic_vector(15 downto 0) := (others => '0');
    signal db_wdata : std_logic_vector(31 downto 0) := (others => '0');
    signal db_wen   : std_logic := '0';
    signal db_rdata : std_logic_vector(31 downto 0);
    signal db_ren   : std_logic := '0';

    signal sq_tail       : std_logic_vector(16*NVME_TOTAL_QUEUES-1 downto 0);
    signal sq_tail_update: std_logic_vector(NVME_TOTAL_QUEUES-1 downto 0);
    signal cq_head       : std_logic_vector(16*NVME_TOTAL_QUEUES-1 downto 0);
    signal cq_head_update: std_logic_vector(NVME_TOTAL_QUEUES-1 downto 0);

    procedure check(cond : boolean; msg : string) is
    begin
        assert cond report "FAIL: " & msg severity failure;
    end procedure;

    -- Write a doorbell register
    procedure db_write(
        addr_v : natural;
        data_v : std_logic_vector(31 downto 0);
        signal addr_s  : out std_logic_vector(15 downto 0);
        signal wdata_s : out std_logic_vector(31 downto 0);
        signal wen_s   : out std_logic
    ) is
    begin
        addr_s  <= std_logic_vector(to_unsigned(addr_v, 16));
        wdata_s <= data_v;
        wen_s   <= '1';
        wait for CLK_PERIOD;
        wen_s   <= '0';
        wait for CLK_PERIOD;
    end procedure;

    -- Read a doorbell register
    procedure db_read(
        addr_v : natural;
        signal addr_s : out std_logic_vector(15 downto 0);
        signal ren_s  : out std_logic
    ) is
    begin
        addr_s <= std_logic_vector(to_unsigned(addr_v, 16));
        ren_s  <= '1';
        wait for CLK_PERIOD;
        ren_s  <= '0';
        wait for CLK_PERIOD;
    end procedure;

begin

    clk <= not clk after CLK_PERIOD / 2;

    dut : entity work.nvme_doorbells
        port map (
            clk => clk, rst => rst,
            ctrl_enabled => ctrl_enabled,
            db_addr => db_addr, db_wdata => db_wdata,
            db_wen => db_wen, db_rdata => db_rdata, db_ren => db_ren,
            sq_tail => sq_tail, sq_tail_update => sq_tail_update,
            cq_head => cq_head, cq_head_update => cq_head_update
        );

    stim : process
        variable sq_off : natural;
        variable cq_off : natural;
    begin
        rst <= '1';
        wait for CLK_PERIOD * 3;
        rst <= '0';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------------
        -- Test 1: Write + readback SQ tail doorbell for all 9 queues
        -----------------------------------------------------------------------
        report "=== Test 1: SQ tail write+readback all queues ===" severity note;

        for q in 0 to NVME_TOTAL_QUEUES - 1 loop
            sq_off := sq_doorbell_offset(q);
            db_write(sq_off, std_logic_vector(to_unsigned(q + 1, 32)),
                     db_addr, db_wdata, db_wen);
            db_read(sq_off, db_addr, db_ren);
            check(db_rdata(15 downto 0) = std_logic_vector(to_unsigned(q + 1, 16)),
                  "T1: SQ" & integer'image(q) & " tail readback");
            -- Verify output vector slice
            check(sq_tail(16*q+15 downto 16*q) = std_logic_vector(to_unsigned(q + 1, 16)),
                  "T1: SQ" & integer'image(q) & " tail output");
        end loop;

        -----------------------------------------------------------------------
        -- Test 2: Write + readback CQ head doorbell for all 9 queues
        -----------------------------------------------------------------------
        report "=== Test 2: CQ head write+readback all queues ===" severity note;

        for q in 0 to NVME_TOTAL_QUEUES - 1 loop
            cq_off := cq_doorbell_offset(q);
            db_write(cq_off, std_logic_vector(to_unsigned(q + 10, 32)),
                     db_addr, db_wdata, db_wen);
            db_read(cq_off, db_addr, db_ren);
            check(db_rdata(15 downto 0) = std_logic_vector(to_unsigned(q + 10, 16)),
                  "T2: CQ" & integer'image(q) & " head readback");
            check(cq_head(16*q+15 downto 16*q) = std_logic_vector(to_unsigned(q + 10, 16)),
                  "T2: CQ" & integer'image(q) & " head output");
        end loop;

        -----------------------------------------------------------------------
        -- Test 3: Write with ctrl_enabled='0' - no update
        -----------------------------------------------------------------------
        report "=== Test 3: Disabled writes ===" severity note;

        ctrl_enabled <= '0';
        wait for CLK_PERIOD;

        -- Read current SQ 0 tail before attempted write
        db_read(sq_doorbell_offset(0), db_addr, db_ren);
        check(db_rdata(15 downto 0) = x"0001", "T3: SQ0 tail before disabled write");

        -- Try to write
        db_write(sq_doorbell_offset(0), x"000000FF", db_addr, db_wdata, db_wen);

        -- Readback should be unchanged
        db_read(sq_doorbell_offset(0), db_addr, db_ren);
        check(db_rdata(15 downto 0) = x"0001", "T3: SQ0 tail unchanged when disabled");

        ctrl_enabled <= '1';
        wait for CLK_PERIOD;

        -----------------------------------------------------------------------
        -- Test 4: Invalid address (beyond 9 queues), verify rdata=0
        -----------------------------------------------------------------------
        report "=== Test 4: Invalid address ===" severity note;

        -- Queue 9 (0-based) doesn't exist: offset = 0x1000 + 9*8 = 0x1048
        db_read(16#1048#, db_addr, db_ren);
        check(db_rdata = x"00000000", "T4: invalid SQ addr returns 0");

        -- CQ 9 doesn't exist either: 0x104C
        db_read(16#104C#, db_addr, db_ren);
        check(db_rdata = x"00000000", "T4: invalid CQ addr returns 0");

        -- Non-doorbell address
        db_read(16#0000#, db_addr, db_ren);
        check(db_rdata = x"00000000", "T4: non-doorbell addr returns 0");

        -----------------------------------------------------------------------
        -- Test 5: Update pulse is exactly 1 cycle wide
        -----------------------------------------------------------------------
        report "=== Test 5: Update pulse width ===" severity note;

        -- Write SQ 0 tail (triggers update pulse on rising edge of wen)
        db_addr  <= std_logic_vector(to_unsigned(sq_doorbell_offset(0), 16));
        db_wdata <= x"0000000A";
        db_wen   <= '1';
        wait until rising_edge(clk);
        -- wen_prev captured on this edge, so pulse fires on NEXT edge
        wait until rising_edge(clk);
        -- Now we should see the pulse
        check(sq_tail_update(0) = '1', "T5: update pulse high");
        wait until rising_edge(clk);
        -- Pulse should clear (defaults to 0)
        check(sq_tail_update(0) = '0', "T5: update pulse cleared after 1 cycle");
        db_wen <= '0';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------------
        -- Test 6: Double-write same doorbell in succession
        -----------------------------------------------------------------------
        report "=== Test 6: Double-write same doorbell ===" severity note;

        -- First write
        db_write(sq_doorbell_offset(1), x"00000010", db_addr, db_wdata, db_wen);
        db_read(sq_doorbell_offset(1), db_addr, db_ren);
        check(db_rdata(15 downto 0) = x"0010", "T6: first write value");

        -- Second write to same doorbell
        db_write(sq_doorbell_offset(1), x"00000020", db_addr, db_wdata, db_wen);
        db_read(sq_doorbell_offset(1), db_addr, db_ren);
        check(db_rdata(15 downto 0) = x"0020", "T6: second write overwrites first");

        report "=== ALL NVME DOORBELLS TESTS PASSED ===" severity note;
        wait for CLK_PERIOD * 2;
        std.env.stop(0);
    end process;

end architecture sim;
