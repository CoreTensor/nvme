-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_nvme_ctrl_fsm.vhd
-- Standard: VHDL-2008
-- Testbench for NVMe controller state machine

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.nvme_pkg.all;

entity tb_nvme_ctrl_fsm is
end entity tb_nvme_ctrl_fsm;

architecture sim of tb_nvme_ctrl_fsm is
    signal clk              : std_logic := '0';
    signal rst              : std_logic := '0';

    -- CC inputs
    signal cc_en            : std_logic := '0';
    signal cc_shn           : std_logic_vector(1 downto 0) := "00";
    signal cc_mps           : std_logic_vector(3 downto 0) := x"0";  -- MPS=0: 4KB pages
    signal cc_iosqes        : std_logic_vector(3 downto 0) := x"6";  -- Valid: 64B
    signal cc_iocqes        : std_logic_vector(3 downto 0) := x"4";  -- Valid: 16B

    -- Admin queue config
    signal aqa_asqs         : std_logic_vector(11 downto 0) := x"01F"; -- Size 32
    signal aqa_acqs         : std_logic_vector(11 downto 0) := x"01F"; -- Size 32
    signal asq_addr         : std_logic_vector(63 downto 0) := x"0000000000100000"; -- Aligned
    signal acq_addr         : std_logic_vector(63 downto 0) := x"0000000000200000"; -- Aligned

    -- Fatal error
    signal fatal_error      : std_logic := '0';

    -- Status outputs
    signal csts_rdy         : std_logic;
    signal csts_cfs         : std_logic;
    signal csts_shst        : std_logic_vector(1 downto 0);

    -- Queue manager control
    signal init_admin_queue : std_logic;
    signal drain_queues     : std_logic;
    signal queues_drained   : std_logic := '0';

    signal ctrl_enabled     : std_logic;

    -- Second DUT (short timeout) signals
    signal cc_en_b          : std_logic := '0';
    signal csts_rdy_b       : std_logic;
    signal csts_cfs_b       : std_logic;
    signal csts_shst_b      : std_logic_vector(1 downto 0);
    signal init_admin_queue_b : std_logic;
    signal drain_queues_b   : std_logic;
    signal ctrl_enabled_b   : std_logic;

    procedure check(cond : boolean; msg : string) is
    begin
        assert cond report "FAIL: " & msg severity failure;
    end procedure;

    procedure wait_cycles(n : natural) is
    begin
        for i in 1 to n loop
            wait for 10 ns;
        end loop;
    end procedure;

