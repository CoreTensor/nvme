-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_nvme_nsid.vhd
-- Standard: VHDL-2008
-- Tests: NSID validation in nvme_cmd_exec
--   1. Valid NSID=1 (accepted)
--   2. Invalid NSID=0 (rejected with SC_INVALID_NS)
--   3. Invalid NSID=2 (rejected with SC_INVALID_NS)
--   4. Broadcast NSID=0xFFFFFFFF (accepted for Flush)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.nvme_pkg.all;

entity tb_nvme_nsid is
end entity;

architecture sim of tb_nvme_nsid is

    constant CLK_PERIOD : time := 10 ns;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';
    signal ctrl_enabled : std_logic := '1';
    signal mps : std_logic_vector(3 downto 0) := "0000";

    signal cmd_valid : std_logic := '0';
    signal cmd_sqid  : std_logic_vector(15 downto 0) := x"0001";
    signal cmd_cqid  : std_logic_vector(15 downto 0) := x"0001";
    signal cmd_sqe   : nvme_sqe_t;
    signal cmd_ready : std_logic;

    signal cpl_req_valid  : std_logic;
    signal cpl_req_cqid   : std_logic_vector(15 downto 0);
    signal cpl_req_sqid   : std_logic_vector(15 downto 0);
    signal cpl_req_cid    : std_logic_vector(15 downto 0);
    signal cpl_req_sqhd   : std_logic_vector(15 downto 0);
    signal cpl_req_status : std_logic_vector(14 downto 0);
    signal cpl_req_dw0    : std_logic_vector(31 downto 0);
    signal cpl_req_ready  : std_logic := '0';

    signal sq_lookup_head : std_logic_vector(15 downto 0) := x"0001";

    signal media_cmd_valid  : std_logic;
    signal media_cmd_opcode : std_logic_vector(7 downto 0);
    signal media_cmd_lba    : std_logic_vector(63 downto 0);
    signal media_cmd_count  : std_logic_vector(15 downto 0);
    signal media_cmd_prp1   : std_logic_vector(63 downto 0);
    signal media_cmd_prp2   : std_logic_vector(63 downto 0);
    signal media_cmd_ready  : std_logic := '0';
    signal media_cpl_valid  : std_logic := '0';
    signal media_cpl_status : std_logic_vector(14 downto 0) := (others => '0');

    signal admin_cmd_valid    : std_logic;
    signal admin_cmd_sqe      : nvme_sqe_t;
    signal admin_cmd_ready    : std_logic := '0';
    signal admin_cpl_valid    : std_logic := '0';
    signal admin_cpl_status   : std_logic_vector(14 downto 0) := (others => '0');
    signal admin_cpl_dw0      : std_logic_vector(31 downto 0) := (others => '0');
    signal admin_cmd_deferred : std_logic := '0';

    constant SQE_INIT : nvme_sqe_t := (
        opc => (others => '0'), fuse => (others => '0'),
        psdt => (others => '0'), cid => (others => '0'),
        nsid => (others => '0'), mptr => (others => '0'),
        prp1 => (others => '0'), prp2 => (others => '0'),
        cdw10 => (others => '0'), cdw11 => (others => '0'),
        cdw12 => (others => '0'), cdw13 => (others => '0'),
        cdw14 => (others => '0'), cdw15 => (others => '0')
    );

    procedure check(cond : boolean; msg : string) is
    begin
        assert cond report "FAIL: " & msg severity failure;
    end procedure;

