-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_nvme_lba_range.vhd
-- Standard: VHDL-2008
-- Tests: LBA range validation in nvme_media_adapter
--   1. Out-of-range LBA (beyond device capacity)
--   2. Boundary LBA (last valid sector)
--   3. Multi-sector overflow (LBA + count > capacity)
--   4. Valid LBA (within range)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.nvme_pkg.all;
use work.flash_pkg.all;

entity tb_nvme_lba_range is
end entity;

architecture sim of tb_nvme_lba_range is

    constant CLK_PERIOD : time := 10 ns;
    constant TOTAL_SECTORS : positive := 256;  -- Small device for testing

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    -- NVMe command interface
    signal nvme_cmd_valid  : std_logic := '0';
    signal nvme_cmd_opcode : std_logic_vector(7 downto 0) := (others => '0');
    signal nvme_cmd_lba    : std_logic_vector(63 downto 0) := (others => '0');
    signal nvme_cmd_count  : std_logic_vector(15 downto 0) := (others => '0');
    signal nvme_cmd_prp1   : std_logic_vector(63 downto 0) := (others => '0');
    signal nvme_cmd_prp2   : std_logic_vector(63 downto 0) := (others => '0');
    signal nvme_cmd_ready  : std_logic;

    signal nvme_cpl_valid  : std_logic;
    signal nvme_cpl_status : std_logic_vector(14 downto 0);

    -- Flash controller interface (stub)
    signal blk_cmd_valid   : std_logic;
    signal blk_cmd_opcode  : std_logic_vector(1 downto 0);
    signal blk_cmd_lba     : std_logic_vector(47 downto 0);
    signal blk_cmd_count   : std_logic_vector(15 downto 0);
    signal blk_cmd_ready   : std_logic := '0';
    signal blk_cpl_valid   : std_logic := '0';
    signal blk_cpl_status  : std_logic_vector(7 downto 0) := BLK_STATUS_OK;

    -- Data streaming (unused)
    signal blk_wr_data     : std_logic_vector(127 downto 0);
    signal blk_wr_valid    : std_logic;
    signal blk_wr_ready    : std_logic := '0';
    signal blk_rd_data     : std_logic_vector(127 downto 0) := (others => '0');
    signal blk_rd_valid    : std_logic := '0';
    signal blk_rd_ready    : std_logic;

    -- DMA stubs
    signal dma_rd_req      : std_logic;
    signal dma_rd_addr     : std_logic_vector(63 downto 0);
    signal dma_rd_len      : std_logic_vector(8 downto 0);
    signal dma_rd_ready    : std_logic := '0';
    signal dma_rd_data     : std_logic_vector(127 downto 0) := (others => '0');
    signal dma_rd_valid    : std_logic := '0';
    signal dma_rd_last     : std_logic := '0';
    signal dma_rd_data_ready : std_logic;
    signal dma_wr_req      : std_logic;
    signal dma_wr_addr     : std_logic_vector(63 downto 0);
    signal dma_wr_len      : std_logic_vector(8 downto 0);
    signal dma_wr_ready    : std_logic := '0';
    signal dma_wr_data     : std_logic_vector(127 downto 0);
    signal dma_wr_valid    : std_logic;
    signal dma_wr_last     : std_logic;
    signal dma_wr_data_ready : std_logic := '0';

    -- PRP walker stubs
    signal walk_start      : std_logic;
    signal walk_prp1       : std_logic_vector(63 downto 0);
    signal walk_prp2       : std_logic_vector(63 downto 0);
    signal walk_length     : std_logic_vector(31 downto 0);
    signal walk_ready      : std_logic := '0';
    signal seg_valid       : std_logic := '0';
    signal seg_addr        : std_logic_vector(63 downto 0) := (others => '0');
    signal seg_len         : std_logic_vector(15 downto 0) := (others => '0');
    signal seg_last        : std_logic := '0';
    signal seg_ready       : std_logic;

    signal mps             : std_logic_vector(3 downto 0) := "0000";

    procedure check(cond : boolean; msg : string) is
    begin
        assert cond report "FAIL: " & msg severity failure;
    end procedure;

