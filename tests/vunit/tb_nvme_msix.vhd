-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_nvme_msix.vhd
-- Standard: VHDL-2008
-- Unit test for msix_engine (NVMe config): table write/read, IRQ delivery,
-- function masking, per-vector masking, PBA bits, multiple pending

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.nvme_regs_pkg.all;
use work.axi4lite_pkg.all;

entity tb_nvme_msix is
end entity;

architecture sim of tb_nvme_msix is

    constant CLK_PERIOD : time := 10 ns;
    constant NUM_VEC    : positive := 9;
    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    signal msix_enable    : std_logic := '0';
    signal msix_func_mask : std_logic := '0';

    signal tbl_addr    : std_logic_vector(7 downto 0) := (others => '0');
    signal tbl_wr_en   : std_logic := '0';
    signal tbl_wr_data : std_logic_vector(31 downto 0) := (others => '0');
    signal tbl_rd_data : std_logic_vector(31 downto 0);

    signal pba_rd_data : std_logic_vector(31 downto 0);

    signal irq_req : std_logic_vector(NUM_VEC-1 downto 0) := (others => '0');
    signal irq_ack : std_logic_vector(NUM_VEC-1 downto 0);

    signal m_axi_awaddr  : std_logic_vector(63 downto 0);
    signal m_axi_awvalid : std_logic;
    signal m_axi_awready : std_logic := '0';
    signal m_axi_wdata   : std_logic_vector(31 downto 0);
    signal m_axi_wstrb   : std_logic_vector(3 downto 0);
    signal m_axi_wvalid  : std_logic;
    signal m_axi_wready  : std_logic := '0';
    signal m_axi_bresp   : std_logic_vector(1 downto 0) := "00";
    signal m_axi_bvalid  : std_logic := '0';
    signal m_axi_bready  : std_logic;

    -- AXI4-Lite record signals for msix_engine
    signal m_axi_rec_out : axi4lite_master_out_t;
    signal m_axi_rec_in  : axi4lite_master_in_t := AXIL_MASTER_IN_INIT;

    -- Captured IRQ writes
    signal last_irq_addr : std_logic_vector(63 downto 0) := (others => '0');
    signal last_irq_data : std_logic_vector(31 downto 0) := (others => '0');
    signal irq_delivered : std_logic := '0';

    procedure check(cond : boolean; msg : string) is
    begin
        assert cond report "FAIL: " & msg severity failure;
    end procedure;

    procedure write_tbl(
        vec : natural; off : natural; data : std_logic_vector(31 downto 0);
        signal addr : out std_logic_vector(7 downto 0);
        signal wr_data : out std_logic_vector(31 downto 0);
        signal wr_en : out std_logic
    ) is
    begin
        addr <= std_logic_vector(to_unsigned(vec * 16 + off * 4, 8));
        wr_data <= data;
        wr_en <= '1';
        wait for CLK_PERIOD;
        wr_en <= '0';
        wait for CLK_PERIOD;
    end procedure;

    procedure read_tbl(
        vec : natural; off : natural;
        signal addr : out std_logic_vector(7 downto 0)
    ) is
    begin
        addr <= std_logic_vector(to_unsigned(vec * 16 + off * 4, 8));
        wait for CLK_PERIOD;
    end procedure;

    -- Complete an IRQ delivery AXI write transaction
    procedure complete_irq_delivery(
        signal clk_s : in std_logic;
        signal awvalid : in std_logic;
        signal awaddr_s : in std_logic_vector(63 downto 0);
        signal awready_s : out std_logic;
        signal wvalid : in std_logic;
        signal wdata_s : in std_logic_vector(31 downto 0);
        signal wready_s : out std_logic;
        signal bvalid_s : out std_logic;
        signal bready : in std_logic;
        signal cap_addr : out std_logic_vector(63 downto 0);
        signal cap_data : out std_logic_vector(31 downto 0);
        signal delivered : out std_logic
    ) is
    begin
        -- Wait for AW phase
        for i in 0 to 100 loop
            if awvalid = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        cap_addr <= awaddr_s;
        awready_s <= '1';
        wait for CLK_PERIOD;
        awready_s <= '0';

        -- Wait for W phase
        for i in 0 to 100 loop
            if wvalid = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        cap_data <= wdata_s;
        wready_s <= '1';
        wait for CLK_PERIOD;
        wready_s <= '0';

        -- Send B response
        wait for CLK_PERIOD;
        bvalid_s <= '1';
        for i in 0 to 20 loop
            if bready = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        wait for CLK_PERIOD;
        bvalid_s <= '0';
        delivered <= '1';
        wait for CLK_PERIOD;
        delivered <= '0';
    end procedure;

