-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_nvme_queue_validation.vhd
-- Standard: VHDL-2008
-- Tests: Queue size validation in nvme_queue_mgr
--   1. Create SQ with size=0 (< minimum) -> SC_QUEUE_SIZE error
--   2. Create CQ with size=0 (< minimum) -> SC_QUEUE_SIZE error
--   3. Create SQ with size=MQES (valid, maximum)
--   4. Create CQ with size=MQES+1 (> maximum) -> SC_QUEUE_SIZE error
--   5. Create SQ with valid size, then duplicate QID -> error

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.nvme_pkg.all;

entity tb_nvme_queue_validation is
end entity;

architecture sim of tb_nvme_queue_validation is

    constant CLK_PERIOD : time := 10 ns;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';
    signal ctrl_enabled : std_logic := '1';
    signal init_admin_queue : std_logic := '0';

    signal aqa_asqs : std_logic_vector(11 downto 0) := x"01F";
    signal aqa_acqs : std_logic_vector(11 downto 0) := x"01F";
    signal asq_addr : std_logic_vector(63 downto 0) := x"0000000000000000";
    signal acq_addr : std_logic_vector(63 downto 0) := x"0000000000001000";

    signal sq_tail       : std_logic_vector(16*NVME_TOTAL_QUEUES-1 downto 0) := (others => '0');
    signal sq_tail_update: std_logic_vector(NVME_TOTAL_QUEUES-1 downto 0) := (others => '0');
    signal cq_head       : std_logic_vector(16*NVME_TOTAL_QUEUES-1 downto 0) := (others => '0');
    signal cq_head_update: std_logic_vector(NVME_TOTAL_QUEUES-1 downto 0) := (others => '0');

    -- Create SQ
    signal create_sq_valid  : std_logic := '0';
    signal create_sq_qid    : std_logic_vector(15 downto 0) := (others => '0');
    signal create_sq_base   : std_logic_vector(63 downto 0) := (others => '0');
    signal create_sq_size   : std_logic_vector(15 downto 0) := (others => '0');
    signal create_sq_cqid   : std_logic_vector(15 downto 0) := (others => '0');
    signal create_sq_done   : std_logic;
    signal create_sq_status : std_logic_vector(15 downto 0);

    -- Create CQ
    signal create_cq_valid  : std_logic := '0';
    signal create_cq_qid    : std_logic_vector(15 downto 0) := (others => '0');
    signal create_cq_base   : std_logic_vector(63 downto 0) := (others => '0');
    signal create_cq_size   : std_logic_vector(15 downto 0) := (others => '0');
    signal create_cq_iv     : std_logic_vector(15 downto 0) := (others => '0');
    signal create_cq_ien    : std_logic := '1';
    signal create_cq_done   : std_logic;
    signal create_cq_status : std_logic_vector(15 downto 0);

    -- Delete SQ
    signal delete_sq_valid  : std_logic := '0';
    signal delete_sq_qid    : std_logic_vector(15 downto 0) := (others => '0');
    signal delete_sq_done   : std_logic;
    signal delete_sq_status : std_logic_vector(15 downto 0);

    -- Delete CQ
    signal delete_cq_valid  : std_logic := '0';
    signal delete_cq_qid    : std_logic_vector(15 downto 0) := (others => '0');
    signal delete_cq_done   : std_logic;
    signal delete_cq_status : std_logic_vector(15 downto 0);

    -- Lookup (unused)
    signal sq_lookup_qid : std_logic_vector(3 downto 0) := (others => '0');
    signal sq_lookup_valid : std_logic;
    signal sq_lookup_base  : std_logic_vector(63 downto 0);
    signal sq_lookup_size  : std_logic_vector(15 downto 0);
    signal sq_lookup_head  : std_logic_vector(15 downto 0);
    signal sq_lookup_tail  : std_logic_vector(15 downto 0);
    signal sq_lookup_cqid  : std_logic_vector(15 downto 0);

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
            create_sq_cqid => create_sq_cqid,
            create_sq_done => create_sq_done, create_sq_status => create_sq_status,
            create_cq_valid => create_cq_valid, create_cq_qid => create_cq_qid,
            create_cq_base => create_cq_base, create_cq_size => create_cq_size,
            create_cq_iv => create_cq_iv, create_cq_ien => create_cq_ien,
            create_cq_done => create_cq_done, create_cq_status => create_cq_status,
            delete_sq_valid => delete_sq_valid, delete_sq_qid => delete_sq_qid,
            delete_sq_done => delete_sq_done, delete_sq_status => delete_sq_status,
            delete_cq_valid => delete_cq_valid, delete_cq_qid => delete_cq_qid,
            delete_cq_done => delete_cq_done, delete_cq_status => delete_cq_status,
            sq_lookup_qid => sq_lookup_qid,
            sq_lookup_valid => sq_lookup_valid, sq_lookup_base => sq_lookup_base,
            sq_lookup_size => sq_lookup_size, sq_lookup_head => sq_lookup_head,
            sq_lookup_tail => sq_lookup_tail, sq_lookup_cqid => sq_lookup_cqid,
            cq_lookup_qid => cq_lookup_qid,
            cq_lookup_valid => cq_lookup_valid, cq_lookup_base => cq_lookup_base,
            cq_lookup_size => cq_lookup_size, cq_lookup_head => cq_lookup_head,
            cq_lookup_tail => cq_lookup_tail, cq_lookup_phase => cq_lookup_phase,
            cq_lookup_iv => cq_lookup_iv, cq_lookup_ien => cq_lookup_ien,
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
        report "=== Queue Validation Test ===" severity note;
        rst <= '1'; wait for CLK_PERIOD * 5;
        rst <= '0'; wait for CLK_PERIOD * 2;

        -- Init admin queues
        init_admin_queue <= '1'; wait for CLK_PERIOD; init_admin_queue <= '0';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------------
        -- Test 1: Create CQ with size=0 (< minimum, needs >= 1 which means 2 entries)
        -----------------------------------------------------------------------
        report "Test 1: Create CQ with size=0 (too small)" severity note;
        create_cq_valid <= '1';
        create_cq_qid <= x"0001";
        create_cq_base <= x"0000000000002000";
        create_cq_size <= x"0000";  -- size=0 means 1 entry, minimum is 2
        create_cq_iv <= x"0001";
        wait for CLK_PERIOD;
        create_cq_valid <= '0';

        for i in 0 to 20 loop
            if create_cq_done = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(create_cq_done = '1', "T1: CQ create done");
        -- Status field: bits [14:12] = SCT, [11:4] = SC
        check(create_cq_status(14 downto 12) = SCT_CMD_SPECIFIC, "T1: SCT = CMD_SPECIFIC");
        check(create_cq_status(11 downto 4) = SC_QUEUE_SIZE, "T1: SC = QUEUE_SIZE");
        wait for CLK_PERIOD * 2;
        report "  CQ size=0 rejected: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 2: Create CQ with size=MQES (valid maximum, 2047 0-based = 2048 entries)
        -----------------------------------------------------------------------
        report "Test 2: Create CQ with size=MQES (valid max)" severity note;
        create_cq_valid <= '1';
        create_cq_qid <= x"0001";
        create_cq_base <= x"0000000000002000";
        create_cq_size <= std_logic_vector(to_unsigned(NVME_MAX_QUEUE_ENTRIES - 1, 16));  -- 2047
        create_cq_iv <= x"0001";
        wait for CLK_PERIOD;
        create_cq_valid <= '0';

        for i in 0 to 20 loop
            if create_cq_done = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(create_cq_done = '1', "T2: CQ create done");
        check(create_cq_status(14 downto 12) = SCT_GENERIC, "T2: SCT = GENERIC (success)");
        check(create_cq_status(11 downto 4) = SC_SUCCESS, "T2: SC = SUCCESS");
        wait for CLK_PERIOD * 2;
        report "  CQ size=MQES accepted: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 3: Create SQ with size=0 (too small)
        -----------------------------------------------------------------------
        report "Test 3: Create SQ with size=0 (too small)" severity note;
        create_sq_valid <= '1';
        create_sq_qid <= x"0001";
        create_sq_base <= x"0000000000003000";
        create_sq_size <= x"0000";  -- too small
        create_sq_cqid <= x"0001";
        wait for CLK_PERIOD;
        create_sq_valid <= '0';

        for i in 0 to 20 loop
            if create_sq_done = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(create_sq_done = '1', "T3: SQ create done");
        check(create_sq_status(14 downto 12) = SCT_CMD_SPECIFIC, "T3: SCT = CMD_SPECIFIC");
        check(create_sq_status(11 downto 4) = SC_QUEUE_SIZE, "T3: SC = QUEUE_SIZE");
        wait for CLK_PERIOD * 2;
        report "  SQ size=0 rejected: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 4: Create CQ with size=MQES+1 (too large, 2048 0-based = 2049 entries)
        -----------------------------------------------------------------------
        report "Test 4: Create CQ with size > MQES (too large)" severity note;
        -- First delete CQ 1 to free it
        delete_cq_valid <= '1';
        delete_cq_qid <= x"0001";
        wait for CLK_PERIOD;
        delete_cq_valid <= '0';
        for i in 0 to 20 loop
            if delete_cq_done = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        wait for CLK_PERIOD * 2;

        create_cq_valid <= '1';
        create_cq_qid <= x"0001";
        create_cq_base <= x"0000000000002000";
        create_cq_size <= std_logic_vector(to_unsigned(NVME_MAX_QUEUE_ENTRIES, 16));  -- 2048 (too large)
        create_cq_iv <= x"0001";
        wait for CLK_PERIOD;
        create_cq_valid <= '0';

        for i in 0 to 20 loop
            if create_cq_done = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(create_cq_done = '1', "T4: CQ create done");
        check(create_cq_status(14 downto 12) = SCT_CMD_SPECIFIC, "T4: SCT = CMD_SPECIFIC");
        check(create_cq_status(11 downto 4) = SC_QUEUE_SIZE, "T4: SC = QUEUE_SIZE");
        wait for CLK_PERIOD * 2;
        report "  CQ size > MQES rejected: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 5: Create SQ with valid size, then duplicate QID
        -----------------------------------------------------------------------
        report "Test 5: Duplicate SQ QID" severity note;
        -- First create CQ 1 with valid size
        create_cq_valid <= '1';
        create_cq_qid <= x"0001";
        create_cq_base <= x"0000000000002000";
        create_cq_size <= x"001F";  -- 32 entries
        create_cq_iv <= x"0001";
        wait for CLK_PERIOD;
        create_cq_valid <= '0';
        for i in 0 to 20 loop
            if create_cq_done = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        wait for CLK_PERIOD * 2;

        -- Create SQ 1 with valid size
        create_sq_valid <= '1';
        create_sq_qid <= x"0001";
        create_sq_base <= x"0000000000003000";
        create_sq_size <= x"001F";  -- 32 entries
        create_sq_cqid <= x"0001";
        wait for CLK_PERIOD;
        create_sq_valid <= '0';
        for i in 0 to 20 loop
            if create_sq_done = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(create_sq_status(11 downto 4) = SC_SUCCESS, "T5a: first SQ create SUCCESS");
        wait for CLK_PERIOD * 2;

        -- Try to create SQ 1 again (duplicate)
        create_sq_valid <= '1';
        create_sq_qid <= x"0001";
        create_sq_base <= x"0000000000004000";
        create_sq_size <= x"001F";
        create_sq_cqid <= x"0001";
        wait for CLK_PERIOD;
        create_sq_valid <= '0';
        for i in 0 to 20 loop
            if create_sq_done = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(create_sq_done = '1', "T5b: SQ create done");
        check(create_sq_status(14 downto 12) = SCT_CMD_SPECIFIC, "T5b: SCT = CMD_SPECIFIC");
        check(create_sq_status(11 downto 4) = SC_QID_INVALID, "T5b: SC = QID_INVALID (duplicate)");
        wait for CLK_PERIOD * 2;
        report "  Duplicate SQ QID rejected: PASSED" severity note;

        report "=== ALL QUEUE VALIDATION TESTS PASSED ===" severity note;
        wait for CLK_PERIOD * 5;
        std.env.stop(0);
    end process;

end architecture sim;