begin

    clk <= not clk after CLK_PERIOD / 2;

    dut : entity work.nvme_media_adapter
        generic map (
            G_TOTAL_SECTORS => TOTAL_SECTORS
        )
        port map (
            clk => clk, rst => rst,
            nvme_cmd_valid => nvme_cmd_valid, nvme_cmd_opcode => nvme_cmd_opcode,
            nvme_cmd_lba => nvme_cmd_lba, nvme_cmd_count => nvme_cmd_count,
            nvme_cmd_prp1 => nvme_cmd_prp1, nvme_cmd_prp2 => nvme_cmd_prp2,
            nvme_cmd_ready => nvme_cmd_ready,
            nvme_cpl_valid => nvme_cpl_valid, nvme_cpl_status => nvme_cpl_status,
            blk_cmd_valid => blk_cmd_valid, blk_cmd_opcode => blk_cmd_opcode,
            blk_cmd_lba => blk_cmd_lba, blk_cmd_count => blk_cmd_count,
            blk_cmd_ready => blk_cmd_ready,
            blk_cpl_valid => blk_cpl_valid, blk_cpl_status => blk_cpl_status,
            dma_rd_req => dma_rd_req, dma_rd_addr => dma_rd_addr,
            dma_rd_len => dma_rd_len, dma_rd_ready => dma_rd_ready,
            dma_rd_data => dma_rd_data, dma_rd_valid => dma_rd_valid,
            dma_rd_last => dma_rd_last, dma_rd_data_ready => dma_rd_data_ready,
            dma_wr_req => dma_wr_req, dma_wr_addr => dma_wr_addr,
            dma_wr_len => dma_wr_len, dma_wr_ready => dma_wr_ready,
            dma_wr_data => dma_wr_data, dma_wr_valid => dma_wr_valid,
            dma_wr_last => dma_wr_last, dma_wr_data_ready => dma_wr_data_ready,
            walk_start => walk_start, walk_prp1 => walk_prp1,
            walk_prp2 => walk_prp2, walk_length => walk_length,
            walk_ready => walk_ready,
            seg_valid => seg_valid, seg_addr => seg_addr,
            seg_len => seg_len, seg_last => seg_last, seg_ready => seg_ready,
            mps => mps,
            blk_wr_data => blk_wr_data, blk_wr_valid => blk_wr_valid,
            blk_wr_ready => blk_wr_ready,
            blk_rd_data => blk_rd_data, blk_rd_valid => blk_rd_valid,
            blk_rd_ready => blk_rd_ready
        );

    stim : process
    begin
        report "=== LBA Range Validation Test ===" severity note;
        rst <= '1'; wait for CLK_PERIOD * 5;
        rst <= '0'; wait for CLK_PERIOD * 2;

        -- Wait for ready
        for i in 0 to 20 loop
            if nvme_cmd_ready = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(nvme_cmd_ready = '1', "DUT ready after reset");

        -----------------------------------------------------------------------
        -- Test 1: Out-of-range LBA (LBA=1000, count=0 -> 1 sector, capacity=256)
        -----------------------------------------------------------------------
        report "Test 1: Out-of-range LBA" severity note;
        nvme_cmd_opcode <= IO_READ;
        nvme_cmd_lba <= std_logic_vector(to_unsigned(1000, 64));
        nvme_cmd_count <= x"0000";  -- 1 sector (0-based)
        nvme_cmd_prp1 <= x"0000000000001000";
        nvme_cmd_prp2 <= (others => '0');
        nvme_cmd_valid <= '1';
        wait for CLK_PERIOD;
        nvme_cmd_valid <= '0';

        -- Should get immediate completion with LBA_OUT_OF_RANGE
        for i in 0 to 50 loop
            if nvme_cpl_valid = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(nvme_cpl_valid = '1', "T1: completion valid");
        check(nvme_cpl_status(14 downto 12) = SCT_GENERIC, "T1: SCT = GENERIC");
        check(nvme_cpl_status(11 downto 4) = SC_LBA_OUT_OF_RANGE, "T1: SC = LBA_OUT_OF_RANGE");
        report "  Out-of-range LBA: PASSED" severity note;

        -- Wait for ready
        for i in 0 to 20 loop
            if nvme_cmd_ready = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;

        -----------------------------------------------------------------------
        -- Test 2: Multi-sector overflow (LBA=250, count=7 -> 8 sectors, 250+8=258 > 256)
        -----------------------------------------------------------------------
        report "Test 2: Multi-sector overflow" severity note;
        nvme_cmd_opcode <= IO_WRITE;
        nvme_cmd_lba <= std_logic_vector(to_unsigned(250, 64));
        nvme_cmd_count <= x"0007";  -- 8 sectors (0-based)
        nvme_cmd_prp1 <= x"0000000000001000";
        nvme_cmd_prp2 <= (others => '0');
        nvme_cmd_valid <= '1';
        wait for CLK_PERIOD;
        nvme_cmd_valid <= '0';

        for i in 0 to 50 loop
            if nvme_cpl_valid = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(nvme_cpl_valid = '1', "T2: completion valid");
        check(nvme_cpl_status(11 downto 4) = SC_LBA_OUT_OF_RANGE, "T2: SC = LBA_OUT_OF_RANGE");
        report "  Multi-sector overflow: PASSED" severity note;

        -- Wait for ready
        for i in 0 to 20 loop
            if nvme_cmd_ready = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;

        -----------------------------------------------------------------------
        -- Test 3: Boundary LBA (LBA=255, count=0 -> 1 sector, exact boundary)
        -- 255 + 1 = 256 = TOTAL_SECTORS -> should succeed (not rejected)
        -- Verify command passes LBA validation and reaches flash controller
        -----------------------------------------------------------------------
        report "Test 3: Boundary LBA (last valid sector)" severity note;
        nvme_cmd_opcode <= IO_READ;
        nvme_cmd_lba <= std_logic_vector(to_unsigned(255, 64));
        nvme_cmd_count <= x"0000";  -- 1 sector
        nvme_cmd_prp1 <= x"0000000000001000";
        nvme_cmd_prp2 <= (others => '0');
        nvme_cmd_valid <= '1';
        wait for CLK_PERIOD;
        nvme_cmd_valid <= '0';

        -- Wait for blk_cmd_valid (proves LBA validation passed -> ST_SEND_CMD)
        for i in 0 to 50 loop
            if blk_cmd_valid = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(blk_cmd_valid = '1', "T3: blk_cmd dispatched (LBA accepted)");
        check(blk_cmd_lba = std_logic_vector(to_unsigned(255, 48)), "T3: correct LBA");

        -- Accept the block command
        blk_cmd_ready <= '1';
        wait for CLK_PERIOD;
        blk_cmd_ready <= '0';

        -- Wait for DMA write request (ST_READ_SETUP)
        for i in 0 to 50 loop
            if dma_wr_req = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(dma_wr_req = '1', "T3: DMA write request issued");

        -- Accept DMA write request
        dma_wr_ready <= '1';
        wait for CLK_PERIOD;
        dma_wr_ready <= '0';

        -- ST_READ_DATA: blk_rd_ready <= dma_wr_data_ready (registered)
        -- Drive both dma_wr_data_ready and blk_rd_valid, stream 32 words
        -- First cycle: set dma_wr_data_ready so blk_rd_ready goes high next cycle
        dma_wr_data_ready <= '1';
        wait for CLK_PERIOD;

        -- Now blk_rd_ready='1' (registered from dma_wr_data_ready).
        -- Provide flash data beats. The adapter counts down words_left from 32.
        blk_rd_valid <= '1';
        for i in 0 to 31 loop
            blk_rd_data <= std_logic_vector(to_unsigned(i, 128));
            wait for CLK_PERIOD;
        end loop;
        blk_rd_valid <= '0';
        dma_wr_data_ready <= '0';
        wait for CLK_PERIOD;

        -- Flash completion
        blk_cpl_valid <= '1';
        blk_cpl_status <= BLK_STATUS_OK;
        wait for CLK_PERIOD;
        blk_cpl_valid <= '0';

        -- Wait for NVMe completion
        for i in 0 to 50 loop
            if nvme_cpl_valid = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(nvme_cpl_valid = '1', "T3: completion valid");
        check(nvme_cpl_status(14 downto 12) = SCT_GENERIC, "T3: SCT = GENERIC");
        check(nvme_cpl_status(11 downto 4) = SC_SUCCESS, "T3: SC = SUCCESS");
        report "  Boundary LBA: PASSED" severity note;

        -- Wait for ready
        for i in 0 to 20 loop
            if nvme_cmd_ready = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;

        -----------------------------------------------------------------------
        -- Test 4: Boundary+1 (LBA=256, count=0 -> exactly out of range)
        -----------------------------------------------------------------------
        report "Test 4: LBA = capacity (out of range)" severity note;
        nvme_cmd_opcode <= IO_READ;
        nvme_cmd_lba <= std_logic_vector(to_unsigned(256, 64));
        nvme_cmd_count <= x"0000";
        nvme_cmd_prp1 <= x"0000000000001000";
        nvme_cmd_prp2 <= (others => '0');
        nvme_cmd_valid <= '1';
        wait for CLK_PERIOD;
        nvme_cmd_valid <= '0';

        for i in 0 to 50 loop
            if nvme_cpl_valid = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(nvme_cpl_valid = '1', "T4: completion valid");
        check(nvme_cpl_status(11 downto 4) = SC_LBA_OUT_OF_RANGE, "T4: SC = LBA_OUT_OF_RANGE");
        report "  LBA = capacity: PASSED" severity note;

        report "=== ALL LBA RANGE TESTS PASSED ===" severity note;
        wait for CLK_PERIOD * 5;
        std.env.stop(0);
    end process;

end architecture sim;