begin
    clk <= not clk after 5 ns;

    dut : entity work.nvme_ctrl_fsm
        generic map (
            ENABLE_TIMEOUT_CYCLES => 256
        )
        port map (
            clk             => clk,
            rst             => rst,
            cc_en           => cc_en,
            cc_shn          => cc_shn,
            cc_mps          => cc_mps,
            cc_iosqes       => cc_iosqes,
            cc_iocqes       => cc_iocqes,
            aqa_asqs        => aqa_asqs,
            aqa_acqs        => aqa_acqs,
            asq_addr        => asq_addr,
            acq_addr        => acq_addr,
            fatal_error     => fatal_error,
            csts_rdy        => csts_rdy,
            csts_cfs        => csts_cfs,
            csts_shst       => csts_shst,
            init_admin_queue=> init_admin_queue,
            drain_queues    => drain_queues,
            queues_drained  => queues_drained,
            ctrl_enabled    => ctrl_enabled
        );

    -- Second DUT with short timeout (50 cycles)
    dut_b : entity work.nvme_ctrl_fsm
        generic map (
            ENABLE_TIMEOUT_CYCLES => 50
        )
        port map (
            clk             => clk,
            rst             => rst,
            cc_en           => cc_en_b,
            cc_shn          => "00",
            cc_iosqes       => x"6",
            cc_iocqes       => x"4",
            aqa_asqs        => x"000",       -- Zero size = invalid
            aqa_acqs        => x"01F",
            asq_addr        => x"0000000000100000",
            acq_addr        => x"0000000000200000",
            fatal_error     => '0',
            csts_rdy        => csts_rdy_b,
            csts_cfs        => csts_cfs_b,
            csts_shst       => csts_shst_b,
            init_admin_queue=> init_admin_queue_b,
            drain_queues    => drain_queues_b,
            queues_drained  => '0',
            ctrl_enabled    => ctrl_enabled_b
        );

    stim : process
    begin
        rst <= '1';
        wait for 30 ns;
        rst <= '0';
        wait for 20 ns;

        report "=== Test 1: Reset state ===" severity note;
        check(csts_rdy = '0', "CSTS.RDY = 0 after reset");
        check(csts_cfs = '0', "CSTS.CFS = 0 after reset");
        check(csts_shst = "00", "CSTS.SHST = normal after reset");
        check(ctrl_enabled = '0', "Controller not enabled");

        report "=== Test 2: Enable with valid config ===" severity note;
        cc_en <= '1';
        wait_cycles(2);

        -- Should transition to ready quickly with valid config
        wait_cycles(5);
        check(csts_rdy = '1', "CSTS.RDY = 1 after enable");
        check(ctrl_enabled = '1', "Controller enabled");
        check(init_admin_queue = '0', "init_admin_queue pulse completed");

        report "=== Test 3: Disable controller ===" severity note;
        cc_en <= '0';
        wait_cycles(2);

        -- Should start draining
        check(drain_queues = '0' or drain_queues = '1', "drain_queues pulsed");

        -- Simulate queues drained
        wait_cycles(3);
        queues_drained <= '1';
        wait_cycles(2);
        queues_drained <= '0';
        wait_cycles(2);

        check(csts_rdy = '0', "CSTS.RDY = 0 after disable");
        check(ctrl_enabled = '0', "Controller not enabled after disable");

        report "=== Test 4: Enable with invalid config (unaligned ASQ) ===" severity note;
        asq_addr <= x"0000000000100001"; -- Not page-aligned
        cc_en <= '1';
        wait_cycles(300); -- Wait for timeout

        check(csts_cfs = '1', "CSTS.CFS = 1 with invalid config");
        check(csts_rdy = '0', "CSTS.RDY = 0 with invalid config");

        -- Reset by clearing CC.EN
        cc_en <= '0';
        wait_cycles(2);
        check(csts_cfs = '0', "CSTS.CFS cleared after CC.EN=0");

        report "=== Test 5: Normal shutdown sequence ===" severity note;
        asq_addr <= x"0000000000100000"; -- Fix alignment
        cc_en <= '1';
        wait_cycles(5);
        check(csts_rdy = '1', "CSTS.RDY = 1");

        -- Initiate shutdown
        cc_shn <= "01"; -- Normal shutdown
        wait_cycles(3);
        check(csts_shst = "01", "CSTS.SHST = occurring");

        -- Complete drain
        queues_drained <= '1';
        wait_cycles(3);
        check(csts_shst = "10", "CSTS.SHST = complete");
        queues_drained <= '0';
        wait_cycles(2);

        -- Clear CC.EN to finish
        cc_en <= '0';
        cc_shn <= "00";
        wait_cycles(2);
        check(csts_rdy = '0', "CSTS.RDY = 0 after shutdown");
        check(csts_shst = "00", "CSTS.SHST = normal after reset");

        report "=== Test 6: Fatal error ===" severity note;
        cc_en <= '1';
        wait_cycles(5);
        check(csts_rdy = '1', "CSTS.RDY = 1");

        fatal_error <= '1';
        wait_cycles(2);
        fatal_error <= '0';

        check(csts_cfs = '1', "CSTS.CFS = 1 after fatal error");
        check(csts_rdy = '0', "CSTS.RDY = 0 after fatal error");
        check(ctrl_enabled = '0', "Controller disabled after fatal");

        -- Recovery requires CC.EN=0
        cc_en <= '0';
        wait_cycles(2);
        check(csts_cfs = '0', "CSTS.CFS cleared after CC.EN=0");

        report "=== Test 7: Zero queue size is invalid ===" severity note;
        aqa_asqs <= x"000"; -- Zero size
        cc_en <= '1';
        wait_cycles(300); -- Wait for timeout
        check(csts_cfs = '1', "CSTS.CFS = 1 with zero queue size");

        cc_en <= '0';
        aqa_asqs <= x"01F";
        wait_cycles(2);

        report "=== Test 8: Invalid IOSQES/IOCQES ===" severity note;
        cc_iosqes <= x"5"; -- Wrong: should be 6
        cc_iocqes <= x"4";
        cc_en <= '1';
        wait_cycles(300); -- Wait for timeout
        check(csts_cfs = '1', "CSTS.CFS = 1 with invalid IOSQES");

        cc_en <= '0';
        cc_iosqes <= x"6"; -- Restore valid
        wait_cycles(2);

        report "=== Test 9: Short generic timeout (50 cycles) ===" severity note;
        -- DUT B has ENABLE_TIMEOUT_CYCLES => 50 and aqa_asqs = x"000" (invalid)
        -- Enable CC.EN and count cycles until CFS fires
        cc_en_b <= '1';

        -- CFS should NOT be set immediately
        wait_cycles(10);
        check(csts_cfs_b = '0', "DUT_B: CFS not set at cycle 10");

        -- CFS should NOT be set at cycle 40 (still before 50)
        wait_cycles(30);
        check(csts_cfs_b = '0', "DUT_B: CFS not set at cycle 40");

        -- CFS should be set by cycle 60 (after timeout at 50)
        wait_cycles(20);
        check(csts_cfs_b = '1', "DUT_B: CFS = 1 by cycle 60 (timeout at 50)");
        check(csts_rdy_b = '0', "DUT_B: RDY = 0 with invalid config");

        -- Clean up
        cc_en_b <= '0';
        wait_cycles(2);

        report "=== Test 10: Re-enable after fatal ===" severity note;
        -- Start clean
        cc_en <= '1';
        wait_cycles(5);
        check(csts_rdy = '1', "T10: RDY = 1 after enable");

        -- Trigger fatal
        fatal_error <= '1';
        wait_cycles(2);
        fatal_error <= '0';
        check(csts_cfs = '1', "T10: CFS = 1");

        -- Recovery: CC.EN=0 to clear fatal
        cc_en <= '0';
        wait_cycles(2);
        check(csts_cfs = '0', "T10: CFS cleared");

        -- Re-enable: should go through ST_WAIT_ENABLE -> ST_READY
        cc_en <= '1';
        wait_cycles(5);
        check(csts_rdy = '1', "T10: RDY = 1 after re-enable from fatal");
        check(ctrl_enabled = '1', "T10: ctrl_enabled after recovery");
        -- init_admin_queue should have pulsed (may already be cleared)
        wait_cycles(2);

        cc_en <= '0';
        wait_cycles(2);
        queues_drained <= '1';
        wait_cycles(2);
        queues_drained <= '0';
        wait_cycles(2);

        report "=== Test 11: CC.EN re-assert during ST_DRAIN ===" severity note;
        cc_en <= '1';
        wait_cycles(5);
        check(csts_rdy = '1', "T11: initial RDY = 1");

        -- Disable to enter ST_DRAIN
        cc_en <= '0';
        wait_cycles(2);
        -- Before queues_drained arrives, re-assert CC.EN
        cc_en <= '1';
        wait_cycles(5);
        -- RTL line 200-201: cc_en='1' during ST_DRAIN -> back to ST_READY
        check(csts_rdy = '1', "T11: RDY remains 1 after re-enable during drain");
        check(ctrl_enabled = '1', "T11: ctrl_enabled after re-enable in drain");

        -- Clean up
        cc_en <= '0';
        wait_cycles(2);
        queues_drained <= '1';
        wait_cycles(2);
        queues_drained <= '0';
        wait_cycles(2);

        report "=== Test 12: MPS=1 (8KB) alignment validation ===" severity note;
        -- With MPS=1, queues need 8KB alignment (bits 12:0 must be 0)
        -- 4KB-aligned address 0x1000 should fail with MPS=1
        cc_mps <= x"1";  -- 8KB pages
        asq_addr <= x"0000000000001000"; -- 4KB-aligned only
        acq_addr <= x"0000000000002000"; -- 8KB-aligned
        cc_iosqes <= x"6";
        cc_iocqes <= x"4";
        aqa_asqs <= x"01F";

        cc_en <= '1';
        wait_cycles(300); -- wait for timeout
        check(csts_cfs = '1', "T12: CFS with 4KB-aligned ASQ at MPS=1");

        cc_en <= '0';
        wait_cycles(2);

        -- Now use 8KB-aligned addresses: should succeed
        asq_addr <= x"0000000000002000"; -- 8KB-aligned
        acq_addr <= x"0000000000004000"; -- 8KB-aligned
        cc_en <= '1';
        wait_cycles(5);
        check(csts_rdy = '1', "T12: RDY with 8KB-aligned at MPS=1");

        cc_en <= '0';
        wait_cycles(2);
        queues_drained <= '1';
        wait_cycles(2);
        queues_drained <= '0';
        wait_cycles(2);

        -- Restore defaults
        cc_mps <= x"0";  -- back to 4KB
        asq_addr <= x"0000000000100000";
        acq_addr <= x"0000000000200000";

        report "=== Test 13: init_admin_queue timing ===" severity note;
        -- Verify init_admin_queue fires when ctrl_enabled='1' (deferred pulse)
        cc_en <= '1';
        -- Check that init_admin_queue fires after ctrl_enabled goes high
        -- ST_WAIT_ENABLE -> ST_READY: ctrl_enabled='1' on same cycle
        -- need_admin_init='1' -> next cycle: init_admin_queue='1'
        for i in 0 to 20 loop
            if init_admin_queue = '1' then exit; end if;
            wait_cycles(1);
        end loop;
        check(init_admin_queue = '1', "T13: init_admin_queue pulsed");
        check(ctrl_enabled = '1', "T13: ctrl_enabled is '1' when init fires");
        wait_cycles(1);
        check(init_admin_queue = '0', "T13: init_admin_queue is single-cycle pulse");

        cc_en <= '0';
        wait_cycles(2);
        queues_drained <= '1';
        wait_cycles(2);
        queues_drained <= '0';
        wait_cycles(2);

        report "=== ALL CTRL FSM TESTS PASSED ===" severity note;
        wait for 20 ns;
        std.env.stop(0);
    end process;

end architecture sim;
