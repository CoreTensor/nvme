-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- nvme_megatest.vhd
-- Standard: VHDL-2008
-- ECP5 FPGA test: Full NVMe E2E with FTL (Phase 12)
--
-- DUT: nvme_top (full NVMe stack, PHY_QSPI, ENABLE_FTL=true)
-- Uses eth_bram_axi_slave (16KB) as host memory for DMA.
-- MSI-X writes accepted by simple sink.
--
-- Host BRAM layout (byte addresses):
--   0x0000-0x00FF  Admin SQ (4 entries x 64B)
--   0x0100-0x02FF  I/O SQ 1 (8 entries x 64B)
--   0x1000-0x103F  Admin CQ (4 entries x 16B)
--   0x1040-0x10BF  I/O CQ 1 (8 entries x 16B)
--   0x2000-0x2FFF  Data region A (4KB write source)
--   0x3000-0x3FFF  Data region B (4KB read dest)
--
-- Tests (12):
--   1:  Admin Identify Controller
--   2:  Admin Create I/O CQ (QID=1, 8 entries)
--   3:  Admin Create I/O SQ (QID=1, CQID=1, 8 entries)
--   4:  Admin Set Features (NUM_QUEUES)
--   5:  Fill A + I/O Write LBA 0 (pattern A = counter)
--   6:  I/O Read LBA 0, verify pattern A
--   7:  Fill A + I/O Write LBA 1 (pattern B = inverted)
--   8:  I/O Read LBA 1, verify pattern B
--   9:  Fill A + I/O Write LBA 0 (pattern C = XOR 0x55, FTL overwrite)
--   10: I/O Read LBA 0, verify pattern C (FTL remap)
--   11: I/O Read LBA 1, verify pattern B still intact (FTL isolation)
--   12: I/O Write OOB LBA, verify error CQE
--
-- 8-entry I/O queues: all 8 I/O completions in one CQ pass (phase=1).
-- LED protocol: LED7=heartbeat, LED6:0=test# during run, knight rider=PASS
-- Watchdog: 60s at 24 MHz

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.axi4_pkg.all;
use work.flash_pkg.all;

entity nvme_megatest is
    port (
        sys_clk  : in  std_logic;
        pll_lock : in  std_logic;
        led_o    : out std_logic_vector(7 downto 0);

        spi_sclk : out std_logic;
        spi_cs_n : out std_logic;
        spi_io_o : out std_logic_vector(3 downto 0);
        spi_io_i : in  std_logic_vector(3 downto 0);
        spi_io_t : out std_logic_vector(3 downto 0)
    );
end entity nvme_megatest;