begin

    clk <= not clk after CLK_PERIOD / 2;

    dut : entity work.msix_engine
        generic map (NUM_VECTORS => NUM_VEC)
        port map (
            clk => clk, rst => rst,
            msix_enable => msix_enable, msix_func_mask => msix_func_mask,
            tbl_addr => tbl_addr, tbl_wr_en => tbl_wr_en,
            tbl_wr_data => tbl_wr_data, tbl_rd_data => tbl_rd_data,
            pba_rd_data => pba_rd_data,
            irq_req => irq_req, irq_ack => irq_ack,
            m_axi_out => m_axi_rec_out, m_axi_in => m_axi_rec_in
        );

    -- Bridge record to flat AXI signals for test capture
    m_axi_awaddr(31 downto 0)  <= m_axi_rec_out.awaddr;
    m_axi_awaddr(63 downto 32) <= (others => '0');
    m_axi_awvalid <= m_axi_rec_out.awvalid;
    m_axi_wdata   <= m_axi_rec_out.wdata;
    m_axi_wstrb   <= m_axi_rec_out.wstrb;
    m_axi_wvalid  <= m_axi_rec_out.wvalid;
    m_axi_bready  <= m_axi_rec_out.bready;

    m_axi_rec_in.awready <= m_axi_awready;
    m_axi_rec_in.wready  <= m_axi_wready;
    m_axi_rec_in.bresp   <= m_axi_bresp;
    m_axi_rec_in.bvalid  <= m_axi_bvalid;
    m_axi_rec_in.arready <= '0';
    m_axi_rec_in.rdata   <= (others => '0');
    m_axi_rec_in.rresp   <= "00";
    m_axi_rec_in.rvalid  <= '0';

    stim : process
    begin
        rst <= '1';
        wait for CLK_PERIOD * 3;
        rst <= '0';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------------
        -- Test 1: Table write/read for vector 0
        -----------------------------------------------------------------------
        report "=== Test 1: MSI-X table write/read ===" severity note;

        -- Write vector 0: addr_lo, addr_hi, data, unmask
        write_tbl(0, 0, x"FEE00000", tbl_addr, tbl_wr_data, tbl_wr_en);
        write_tbl(0, 1, x"00000000", tbl_addr, tbl_wr_data, tbl_wr_en);
        write_tbl(0, 2, x"00000041", tbl_addr, tbl_wr_data, tbl_wr_en);
        write_tbl(0, 3, x"00000000", tbl_addr, tbl_wr_data, tbl_wr_en); -- unmask

        -- Read back
        read_tbl(0, 0, tbl_addr);
        check(tbl_rd_data = x"FEE00000", "T1: addr_lo readback");
        read_tbl(0, 2, tbl_addr);
        check(tbl_rd_data = x"00000041", "T1: data readback");
        read_tbl(0, 3, tbl_addr);
        check(tbl_rd_data(0) = '0', "T1: vector unmasked");

        -----------------------------------------------------------------------
        -- Test 2: IRQ delivery via AXI write
        -----------------------------------------------------------------------
        report "=== Test 2: IRQ delivery ===" severity note;
        msix_enable <= '1';
        wait for CLK_PERIOD * 2;

        irq_req(0) <= '1';
        wait for CLK_PERIOD;
        irq_req(0) <= '0';

        complete_irq_delivery(clk, m_axi_awvalid, m_axi_awaddr, m_axi_awready,
                              m_axi_wvalid, m_axi_wdata, m_axi_wready,
                              m_axi_bvalid, m_axi_bready,
                              last_irq_addr, last_irq_data, irq_delivered);

        check(last_irq_addr = x"00000000FEE00000", "T2: IRQ write addr");
        check(last_irq_data = x"00000041", "T2: IRQ write data");
        wait for CLK_PERIOD * 3;

        -----------------------------------------------------------------------
        -- Test 3: Function masking blocks delivery
        -----------------------------------------------------------------------
        report "=== Test 3: Function masking ===" severity note;
        msix_func_mask <= '1';
        wait for CLK_PERIOD;

        irq_req(0) <= '1';
        wait for CLK_PERIOD;
        irq_req(0) <= '0';

        -- PBA should show pending
        wait for CLK_PERIOD * 5;
        check(pba_rd_data(0) = '1', "T3: PBA bit 0 set while func masked");
        -- No AXI write should happen
        check(m_axi_awvalid = '0', "T3: no AXI write while func masked");

        -- Unmask function
        msix_func_mask <= '0';
        wait for CLK_PERIOD * 2;

        -- Now should deliver
        complete_irq_delivery(clk, m_axi_awvalid, m_axi_awaddr, m_axi_awready,
                              m_axi_wvalid, m_axi_wdata, m_axi_wready,
                              m_axi_bvalid, m_axi_bready,
                              last_irq_addr, last_irq_data, irq_delivered);
        wait for CLK_PERIOD * 3;

        -- PBA should be clear now
        check(pba_rd_data(0) = '0', "T3: PBA bit 0 cleared after delivery");

        -----------------------------------------------------------------------
        -- Test 4: Per-vector masking
        -----------------------------------------------------------------------
        report "=== Test 4: Per-vector masking ===" severity note;

        -- Configure vector 1
        write_tbl(1, 0, x"FEE00000", tbl_addr, tbl_wr_data, tbl_wr_en);
        write_tbl(1, 1, x"00000000", tbl_addr, tbl_wr_data, tbl_wr_en);
        write_tbl(1, 2, x"00000042", tbl_addr, tbl_wr_data, tbl_wr_en);
        write_tbl(1, 3, x"00000001", tbl_addr, tbl_wr_data, tbl_wr_en); -- masked

        irq_req(1) <= '1';
        wait for CLK_PERIOD;
        irq_req(1) <= '0';
        wait for CLK_PERIOD * 10;

        -- PBA bit 1 should be set
        check(pba_rd_data(1) = '1', "T4: PBA bit 1 set while vector masked");

        -- Unmask vector 1
        write_tbl(1, 3, x"00000000", tbl_addr, tbl_wr_data, tbl_wr_en);
        wait for CLK_PERIOD;

        -- Should deliver now
        complete_irq_delivery(clk, m_axi_awvalid, m_axi_awaddr, m_axi_awready,
                              m_axi_wvalid, m_axi_wdata, m_axi_wready,
                              m_axi_bvalid, m_axi_bready,
                              last_irq_addr, last_irq_data, irq_delivered);
        check(last_irq_data = x"00000042", "T4: vector 1 data delivered");
        wait for CLK_PERIOD * 3;

        -----------------------------------------------------------------------
        -- Test 5: Multiple pending IRQs
        -----------------------------------------------------------------------
        report "=== Test 5: Multiple pending IRQs ===" severity note;

        -- Configure vector 2
        write_tbl(2, 0, x"FEE00000", tbl_addr, tbl_wr_data, tbl_wr_en);
        write_tbl(2, 1, x"00000000", tbl_addr, tbl_wr_data, tbl_wr_en);
        write_tbl(2, 2, x"00000043", tbl_addr, tbl_wr_data, tbl_wr_en);
        write_tbl(2, 3, x"00000000", tbl_addr, tbl_wr_data, tbl_wr_en);

        -- Request IRQ on vectors 0 and 2 simultaneously
        irq_req(0) <= '1';
        irq_req(2) <= '1';
        wait for CLK_PERIOD;
        irq_req(0) <= '0';
        irq_req(2) <= '0';

        -- Should deliver first IRQ (vector 0 first in scan)
        complete_irq_delivery(clk, m_axi_awvalid, m_axi_awaddr, m_axi_awready,
                              m_axi_wvalid, m_axi_wdata, m_axi_wready,
                              m_axi_bvalid, m_axi_bready,
                              last_irq_addr, last_irq_data, irq_delivered);
        check(last_irq_data = x"00000041", "T5: first IRQ = vector 0 data");

        -- Then deliver second (vector 2)
        complete_irq_delivery(clk, m_axi_awvalid, m_axi_awaddr, m_axi_awready,
                              m_axi_wvalid, m_axi_wdata, m_axi_wready,
                              m_axi_bvalid, m_axi_bready,
                              last_irq_addr, last_irq_data, irq_delivered);
        check(last_irq_data = x"00000043", "T5: second IRQ = vector 2 data");
        wait for CLK_PERIOD * 3;

        -----------------------------------------------------------------------
        -- Test 6: IRQ on same vector during active delivery
        -- Verify second IRQ is captured as pending and delivered after first
        -----------------------------------------------------------------------
        report "=== Test 6: IRQ during active delivery ===" severity note;

        irq_req(0) <= '1';
        wait for CLK_PERIOD;
        irq_req(0) <= '0';

        -- Wait for AW phase to start (delivery in progress)
        for i in 0 to 100 loop
            if m_axi_awvalid = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(m_axi_awvalid = '1', "T6: first IRQ delivery started");

        -- Fire same vector again while delivery in progress
        irq_req(0) <= '1';
        wait for CLK_PERIOD;
        irq_req(0) <= '0';

        -- Complete first delivery
        m_axi_awready <= '1';
        wait for CLK_PERIOD;
        m_axi_awready <= '0';

        for i in 0 to 100 loop
            if m_axi_wvalid = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        m_axi_wready <= '1';
        wait for CLK_PERIOD;
        m_axi_wready <= '0';

        wait for CLK_PERIOD;
        m_axi_bvalid <= '1';
        for i in 0 to 20 loop
            if m_axi_bready = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        wait for CLK_PERIOD;
        m_axi_bvalid <= '0';
        wait for CLK_PERIOD * 2;

        -- Second IRQ should now be delivered (pending_mask was set)
        complete_irq_delivery(clk, m_axi_awvalid, m_axi_awaddr, m_axi_awready,
                              m_axi_wvalid, m_axi_wdata, m_axi_wready,
                              m_axi_bvalid, m_axi_bready,
                              last_irq_addr, last_irq_data, irq_delivered);
        check(last_irq_data = x"00000041", "T6: second IRQ delivered (same vector 0)");
        wait for CLK_PERIOD * 3;

        -----------------------------------------------------------------------
        -- Test 7: AXI stall (delay awready/wready/bvalid 50 cycles each)
        -----------------------------------------------------------------------
        report "=== Test 7: AXI stall ===" severity note;

        irq_req(0) <= '1';
        wait for CLK_PERIOD;
        irq_req(0) <= '0';

        -- Wait for AW phase
        for i in 0 to 100 loop
            if m_axi_awvalid = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(m_axi_awvalid = '1', "T7: AW valid asserted");

        -- Stall AW for 50 cycles
        for i in 0 to 49 loop
            check(m_axi_awvalid = '1', "T7: AW valid held during stall");
            wait for CLK_PERIOD;
        end loop;
        m_axi_awready <= '1';
        wait for CLK_PERIOD;
        m_axi_awready <= '0';

        -- Wait for W phase
        for i in 0 to 100 loop
            if m_axi_wvalid = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        check(m_axi_wvalid = '1', "T7: W valid asserted");

        -- Stall W for 50 cycles
        for i in 0 to 49 loop
            check(m_axi_wvalid = '1', "T7: W valid held during stall");
            wait for CLK_PERIOD;
        end loop;
        m_axi_wready <= '1';
        wait for CLK_PERIOD;
        m_axi_wready <= '0';

        -- Delay B for 50 cycles
        for i in 0 to 100 loop
            if m_axi_bready = '1' then exit; end if;
            wait for CLK_PERIOD;
        end loop;
        wait for CLK_PERIOD * 50;
        m_axi_bvalid <= '1';
        wait for CLK_PERIOD;
        m_axi_bvalid <= '0';
        wait for CLK_PERIOD * 3;

        -----------------------------------------------------------------------
        -- Test 8: All 9 vectors pending, verify all delivered in scan order
        -----------------------------------------------------------------------
        report "=== Test 8: All 9 vectors pending ===" severity note;

        -- Configure all 9 vectors
        for v in 0 to 8 loop
            write_tbl(v, 0, x"FEE00000", tbl_addr, tbl_wr_data, tbl_wr_en);
            write_tbl(v, 1, x"00000000", tbl_addr, tbl_wr_data, tbl_wr_en);
            write_tbl(v, 2, std_logic_vector(to_unsigned(16#100# + v, 32)),
                      tbl_addr, tbl_wr_data, tbl_wr_en);
            write_tbl(v, 3, x"00000000", tbl_addr, tbl_wr_data, tbl_wr_en); -- unmask
        end loop;

        -- Fire all 9 simultaneously
        irq_req <= (others => '1');
        wait for CLK_PERIOD;
        irq_req <= (others => '0');
        wait for CLK_PERIOD;

        -- All 9 should be delivered in order 0..8
        for v in 0 to 8 loop
            complete_irq_delivery(clk, m_axi_awvalid, m_axi_awaddr, m_axi_awready,
                                  m_axi_wvalid, m_axi_wdata, m_axi_wready,
                                  m_axi_bvalid, m_axi_bready,
                                  last_irq_addr, last_irq_data, irq_delivered);
            check(last_irq_data = std_logic_vector(to_unsigned(16#100# + v, 32)),
                  "T8: vector " & integer'image(v) & " delivered");
        end loop;
        wait for CLK_PERIOD * 3;

        -- Verify all PBA bits cleared
        check(pba_rd_data(8 downto 0) = "000000000", "T8: all PBA bits cleared");

        report "=== ALL NVME MSIX TESTS PASSED ===" severity note;
        wait for CLK_PERIOD * 2;
        std.env.stop(0);
    end process;

end architecture sim;
