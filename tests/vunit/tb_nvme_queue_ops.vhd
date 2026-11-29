-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_nvme_queue_ops.vhd
-- Standard: VHDL-2008
-- Unit test for nvme_queue_mgr: admin init, create/delete CQ/SQ,
-- doorbell updates, lookup, sq_has_work, duplicate QID rejection

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.nvme_pkg.all;

entity tb_nvme_queue_ops is
end entity;

architecture sim of tb_nvme_queue_ops is

    constant CLK_PERIOD : time := 10 ns;
    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    signal ctrl_enabled     : std_logic := '1';
    signal init_admin_queue : std_logic := '0';

    signal aqa_asqs : std_logic_vector(11 downto 0) := x"01F";
    signal aqa_acqs : std_logic_vector(11 downto 0) := x"01F";
    signal asq_addr : std_logic_vector(63 downto 0) := x"0000000000100000";
    signal acq_addr : std_logic_vector(63 downto 0) := x"0000000000200000";

    signal sq_tail       : std_logic_vector(16*NVME_TOTAL_QUEUES-1 downto 0) := (others => '0');
    signal sq_tail_update: std_logic_vector(NVME_TOTAL_QUEUES-1 downto 0) := (others => '0');
    signal cq_head       : std_logic_vector(16*NVME_TOTAL_QUEUES-1 downto 0) := (others => '0');
    signal cq_head_update: std_logic_vector(NVME_TOTAL_QUEUES-1 downto 0) := (others => '0');

    signal create_sq_valid  : std_logic := '0';
    signal create_sq_qid    : std_logic_vector(15 downto 0) := (others => '0');
    signal create_sq_base   : std_logic_vector(63 downto 0) := (others => '0');
    signal create_sq_size   : std_logic_vector(15 downto 0) := (others => '0');
    signal create_sq_cqid   : std_logic_vector(15 downto 0) := (others => '0');
    signal create_sq_done   : std_logic;
    signal create_sq_status : std_logic_vector(15 downto 0);

    signal create_cq_valid  : std_logic := '0';
    signal create_cq_qid    : std_logic_vector(15 downto 0) := (others => '0');
    signal create_cq_base   : std_logic_vector(63 downto 0) := (others => '0');
    signal create_cq_size   : std_logic_vector(15 downto 0) := (others => '0');
    signal create_cq_iv     : std_logic_vector(15 downto 0) := (others => '0');
    signal create_cq_ien    : std_logic := '0';
    signal create_cq_done   : std_logic;
    signal create_cq_status : std_logic_vector(15 downto 0);

    signal delete_sq_valid  : std_logic := '0';
    signal delete_sq_qid    : std_logic_vector(15 downto 0) := (others => '0');
    signal delete_sq_done   : std_logic;
    signal delete_sq_status : std_logic_vector(15 downto 0);

    signal delete_cq_valid  : std_logic := '0';
    signal delete_cq_qid    : std_logic_vector(15 downto 0) := (others => '0');
    signal delete_cq_done   : std_logic;
    signal delete_cq_status : std_logic_vector(15 downto 0);

    signal sq_lookup_qid   : std_logic_vector(3 downto 0) := (others => '0');
    signal sq_lookup_valid  : std_logic;
    signal sq_lookup_base   : std_logic_vector(63 downto 0);
    signal sq_lookup_size   : std_logic_vector(15 downto 0);
    signal sq_lookup_head   : std_logic_vector(15 downto 0);
    signal sq_lookup_tail   : std_logic_vector(15 downto 0);
    signal sq_lookup_cqid   : std_logic_vector(15 downto 0);

    signal cq_lookup_qid   : std_logic_vector(3 downto 0) := (others => '0');
    signal cq_lookup_valid  : std_logic;
    signal cq_lookup_base   : std_logic_vector(63 downto 0);
    signal cq_lookup_size   : std_logic_vector(15 downto 0);
    signal cq_lookup_head   : std_logic_vector(15 downto 0);
    signal cq_lookup_tail   : std_logic_vector(15 downto 0);
    signal cq_lookup_phase  : std_logic;
    signal cq_lookup_iv     : std_logic_vector(15 downto 0);
    signal cq_lookup_ien    : std_logic;

    signal sq_head_update_qid : std_logic_vector(3 downto 0) := (others => '0');
    signal sq_head_update_val : std_logic_vector(15 downto 0) := (others => '0');
    signal sq_head_update_en  : std_logic := '0';

    signal cq_tail_update_qid : std_logic_vector(3 downto 0) := (others => '0');
    signal cq_tail_update_val : std_logic_vector(15 downto 0) := (others => '0');
    signal cq_tail_update_en  : std_logic := '0';
    signal cq_phase_toggle_qid: std_logic_vector(3 downto 0) := (others => '0');
    signal cq_phase_toggle_en : std_logic := '0';

    signal sq_has_work : std_logic_vector(NVME_TOTAL_QUEUES-1 downto 0);

    procedure check(cond : boolean; msg : string) is
    begin
        assert cond report "FAIL: " & msg severity failure;
    end procedure;

