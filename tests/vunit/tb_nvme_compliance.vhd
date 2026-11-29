-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_nvme_compliance.vhd
-- Standard: VHDL-2008
-- Tests: NVMe 1.3 mandatory compliance checks
--   1. Identify CNS=3 (NS ID Descriptor List)
--   2. Set/Get FID 0x04 (Temperature Threshold)
--   3. Set/Get FID 0x05 (Error Recovery)
--   4. Set/Get FID 0x0A (Write Atomicity Normal)
--   5. Identify Controller field verification (AERL, VER, SQES, CQES, NN)
--   6. Identify Controller: MDTS, ACL, FRMW, ONCS, SUBNQN, PSD0
--   7. Identify Namespace: EUI64
--   8. Abort command: DW0 bit 0 = 1

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.nvme_pkg.all;
use work.nvme_regs_pkg.all;

entity tb_nvme_compliance is
end entity;

architecture sim of tb_nvme_compliance is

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

    -- Simulated host memory (expanded for 4KB Identify data at 0x2000)
    constant HOST_MEM_DEPTH : natural := 1024;
    type host_mem_t is array (0 to HOST_MEM_DEPTH-1) of std_logic_vector(127 downto 0);
    signal host_mem : host_mem_t := (others => (others => '0'));

    signal hmem_wr_en   : std_logic := '0';
    signal hmem_wr_idx  : natural range 0 to HOST_MEM_DEPTH-1 := 0;
    signal hmem_wr_data : std_logic_vector(127 downto 0) := (others => '0');

    constant ASQ_BASE : unsigned(63 downto 0) := x"0000000000000000";
    constant ACQ_BASE : unsigned(63 downto 0) := x"0000000000001000";

    -- PRP1 for Identify commands - DMA data written here by ident DMA writer
    constant IDENT_PRP1 : std_logic_vector(63 downto 0) := x"0000000000002000";

    function addr_to_idx(addr : unsigned(63 downto 0)) return natural is
    begin
        return to_integer(addr(13 downto 4));
    end function;

    procedure check(cond : boolean; msg : string) is
    begin
        assert cond report "FAIL: " & msg severity failure;
    end procedure;