architecture rtl of nvme_megatest is

    -- Reset synchronizer
    signal rst_sr : std_logic_vector(3 downto 0) := (others => '1');
    signal rst    : std_logic;

    -- PCI config interface
    signal cfg_addr  : std_logic_vector(7 downto 0)  := (others => '0');
    signal cfg_wdata : std_logic_vector(31 downto 0) := (others => '0');
    signal cfg_wen   : std_logic := '0';
    signal cfg_be    : std_logic_vector(3 downto 0)  := (others => '0');
    signal cfg_rdata : std_logic_vector(31 downto 0);
    signal cfg_ren   : std_logic := '0';

    -- BAR0 register interface
    signal reg_addr  : std_logic_vector(15 downto 0) := (others => '0');
    signal reg_wdata : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_wen   : std_logic := '0';
    signal reg_be    : std_logic_vector(3 downto 0)  := (others => '0');
    signal reg_rdata : std_logic_vector(31 downto 0);
    signal reg_ren   : std_logic := '0';

    -- AXI4 DMA master (nvme_top -> BRAM)
    signal dma_m2s : axi4_m2s_t;
    signal dma_s2m : axi4_s2m_t;

    -- MSI-X AXI-Lite sink (not used — just accept)
    signal msi_awaddr  : std_logic_vector(63 downto 0);
    signal msi_awvalid : std_logic;
    signal msi_wdata   : std_logic_vector(31 downto 0);
    signal msi_wstrb   : std_logic_vector(3 downto 0);
    signal msi_wvalid  : std_logic;
    signal msi_bresp   : std_logic_vector(1 downto 0);
    signal msi_bvalid  : std_logic;
    signal msi_bready  : std_logic;
    signal intx_irq    : std_logic;

    -- BRAM DA port
    signal da_addr  : std_logic_vector(13 downto 0) := (others => '0');
    signal da_wdata : std_logic_vector(7 downto 0)  := (others => '0');
    signal da_wen   : std_logic := '0';
    signal da_rdata : std_logic_vector(7 downto 0);

    -- Test FSM
    type state_t is (
        ST_RESET_WAIT,
        -- Init
        INIT_BM, INIT_BM_W,
        INIT_AQA, INIT_ASQ_LO, INIT_ASQ_HI, INIT_ACQ_LO, INIT_ACQ_HI,
        INIT_CC, INIT_POLL, INIT_POLL_W, INIT_POLL_C,
        -- Generic command: preload SQE, doorbell, poll CQE, advance head
        CMD_PRELOAD, CMD_DOORBELL,
        CMD_POLL_SETUP, CMD_POLL_PRIME, CMD_POLL_READ,
        CMD_STATUS_SETUP, CMD_STATUS_PRIME, CMD_STATUS_READ,
        CMD_CQ_HEAD,
        -- Data fill/verify
        DATA_FILL,
        DATA_VERIFY_SETUP, DATA_VERIFY_PRIME, DATA_VERIFY_READ,
        -- Result
        ST_PASS, ST_FAIL
    );
    signal state : state_t := ST_RESET_WAIT;

    -- Reset wait counter
    signal rst_wait : unsigned(7 downto 0) := (others => '0');

    -- Test number for LED display
    signal test_num : unsigned(6 downto 0) := (others => '0');

    -- Poll counter
    signal poll_cnt : unsigned(23 downto 0) := (others => '0');

    -- DA preload byte index (0..63)
    signal da_byte_idx : unsigned(5 downto 0) := (others => '0');

    -- SQE buffer
    type sqe_data_t is array (0 to 63) of std_logic_vector(7 downto 0);
    signal sqe_buf : sqe_data_t := (others => x"00");

    -- DA preload base address for SQE write
    signal da_base : unsigned(13 downto 0) := (others => '0');

    -- Data fill/verify index
    signal data_idx : unsigned(11 downto 0) := (others => '0');

    -- Command context
    signal is_admin_cmd   : std_logic := '0';
    signal cqe_poll_addr  : unsigned(13 downto 0) := (others => '0');
    signal cqe_stat_addr  : unsigned(13 downto 0) := (others => '0');
    signal expect_status  : std_logic_vector(7 downto 0) := x"00";
    signal doorbell_addr  : std_logic_vector(15 downto 0) := x"1000";
    signal doorbell_val   : std_logic_vector(31 downto 0) := (others => '0');
    signal cqhead_addr    : std_logic_vector(15 downto 0) := x"1004";
    signal cqhead_val     : std_logic_vector(31 downto 0) := (others => '0');

    -- Expected data pattern for verify
    -- 00=counter, 01=inverted, 10=XOR 0x55
    signal expect_pat : std_logic_vector(1 downto 0) := "00";

    -- Sequence counter (0-based test step, drives dispatch)
    signal seq : unsigned(3 downto 0) := (others => '0');

    -- Heartbeat
    signal hb_cnt : unsigned(24 downto 0) := (others => '0');

    -- Knight rider
    signal kr_cnt : unsigned(23 downto 0) := (others => '0');
    signal kr_reg : std_logic_vector(6 downto 0) := "0000001";
    signal kr_dir : std_logic := '0';

    -- Watchdog (60s at 24 MHz = 1.44B, fits in 31 bits)
    signal wdog_cnt : unsigned(30 downto 0) := (others => '0');
    constant WDOG_MAX : unsigned(30 downto 0) :=
        to_unsigned(1_440_000_000 - 1, 31);

    ---------------------------------------------------------------------------
    -- SQE builders
    ---------------------------------------------------------------------------
    procedure build_sqe_identify(signal buf : out sqe_data_t) is
    begin
        for i in 0 to 63 loop buf(i) <= x"00"; end loop;
        buf(0)  <= x"06";  buf(2)  <= x"01";  -- Identify, CID=1
        buf(24) <= x"00";  buf(25) <= x"20";  -- PRP1=0x2000
        buf(40) <= x"01";                      -- CNS=1
    end procedure;

    procedure build_sqe_create_iocq(signal buf : out sqe_data_t) is
    begin
        for i in 0 to 63 loop buf(i) <= x"00"; end loop;
        buf(0)  <= x"05";  buf(2)  <= x"02";  -- Create I/O CQ, CID=2
        buf(24) <= x"40";  buf(25) <= x"10";  -- PRP1=0x1040
        buf(40) <= x"01";  buf(42) <= x"07";  -- QID=1, QSIZE=7 (8 entries)
        buf(44) <= x"01";                      -- PC=1
    end procedure;

    procedure build_sqe_create_iosq(signal buf : out sqe_data_t) is
    begin
        for i in 0 to 63 loop buf(i) <= x"00"; end loop;
        buf(0)  <= x"01";  buf(2)  <= x"03";  -- Create I/O SQ, CID=3
        buf(25) <= x"01";                      -- PRP1=0x0100
        buf(40) <= x"01";  buf(42) <= x"07";  -- QID=1, QSIZE=7 (8 entries)
        buf(44) <= x"01";  buf(46) <= x"01";  -- PC=1, CQID=1
    end procedure;

    procedure build_sqe_set_features(signal buf : out sqe_data_t) is
    begin
        for i in 0 to 63 loop buf(i) <= x"00"; end loop;
        buf(0)  <= x"09";  buf(2)  <= x"04";  -- Set Features, CID=4
        buf(40) <= x"07";                      -- FID=NUM_QUEUES
    end procedure;

    procedure build_sqe_io(
        signal   buf     : out sqe_data_t;
        constant opcode  : in  std_logic_vector(7 downto 0);
        constant cid_lo  : in  std_logic_vector(7 downto 0);
        constant lba_lo  : in  std_logic_vector(7 downto 0);
        constant prp1_b1 : in  std_logic_vector(7 downto 0)
    ) is
    begin
        for i in 0 to 63 loop buf(i) <= x"00"; end loop;
        buf(0) <= opcode;  buf(2) <= cid_lo;
        buf(4) <= x"01";  buf(25) <= prp1_b1;  buf(40) <= lba_lo;
    end procedure;

    procedure build_sqe_io_oob(signal buf : out sqe_data_t) is
    begin
        for i in 0 to 63 loop buf(i) <= x"00"; end loop;
        buf(0)  <= x"01";  buf(2)  <= x"20";  -- Write, CID=0x20
        buf(4)  <= x"01";  buf(25) <= x"20";  -- NSID=1, PRP1=0x2000
        buf(40) <= x"FF";                      -- LBA=0xFF (OOB)
    end procedure;

    ---------------------------------------------------------------------------
    -- Dispatch: set up command context for given step
    ---------------------------------------------------------------------------
    -- Admin CQ entry byte-14 addr: 0x1000 + entry*16 + 14
    -- I/O CQ entry byte-14 addr:   0x1040 + entry*16 + 14
    ---------------------------------------------------------------------------

