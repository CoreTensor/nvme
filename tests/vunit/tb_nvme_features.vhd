-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_nvme_features.vhd
-- Standard: VHDL-2008
-- Tests: Set/Get Features for expanded FIDs (Arbitration, Power Management,
--        Interrupt Coalescing, Interrupt Vector Config, Async Event Config)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.nvme_pkg.all;
use work.nvme_regs_pkg.all;

entity tb_nvme_features is
end entity;

architecture sim of tb_nvme_features is

    constant CLK_PERIOD : time := 10 ns;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    -- PCIe config interface
    signal cfg_addr   : std_logic_vector(7 downto 0) := (others => '0');
    signal cfg_wdata  : std_logic_vector(31 downto 0) := (others => '0');
    signal cfg_wen    : std_logic := '0';
    signal cfg_be     : std_logic_vector(3 downto 0) := "1111";
    signal cfg_rdata  : std_logic_vector(31 downto 0);
    signal cfg_ren    : std_logic := '0';

    -- BAR0 MMIO
    signal reg_addr   : std_logic_vector(15 downto 0) := (others => '0');
    signal reg_wdata  : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_wen    : std_logic := '0';
    signal reg_be     : std_logic_vector(3 downto 0) := "1111";
    signal reg_rdata  : std_logic_vector(31 downto 0);
    signal reg_ren    : std_logic := '0';

    -- AXI4 master (DMA)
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

    -- MSI-X AXI-Lite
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

    -- Simulated host memory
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

    -- AXI memory responder (same pattern as tb_nvme_integration)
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

        procedure setup_pcie is
        begin
            cfg_addr <= x"04"; cfg_wdata <= x"00000006"; cfg_wen <= '1';
            wait until rising_edge(clk); cfg_wen <= '0';
            wait until rising_edge(clk);
        end procedure;

        -- Submit admin command and wait for completion
        procedure admin_cmd(entry_idx : natural;
                           opc : std_logic_vector(7 downto 0);
                           cid : std_logic_vector(15 downto 0);
                           cdw10 : std_logic_vector(31 downto 0);
                           cdw11 : std_logic_vector(31 downto 0);
                           cqe_out : out std_logic_vector(127 downto 0)) is
        begin
            write_sqe(ASQ_BASE, entry_idx, opc, cid, x"00000000",
                      (others => '0'), cdw10, cdw11);
            ring_sq_doorbell(0, entry_idx + 1);
            wait_cqe(ACQ_BASE, entry_idx, '1', 5000, cqe_out);
            ring_cq_doorbell(0, entry_idx + 1);
            wait for CLK_PERIOD * 10;
        end procedure;

        variable cqe_data   : std_logic_vector(127 downto 0);
        variable cqe_status : std_logic_vector(14 downto 0);

    begin
        report "=== NVMe Features Test ===" severity note;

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
        -- Test 1: Set/Get Arbitration (FID=0x01)
        -----------------------------------------------------------------------
        report "Test 1: Set/Get Arbitration" severity note;
        admin_cmd(0, ADMIN_SET_FEATURES, x"0010", x"00000001", x"DEADBEEF", cqe_data);
        cqe_status := cqe_data(127 downto 113);
        check(cqe_status(14 downto 12) = "000", "Set Arbitration SUCCESS");

        admin_cmd(1, ADMIN_GET_FEATURES, x"0011", x"00000001", x"00000000", cqe_data);
        cqe_status := cqe_data(127 downto 113);
        check(cqe_status(14 downto 12) = "000", "Get Arbitration SUCCESS");
        check(cqe_data(31 downto 0) = x"DEADBEEF", "Arbitration value matches");
        report "  Arbitration: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 2: Set/Get Power Management (FID=0x02)
        -----------------------------------------------------------------------
        report "Test 2: Set/Get Power Management" severity note;
        admin_cmd(2, ADMIN_SET_FEATURES, x"0020", x"00000002", x"00000003", cqe_data);
        cqe_status := cqe_data(127 downto 113);
        check(cqe_status(14 downto 12) = "000", "Set Power Mgmt SUCCESS");

        admin_cmd(3, ADMIN_GET_FEATURES, x"0021", x"00000002", x"00000000", cqe_data);
        cqe_status := cqe_data(127 downto 113);
        check(cqe_status(14 downto 12) = "000", "Get Power Mgmt SUCCESS");
        check(cqe_data(31 downto 0) = x"00000003", "Power Mgmt value matches");
        report "  Power Management: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 3: Set/Get Interrupt Coalescing (FID=0x08)
        -----------------------------------------------------------------------
        report "Test 3: Set/Get Interrupt Coalescing" severity note;
        admin_cmd(4, ADMIN_SET_FEATURES, x"0030", x"00000008", x"00100020", cqe_data);
        cqe_status := cqe_data(127 downto 113);
        check(cqe_status(14 downto 12) = "000", "Set Int Coalescing SUCCESS");

        admin_cmd(5, ADMIN_GET_FEATURES, x"0031", x"00000008", x"00000000", cqe_data);
        cqe_status := cqe_data(127 downto 113);
        check(cqe_status(14 downto 12) = "000", "Get Int Coalescing SUCCESS");
        check(cqe_data(31 downto 0) = x"00100020", "Int Coalescing value matches");
        report "  Interrupt Coalescing: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 4: Set/Get Interrupt Vector Config (FID=0x09)
        -----------------------------------------------------------------------
        report "Test 4: Set/Get Interrupt Vector Config" severity note;
        admin_cmd(6, ADMIN_SET_FEATURES, x"0040", x"00000009", x"00010001", cqe_data);
        cqe_status := cqe_data(127 downto 113);
        check(cqe_status(14 downto 12) = "000", "Set Int Vec Cfg SUCCESS");

        admin_cmd(7, ADMIN_GET_FEATURES, x"0041", x"00000009", x"00000000", cqe_data);
        cqe_status := cqe_data(127 downto 113);
        check(cqe_status(14 downto 12) = "000", "Get Int Vec Cfg SUCCESS");
        check(cqe_data(31 downto 0) = x"00010001", "Int Vec Cfg value matches");
        report "  Interrupt Vector Config: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 5: Set/Get Async Event Config (FID=0x0B)
        -----------------------------------------------------------------------
        report "Test 5: Set/Get Async Event Config" severity note;
        admin_cmd(8, ADMIN_SET_FEATURES, x"0050", x"0000000B", x"000000FF", cqe_data);
        cqe_status := cqe_data(127 downto 113);
        check(cqe_status(14 downto 12) = "000", "Set Async Event Cfg SUCCESS");

        admin_cmd(9, ADMIN_GET_FEATURES, x"0051", x"0000000B", x"00000000", cqe_data);
        cqe_status := cqe_data(127 downto 113);
        check(cqe_status(14 downto 12) = "000", "Get Async Event Cfg SUCCESS");
        check(cqe_data(31 downto 0) = x"000000FF", "Async Event Cfg value matches");
        report "  Async Event Config: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 6: Set/Get Volatile Write Cache (FID=0x06, simple)
        -----------------------------------------------------------------------
        report "Test 6: Set/Get Volatile Write Cache" severity note;
        admin_cmd(10, ADMIN_SET_FEATURES, x"0060", x"00000006", x"00000001", cqe_data);
        cqe_status := cqe_data(127 downto 113);
        check(cqe_status(14 downto 12) = "000", "Set Volatile WC SUCCESS");

        admin_cmd(11, ADMIN_GET_FEATURES, x"0061", x"00000006", x"00000000", cqe_data);
        cqe_status := cqe_data(127 downto 113);
        check(cqe_status(14 downto 12) = "000", "Get Volatile WC SUCCESS");
        -- VWC returns 0 (not stored per-CSR, just simple success)
        report "  Volatile Write Cache: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 7: Invalid FID
        -----------------------------------------------------------------------
        report "Test 7: Invalid FID" severity note;
        admin_cmd(12, ADMIN_SET_FEATURES, x"0070", x"000000FF", x"00000000", cqe_data);
        cqe_status := cqe_data(127 downto 113);
        check(cqe_status(11 downto 4) = SC_INVALID_FIELD, "Invalid FID returns error");
        report "  Invalid FID: PASSED" severity note;

        report "=== ALL NVME FEATURES TESTS PASSED ===" severity note;
        wait for CLK_PERIOD * 10;
        std.env.stop(0);
    end process;

end architecture sim;