begin

    clk <= not clk after CLK_PERIOD / 2;

    dut : entity work.nvme_queue_mgr
        port map (
            clk => clk, rst => rst,
            ctrl_enabled => ctrl_enabled,
            init_admin_queue => init_admin_queue,
            aqa_asqs => aqa_asqs, aqa_acqs => aqa_acqs,
            asq_addr => asq_addr, acq_addr => acq_addr,
            sq_tail => sq_tail, sq_tail_update => sq_tail_update,
            cq_head => cq_head, cq_head_update => cq_head_update,
            create_sq_valid => create_sq_valid, create_sq_qid => create_sq_qid,
            create_sq_base => create_sq_base, create_sq_size => create_sq_size,
            create_sq_cqid => create_sq_cqid, create_sq_done => create_sq_done,
            create_sq_status => create_sq_status,
            create_cq_valid => create_cq_valid, create_cq_qid => create_cq_qid,
            create_cq_base => create_cq_base, create_cq_size => create_cq_size,
            create_cq_iv => create_cq_iv, create_cq_ien => create_cq_ien,
            create_cq_done => create_cq_done, create_cq_status => create_cq_status,
            delete_sq_valid => delete_sq_valid, delete_sq_qid => delete_sq_qid,
            delete_sq_done => delete_sq_done, delete_sq_status => delete_sq_status,
            delete_cq_valid => delete_cq_valid, delete_cq_qid => delete_cq_qid,
            delete_cq_done => delete_cq_done, delete_cq_status => delete_cq_status,
            sq_lookup_qid => sq_lookup_qid, sq_lookup_valid => sq_lookup_valid,
            sq_lookup_base => sq_lookup_base, sq_lookup_size => sq_lookup_size,
            sq_lookup_head => sq_lookup_head, sq_lookup_tail => sq_lookup_tail,
            sq_lookup_cqid => sq_lookup_cqid,
            cq_lookup_qid => cq_lookup_qid, cq_lookup_valid => cq_lookup_valid,
            cq_lookup_base => cq_lookup_base, cq_lookup_size => cq_lookup_size,
            cq_lookup_head => cq_lookup_head, cq_lookup_tail => cq_lookup_tail,
            cq_lookup_phase => cq_lookup_phase, cq_lookup_iv => cq_lookup_iv,
            cq_lookup_ien => cq_lookup_ien,
            sq_head_update_qid => sq_head_update_qid,
            sq_head_update_val => sq_head_update_val,
            sq_head_update_en => sq_head_update_en,
            cq_tail_update_qid => cq_tail_update_qid,
            cq_tail_update_val => cq_tail_update_val,
            cq_tail_update_en => cq_tail_update_en,
            cq_phase_toggle_qid => cq_phase_toggle_qid,
            cq_phase_toggle_en => cq_phase_toggle_en,
            sq_has_work => sq_has_work
        );

    stim : process
    begin
        rst <= '1';
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        rst <= '0';
        wait until rising_edge(clk);
        wait until rising_edge(clk);

        report "=== Test 1: Admin queue init ===" severity note;
        init_admin_queue <= '1';
        wait until rising_edge(clk);
        init_admin_queue <= '0';
        wait until rising_edge(clk);
        wait until rising_edge(clk);

        sq_lookup_qid <= x"0";
        cq_lookup_qid <= x"0";
        wait until rising_edge(clk);
        check(sq_lookup_valid = '1', "Admin SQ valid after init");
        check(sq_lookup_base = x"0000000000100000", "Admin SQ base");
        check(sq_lookup_size = x"001F", "Admin SQ size");
        check(cq_lookup_valid = '1', "Admin CQ valid after init");
        check(cq_lookup_base = x"0000000000200000", "Admin CQ base");
        check(cq_lookup_phase = '1', "Admin CQ phase = 1 initially");

        report "=== Test 2: Create I/O CQ 1 ===" severity note;
        create_cq_valid <= '1';
        create_cq_qid <= x"0001";
        create_cq_base <= x"0000000000300000";
        create_cq_size <= x"003F";
        create_cq_iv <= x"0001";
        create_cq_ien <= '1';
        wait until rising_edge(clk);  -- valid seen on this edge
        wait until rising_edge(clk);  -- done & status available after this edge
        check(create_cq_done = '1', "Create CQ 1 done");
        check(create_cq_status(14 downto 12) = "000", "Create CQ 1 success SCT");
        check(create_cq_status(11 downto 4) = x"00", "Create CQ 1 success SC");
        create_cq_valid <= '0';
        wait until rising_edge(clk);

        cq_lookup_qid <= x"1";
        wait until rising_edge(clk);
        check(cq_lookup_valid = '1', "CQ 1 valid after create");
        check(cq_lookup_base = x"0000000000300000", "CQ 1 base");
        check(cq_lookup_iv = x"0001", "CQ 1 interrupt vector");

        report "=== Test 3: Create I/O SQ 1 ===" severity note;
        create_sq_valid <= '1';
        create_sq_qid <= x"0001";
        create_sq_base <= x"0000000000400000";
        create_sq_size <= x"003F";
        create_sq_cqid <= x"0001";
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        check(create_sq_done = '1', "Create SQ 1 done");
        check(create_sq_status(14 downto 12) = "000", "Create SQ 1 success SCT");
        create_sq_valid <= '0';

        sq_lookup_qid <= x"1";
        wait until rising_edge(clk);
        check(sq_lookup_valid = '1', "SQ 1 valid after create");
        check(sq_lookup_base = x"0000000000400000", "SQ 1 base");
        check(sq_lookup_cqid = x"0001", "SQ 1 CQID");

        report "=== Test 4: Doorbell update and sq_has_work ===" severity note;
        check(sq_has_work(1) = '0', "SQ 1 no work initially (head=tail)");

        -- Update SQ 1 tail to 5
        sq_tail(31 downto 16) <= x"0005";
        sq_tail_update(1) <= '1';
        wait until rising_edge(clk);
        sq_tail_update(1) <= '0';
        wait until rising_edge(clk);

        check(sq_has_work(1) = '1', "SQ 1 has work after tail update");

        -- Update SQ head to match tail
        sq_head_update_qid <= x"1";
        sq_head_update_val <= x"0005";
        sq_head_update_en <= '1';
        wait until rising_edge(clk);
        sq_head_update_en <= '0';
        wait until rising_edge(clk);

        check(sq_has_work(1) = '0', "SQ 1 no work after head catches up");

        report "=== Test 5: Duplicate QID rejection ===" severity note;
        create_sq_valid <= '1';
        create_sq_qid <= x"0001";
        create_sq_base <= x"0000000000500000";
        create_sq_size <= x"003F";
        create_sq_cqid <= x"0001";
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        check(create_sq_done = '1', "Dup SQ create done");
        check(create_sq_status(14 downto 12) = "001", "Dup SQ returns cmd-specific error SCT");
        create_sq_valid <= '0';
        wait until rising_edge(clk);

        report "=== Test 6: Invalid QID (out of range) ===" severity note;
        create_sq_valid <= '1';
        create_sq_qid <= x"000F";  -- QID 15, >= NVME_TOTAL_QUEUES (9)
        create_sq_base <= x"0000000000600000";
        create_sq_size <= x"003F";
        create_sq_cqid <= x"0001";
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        check(create_sq_done = '1', "Invalid QID create done");
        check(create_sq_status(14 downto 12) = "001", "Invalid QID returns error");
        create_sq_valid <= '0';
        wait until rising_edge(clk);

        report "=== Test 7: Create SQ with QID 0 (admin, should fail) ===" severity note;
        create_sq_valid <= '1';
        create_sq_qid <= x"0000";
        create_sq_base <= x"0000000000700000";
        create_sq_size <= x"003F";
        create_sq_cqid <= x"0000";
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        check(create_sq_done = '1', "QID 0 create done");
        check(create_sq_status(14 downto 12) = "001", "QID 0 returns error");
        create_sq_valid <= '0';
        wait until rising_edge(clk);

        report "=== Test 8: Delete CQ with active SQ (should fail) ===" severity note;
        delete_cq_valid <= '1';
        delete_cq_qid <= x"0001";
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        check(delete_cq_done = '1', "Delete CQ with active SQ done");
        check(delete_cq_status(14 downto 12) = "001", "SCT=cmd-specific");
        check(delete_cq_status(11 downto 4) = x"0C", "SC=INVALID_QUEUE_DEL");
        delete_cq_valid <= '0';
        wait until rising_edge(clk);

        cq_lookup_qid <= x"1";
        wait until rising_edge(clk);
        check(cq_lookup_valid = '1', "CQ 1 still valid after failed delete");

        report "=== Test 9: Delete SQ 1 ===" severity note;
        delete_sq_valid <= '1';
        delete_sq_qid <= x"0001";
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        check(delete_sq_done = '1', "Delete SQ 1 done");
        check(delete_sq_status(14 downto 12) = "000", "Delete SQ 1 success");
        delete_sq_valid <= '0';
        wait until rising_edge(clk);

        sq_lookup_qid <= x"1";
        wait until rising_edge(clk);
        check(sq_lookup_valid = '0', "SQ 1 invalid after delete");

        report "=== Test 10: Delete CQ 1 ===" severity note;
        delete_cq_valid <= '1';
        delete_cq_qid <= x"0001";
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        check(delete_cq_done = '1', "Delete CQ 1 done");
        check(delete_cq_status(14 downto 12) = "000", "Delete CQ 1 success");
        delete_cq_valid <= '0';
        wait until rising_edge(clk);

        cq_lookup_qid <= x"1";
        wait until rising_edge(clk);
        check(cq_lookup_valid = '0', "CQ 1 invalid after delete");

        report "=== Test 11: Delete non-existent queue ===" severity note;
        delete_sq_valid <= '1';
        delete_sq_qid <= x"0002";
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        check(delete_sq_done = '1', "Delete non-existent SQ done");
        check(delete_sq_status(14 downto 12) = "001", "Delete non-existent returns error");
        delete_sq_valid <= '0';
        wait until rising_edge(clk);

        report "=== Test 12: CQ phase toggle ===" severity note;
        -- Re-create CQ 1 for phase test
        create_cq_valid <= '1';
        create_cq_qid <= x"0001";
        create_cq_base <= x"0000000000300000";
        create_cq_size <= x"003F";
        create_cq_iv <= x"0001";
        create_cq_ien <= '1';
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        create_cq_valid <= '0';
        wait until rising_edge(clk);

        cq_lookup_qid <= x"1";
        wait until rising_edge(clk);
        check(cq_lookup_phase = '1', "CQ 1 phase starts at 1");

        cq_phase_toggle_qid <= x"1";
        cq_phase_toggle_en <= '1';
        wait until rising_edge(clk);
        cq_phase_toggle_en <= '0';
        wait until rising_edge(clk);

        check(cq_lookup_phase = '0', "CQ 1 phase toggled to 0");

        -----------------------------------------------------------------------
        -- Test 13: ctrl_enabled toggle clears all queues
        -----------------------------------------------------------------------
        report "=== Test 13: ctrl_enabled toggle clears all queues ===" severity note;

        -- Re-create SQ 1 on CQ 1
        create_sq_valid <= '1';
        create_sq_qid <= x"0001";
        create_sq_base <= x"0000000000400000";
        create_sq_size <= x"003F";
        create_sq_cqid <= x"0001";
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        create_sq_valid <= '0';
        wait until rising_edge(clk);

        -- Disable controller
        ctrl_enabled <= '0';
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        wait until rising_edge(clk);

        -- Re-enable
        ctrl_enabled <= '1';
        wait until rising_edge(clk);
        wait until rising_edge(clk);

        -- All I/O queues should be invalid (CQ 1, SQ 1)
        cq_lookup_qid <= x"1";
        wait until rising_edge(clk);
        check(cq_lookup_valid = '0', "T13: CQ 1 invalid after ctrl_enabled toggle");

        sq_lookup_qid <= x"1";
        wait until rising_edge(clk);
        check(sq_lookup_valid = '0', "T13: SQ 1 invalid after ctrl_enabled toggle");

        -- Admin queues should also be invalidated
        sq_lookup_qid <= x"0";
        wait until rising_edge(clk);
        check(sq_lookup_valid = '0', "T13: Admin SQ invalid after toggle");

        -- Re-init admin
        init_admin_queue <= '1';
        wait until rising_edge(clk);
        init_admin_queue <= '0';
        wait until rising_edge(clk);
        wait until rising_edge(clk);

        -----------------------------------------------------------------------
        -- Test 14: Delete-recreate cycle resets head/tail/phase
        -----------------------------------------------------------------------
        report "=== Test 14: Delete-recreate resets pointers ===" severity note;

        -- Create CQ 2 + SQ 2
        create_cq_valid <= '1';
        create_cq_qid <= x"0002";
        create_cq_base <= x"0000000000500000";
        create_cq_size <= x"003F";
        create_cq_iv <= x"0002";
        create_cq_ien <= '1';
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        create_cq_valid <= '0';
        wait until rising_edge(clk);

        create_sq_valid <= '1';
        create_sq_qid <= x"0002";
        create_sq_base <= x"0000000000600000";
        create_sq_size <= x"003F";
        create_sq_cqid <= x"0002";
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        create_sq_valid <= '0';
        wait until rising_edge(clk);

        -- Update SQ 2 tail to 5
        sq_tail(47 downto 32) <= x"0005";
        sq_tail_update(2) <= '1';
        wait until rising_edge(clk);
        sq_tail_update(2) <= '0';
        wait until rising_edge(clk);

        -- Toggle CQ 2 phase
        cq_phase_toggle_qid <= x"2";
        cq_phase_toggle_en <= '1';
        wait until rising_edge(clk);
        cq_phase_toggle_en <= '0';
        wait until rising_edge(clk);

        cq_lookup_qid <= x"2";
        wait until rising_edge(clk);
        check(cq_lookup_phase = '0', "T14: CQ 2 phase toggled to 0");

        -- Delete SQ 2, then CQ 2
        delete_sq_valid <= '1';
        delete_sq_qid <= x"0002";
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        delete_sq_valid <= '0';
        wait until rising_edge(clk);

        delete_cq_valid <= '1';
        delete_cq_qid <= x"0002";
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        delete_cq_valid <= '0';
        wait until rising_edge(clk);

        -- Recreate same QIDs
        create_cq_valid <= '1';
        create_cq_qid <= x"0002";
        create_cq_base <= x"0000000000700000";
        create_cq_size <= x"001F";
        create_cq_iv <= x"0002";
        create_cq_ien <= '1';
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        create_cq_valid <= '0';
        wait until rising_edge(clk);

        create_sq_valid <= '1';
        create_sq_qid <= x"0002";
        create_sq_base <= x"0000000000800000";
        create_sq_size <= x"001F";
        create_sq_cqid <= x"0002";
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        create_sq_valid <= '0';
        wait until rising_edge(clk);

        -- Verify fresh state
        cq_lookup_qid <= x"2";
        wait until rising_edge(clk);
        check(cq_lookup_valid = '1', "T14: CQ 2 valid after recreate");
        check(cq_lookup_tail = x"0000", "T14: CQ 2 tail = 0 after recreate");
        check(cq_lookup_phase = '1', "T14: CQ 2 phase = 1 after recreate");

        sq_lookup_qid <= x"2";
        wait until rising_edge(clk);
        check(sq_lookup_valid = '1', "T14: SQ 2 valid after recreate");
        check(sq_lookup_head = x"0000", "T14: SQ 2 head = 0 after recreate");

        -----------------------------------------------------------------------
        -- Test 15: Multiple SQs sharing one CQ, delete guard
        -----------------------------------------------------------------------
        report "=== Test 15: Multiple SQs sharing one CQ ===" severity note;

        -- SQ 2 already on CQ 2. Create SQ 3 also on CQ 2.
        create_sq_valid <= '1';
        create_sq_qid <= x"0003";
        create_sq_base <= x"0000000000900000";
        create_sq_size <= x"001F";
        create_sq_cqid <= x"0002";
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        check(create_sq_done = '1', "T15: Create SQ 3 done");
        check(create_sq_status(14 downto 12) = "000", "T15: SQ 3 success");
        create_sq_valid <= '0';
        wait until rising_edge(clk);

        -- Try to delete CQ 2 -> should fail (SQ 2 + SQ 3 active)
        delete_cq_valid <= '1';
        delete_cq_qid <= x"0002";
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        check(delete_cq_done = '1', "T15: Delete CQ 2 done");
        check(delete_cq_status(11 downto 4) = x"0C", "T15: SC=INVALID_QUEUE_DEL");
        delete_cq_valid <= '0';
        wait until rising_edge(clk);

        -- Delete SQ 2
        delete_sq_valid <= '1';
        delete_sq_qid <= x"0002";
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        delete_sq_valid <= '0';
        wait until rising_edge(clk);

        -- Try to delete CQ 2 again -> should still fail (SQ 3 active)
        delete_cq_valid <= '1';
        delete_cq_qid <= x"0002";
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        check(delete_cq_done = '1', "T15: Delete CQ 2 after SQ2 gone done");
        check(delete_cq_status(11 downto 4) = x"0C", "T15: still INVALID_QUEUE_DEL (SQ3)");
        delete_cq_valid <= '0';
        wait until rising_edge(clk);

        -- Delete SQ 3
        delete_sq_valid <= '1';
        delete_sq_qid <= x"0003";
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        delete_sq_valid <= '0';
        wait until rising_edge(clk);

        -- Now delete CQ 2 should succeed
        delete_cq_valid <= '1';
        delete_cq_qid <= x"0002";
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        check(delete_cq_done = '1', "T15: Delete CQ 2 after all SQs gone done");
        check(delete_cq_status(14 downto 12) = "000", "T15: CQ 2 delete success");
        delete_cq_valid <= '0';
        wait until rising_edge(clk);

        -----------------------------------------------------------------------
        -- Test 16: Max queue size boundary
        -----------------------------------------------------------------------
        report "=== Test 16: Max queue size boundary ===" severity note;

        -- Create CQ 3 with max size 2047 (MQES, 0-based)
        create_cq_valid <= '1';
        create_cq_qid <= x"0003";
        create_cq_base <= x"0000000000A00000";
        create_cq_size <= x"07FF"; -- 2047
        create_cq_iv <= x"0003";
        create_cq_ien <= '1';
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        check(create_cq_done = '1', "T16: Create CQ 3 done");
        check(create_cq_status(14 downto 12) = "000", "T16: CQ 3 max size success");
        create_cq_valid <= '0';
        wait until rising_edge(clk);

        cq_lookup_qid <= x"3";
        wait until rising_edge(clk);
        check(cq_lookup_valid = '1', "T16: CQ 3 valid");
        check(cq_lookup_size = x"07FF", "T16: CQ 3 size = 2047");

        -- Clean up
        delete_cq_valid <= '1';
        delete_cq_qid <= x"0003";
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        delete_cq_valid <= '0';
        wait until rising_edge(clk);

        report "=== ALL NVME QUEUE OPS TESTS PASSED ===" severity note;
        wait for CLK_PERIOD * 2;
        std.env.stop(0);
    end process;

end architecture sim;
