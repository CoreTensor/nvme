-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- nvme_ctrl_fsm.vhd
-- Standard: VHDL-2008
-- NVMe controller state machine: DISABLED -> READY -> SHUTDOWN
-- Reference: NVM Express Base Specification 1.3c, Section 7.6.1

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.nvme_pkg.all;

entity nvme_ctrl_fsm is
    generic (
        ENABLE_TIMEOUT_CYCLES : positive := 256
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- Controller Configuration inputs
        cc_en           : in  std_logic;
        cc_shn          : in  std_logic_vector(1 downto 0);
        cc_mps          : in  std_logic_vector(3 downto 0) := x"0";  -- Memory Page Size (2^(12+MPS))
        cc_iosqes       : in  std_logic_vector(3 downto 0) := x"6";  -- I/O SQ entry size (2^N)
        cc_iocqes       : in  std_logic_vector(3 downto 0) := x"4";  -- I/O CQ entry size (2^N)

        -- Admin queue configuration validation
        aqa_asqs        : in  std_logic_vector(11 downto 0);
        aqa_acqs        : in  std_logic_vector(11 downto 0);
        asq_addr        : in  std_logic_vector(63 downto 0);
        acq_addr        : in  std_logic_vector(63 downto 0);

        -- Fatal error input
        fatal_error     : in  std_logic;

        -- Controller Status outputs
        csts_rdy        : out std_logic;
        csts_cfs        : out std_logic;
        csts_shst       : out std_logic_vector(1 downto 0);

        -- Queue manager control
        init_admin_queue: out std_logic;
        drain_queues    : out std_logic;
        queues_drained  : in  std_logic;

        -- Operational status
        ctrl_enabled    : out std_logic  -- Controller is operational
    );
end entity nvme_ctrl_fsm;

architecture rtl of nvme_ctrl_fsm is

    type ctrl_state_t is (
        ST_RESET_DISABLED,  -- CC.EN=0, CSTS.RDY=0
        ST_WAIT_ENABLE,     -- Validating AQA/ASQ/ACQ
        ST_READY,           -- CSTS.RDY=1, operational
        ST_DRAIN,           -- CC.EN=0, draining queues
        ST_SHUTDOWN,        -- CC.SHN!=0, shutdown in progress
        ST_FATAL            -- CSTS.CFS=1, fatal error
    );

    signal state        : ctrl_state_t := ST_RESET_DISABLED;

    -- Internal registers
    signal rdy_r        : std_logic := '0';
    signal cfs_r        : std_logic := '0';
    signal shst_r       : std_logic_vector(1 downto 0) := SHST_NORMAL;

    -- Timeout counter for enable (CAP.TO = 40 * 500ms = 20s)
    signal enable_timer : unsigned(32 downto 0) := (others => '0');
    constant ENABLE_TIMEOUT : unsigned(32 downto 0) :=
        to_unsigned(ENABLE_TIMEOUT_CYCLES - 1, 33);

    -- Validation signals
    signal aq_valid     : std_logic := '0';
    signal es_valid     : std_logic := '0';

    -- Page alignment mask based on MPS (2^(12+MPS) alignment required)
    -- MPS=0: 4KB (bits 11:0 must be 0)
    -- MPS=1: 8KB (bits 12:0 must be 0)
    -- etc.
    signal align_mask   : std_logic_vector(19 downto 0) := (others => '0');
    signal asq_aligned  : std_logic := '0';
    signal acq_aligned  : std_logic := '0';

    -- Deferred init: set when transitioning to ST_READY, consumed one cycle later
    signal need_admin_init : std_logic := '0';

