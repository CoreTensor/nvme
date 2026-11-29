-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_nvme_aer.vhd
-- Standard: VHDL-2008
-- Tests: Async Event Request (accept-only, deferred completion)
-- Verifies: AER acceptance, deferred completion (no CQE posted),
--           AER limit (max 4 outstanding), Abort command

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.nvme_pkg.all;
use work.nvme_regs_pkg.all;

entity tb_nvme_aer is
end entity;

architecture sim of tb_nvme_aer is

    constant CLK_PERIOD : time := 10 ns;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    signal cfg_addr   : std_logic_vector(7 downto 0) := (others => '0');
    signal cfg_wdata  : std_logic_vector(31 downto 0) := (others => '0');
    signal cfg_wen    : std_logic := '0';
    signal cfg_be     : std_logic_vector(3 downto 0) := "1111";
    signal cfg_rdata  : std_logic_vector(31 downto 0);
    signal cfg_ren    : std_logic := '0';

    signal reg_addr   : std_logic_vector(15 downto 0) := (others => '0');
    signal reg_wdata  : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_wen    : std_logic := '0';
    signal reg_be     : std_logic_vector(3 downto 0) := "1111";
    signal reg_rdata  : std_logic_vector(31 downto 0);
    signal reg_ren    : std_logic := '0';

    signal m_axi_awaddr  : std_logic_vector(63 downto 0);
    signal m_axi_awlen   : std_logic_vector(7 downto 0);
    signal m_axi_awsize  : std_logic_vector(2 downto 0);
    signal m_axi_awburst : std_logic_vector(1 downto 0);
    signal m_axi_awvalid : std_logic;
    signal m_axi_awready : std_logic := '0';
    signal m_axi_wdata   : std_logic_vector(127 downto 0);
    signal m_axi_wstrb   : std_logic_vector(15 downto 0);
    signal m_axi_wlast   : std_logic;
    signal m_axi_wvalid  : std_logic;
    signal m_axi_wready  : std_logic := '0';
    signal m_axi_bresp   : std_logic_vector(1 downto 0) := "00";
    signal m_axi_bvalid  : std_logic := '0';
    signal m_axi_bready  : std_logic;
    signal m_axi_araddr  : std_logic_vector(63 downto 0);
    signal m_axi_arlen   : std_logic_vector(7 downto 0);
    signal m_axi_arsize  : std_logic_vector(2 downto 0);
    signal m_axi_arburst : std_logic_vector(1 downto 0);
    signal m_axi_arvalid : std_logic;
    signal m_axi_arready : std_logic := '0';
    signal m_axi_rdata   : std_logic_vector(127 downto 0) := (others => '0');
    signal m_axi_rresp   : std_logic_vector(1 downto 0) := "00";
    signal m_axi_rlast   : std_logic := '0';
    signal m_axi_rvalid  : std_logic := '0';
    signal m_axi_rready  : std_logic;

    signal msi_axi_awaddr  : std_logic_vector(63 downto 0);
    signal msi_axi_awvalid : std_logic;
    signal msi_axi_awready : std_logic := '1';
    signal msi_axi_wdata   : std_logic_vector(31 downto 0);
    signal msi_axi_wstrb   : std_logic_vector(3 downto 0);
    signal msi_axi_wvalid  : std_logic;
    signal msi_axi_wready  : std_logic := '1';
    signal msi_axi_bresp   : std_logic_vector(1 downto 0) := "00";
    signal msi_axi_bvalid  : std_logic := '0';
    signal msi_axi_bready  : std_logic;

    constant HOST_MEM_DEPTH : natural := 512;
    type host_mem_t is array (0 to HOST_MEM_DEPTH-1) of std_logic_vector(127 downto 0);
    signal host_mem : host_mem_t := (others => (others => '0'));

    signal hmem_wr_en   : std_logic := '0';
    signal hmem_wr_idx  : natural range 0 to HOST_MEM_DEPTH-1 := 0;
    signal hmem_wr_data : std_logic_vector(127 downto 0) := (others => '0');

    constant ASQ_BASE : unsigned(63 downto 0) := x"0000000000000000";
    constant ACQ_BASE : unsigned(63 downto 0) := x"0000000000001000";

    function addr_to_idx(addr : unsigned(63 downto 0)) return natural is
    begin
        return to_integer(addr(12 downto 4));
    end function;

    procedure check(cond : boolean; msg : string) is
    begin
        assert cond report "FAIL: " & msg severity failure;
    end procedure;