begin

    ---------------------------------------------------------------------------
    -- Reset synchronizer
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            rst_sr <= rst_sr(2 downto 0) & (not pll_lock);
        end if;
    end process;
    rst <= rst_sr(3);

    ---------------------------------------------------------------------------
    -- Heartbeat
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            hb_cnt <= hb_cnt + 1;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- DUT: NVMe Top (FTL enabled)
    ---------------------------------------------------------------------------
    u_nvme : entity work.nvme_top
        generic map (
            MEDIA_SECTORS       => 16,
            SYNTHESIS           => true,
            FLASH_PHY_TYPE      => PHY_QSPI,
            ENABLE_FTL          => true,
            FLASH_PAGE_SIZE     => 4096,
            FLASH_PAGES_PER_BLK => 1,
            FLASH_SECTOR_SIZE   => 4096,
            QSPI_CLK_DIV        => 6,
            FLASH_OFFSET         => 16#400000#,
            LBA_DATA_SIZE_LOG2   => 12,
            NPP_DMEM_SIZE        => 8192
        )
        port map (
            clk             => sys_clk,
            rst             => rst,
            cfg_addr        => cfg_addr,
            cfg_wdata       => cfg_wdata,
            cfg_wen         => cfg_wen,
            cfg_be          => cfg_be,
            cfg_rdata       => cfg_rdata,
            cfg_ren         => cfg_ren,
            reg_addr        => reg_addr,
            reg_wdata       => reg_wdata,
            reg_wen         => reg_wen,
            reg_be          => reg_be,
            reg_rdata       => reg_rdata,
            reg_ren         => reg_ren,
            m_axi_awaddr    => dma_m2s.awaddr,
            m_axi_awlen     => dma_m2s.awlen,
            m_axi_awsize    => dma_m2s.awsize,
            m_axi_awburst   => dma_m2s.awburst,
            m_axi_awvalid   => dma_m2s.awvalid,
            m_axi_awready   => dma_s2m.awready,
            m_axi_wdata     => dma_m2s.wdata,
            m_axi_wstrb     => dma_m2s.wstrb,
            m_axi_wlast     => dma_m2s.wlast,
            m_axi_wvalid    => dma_m2s.wvalid,
            m_axi_wready    => dma_s2m.wready,
            m_axi_bresp     => dma_s2m.bresp,
            m_axi_bvalid    => dma_s2m.bvalid,
            m_axi_bready    => dma_m2s.bready,
            m_axi_araddr    => dma_m2s.araddr,
            m_axi_arlen     => dma_m2s.arlen,
            m_axi_arsize    => dma_m2s.arsize,
            m_axi_arburst   => dma_m2s.arburst,
            m_axi_arvalid   => dma_m2s.arvalid,
            m_axi_arready   => dma_s2m.arready,
            m_axi_rdata     => dma_s2m.rdata,
            m_axi_rresp     => dma_s2m.rresp,
            m_axi_rlast     => dma_s2m.rlast,
            m_axi_rvalid    => dma_s2m.rvalid,
            m_axi_rready    => dma_m2s.rready,
            msi_axi_awaddr  => msi_awaddr,
            msi_axi_awvalid => msi_awvalid,
            msi_axi_awready => '1',
            msi_axi_wdata   => msi_wdata,
            msi_axi_wstrb   => msi_wstrb,
            msi_axi_wvalid  => msi_wvalid,
            msi_axi_wready  => '1',
            msi_axi_bresp   => "00",
            msi_axi_bvalid  => msi_wvalid,
            msi_axi_bready  => msi_bready,
            intx_irq        => intx_irq,
            spi_sclk        => spi_sclk,
            spi_cs_n        => spi_cs_n,
            spi_io_o        => spi_io_o,
            spi_io_i        => spi_io_i,
            spi_io_t        => spi_io_t
        );

    dma_m2s.awid    <= (others => '0');
    dma_m2s.awlock  <= '0';
    dma_m2s.awcache <= (others => '0');
    dma_m2s.awprot  <= (others => '0');
    dma_m2s.awqos   <= (others => '0');
    dma_m2s.arid    <= (others => '0');
    dma_m2s.arlock  <= '0';
    dma_m2s.arcache <= (others => '0');
    dma_m2s.arprot  <= (others => '0');
    dma_m2s.arqos   <= (others => '0');

    ---------------------------------------------------------------------------
    -- BRAM slave (16KB)
    ---------------------------------------------------------------------------
    u_bram : entity work.eth_bram_axi_slave
        generic map (
            G_ADDR_BITS => 14
        )
        port map (
            clk      => sys_clk,
            rst      => rst,
            axi_in   => dma_m2s,
            axi_out  => dma_s2m,
            da_addr  => da_addr,
            da_wdata => da_wdata,
            da_wen   => da_wen,
            da_rdata => da_rdata
        );

    ---------------------------------------------------------------------------
    -- LED output
    ---------------------------------------------------------------------------
    process(state, test_num, hb_cnt, kr_reg)
    begin
        if state = ST_PASS then
            led_o <= not (hb_cnt(24) & kr_reg);
        elsif state = ST_FAIL then
            led_o <= not x"FF";
        else
            led_o <= not (hb_cnt(24) & std_logic_vector(test_num));
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Knight rider
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if state = ST_PASS then
                kr_cnt <= kr_cnt + 1;
                if kr_cnt = 0 then
                    if kr_dir = '0' then
                        kr_reg <= kr_reg(5 downto 0) & '0';
                        if kr_reg(5) = '1' then kr_dir <= '1'; end if;
                    else
                        kr_reg <= '0' & kr_reg(6 downto 1);
                        if kr_reg(1) = '1' then kr_dir <= '0'; end if;
                    end if;
                end if;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Main FSM
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if rst = '1' then
                state        <= ST_RESET_WAIT;
                cfg_wen      <= '0';
                cfg_ren      <= '0';
                reg_wen      <= '0';
                reg_ren      <= '0';
                da_wen       <= '0';
                test_num     <= (others => '0');
                rst_wait     <= (others => '0');
                wdog_cnt     <= (others => '0');
                poll_cnt     <= (others => '0');
                da_byte_idx  <= (others => '0');
                data_idx     <= (others => '0');
                seq          <= (others => '0');
                expect_pat   <= "00";
            else
                cfg_wen <= '0';
                cfg_ren <= '0';
                reg_wen <= '0';
                reg_ren <= '0';
                da_wen  <= '0';

                -- Watchdog
                if state /= ST_PASS and state /= ST_FAIL
                   and state /= ST_RESET_WAIT then
                    if wdog_cnt = WDOG_MAX then
                        state <= ST_FAIL;
                    else
                        wdog_cnt <= wdog_cnt + 1;
                    end if;
                end if;

                case state is
                    when ST_RESET_WAIT =>
                        rst_wait <= rst_wait + 1;
                        if rst_wait(7) = '1' then
                            state <= INIT_BM;
                        end if;

                    -- Init: bus master
                    when INIT_BM =>
                        cfg_addr <= x"04"; cfg_wdata <= x"00000006";
                        cfg_be <= "0011"; cfg_wen <= '1';
                        state <= INIT_BM_W;
                    when INIT_BM_W =>
                        state <= INIT_AQA;

                    -- Init: AQA/ASQ/ACQ
                    when INIT_AQA =>
                        reg_addr <= x"0024"; reg_wdata <= x"00030003";
                        reg_be <= "1111"; reg_wen <= '1';
                        state <= INIT_ASQ_LO;
                    when INIT_ASQ_LO =>
                        reg_addr <= x"0028"; reg_wdata <= x"00000000";
                        reg_be <= "1111"; reg_wen <= '1';
                        state <= INIT_ASQ_HI;
                    when INIT_ASQ_HI =>
                        reg_addr <= x"002C"; reg_wdata <= x"00000000";
                        reg_be <= "1111"; reg_wen <= '1';
                        state <= INIT_ACQ_LO;
                    when INIT_ACQ_LO =>
                        reg_addr <= x"0030"; reg_wdata <= x"00001000";
                        reg_be <= "1111"; reg_wen <= '1';
                        state <= INIT_ACQ_HI;
                    when INIT_ACQ_HI =>
                        reg_addr <= x"0034"; reg_wdata <= x"00000000";
                        reg_be <= "1111"; reg_wen <= '1';
                        state <= INIT_CC;

                    -- Init: CC.EN=1, poll RDY
                    when INIT_CC =>
                        reg_addr <= x"0014"; reg_wdata <= x"00460001";
                        reg_be <= "1111"; reg_wen <= '1';
                        poll_cnt <= (others => '0');
                        state <= INIT_POLL;
                    when INIT_POLL =>
                        reg_addr <= x"001C"; reg_ren <= '1';
                        state <= INIT_POLL_W;
                    when INIT_POLL_W =>
                        state <= INIT_POLL_C;
                    when INIT_POLL_C =>
                        if reg_rdata(1) = '1' then
                            state <= ST_FAIL;
                        elsif reg_rdata(0) = '1' then
                            -- RDY: dispatch step 0 (Test 1: Identify)
                            seq <= (others => '0');
                            test_num <= "0000001";
                            build_sqe_identify(sqe_buf);
                            -- Admin SQ entry 0 at 0x0000
                            da_base       <= (others => '0');
                            da_byte_idx   <= (others => '0');
                            is_admin_cmd  <= '1';
                            doorbell_addr <= x"1000";
                            doorbell_val  <= x"00000001";
                            cqe_poll_addr <= to_unsigned(16#100E#, 14);
                            cqe_stat_addr <= to_unsigned(16#100F#, 14);
                            expect_status <= x"00";
                            cqhead_addr   <= x"1004";
                            cqhead_val    <= x"00000001";
                            state         <= CMD_PRELOAD;
                        else
                            poll_cnt <= poll_cnt + 1;
                            if poll_cnt(23) = '1' then
                                state <= ST_FAIL;
                            else
                                state <= INIT_POLL;
                            end if;
                        end if;

                    -----------------------------------------------------------
                    -- Generic command engine
                    -----------------------------------------------------------
                    when CMD_PRELOAD =>
                        da_addr  <= std_logic_vector(da_base + da_byte_idx);
                        da_wdata <= sqe_buf(to_integer(da_byte_idx));
                        da_wen   <= '1';
                        if da_byte_idx = 63 then
                            da_byte_idx <= (others => '0');
                            state       <= CMD_DOORBELL;
                        else
                            da_byte_idx <= da_byte_idx + 1;
                        end if;

                    when CMD_DOORBELL =>
                        reg_addr  <= doorbell_addr;
                        reg_wdata <= doorbell_val;
                        reg_be    <= "1111";
                        reg_wen   <= '1';
                        poll_cnt  <= (others => '0');
                        state     <= CMD_POLL_SETUP;

                    when CMD_POLL_SETUP =>
                        da_addr <= std_logic_vector(cqe_poll_addr);
                        state   <= CMD_POLL_PRIME;
                    when CMD_POLL_PRIME =>
                        state <= CMD_POLL_READ;
                    when CMD_POLL_READ =>
                        if da_rdata(0) = '1' then
                            da_addr <= std_logic_vector(cqe_stat_addr);
                            state   <= CMD_STATUS_SETUP;
                        else
                            poll_cnt <= poll_cnt + 1;
                            if poll_cnt(23) = '1' then
                                state <= ST_FAIL;
                            else
                                state <= CMD_POLL_SETUP;
                            end if;
                        end if;

                    when CMD_STATUS_SETUP =>
                        state <= CMD_STATUS_PRIME;
                    when CMD_STATUS_PRIME =>
                        state <= CMD_STATUS_READ;
                    when CMD_STATUS_READ =>
                        if da_rdata = expect_status then
                            state <= CMD_CQ_HEAD;
                        else
                            state <= ST_FAIL;
                        end if;

                    -----------------------------------------------------------
                    -- CQ head advance + dispatch next step
                    -----------------------------------------------------------
                    when CMD_CQ_HEAD =>
                        reg_addr  <= cqhead_addr;
                        reg_wdata <= cqhead_val;
                        reg_be    <= "1111";
                        reg_wen   <= '1';
                        seq       <= seq + 1;

                        case seq is
                            -- After Test 1 (Identify) → Test 2 (Create I/O CQ)
                            when x"0" =>
                                test_num <= "0000010";
                                build_sqe_create_iocq(sqe_buf);
                                da_base       <= to_unsigned(16#0040#, 14);
                                da_byte_idx   <= (others => '0');
                                is_admin_cmd  <= '1';
                                doorbell_addr <= x"1000";
                                doorbell_val  <= x"00000002";
                                cqe_poll_addr <= to_unsigned(16#101E#, 14);
                                cqe_stat_addr <= to_unsigned(16#101F#, 14);
                                expect_status <= x"00";
                                cqhead_addr   <= x"1004";
                                cqhead_val    <= x"00000002";
                                state         <= CMD_PRELOAD;

                            -- After Test 2 → Test 3 (Create I/O SQ)
                            when x"1" =>
                                test_num <= "0000011";
                                build_sqe_create_iosq(sqe_buf);
                                da_base       <= to_unsigned(16#0080#, 14);
                                da_byte_idx   <= (others => '0');
                                is_admin_cmd  <= '1';
                                doorbell_addr <= x"1000";
                                doorbell_val  <= x"00000003";
                                cqe_poll_addr <= to_unsigned(16#102E#, 14);
                                cqe_stat_addr <= to_unsigned(16#102F#, 14);
                                expect_status <= x"00";
                                cqhead_addr   <= x"1004";
                                cqhead_val    <= x"00000003";
                                state         <= CMD_PRELOAD;

                            -- After Test 3 → Test 4 (Set Features)
                            when x"2" =>
                                test_num <= "0000100";
                                build_sqe_set_features(sqe_buf);
                                da_base       <= to_unsigned(16#00C0#, 14);
                                da_byte_idx   <= (others => '0');
                                is_admin_cmd  <= '1';
                                doorbell_addr <= x"1000";
                                doorbell_val  <= x"00000000"; -- tail wraps
                                cqe_poll_addr <= to_unsigned(16#103E#, 14);
                                cqe_stat_addr <= to_unsigned(16#103F#, 14);
                                expect_status <= x"00";
                                cqhead_addr   <= x"1004";
                                cqhead_val    <= x"00000000"; -- head wraps
                                state         <= CMD_PRELOAD;

                            -- After Test 4 → Fill A + Test 5
                            when x"3" =>
                                test_num   <= "0000101";
                                data_idx   <= (others => '0');
                                expect_pat <= "00"; -- counter
                                state      <= DATA_FILL;

                            -- After Test 5 → Test 6 (Read LBA 0)
                            when x"4" =>
                                test_num <= "0000110";
                                build_sqe_io(sqe_buf, x"02", x"11",
                                             x"00", x"30");
                                da_base       <= to_unsigned(16#0140#, 14);
                                da_byte_idx   <= (others => '0');
                                is_admin_cmd  <= '0';
                                doorbell_addr <= x"1008";
                                doorbell_val  <= x"00000002";
                                cqe_poll_addr <= to_unsigned(16#105E#, 14);
                                cqe_stat_addr <= to_unsigned(16#105F#, 14);
                                expect_status <= x"00";
                                cqhead_addr   <= x"100C";
                                cqhead_val    <= x"00000002";
                                state         <= CMD_PRELOAD;

                            -- After Test 6 → Verify B=A, then Fill A + Test 7
                            when x"5" =>
                                data_idx   <= (others => '0');
                                expect_pat <= "00"; -- verify pattern A
                                state      <= DATA_VERIFY_SETUP;

                            -- After Test 7 → Test 8 (Read LBA 1)
                            when x"6" =>
                                test_num <= "0001000";
                                build_sqe_io(sqe_buf, x"02", x"13",
                                             x"01", x"30");
                                da_base       <= to_unsigned(16#01C0#, 14);
                                da_byte_idx   <= (others => '0');
                                is_admin_cmd  <= '0';
                                doorbell_addr <= x"1008";
                                doorbell_val  <= x"00000004";
                                cqe_poll_addr <= to_unsigned(16#107E#, 14);
                                cqe_stat_addr <= to_unsigned(16#107F#, 14);
                                expect_status <= x"00";
                                cqhead_addr   <= x"100C";
                                cqhead_val    <= x"00000004";
                                state         <= CMD_PRELOAD;

                            -- After Test 8 → Verify B=B, then Fill A + Test 9
                            when x"7" =>
                                data_idx   <= (others => '0');
                                expect_pat <= "01"; -- verify pattern B
                                state      <= DATA_VERIFY_SETUP;

                            -- After Test 9 → Test 10 (Read LBA 0)
                            when x"8" =>
                                test_num <= "0001010";
                                build_sqe_io(sqe_buf, x"02", x"15",
                                             x"00", x"30");
                                da_base       <= to_unsigned(16#0240#, 14);
                                da_byte_idx   <= (others => '0');
                                is_admin_cmd  <= '0';
                                doorbell_addr <= x"1008";
                                doorbell_val  <= x"00000006";
                                cqe_poll_addr <= to_unsigned(16#109E#, 14);
                                cqe_stat_addr <= to_unsigned(16#109F#, 14);
                                expect_status <= x"00";
                                cqhead_addr   <= x"100C";
                                cqhead_val    <= x"00000006";
                                state         <= CMD_PRELOAD;

                            -- After Test 10 → Verify B=C, then Test 11
                            when x"9" =>
                                data_idx   <= (others => '0');
                                expect_pat <= "10"; -- verify pattern C
                                state      <= DATA_VERIFY_SETUP;

                            -- After Test 11 → Verify B=B, then Test 12
                            when x"A" =>
                                data_idx   <= (others => '0');
                                expect_pat <= "01"; -- verify pattern B
                                state      <= DATA_VERIFY_SETUP;

                            -- After Test 12 → PASS
                            when x"B" =>
                                state <= ST_PASS;

                            when others =>
                                state <= ST_FAIL;
                        end case;

                    -----------------------------------------------------------
                    -- Data fill: write pattern to region A (0x2000)
                    -- Pattern: counter (00), inverted (01), XOR 0x55 (10)
                    -----------------------------------------------------------
                    when DATA_FILL =>
                        da_addr <= std_logic_vector(
                                   to_unsigned(16#2000#, 14) + data_idx);
                        case expect_pat is
                            when "00" =>
                                da_wdata <= std_logic_vector(
                                            data_idx(7 downto 0));
                            when "01" =>
                                da_wdata <= not std_logic_vector(
                                            data_idx(7 downto 0));
                            when "10" =>
                                da_wdata <= std_logic_vector(
                                            data_idx(7 downto 0)) xor x"55";
                            when others =>
                                da_wdata <= std_logic_vector(
                                            data_idx(7 downto 0));
                        end case;
                        da_wen <= '1';
                        if data_idx = 4095 then
                            da_byte_idx <= (others => '0');
                            -- After fill, issue I/O Write command
                            -- seq determines which write
                            case seq is
                                -- seq=4 → Test 5: Write LBA 0 (pattern A)
                                when x"4" =>
                                    build_sqe_io(sqe_buf, x"01", x"10",
                                                 x"00", x"20");
                                    da_base       <= to_unsigned(16#0100#, 14);
                                    is_admin_cmd  <= '0';
                                    doorbell_addr <= x"1008";
                                    doorbell_val  <= x"00000001";
                                    cqe_poll_addr <= to_unsigned(16#104E#, 14);
                                    cqe_stat_addr <= to_unsigned(16#104F#, 14);
                                    expect_status <= x"00";
                                    cqhead_addr   <= x"100C";
                                    cqhead_val    <= x"00000001";
                                    state         <= CMD_PRELOAD;
                                -- seq=6 → Test 7: Write LBA 1 (pattern B)
                                when x"6" =>
                                    build_sqe_io(sqe_buf, x"01", x"12",
                                                 x"01", x"20");
                                    da_base       <= to_unsigned(16#0180#, 14);
                                    is_admin_cmd  <= '0';
                                    doorbell_addr <= x"1008";
                                    doorbell_val  <= x"00000003";
                                    cqe_poll_addr <= to_unsigned(16#106E#, 14);
                                    cqe_stat_addr <= to_unsigned(16#106F#, 14);
                                    expect_status <= x"00";
                                    cqhead_addr   <= x"100C";
                                    cqhead_val    <= x"00000003";
                                    state         <= CMD_PRELOAD;
                                -- seq=8 → Test 9: Write LBA 0 (pattern C, FTL overwrite)
                                when x"8" =>
                                    build_sqe_io(sqe_buf, x"01", x"14",
                                                 x"00", x"20");
                                    da_base       <= to_unsigned(16#0200#, 14);
                                    is_admin_cmd  <= '0';
                                    doorbell_addr <= x"1008";
                                    doorbell_val  <= x"00000005";
                                    cqe_poll_addr <= to_unsigned(16#108E#, 14);
                                    cqe_stat_addr <= to_unsigned(16#108F#, 14);
                                    expect_status <= x"00";
                                    cqhead_addr   <= x"100C";
                                    cqhead_val    <= x"00000005";
                                    state         <= CMD_PRELOAD;
                                when others =>
                                    state <= ST_FAIL;
                            end case;
                        else
                            data_idx <= data_idx + 1;
                        end if;

                    -----------------------------------------------------------
                    -- Data verify: read region B (0x3000)
                    -----------------------------------------------------------
                    when DATA_VERIFY_SETUP =>
                        da_addr <= std_logic_vector(
                                   to_unsigned(16#3000#, 14) + data_idx);
                        state   <= DATA_VERIFY_PRIME;

                    when DATA_VERIFY_PRIME =>
                        state <= DATA_VERIFY_READ;

                    when DATA_VERIFY_READ =>
                        case expect_pat is
                            when "00" =>
                                if da_rdata /= std_logic_vector(
                                               data_idx(7 downto 0)) then
                                    state <= ST_FAIL;
                                end if;
                            when "01" =>
                                if da_rdata /= (not std_logic_vector(
                                               data_idx(7 downto 0))) then
                                    state <= ST_FAIL;
                                end if;
                            when "10" =>
                                if da_rdata /= (std_logic_vector(
                                               data_idx(7 downto 0))
                                               xor x"55") then
                                    state <= ST_FAIL;
                                end if;
                            when others =>
                                state <= ST_FAIL;
                        end case;
                        if state /= ST_FAIL then
                            if data_idx = 4095 then
                                -- After verify, dispatch next step
                                case seq is
                                    -- After verify6 → Fill B + Test 7
                                    when x"6" =>
                                        test_num   <= "0000111";
                                        data_idx   <= (others => '0');
                                        expect_pat <= "01"; -- inv
                                        state      <= DATA_FILL;
                                    -- After verify8 → Fill C + Test 9
                                    when x"8" =>
                                        test_num   <= "0001001";
                                        data_idx   <= (others => '0');
                                        expect_pat <= "10"; -- xor55
                                        state      <= DATA_FILL;
                                    -- After verify10 → Test 11 (Read LBA 1)
                                    when x"A" =>
                                        test_num <= "0001011";
                                        build_sqe_io(sqe_buf, x"02", x"16",
                                                     x"01", x"30");
                                        da_base       <= to_unsigned(16#0280#, 14);
                                        da_byte_idx   <= (others => '0');
                                        is_admin_cmd  <= '0';
                                        doorbell_addr <= x"1008";
                                        doorbell_val  <= x"00000007";
                                        cqe_poll_addr <= to_unsigned(16#10AE#, 14);
                                        cqe_stat_addr <= to_unsigned(16#10AF#, 14);
                                        expect_status <= x"00";
                                        cqhead_addr   <= x"100C";
                                        cqhead_val    <= x"00000007";
                                        state         <= CMD_PRELOAD;
                                    -- After verify11 → Test 12 (OOB LBA)
                                    when x"B" =>
                                        test_num <= "0001100";
                                        build_sqe_io_oob(sqe_buf);
                                        da_base       <= to_unsigned(16#02C0#, 14);
                                        da_byte_idx   <= (others => '0');
                                        is_admin_cmd  <= '0';
                                        doorbell_addr <= x"1008";
                                        doorbell_val  <= x"00000000"; -- wraps
                                        cqe_poll_addr <= to_unsigned(16#10BE#, 14);
                                        cqe_stat_addr <= to_unsigned(16#10BF#, 14);
                                        expect_status <= x"10"; -- LBA_OOB
                                        cqhead_addr   <= x"100C";
                                        cqhead_val    <= x"00000000"; -- wraps
                                        state         <= CMD_PRELOAD;
                                    when others =>
                                        state <= ST_FAIL;
                                end case;
                            else
                                data_idx <= data_idx + 1;
                                state    <= DATA_VERIFY_SETUP;
                            end if;
                        end if;

                    -----------------------------------------------------------
                    -- Terminal
                    -----------------------------------------------------------
                    when ST_PASS =>
                        null;
                    when ST_FAIL =>
                        null;
                    when others =>
                        state <= ST_FAIL;
                end case;
            end if;
        end if;
    end process;

end architecture rtl;