begin

    -- Output assignments
    csts_rdy     <= rdy_r;
    csts_cfs     <= cfs_r;
    csts_shst    <= shst_r;
    ctrl_enabled <= '1' when state = ST_READY else '0';

    -- Generate alignment mask based on MPS
    -- MPS=0: mask = 0x0FFF (12 bits)
    -- MPS=1: mask = 0x1FFF (13 bits)
    -- MPS=2: mask = 0x3FFF (14 bits), etc.
    process(cc_mps)
        variable shift : natural;
    begin
        shift := safe_to_int(cc_mps);
        align_mask <= std_logic_vector(to_unsigned((2**(12 + shift)) - 1, 20));
    end process;

    -- Check ASQ/ACQ alignment based on MPS
    asq_aligned <= '1' when (asq_addr(19 downto 0) and align_mask) = x"00000" else '0';
    acq_aligned <= '1' when (acq_addr(19 downto 0) and align_mask) = x"00000" else '0';

    -- IOSQES must be 6 (64B), IOCQES must be 4 (16B) per NVMe 1.3c
    es_valid <= '1' when cc_iosqes = x"6" and cc_iocqes = x"4" else '0';

    -- Admin queue validation (MPS-aware alignment + entry size check)
    aq_valid <= '1' when asq_aligned = '1' and
                         acq_aligned = '1' and
                         unsigned(aqa_asqs) > 0 and
                         unsigned(aqa_acqs) > 0 and
                         es_valid = '1'
                else '0';

    -- State machine
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                state        <= ST_RESET_DISABLED;
                rdy_r        <= '0';
                cfs_r        <= '0';
                shst_r       <= SHST_NORMAL;
                enable_timer <= (others => '0');
                init_admin_queue <= '0';
                drain_queues <= '0';
            else
                -- Default pulse signals
                init_admin_queue <= '0';
                drain_queues <= '0';

                case state is
                    when ST_RESET_DISABLED =>
                        rdy_r  <= '0';
                        cfs_r  <= '0';
                        shst_r <= SHST_NORMAL;
                        need_admin_init <= '0';

                        if cc_en = '1' then
                            state <= ST_WAIT_ENABLE;
                            enable_timer <= (others => '0');
                        end if;

                    when ST_WAIT_ENABLE =>
                        enable_timer <= enable_timer + 1;

                        -- Validate admin queue configuration
                        if aq_valid = '1' then
                            -- Configuration valid, transition to ready
                            -- Defer init_admin_queue by one cycle so ctrl_enabled='1'
                            -- when queue_mgr sees the pulse
                            state <= ST_READY;
                            rdy_r <= '1';
                            need_admin_init <= '1';
                        elsif cc_en = '0' then
                            -- Enable withdrawn
                            state <= ST_RESET_DISABLED;
                        elsif enable_timer = ENABLE_TIMEOUT then
                            -- Timeout without valid config
                            state <= ST_FATAL;
                            cfs_r <= '1';
                        end if;

                    when ST_READY =>
                        rdy_r <= '1';

                        -- Fire deferred admin queue init (now ctrl_enabled='1')
                        if need_admin_init = '1' then
                            init_admin_queue <= '1';
                            need_admin_init <= '0';
                        end if;

                        if fatal_error = '1' then
                            state <= ST_FATAL;
                            cfs_r <= '1';
                        elsif cc_shn /= SHN_NONE then
                            -- Shutdown requested
                            state <= ST_SHUTDOWN;
                            shst_r <= SHST_OCCURRING;
                            drain_queues <= '1';
                        elsif cc_en = '0' then
                            -- Disable requested
                            state <= ST_DRAIN;
                            drain_queues <= '1';
                        end if;

                    when ST_DRAIN =>
                        -- Wait for queues to drain
                        if queues_drained = '1' then
                            state <= ST_RESET_DISABLED;
                            rdy_r <= '0';
                        elsif cc_en = '1' then
                            -- Re-enable requested during drain - go back to ready
                            state <= ST_READY;
                        end if;

                    when ST_SHUTDOWN =>
                        -- Once queues are drained, set SHST_COMPLETE
                        -- Otherwise keep SHST_OCCURRING (initial set on entry)
                        if queues_drained = '1' or shst_r = SHST_COMPLETE then
                            shst_r <= SHST_COMPLETE;
                        else
                            shst_r <= SHST_OCCURRING;
                        end if;

                        -- Wait for CC.EN=0 to exit shutdown (SHST must be complete first)
                        if cc_en = '0' and shst_r = SHST_COMPLETE then
                            state <= ST_RESET_DISABLED;
                            rdy_r <= '0';
                        end if;

                    when ST_FATAL =>
                        cfs_r <= '1';
                        rdy_r <= '0';

                        -- Only way out is CC.EN=0
                        if cc_en = '0' then
                            state <= ST_RESET_DISABLED;
                            cfs_r <= '0';
                        end if;

                    when others =>
                        state <= ST_RESET_DISABLED;

                end case;
            end if;
        end if;
    end process;

end architecture rtl;