begin

    clk <= not clk after CLK_PERIOD / 2;

    u_dut : entity work.nvme_top
        generic map (MEDIA_SECTORS => 2048)
        port map (
            clk => clk, rst => rst,
            cfg_addr => cfg_addr, cfg_wdata => cfg_wdata, cfg_wen => cfg_wen,
            cfg_be => cfg_be, cfg_rdata => cfg_rdata, cfg_ren => cfg_ren,
            reg_addr => reg_addr, reg_wdata => reg_wdata, reg_wen => reg_wen,
            reg_be => reg_be, reg_rdata => reg_rdata, reg_ren => reg_ren,
            m_axi_awaddr => m_axi_awaddr, m_axi_awlen => m_axi_awlen,
            m_axi_awsize => m_axi_awsize, m_axi_awburst => m_axi_awburst,
            m_axi_awvalid => m_axi_awvalid, m_axi_awready => m_axi_awready,
            m_axi_wdata => m_axi_wdata, m_axi_wstrb => m_axi_wstrb,
            m_axi_wlast => m_axi_wlast, m_axi_wvalid => m_axi_wvalid,
            m_axi_wready => m_axi_wready, m_axi_bresp => m_axi_bresp,
            m_axi_bvalid => m_axi_bvalid, m_axi_bready => m_axi_bready,
            m_axi_araddr => m_axi_araddr, m_axi_arlen => m_axi_arlen,
            m_axi_arsize => m_axi_arsize, m_axi_arburst => m_axi_arburst,
            m_axi_arvalid => m_axi_arvalid, m_axi_arready => m_axi_arready,
            m_axi_rdata => m_axi_rdata, m_axi_rresp => m_axi_rresp,
            m_axi_rlast => m_axi_rlast, m_axi_rvalid => m_axi_rvalid,
            m_axi_rready => m_axi_rready,
            msi_axi_awaddr => msi_axi_awaddr, msi_axi_awvalid => msi_axi_awvalid,
            msi_axi_awready => msi_axi_awready, msi_axi_wdata => msi_axi_wdata,
            msi_axi_wstrb => msi_axi_wstrb, msi_axi_wvalid => msi_axi_wvalid,
            msi_axi_wready => msi_axi_wready, msi_axi_bresp => msi_axi_bresp,
            msi_axi_bvalid => msi_axi_bvalid, msi_axi_bready => msi_axi_bready,
            intx_irq        => open
        );

    p_axi_mem : process(clk)
        variable rd_addr   : unsigned(63 downto 0);
        variable rd_len    : unsigned(7 downto 0);
        variable rd_cnt    : unsigned(7 downto 0);
        variable rd_active : boolean := false;
        variable wr_addr   : unsigned(63 downto 0);
        variable wr_active : boolean := false;
        variable wr_resp   : boolean := false;
        variable idx       : natural;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                m_axi_arready <= '0'; m_axi_rvalid <= '0';
                m_axi_rdata <= (others => '0'); m_axi_rlast <= '0';
                m_axi_awready <= '0'; m_axi_wready <= '0'; m_axi_bvalid <= '0';
                rd_active := false; wr_active := false; wr_resp := false;
            else
                m_axi_arready <= '0'; m_axi_awready <= '0';
                if not rd_active then
                    if m_axi_arvalid = '1' then
                        m_axi_arready <= '1';
                        rd_addr := unsigned(m_axi_araddr);
                        rd_len := unsigned(m_axi_arlen);
                        rd_cnt := (others => '0');
                        rd_active := true;
                        idx := addr_to_idx(unsigned(m_axi_araddr));
                        if idx < HOST_MEM_DEPTH then
                            m_axi_rdata <= host_mem(idx);
                        else m_axi_rdata <= (others => '0');
                        end if;
                        m_axi_rvalid <= '1';
                        m_axi_rlast <= '1' when unsigned(m_axi_arlen) = 0 else '0';
                    end if;
                else
                    if m_axi_rready = '1' then
                        if rd_cnt = rd_len then
                            m_axi_rvalid <= '0'; m_axi_rlast <= '0'; rd_active := false;
                        else
                            rd_cnt := rd_cnt + 1;
                            idx := addr_to_idx(rd_addr + rd_cnt * 16);
                            if idx < HOST_MEM_DEPTH then
                                m_axi_rdata <= host_mem(idx);
                            else m_axi_rdata <= (others => '0');
                            end if;
                            m_axi_rvalid <= '1';
                            m_axi_rlast <= '1' when rd_cnt = rd_len else '0';
                        end if;
                    end if;
                end if;
                if not wr_active and not wr_resp then
                    if m_axi_awvalid = '1' then
                        m_axi_awready <= '1'; wr_addr := unsigned(m_axi_awaddr);
                        wr_active := true; m_axi_wready <= '1';
                    end if;
                end if;
                if wr_active then
                    m_axi_wready <= '1';
                    if m_axi_wvalid = '1' then
                        idx := addr_to_idx(wr_addr);
                        if idx < HOST_MEM_DEPTH then host_mem(idx) <= m_axi_wdata; end if;
                        wr_addr := wr_addr + 16;
                        if m_axi_wlast = '1' then
                            m_axi_wready <= '0'; wr_active := false; wr_resp := true;
                        end if;
                    end if;
                end if;
                if wr_resp then
                    m_axi_bvalid <= '1'; m_axi_bresp <= "00";
                    if m_axi_bready = '1' and m_axi_bvalid = '1' then
                        m_axi_bvalid <= '0'; wr_resp := false;
                    end if;
                end if;
                if msi_axi_bvalid = '0' and msi_axi_wvalid = '1' and msi_axi_wready = '1' then
                    msi_axi_bvalid <= '1';
                elsif msi_axi_bvalid = '1' and msi_axi_bready = '1' then
                    msi_axi_bvalid <= '0';
                end if;
                if hmem_wr_en = '1' then host_mem(hmem_wr_idx) <= hmem_wr_data; end if;
            end if;
        end if;
    end process;

    stim : process
        procedure mmio_write(addr : natural; data : std_logic_vector(31 downto 0)) is
        begin
            wait until rising_edge(clk);
            reg_addr <= std_logic_vector(to_unsigned(addr, 16));
            reg_wdata <= data; reg_wen <= '1';
            wait until rising_edge(clk); reg_wen <= '0';
        end procedure;

        procedure mmio_read(addr : natural) is
        begin
            wait until rising_edge(clk);
            reg_addr <= std_logic_vector(to_unsigned(addr, 16));
            reg_ren <= '1';
            wait until rising_edge(clk); reg_ren <= '0';
            wait until rising_edge(clk);
        end procedure;

        procedure wait_ready(timeout_cycles : natural) is
        begin
            for i in 0 to timeout_cycles loop
                mmio_read(NVME_REG_CSTS);
                if reg_rdata(0) = '1' then return; end if;
            end loop;
            check(false, "Timeout waiting for CSTS.RDY");
        end procedure;

        procedure write_sqe(sq_base : unsigned(63 downto 0);
                           entry_idx : natural;
                           opc : std_logic_vector(7 downto 0);
                           cid : std_logic_vector(15 downto 0);
                           nsid : std_logic_vector(31 downto 0);
                           prp1 : std_logic_vector(63 downto 0);
                           cdw10 : std_logic_vector(31 downto 0);
                           cdw11 : std_logic_vector(31 downto 0)) is
            variable base_idx : natural;
        begin
            base_idx := addr_to_idx(sq_base + entry_idx * 64);
            hmem_wr_idx <= base_idx;
            hmem_wr_data <= x"0000000000000000" & nsid & cid & x"00" & opc;
            hmem_wr_en <= '1'; wait until rising_edge(clk); hmem_wr_en <= '0';
            hmem_wr_idx <= base_idx + 1;
            hmem_wr_data <= prp1 & x"0000000000000000";
            hmem_wr_en <= '1'; wait until rising_edge(clk); hmem_wr_en <= '0';
            hmem_wr_idx <= base_idx + 2;
            hmem_wr_data <= cdw11 & cdw10 & x"0000000000000000";
            hmem_wr_en <= '1'; wait until rising_edge(clk); hmem_wr_en <= '0';
            hmem_wr_idx <= base_idx + 3;
            hmem_wr_data <= (others => '0');
            hmem_wr_en <= '1'; wait until rising_edge(clk); hmem_wr_en <= '0';
        end procedure;

        procedure ring_sq_doorbell(qid : natural; tail : natural) is
        begin
            mmio_write(NVME_DOORBELL_BASE + qid * NVME_DOORBELL_STRIDE,
                       std_logic_vector(to_unsigned(tail, 32)));
        end procedure;

        procedure ring_cq_doorbell(qid : natural; head : natural) is
        begin
            mmio_write(NVME_DOORBELL_BASE + qid * NVME_DOORBELL_STRIDE + 4,
                       std_logic_vector(to_unsigned(head, 32)));
        end procedure;

        procedure wait_cqe(cq_base : unsigned(63 downto 0);
                          entry_idx : natural;
                          expected_phase : std_logic;
                          timeout_cycles : natural;
                          cqe_out : out std_logic_vector(127 downto 0)) is
            variable cqe : std_logic_vector(127 downto 0);
            variable idx : natural;
        begin
            idx := addr_to_idx(cq_base + entry_idx * 16);
            for i in 0 to timeout_cycles loop
                wait until rising_edge(clk);
                cqe := host_mem(idx);
                if cqe(112) = expected_phase then
                    cqe_out := cqe; return;
                end if;
            end loop;
            cqe_out := host_mem(idx);
            check(false, "Timeout waiting for CQE at index " & integer'image(entry_idx));
        end procedure;

        -- Check NO CQE arrives at given index (for deferred commands)
        procedure check_no_cqe(cq_base : unsigned(63 downto 0);
                              entry_idx : natural;
                              wait_cycles : natural) is
            variable cqe : std_logic_vector(127 downto 0);
            variable idx : natural;
        begin
            idx := addr_to_idx(cq_base + entry_idx * 16);
            for i in 0 to wait_cycles loop
                wait until rising_edge(clk);
                cqe := host_mem(idx);
                check(cqe(112) = '0',
                      "Unexpected CQE at index " & integer'image(entry_idx));
            end loop;
        end procedure;

        procedure setup_pcie is
        begin
            cfg_addr <= x"04"; cfg_wdata <= x"00000006"; cfg_wen <= '1';
            wait until rising_edge(clk); cfg_wen <= '0';
            wait until rising_edge(clk);
        end procedure;

        variable cqe_data   : std_logic_vector(127 downto 0);
        variable cqe_status : std_logic_vector(14 downto 0);
        variable sq_tail    : natural := 0;
        variable cq_head    : natural := 0;

    begin
        report "=== NVMe AER Test ===" severity note;

        rst <= '1'; wait for CLK_PERIOD * 10;
        rst <= '0'; wait for CLK_PERIOD * 10;
        setup_pcie; wait for CLK_PERIOD * 5;

        -- Enable controller
        mmio_write(NVME_REG_AQA, x"001F001F");
        mmio_write(NVME_REG_ASQ_LO, std_logic_vector(ASQ_BASE(31 downto 0)));
        mmio_write(NVME_REG_ASQ_HI, std_logic_vector(ASQ_BASE(63 downto 32)));
        mmio_write(NVME_REG_ACQ_LO, std_logic_vector(ACQ_BASE(31 downto 0)));
        mmio_write(NVME_REG_ACQ_HI, std_logic_vector(ACQ_BASE(63 downto 32)));
        mmio_write(NVME_REG_CC, x"00460001");
        wait_ready(500);

        -----------------------------------------------------------------------
        -- Test 1: AER accept (deferred, no CQE posted)
        -----------------------------------------------------------------------
        report "Test 1: AER accept (deferred)" severity note;

        write_sqe(ASQ_BASE, sq_tail, ADMIN_ASYNC_EVENT, x"A001",
                  x"00000000", (others => '0'), x"00000000", x"00000000");
        sq_tail := sq_tail + 1;
        ring_sq_doorbell(0, sq_tail);

        -- AER should NOT produce a CQE (deferred)
        check_no_cqe(ACQ_BASE, cq_head, 2000);
        report "  AER deferred (no CQE): PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 2: Submit 3 more AERs (total 4 = max)
        -----------------------------------------------------------------------
        report "Test 2: Accept 3 more AERs" severity note;

        for i in 1 to 3 loop
            write_sqe(ASQ_BASE, sq_tail, ADMIN_ASYNC_EVENT,
                      std_logic_vector(to_unsigned(16#A002# + i - 1, 16)),
                      x"00000000", (others => '0'), x"00000000", x"00000000");
            sq_tail := sq_tail + 1;
            ring_sq_doorbell(0, sq_tail);
            -- Each AER should be deferred (no CQE)
            check_no_cqe(ACQ_BASE, cq_head, 500);
        end loop;
        report "  3 more AERs deferred: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 3: 5th AER should fail (SC_ASYNC_LIMIT)
        -----------------------------------------------------------------------
        report "Test 3: 5th AER should fail with ASYNC_LIMIT" severity note;

        write_sqe(ASQ_BASE, sq_tail, ADMIN_ASYNC_EVENT, x"A005",
                  x"00000000", (others => '0'), x"00000000", x"00000000");
        sq_tail := sq_tail + 1;
        ring_sq_doorbell(0, sq_tail);

        -- This AER should produce a CQE with error
        wait_cqe(ACQ_BASE, cq_head, '1', 5000, cqe_data);
        cqe_status := cqe_data(127 downto 113);
        check(cqe_status(11 downto 4) = SC_ASYNC_LIMIT,
              "5th AER returns SC_ASYNC_LIMIT");
        cq_head := cq_head + 1;
        ring_cq_doorbell(0, cq_head);
        wait for CLK_PERIOD * 10;
        report "  5th AER limit: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 4: Abort command (simple success)
        -----------------------------------------------------------------------
        report "Test 4: Abort command" severity note;

        write_sqe(ASQ_BASE, sq_tail, ADMIN_ABORT, x"B001",
                  x"00000000", (others => '0'), x"00000000", x"00000000");
        sq_tail := sq_tail + 1;
        ring_sq_doorbell(0, sq_tail);

        wait_cqe(ACQ_BASE, cq_head, '1', 5000, cqe_data);
        cqe_status := cqe_data(127 downto 113);
        check(cqe_status(14 downto 12) = "000" and cqe_status(11 downto 4) = x"00",
              "Abort completed with SUCCESS");
        cq_head := cq_head + 1;
        ring_cq_doorbell(0, cq_head);
        wait for CLK_PERIOD * 10;
        report "  Abort: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 5: AER event completion on temperature threshold
        -- SMART_TEMPERATURE = 0x0131 (305K). Set threshold to 0x0100 (256K)
        -- so threshold < temperature => aer_events(0) = '1'.
        -- We already have 4 AER CIDs queued (A001, A002, A003, A004)
        -- minus the 5th which was rejected. So 4 pending AER CIDs remain.
        -----------------------------------------------------------------------
        report "Test 5: AER event on temperature threshold" severity note;

        -- Set Features FID=0x04 (Temperature Threshold) with DW11=0x0100
        write_sqe(ASQ_BASE, sq_tail, ADMIN_SET_FEATURES, x"C001",
                  x"00000000", (others => '0'),
                  x"00000004",   -- CDW10: FID = 0x04
                  x"00000100");  -- CDW11: threshold = 256K (< 305K)
        sq_tail := sq_tail + 1;
        ring_sq_doorbell(0, sq_tail);

        -- Wait for Set Features completion
        wait_cqe(ACQ_BASE, cq_head, '1', 5000, cqe_data);
        cqe_status := cqe_data(127 downto 113);
        check(cqe_status(14 downto 1) = "00000000000000",
              "Set Features FID=0x04 completed with SUCCESS");
        cq_head := cq_head + 1;
        ring_cq_doorbell(0, cq_head);
        wait for CLK_PERIOD * 10;

        -- Now the temperature threshold (256K) < SMART_TEMPERATURE (305K),
        -- so aer_events(0) should fire. The npp_core S_IDLE AER check
        -- should pop one of the 4 queued AER CIDs and post a completion.
        wait_cqe(ACQ_BASE, cq_head, '1', 10000, cqe_data);
        cqe_status := cqe_data(127 downto 113);

        -- Verify success status
        check(cqe_status(14 downto 1) = "00000000000000",
              "AER event completion: SUCCESS status");

        -- Verify DW0: Type=1 (SMART), Info=0x01, LID=0x02
        -- DW0 format: [2:0]=Type, [15:8]=Info, [23:16]=LID
        check(cqe_data(2 downto 0) = "001",
              "AER DW0 Type = 1 (SMART/Health)");
        check(cqe_data(15 downto 8) = x"01",
              "AER DW0 Info = 0x01 (Temp above threshold)");
        check(cqe_data(23 downto 16) = x"02",
              "AER DW0 LID = 0x02 (SMART Log Page)");

        -- Verify the CID is one of our queued AER CIDs (A001)
        check(cqe_data(111 downto 96) = x"A001",
              "AER CID = 0xA001 (first queued AER)");

        cq_head := cq_head + 1;
        ring_cq_doorbell(0, cq_head);
        wait for CLK_PERIOD * 10;
        report "  AER event on temperature threshold: PASSED" severity note;

        report "=== ALL NVME AER TESTS PASSED ===" severity note;
        wait for CLK_PERIOD * 10;
        std.env.stop(0);
    end process;

end architecture sim;