begin

    clk <= not clk after CLK_PERIOD / 2;

    u_dut : entity work.nvme_top
        generic map (MEDIA_SECTORS => 512)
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

    -- AXI memory responder (same pattern as tb_nvme_features)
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

        -- Submit admin command with PRP1 and wait for completion
        procedure admin_cmd(entry_idx : natural;
                           opc : std_logic_vector(7 downto 0);
                           cid : std_logic_vector(15 downto 0);
                           nsid : std_logic_vector(31 downto 0);
                           prp1 : std_logic_vector(63 downto 0);
                           cdw10 : std_logic_vector(31 downto 0);
                           cdw11 : std_logic_vector(31 downto 0);
                           cqe_out : out std_logic_vector(127 downto 0)) is
        begin
            write_sqe(ASQ_BASE, entry_idx, opc, cid, nsid, prp1, cdw10, cdw11);
            ring_sq_doorbell(0, entry_idx + 1);
            wait_cqe(ACQ_BASE, entry_idx, '1', 5000, cqe_out);
            ring_cq_doorbell(0, entry_idx + 1);
            wait for CLK_PERIOD * 10;
        end procedure;

        -- Simplified admin_cmd without NSID/PRP1
        procedure admin_cmd_simple(entry_idx : natural;
                                  opc : std_logic_vector(7 downto 0);
                                  cid : std_logic_vector(15 downto 0);
                                  cdw10 : std_logic_vector(31 downto 0);
                                  cdw11 : std_logic_vector(31 downto 0);
                                  cqe_out : out std_logic_vector(127 downto 0)) is
        begin
            admin_cmd(entry_idx, opc, cid, x"00000000", (others => '0'),
                      cdw10, cdw11, cqe_out);
        end procedure;

        variable cqe_data   : std_logic_vector(127 downto 0);
        variable cqe_status : std_logic_vector(14 downto 0);

    begin
        report "=== NVMe Compliance Test ===" severity note;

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
        -- Test 1: Identify CNS=3 (NS ID Descriptor List)
        -- Verify command completes with success status
        -- (DMA data write to host is stub: ident_data_ready => '1')
        -----------------------------------------------------------------------
        report "Test 1: Identify CNS=3 (NS ID Descriptor List)" severity note;
        admin_cmd(0, ADMIN_IDENTIFY, x"0001", x"00000001", IDENT_PRP1,
                  x"00000003", x"00000000", cqe_data);
        cqe_status := cqe_data(127 downto 113);
        check(cqe_status(14 downto 12) = "000" and cqe_status(11 downto 4) = SC_SUCCESS,
              "Identify CNS=3 SUCCESS");
        report "  CNS=3 NS ID Descriptor: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 2: Set/Get FID 0x04 (Temperature Threshold)
        -----------------------------------------------------------------------
        report "Test 2: Set/Get Temperature Threshold (FID=0x04)" severity note;
        admin_cmd_simple(1, ADMIN_SET_FEATURES, x"0010", x"00000004", x"0000014D", cqe_data);
        cqe_status := cqe_data(127 downto 113);
        check(cqe_status(14 downto 12) = "000", "Set Temp Thresh SUCCESS");

        admin_cmd_simple(2, ADMIN_GET_FEATURES, x"0011", x"00000004", x"00000000", cqe_data);
        cqe_status := cqe_data(127 downto 113);
        check(cqe_status(14 downto 12) = "000", "Get Temp Thresh SUCCESS");
        check(cqe_data(31 downto 0) = x"0000014D", "Temp Thresh value matches");
        report "  Temperature Threshold: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 3: Set/Get FID 0x05 (Error Recovery)
        -----------------------------------------------------------------------
        report "Test 3: Set/Get Error Recovery (FID=0x05)" severity note;
        admin_cmd_simple(3, ADMIN_SET_FEATURES, x"0020", x"00000005", x"00000080", cqe_data);
        cqe_status := cqe_data(127 downto 113);
        check(cqe_status(14 downto 12) = "000", "Set Error Recovery SUCCESS");

        admin_cmd_simple(4, ADMIN_GET_FEATURES, x"0021", x"00000005", x"00000000", cqe_data);
        cqe_status := cqe_data(127 downto 113);
        check(cqe_status(14 downto 12) = "000", "Get Error Recovery SUCCESS");
        check(cqe_data(31 downto 0) = x"00000080", "Error Recovery value matches");
        report "  Error Recovery: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 4: Set/Get FID 0x0A (Write Atomicity Normal)
        -----------------------------------------------------------------------
        report "Test 4: Set/Get Write Atomicity Normal (FID=0x0A)" severity note;
        admin_cmd_simple(5, ADMIN_SET_FEATURES, x"0030", x"0000000A", x"00000001", cqe_data);
        cqe_status := cqe_data(127 downto 113);
        check(cqe_status(14 downto 12) = "000", "Set Write Atomicity SUCCESS");

        admin_cmd_simple(6, ADMIN_GET_FEATURES, x"0031", x"0000000A", x"00000000", cqe_data);
        cqe_status := cqe_data(127 downto 113);
        check(cqe_status(14 downto 12) = "000", "Get Write Atomicity SUCCESS");
        check(cqe_data(31 downto 0) = x"00000001", "Write Atomicity value matches");
        report "  Write Atomicity Normal: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 5: Identify Controller completes successfully
        -- Identify data is now DMA'd to host memory at IDENT_PRP1
        -----------------------------------------------------------------------
        report "Test 5: Identify Controller" severity note;
        admin_cmd(7, ADMIN_IDENTIFY, x"0040", x"00000000", IDENT_PRP1,
                  x"00000001", x"00000000", cqe_data);
        cqe_status := cqe_data(127 downto 113);
        check(cqe_status(14 downto 12) = "000" and cqe_status(11 downto 4) = SC_SUCCESS,
              "Identify Controller SUCCESS");
        report "  Identify Controller: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 6: Verify Identify Controller ROM fields (DMA'd data)
        -- Host memory at IDENT_PRP1 (0x2000) contains 4KB of Identify data
        -- Each host_mem entry is 128 bits (16 bytes)
        -- rom(N) = host_mem(addr_to_idx(IDENT_PRP1) + N)
        -----------------------------------------------------------------------
        report "Test 6: Identify Controller field verification" severity note;
        -- Wait extra cycles for DMA to complete
        wait for CLK_PERIOD * 100;

        -- Verify MDTS (byte 77) = 5: rom(4), bits 111:104
        -- host_mem entry for rom(4) = addr_to_idx(0x2000) + 4
        check(host_mem(addr_to_idx(unsigned(IDENT_PRP1)) + 4)(111 downto 104) = x"05",
              "MDTS = 5 (128KB max transfer)");

        -- Verify CNTLID (bytes 78-79) = 1: rom(4), bits 127:112
        check(host_mem(addr_to_idx(unsigned(IDENT_PRP1)) + 4)(127 downto 112) = x"0001",
              "CNTLID = 1");

        -- Verify ACL (byte 258) = 3: rom(16), bits 23:16
        check(host_mem(addr_to_idx(unsigned(IDENT_PRP1)) + 16)(23 downto 16) = x"03",
              "ACL = 3 (4 concurrent aborts)");

        -- Verify FRMW (byte 260) = 0x02: rom(16), bits 39:32
        check(host_mem(addr_to_idx(unsigned(IDENT_PRP1)) + 16)(39 downto 32) = x"02",
              "FRMW = 0x02 (1 FW slot)");

        -- Verify ONCS (bytes 264-265) = 0x0004: rom(16), bits 79:64
        check(host_mem(addr_to_idx(unsigned(IDENT_PRP1)) + 16)(79 downto 64) = x"0004",
              "ONCS = 0x0004 (Dataset Management)");

        -- Verify SQES (byte 512) = 0x66: rom(32), bits 7:0
        check(host_mem(addr_to_idx(unsigned(IDENT_PRP1)) + 32)(7 downto 0) = x"66",
              "SQES = 0x66");

        -- Verify CQES (byte 513) = 0x44: rom(32), bits 15:8
        check(host_mem(addr_to_idx(unsigned(IDENT_PRP1)) + 32)(15 downto 8) = x"44",
              "CQES = 0x44");

        -- Verify NN (bytes 516-519) = 1: rom(32), bits 63:32
        check(host_mem(addr_to_idx(unsigned(IDENT_PRP1)) + 32)(63 downto 32) = x"00000001",
              "NN = 1");

        -- Verify SUBNQN starts with "nqn." at bytes 768+: rom(48)
        check(host_mem(addr_to_idx(unsigned(IDENT_PRP1)) + 48)(7 downto 0) = x"6E",
              "SUBNQN[0] = 'n'");
        check(host_mem(addr_to_idx(unsigned(IDENT_PRP1)) + 48)(15 downto 8) = x"71",
              "SUBNQN[1] = 'q'");
        check(host_mem(addr_to_idx(unsigned(IDENT_PRP1)) + 48)(23 downto 16) = x"6E",
              "SUBNQN[2] = 'n'");
        check(host_mem(addr_to_idx(unsigned(IDENT_PRP1)) + 48)(31 downto 24) = x"2E",
              "SUBNQN[3] = '.'");
        -- SUBNQN bytes 772-775 = "2026" (nqn.2026-11.com.coretensor:...)
        check(host_mem(addr_to_idx(unsigned(IDENT_PRP1)) + 48)(63 downto 32) = x"36323032",
              "SUBNQN[4..7] = '2026'");
        -- SUBNQN bytes 784-787 = "core" (after 'nqn.2026-11.com.')
        check(host_mem(addr_to_idx(unsigned(IDENT_PRP1)) + 49)(31 downto 0) = x"65726F63",
              "SUBNQN[16..19] = 'core'");

        -- Verify VID / SSVID (bytes 0-3) = 0x1234 / 0x1234 (pci_nvme_pkg)
        check(host_mem(addr_to_idx(unsigned(IDENT_PRP1)) + 0)(31 downto 0) = x"12341234",
              "VID/SSVID = 0x1234/0x1234");
        -- Verify SN (bytes 4-23) starts "CT-N", padded with spaces
        check(host_mem(addr_to_idx(unsigned(IDENT_PRP1)) + 0)(63 downto 32) = x"4E2D5443",
              "SN[0..3] = 'CT-N'");
        check(host_mem(addr_to_idx(unsigned(IDENT_PRP1)) + 1)(63 downto 56) = x"20",
              "SN[19] = ' '");
        -- Verify MN (bytes 24-63) starts "Core"
        check(host_mem(addr_to_idx(unsigned(IDENT_PRP1)) + 1)(95 downto 64) = x"65726F43",
              "MN[0..3] = 'Core'");
        -- Verify FR (bytes 64-71) = "1.0.0   "
        check(host_mem(addr_to_idx(unsigned(IDENT_PRP1)) + 4)(63 downto 0) = x"202020302E302E31",
              "FR = '1.0.0   '");

        -- Verify PSD0 max power (bytes 2048-2049) = 2500: rom(128), bits 15:0
        check(host_mem(addr_to_idx(unsigned(IDENT_PRP1)) + 128)(15 downto 0) = x"09C4",
              "PSD0 Max Power = 2500 (25.00W)");

        report "  Identify Controller fields: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 7: Identify Namespace EUI64 verification
        -----------------------------------------------------------------------
        report "Test 7: Identify Namespace EUI64" severity note;
        admin_cmd(8, ADMIN_IDENTIFY, x"0050", x"00000001", IDENT_PRP1,
                  x"00000000", x"00000000", cqe_data);
        cqe_status := cqe_data(127 downto 113);
        check(cqe_status(14 downto 12) = "000", "Identify Namespace SUCCESS");
        wait for CLK_PERIOD * 100;

        -- Verify EUI64 (bytes 120-127) = 0x4354000000000001: rom(7), bits 127:64
        check(host_mem(addr_to_idx(unsigned(IDENT_PRP1)) + 7)(127 downto 64) = x"4354000000000001",
              "EUI64 = 0x4354000000000001");
        report "  Identify Namespace EUI64: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 8: Abort command returns DW0 bit 0 = 1
        -----------------------------------------------------------------------
        report "Test 8: Abort command DW0" severity note;
        -- Abort: CDW10[15:0]=SQID, CDW10[31:16]=CID to abort
        admin_cmd(9, ADMIN_ABORT, x"0060", x"00000000", (others => '0'),
                  x"FFFF0000", x"00000000", cqe_data);
        cqe_status := cqe_data(127 downto 113);
        check(cqe_status(14 downto 12) = "000" and cqe_status(11 downto 4) = SC_SUCCESS,
              "Abort SUCCESS status");
        -- DW0 bit 0 should be 1 (command not found / not aborted)
        check(cqe_data(0) = '1', "Abort DW0 bit 0 = 1 (command not aborted)");
        report "  Abort DW0: PASSED" severity note;

        report "=== ALL NVME COMPLIANCE TESTS PASSED ===" severity note;
        wait for CLK_PERIOD * 10;
        std.env.stop(0);
    end process;

end architecture sim;