begin

    clk <= not clk after CLK_PERIOD / 2;

    dut : entity work.nvme_cmd_exec
        port map (
            clk => clk, rst => rst,
            ctrl_enabled => ctrl_enabled, mps => mps,
            cmd_valid => cmd_valid, cmd_sqid => cmd_sqid,
            cmd_cqid => cmd_cqid, cmd_sqe => cmd_sqe, cmd_ready => cmd_ready,
            cpl_req_valid => cpl_req_valid, cpl_req_cqid => cpl_req_cqid,
            cpl_req_sqid => cpl_req_sqid, cpl_req_cid => cpl_req_cid,
            cpl_req_sqhd => cpl_req_sqhd, cpl_req_status => cpl_req_status,
            cpl_req_dw0 => cpl_req_dw0, cpl_req_ready => cpl_req_ready,
            sq_lookup_head => sq_lookup_head,
            media_cmd_valid => media_cmd_valid, media_cmd_opcode => media_cmd_opcode,
            media_cmd_lba => media_cmd_lba, media_cmd_count => media_cmd_count,
            media_cmd_prp1 => media_cmd_prp1, media_cmd_prp2 => media_cmd_prp2,
            media_cmd_ready => media_cmd_ready,
            media_cpl_valid => media_cpl_valid, media_cpl_status => media_cpl_status,
            admin_cmd_valid => admin_cmd_valid, admin_cmd_sqe => admin_cmd_sqe,
            admin_cmd_ready => admin_cmd_ready,
            admin_cpl_valid => admin_cpl_valid, admin_cpl_status => admin_cpl_status,
            admin_cpl_dw0 => admin_cpl_dw0, admin_cmd_deferred => admin_cmd_deferred,
            aer_cpl_valid => '0', aer_cpl_cid => (others => '0'),
            aer_cpl_dw0 => (others => '0'),
            cmd_idle => open,
            io_lat_sqid => open, io_lat_cid => open,
            io_lat_lba => open, io_lat_nsid => open
        );

    stim : process
        variable sqe_v : nvme_sqe_t;
    begin
        report "=== NSID Validation Test ===" severity note;
        rst <= '1'; wait for CLK_PERIOD * 3;
        rst <= '0'; wait for CLK_PERIOD * 2;

        -- Wait for ready
        for i in 0 to 20 loop
            if cmd_ready = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;

        -----------------------------------------------------------------------
        -- Test 1: Invalid NSID=0 on I/O Read
        -----------------------------------------------------------------------
        report "Test 1: Invalid NSID=0" severity note;
        sqe_v := SQE_INIT;
        sqe_v.opc := IO_READ;
        sqe_v.cid := x"0001";
        sqe_v.nsid := x"00000000";  -- Invalid
        sqe_v.cdw10 := x"00000000";
        sqe_v.cdw12 := x"00000000";

        cmd_sqe <= sqe_v;
        cmd_valid <= '1';
        wait for CLK_PERIOD;
        cmd_valid <= '0';

        for i in 0 to 50 loop
            if cpl_req_valid = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(cpl_req_valid = '1', "T1: completion valid");
        check(cpl_req_status(14 downto 12) = SCT_GENERIC, "T1: SCT = GENERIC");
        check(cpl_req_status(11 downto 4) = SC_INVALID_NS, "T1: SC = INVALID_NS");
        cpl_req_ready <= '1'; wait for CLK_PERIOD; cpl_req_ready <= '0';
        wait for CLK_PERIOD * 3;
        report "  NSID=0 rejected: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 2: Invalid NSID=2 on I/O Write
        -----------------------------------------------------------------------
        report "Test 2: Invalid NSID=2" severity note;
        for i in 0 to 20 loop
            if cmd_ready = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;

        sqe_v := SQE_INIT;
        sqe_v.opc := IO_WRITE;
        sqe_v.cid := x"0002";
        sqe_v.nsid := x"00000002";  -- Invalid
        sqe_v.cdw10 := x"00000000";
        sqe_v.cdw12 := x"00000000";

        cmd_sqe <= sqe_v;
        cmd_valid <= '1';
        wait for CLK_PERIOD;
        cmd_valid <= '0';

        for i in 0 to 50 loop
            if cpl_req_valid = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(cpl_req_valid = '1', "T2: completion valid");
        check(cpl_req_status(11 downto 4) = SC_INVALID_NS, "T2: SC = INVALID_NS");
        cpl_req_ready <= '1'; wait for CLK_PERIOD; cpl_req_ready <= '0';
        wait for CLK_PERIOD * 3;
        report "  NSID=2 rejected: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 3: Valid NSID=1 on I/O Read (dispatched to media)
        -----------------------------------------------------------------------
        report "Test 3: Valid NSID=1" severity note;
        for i in 0 to 20 loop
            if cmd_ready = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;

        sqe_v := SQE_INIT;
        sqe_v.opc := IO_READ;
        sqe_v.cid := x"0003";
        sqe_v.nsid := x"00000001";  -- Valid
        sqe_v.prp1 := x"0000000000010000";
        sqe_v.cdw10 := x"00000000";
        sqe_v.cdw12 := x"00000000";

        cmd_sqe <= sqe_v;
        cmd_valid <= '1';
        wait for CLK_PERIOD;
        cmd_valid <= '0';

        -- Should go to media, not immediate error
        for i in 0 to 50 loop
            if media_cmd_valid = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(media_cmd_valid = '1', "T3: media cmd dispatched");

        -- Complete the media command
        media_cmd_ready <= '1';
        wait for CLK_PERIOD;
        media_cmd_ready <= '0';
        wait for CLK_PERIOD;
        media_cpl_valid <= '1';
        media_cpl_status <= build_cqe_status(SCT_GENERIC, SC_SUCCESS, '0', '0');
        wait for CLK_PERIOD;
        media_cpl_valid <= '0';

        for i in 0 to 50 loop
            if cpl_req_valid = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(cpl_req_status(14 downto 12) = SCT_GENERIC, "T3: SCT = GENERIC");
        check(cpl_req_status(11 downto 4) = SC_SUCCESS, "T3: SC = SUCCESS");
        cpl_req_ready <= '1'; wait for CLK_PERIOD; cpl_req_ready <= '0';
        wait for CLK_PERIOD * 3;
        report "  NSID=1 accepted: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 4: Broadcast NSID=0xFFFFFFFF on Flush (accepted)
        -----------------------------------------------------------------------
        report "Test 4: Broadcast NSID=0xFFFFFFFF on Flush" severity note;
        for i in 0 to 20 loop
            if cmd_ready = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;

        sqe_v := SQE_INIT;
        sqe_v.opc := IO_FLUSH;
        sqe_v.cid := x"0004";
        sqe_v.nsid := x"FFFFFFFF";  -- Broadcast

        cmd_sqe <= sqe_v;
        cmd_valid <= '1';
        wait for CLK_PERIOD;
        cmd_valid <= '0';

        for i in 0 to 50 loop
            if cpl_req_valid = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(cpl_req_valid = '1', "T4: completion valid");
        check(cpl_req_status(14 downto 12) = SCT_GENERIC, "T4: SCT = GENERIC");
        check(cpl_req_status(11 downto 4) = SC_SUCCESS, "T4: SC = SUCCESS");
        cpl_req_ready <= '1'; wait for CLK_PERIOD; cpl_req_ready <= '0';
        wait for CLK_PERIOD * 3;
        report "  Broadcast NSID on Flush: PASSED" severity note;

        report "=== ALL NSID VALIDATION TESTS PASSED ===" severity note;
        wait for CLK_PERIOD * 5;
        std.env.stop(0);
    end process;

end architecture sim;
