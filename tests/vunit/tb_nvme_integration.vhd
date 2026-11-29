-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_nvme_integration.vhd
-- Standard: VHDL-2008
-- End-to-end NVMe integration test through nvme_top
-- Tests: CC.EN -> CSTS.RDY, admin queue setup, SQE fetch, CQE write, completions

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.nvme_pkg.all;
use work.nvme_regs_pkg.all;

entity tb_nvme_integration is
end entity;

architecture sim of tb_nvme_integration is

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

    ---------------------------------------------------------------------------
    -- Simulated Host Memory (8KB, 128-bit words)
    -- 0x100000: Admin SQ (64 entries * 64 bytes = 4KB)
    -- 0x200000: Admin CQ (64 entries * 16 bytes = 1KB)
    ---------------------------------------------------------------------------
    constant HOST_MEM_DEPTH : natural := 512;  -- 512 * 16 bytes = 8KB
    type host_mem_t is array (0 to HOST_MEM_DEPTH-1) of std_logic_vector(127 downto 0);
    signal host_mem : host_mem_t := (others => (others => '0'));

    -- Host write request interface (stim -> p_axi_mem)
    signal hmem_wr_en   : std_logic := '0';
    signal hmem_wr_idx  : natural range 0 to HOST_MEM_DEPTH-1 := 0;
    signal hmem_wr_data : std_logic_vector(127 downto 0) := (others => '0');

    -- Memory base addresses (must not collide within HOST_MEM_DEPTH)
    -- ASQ: 32 entries * 64 bytes = 2048 bytes = 128 indices at base index 0
    -- ACQ: 32 entries * 16 bytes = 512 bytes = 32 indices at base index 256
    constant ASQ_BASE : unsigned(63 downto 0) := x"0000000000000000";
    constant ACQ_BASE : unsigned(63 downto 0) := x"0000000000001000";

    -- Convert 64-bit address to memory index (16-byte granularity)
    function addr_to_idx(addr : unsigned(63 downto 0)) return natural is
    begin
        return to_integer(addr(12 downto 4));
    end function;

    -- Utility: check assertion
    procedure check(cond : boolean; msg : string) is
    begin
        assert cond report "FAIL: " & msg severity failure;
    end procedure;

begin

    -- Clock generation
    clk <= not clk after CLK_PERIOD / 2;

    ---------------------------------------------------------------------------
    -- DUT
    ---------------------------------------------------------------------------
    u_dut : entity work.nvme_top
        generic map (
            MEDIA_SECTORS => 2048
        )
        port map (
            clk             => clk,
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
            m_axi_awaddr    => m_axi_awaddr,
            m_axi_awlen     => m_axi_awlen,
            m_axi_awsize    => m_axi_awsize,
            m_axi_awburst   => m_axi_awburst,
            m_axi_awvalid   => m_axi_awvalid,
            m_axi_awready   => m_axi_awready,
            m_axi_wdata     => m_axi_wdata,
            m_axi_wstrb     => m_axi_wstrb,
            m_axi_wlast     => m_axi_wlast,
            m_axi_wvalid    => m_axi_wvalid,
            m_axi_wready    => m_axi_wready,
            m_axi_bresp     => m_axi_bresp,
            m_axi_bvalid    => m_axi_bvalid,
            m_axi_bready    => m_axi_bready,
            m_axi_araddr    => m_axi_araddr,
            m_axi_arlen     => m_axi_arlen,
            m_axi_arsize    => m_axi_arsize,
            m_axi_arburst   => m_axi_arburst,
            m_axi_arvalid   => m_axi_arvalid,
            m_axi_arready   => m_axi_arready,
            m_axi_rdata     => m_axi_rdata,
            m_axi_rresp     => m_axi_rresp,
            m_axi_rlast     => m_axi_rlast,
            m_axi_rvalid    => m_axi_rvalid,
            m_axi_rready    => m_axi_rready,
            msi_axi_awaddr  => msi_axi_awaddr,
            msi_axi_awvalid => msi_axi_awvalid,
            msi_axi_awready => msi_axi_awready,
            msi_axi_wdata   => msi_axi_wdata,
            msi_axi_wstrb   => msi_axi_wstrb,
            msi_axi_wvalid  => msi_axi_wvalid,
            msi_axi_wready  => msi_axi_wready,
            msi_axi_bresp   => msi_axi_bresp,
            msi_axi_bvalid  => msi_axi_bvalid,
            msi_axi_bready  => msi_axi_bready,
            intx_irq        => open
        );

    ---------------------------------------------------------------------------
    -- Simulated AXI4 Memory Responder
    -- Handles DMA read/write from nvme_top to host memory
    ---------------------------------------------------------------------------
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
                m_axi_arready <= '0';
                m_axi_rvalid  <= '0';
                m_axi_rdata   <= (others => '0');
                m_axi_rlast   <= '0';
                m_axi_awready <= '0';
                m_axi_wready  <= '0';
                m_axi_bvalid  <= '0';
                rd_active := false;
                wr_active := false;
                wr_resp := false;
            else
                -- Default
                m_axi_arready <= '0';
                m_axi_awready <= '0';

                -- Read channel
                if not rd_active then
                    -- Accept read address and present first beat immediately
                    if m_axi_arvalid = '1' then
                        m_axi_arready <= '1';
                        rd_addr := unsigned(m_axi_araddr);
                        rd_len := unsigned(m_axi_arlen);
                        rd_cnt := (others => '0');
                        rd_active := true;
                        -- Present first beat data in same cycle as arready
                        idx := addr_to_idx(unsigned(m_axi_araddr));
                        if idx < HOST_MEM_DEPTH then
                            m_axi_rdata <= host_mem(idx);
                        else
                            m_axi_rdata <= (others => '0');
                        end if;
                        m_axi_rvalid <= '1';
                        m_axi_rlast <= '1' when unsigned(m_axi_arlen) = 0 else '0';
                    end if;
                else
                    -- Handle read handshake
                    if m_axi_rready = '1' then
                        if rd_cnt = rd_len then
                            -- Last beat consumed
                            m_axi_rvalid <= '0';
                            m_axi_rlast <= '0';
                            rd_active := false;
                        else
                            -- Advance to next beat
                            rd_cnt := rd_cnt + 1;
                            idx := addr_to_idx(rd_addr + rd_cnt * 16);
                            if idx < HOST_MEM_DEPTH then
                                m_axi_rdata <= host_mem(idx);
                            else
                                m_axi_rdata <= (others => '0');
                            end if;
                            m_axi_rvalid <= '1';
                            m_axi_rlast <= '1' when rd_cnt = rd_len else '0';
                        end if;
                    end if;
                end if;

                -- Write address channel
                if not wr_active and not wr_resp then
                    if m_axi_awvalid = '1' then
                        m_axi_awready <= '1';
                        wr_addr := unsigned(m_axi_awaddr);
                        wr_active := true;
                        m_axi_wready <= '1';
                    end if;
                end if;

                -- Write data channel
                if wr_active then
                    m_axi_wready <= '1';
                    if m_axi_wvalid = '1' then
                        idx := addr_to_idx(wr_addr);
                        if idx < HOST_MEM_DEPTH then
                            host_mem(idx) <= m_axi_wdata;
                        end if;
                        wr_addr := wr_addr + 16;
                        if m_axi_wlast = '1' then
                            m_axi_wready <= '0';
                            wr_active := false;
                            wr_resp := true;
                        end if;
                    end if;
                end if;

                -- Write response
                if wr_resp then
                    m_axi_bvalid <= '1';
                    m_axi_bresp <= "00";
                    if m_axi_bready = '1' and m_axi_bvalid = '1' then
                        m_axi_bvalid <= '0';
                        wr_resp := false;
                    end if;
                end if;

                -- MSI-X write response (auto-complete)
                if msi_axi_bvalid = '0' and msi_axi_wvalid = '1' and msi_axi_wready = '1' then
                    msi_axi_bvalid <= '1';
                elsif msi_axi_bvalid = '1' and msi_axi_bready = '1' then
                    msi_axi_bvalid <= '0';
                end if;

                -- Host memory write from stim process
                if hmem_wr_en = '1' then
                    host_mem(hmem_wr_idx) <= hmem_wr_data;
                end if;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Main Test Process
    ---------------------------------------------------------------------------
    stim : process

        -- Write a BAR0 register
        procedure mmio_write(addr : natural; data : std_logic_vector(31 downto 0)) is
        begin
            wait until rising_edge(clk);
            reg_addr <= std_logic_vector(to_unsigned(addr, 16));
            reg_wdata <= data;
            reg_wen <= '1';
            wait until rising_edge(clk);
            reg_wen <= '0';
        end procedure;

        -- Read a BAR0 register
        procedure mmio_read(addr : natural) is
        begin
            wait until rising_edge(clk);
            reg_addr <= std_logic_vector(to_unsigned(addr, 16));
            reg_ren <= '1';
            wait until rising_edge(clk);
            reg_ren <= '0';
            wait until rising_edge(clk);  -- One cycle for data to be valid
        end procedure;

        -- Wait for CSTS.RDY=1
        procedure wait_ready(timeout_cycles : natural) is
        begin
            for i in 0 to timeout_cycles loop
                mmio_read(NVME_REG_CSTS);
                if reg_rdata(0) = '1' then
                    return;
                end if;
            end loop;
            check(false, "Timeout waiting for CSTS.RDY");
        end procedure;

        -- Write an SQE into host memory at ASQ
        -- SQE is 64 bytes = 4 x 128-bit words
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
            -- Each SQE is 64 bytes = 4 x 16-byte words
            base_idx := addr_to_idx(sq_base + entry_idx * 64);
            -- SQE layout as 128-bit words:
            -- Word 0 = bits[127:0]: DW0(opc,cid), DW1(nsid), DW2-3(rsvd)
            -- Word 1 = bits[255:128]: DW4-5(mptr), DW6-7(prp1)
            -- Word 2 = bits[383:256]: DW8-9(prp2), DW10(cdw10), DW11(cdw11)
            -- Word 3 = bits[511:384]: DW12-DW15 (zeros)
            -- Word 0: DW0(opc,cid) | DW1(nsid) | DW2-3(rsvd)
            hmem_wr_idx <= base_idx;
            hmem_wr_data <= x"0000000000000000" & nsid & cid & x"00" & opc;
            hmem_wr_en <= '1';
            wait until rising_edge(clk);
            hmem_wr_en <= '0';
            -- Word 1: bits[191:128]=mptr, bits[255:192]=prp1
            hmem_wr_idx <= base_idx + 1;
            hmem_wr_data <= prp1 & x"0000000000000000";
            hmem_wr_en <= '1';
            wait until rising_edge(clk);
            hmem_wr_en <= '0';
            -- Word 2: bits[319:256]=prp2, bits[351:320]=cdw10, bits[383:352]=cdw11
            hmem_wr_idx <= base_idx + 2;
            hmem_wr_data <= cdw11 & cdw10 & x"0000000000000000";
            hmem_wr_en <= '1';
            wait until rising_edge(clk);
            hmem_wr_en <= '0';
            -- Word 3: DW12-DW15 (zeros)
            hmem_wr_idx <= base_idx + 3;
            hmem_wr_data <= (others => '0');
            hmem_wr_en <= '1';
            wait until rising_edge(clk);
            hmem_wr_en <= '0';
        end procedure;

        -- Ring SQ doorbell (write tail pointer)
        procedure ring_sq_doorbell(qid : natural; tail : natural) is
            variable db_offset : natural;
        begin
            -- SQ n Tail Doorbell: 0x1000 + 8*n
            db_offset := NVME_DOORBELL_BASE + qid * NVME_DOORBELL_STRIDE;
            mmio_write(db_offset, std_logic_vector(to_unsigned(tail, 32)));
        end procedure;

        -- Read CQE from host memory
        procedure read_cqe(cq_base : unsigned(63 downto 0);
                          entry_idx : natural;
                          cqe_word : out std_logic_vector(127 downto 0)) is
            variable base_idx : natural;
        begin
            -- Each CQE is 16 bytes = 1 x 128-bit word
            base_idx := addr_to_idx(cq_base + entry_idx * 16);
            cqe_word := host_mem(base_idx);
        end procedure;

        -- Ring CQ head doorbell
        procedure ring_cq_doorbell(qid : natural; head : natural) is
            variable db_offset : natural;
        begin
            -- CQ n Head Doorbell: 0x1000 + 8*n + 4
            db_offset := NVME_DOORBELL_BASE + qid * NVME_DOORBELL_STRIDE + 4;
            mmio_write(db_offset, std_logic_vector(to_unsigned(head, 32)));
        end procedure;

        -- Wait for a CQE to appear (phase bit toggle)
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
                -- Phase bit is bit 112 in the CQE (DW3 bit 16)
                if cqe(112) = expected_phase then
                    cqe_out := cqe;
                    return;
                end if;
            end loop;
            cqe_out := host_mem(idx);
            check(false, "Timeout waiting for CQE at index " & integer'image(entry_idx));
        end procedure;

        -- Enable PCIe bus mastering and MSI-X
        procedure setup_pcie is
        begin
            -- Write PCI command register (offset 0x04): bus master enable (bit 2)
            cfg_addr <= x"04";
            cfg_wdata <= x"00000006";  -- Bus Master + Memory Space
            cfg_wen <= '1';
            wait until rising_edge(clk);
            cfg_wen <= '0';
            wait until rising_edge(clk);
        end procedure;

        variable cqe_data : std_logic_vector(127 downto 0);
        variable cqe_status : std_logic_vector(14 downto 0);
        variable cqe_cid : std_logic_vector(15 downto 0);

    begin
        report "=== NVMe Integration Test ===" severity note;

        -- Reset
        rst <= '1';
        wait for CLK_PERIOD * 10;
        rst <= '0';
        wait for CLK_PERIOD * 10;

        -- Setup PCIe
        setup_pcie;
        wait for CLK_PERIOD * 5;

        -----------------------------------------------------------------------
        -- Test 1: Configure and enable controller
        -----------------------------------------------------------------------
        report "Test 1: Configure and enable controller" severity note;

        -- Write AQA (Admin Queue Attributes): ASQS=31, ACQS=31 (32 entries each)
        mmio_write(NVME_REG_AQA, x"001F001F");

        -- Write ASQ (Admin Submission Queue base address)
        mmio_write(NVME_REG_ASQ_LO, std_logic_vector(ASQ_BASE(31 downto 0)));
        mmio_write(NVME_REG_ASQ_HI, std_logic_vector(ASQ_BASE(63 downto 32)));

        -- Write ACQ (Admin Completion Queue base address)
        mmio_write(NVME_REG_ACQ_LO, std_logic_vector(ACQ_BASE(31 downto 0)));
        mmio_write(NVME_REG_ACQ_HI, std_logic_vector(ACQ_BASE(63 downto 32)));

        -- Write CC (Controller Configuration): EN=1, MPS=0 (4KB), CSS=0 (NVM)
        mmio_write(NVME_REG_CC, x"00460001");

        -- Wait for CSTS.RDY
        wait_ready(500);

        report "Controller is READY" severity note;

        -----------------------------------------------------------------------
        -- Test 2: Admin Identify Controller (opcode 0x06, CNS=0x01)
        -----------------------------------------------------------------------
        report "Test 2: Admin Identify Controller" severity note;

        -- Write SQE at ASQ entry 0
        write_sqe(
            sq_base => ASQ_BASE,
            entry_idx => 0,
            opc => ADMIN_IDENTIFY,
            cid => x"0001",
            nsid => x"00000000",
            prp1 => x"0000000000300000",  -- Identify data goes here (not checked in this test)
            cdw10 => x"00000001",  -- CNS=1 (Identify Controller)
            cdw11 => x"00000000"
        );

        -- Ring admin SQ doorbell (tail = 1)
        ring_sq_doorbell(0, 1);

        -- Wait for CQE at ACQ entry 0, expected phase = 1
        wait_cqe(ACQ_BASE, 0, '1', 5000, cqe_data);

        -- Parse CQE: DW3 = cqe_data[127:96]
        -- Status is bits [127:113], phase is bit [112], CID is [111:96]
        cqe_status := cqe_data(127 downto 113);
        cqe_cid := cqe_data(111 downto 96);
        check(cqe_cid = x"0001", "CQE CID matches (Identify Controller)");
        check(cqe_status(14 downto 12) = "000" and cqe_status(11 downto 4) = x"00",
              "Identify Controller completed with SUCCESS");
        report "Admin Identify Controller: PASSED" severity note;

        -- Ring CQ head doorbell to consume the CQE
        ring_cq_doorbell(0, 1);
        wait for CLK_PERIOD * 10;

        -----------------------------------------------------------------------
        -- Test 3: Admin Identify Namespace (opcode 0x06, CNS=0x00)
        -----------------------------------------------------------------------
        report "Test 3: Admin Identify Namespace" severity note;

        write_sqe(
            sq_base => ASQ_BASE,
            entry_idx => 1,
            opc => ADMIN_IDENTIFY,
            cid => x"0002",
            nsid => x"00000001",
            prp1 => x"0000000000300000",
            cdw10 => x"00000000",  -- CNS=0 (Identify Namespace)
            cdw11 => x"00000000"
        );

        ring_sq_doorbell(0, 2);
        wait_cqe(ACQ_BASE, 1, '1', 5000, cqe_data);

        cqe_status := cqe_data(127 downto 113);
        cqe_cid := cqe_data(111 downto 96);
        check(cqe_cid = x"0002", "CQE CID matches (Identify Namespace)");
        check(cqe_status(14 downto 12) = "000" and cqe_status(11 downto 4) = x"00",
              "Identify Namespace completed with SUCCESS");
        report "Admin Identify Namespace: PASSED" severity note;

        ring_cq_doorbell(0, 2);
        wait for CLK_PERIOD * 10;

        -----------------------------------------------------------------------
        -- Test 4: Admin Identify with invalid CNS (should return error)
        -----------------------------------------------------------------------
        report "Test 4: Admin Identify invalid CNS" severity note;

        write_sqe(
            sq_base => ASQ_BASE,
            entry_idx => 2,
            opc => ADMIN_IDENTIFY,
            cid => x"0003",
            nsid => x"00000000",
            prp1 => x"0000000000300000",
            cdw10 => x"000000FF",  -- CNS=0xFF (invalid)
            cdw11 => x"00000000"
        );

        ring_sq_doorbell(0, 3);
        wait_cqe(ACQ_BASE, 2, '1', 5000, cqe_data);

        cqe_status := cqe_data(127 downto 113);
        cqe_cid := cqe_data(111 downto 96);
        check(cqe_cid = x"0003", "CQE CID matches (Invalid CNS)");
        check(cqe_status(11 downto 4) = SC_INVALID_FIELD,
              "Invalid CNS returned SC_INVALID_FIELD");
        report "Admin Identify invalid CNS: PASSED" severity note;

        ring_cq_doorbell(0, 3);
        wait for CLK_PERIOD * 10;

        -----------------------------------------------------------------------
        -- Test 5: Admin Get Features (Number of Queues)
        -----------------------------------------------------------------------
        report "Test 5: Admin Get Features - Number of Queues" severity note;

        write_sqe(
            sq_base => ASQ_BASE,
            entry_idx => 3,
            opc => ADMIN_GET_FEATURES,
            cid => x"0004",
            nsid => x"00000000",
            prp1 => (others => '0'),
            cdw10 => x"00000007",  -- FID=0x07 (Number of Queues)
            cdw11 => x"00000000"
        );

        ring_sq_doorbell(0, 4);
        wait_cqe(ACQ_BASE, 3, '1', 5000, cqe_data);

        cqe_status := cqe_data(127 downto 113);
        cqe_cid := cqe_data(111 downto 96);
        check(cqe_cid = x"0004", "CQE CID matches (Get Features)");
        check(cqe_status(14 downto 12) = "000" and cqe_status(11 downto 4) = x"00",
              "Get Features completed with SUCCESS");
        -- DW0 should contain num_queues (default 0x00070007)
        check(cqe_data(31 downto 0) = x"00070007",
              "Get Features Number of Queues = 0x00070007");
        report "Admin Get Features: PASSED" severity note;

        ring_cq_doorbell(0, 4);
        wait for CLK_PERIOD * 10;

        -----------------------------------------------------------------------
        -- Test 6: Admin Set Features (Number of Queues)
        -----------------------------------------------------------------------
        report "Test 6: Admin Set Features - Number of Queues" severity note;

        write_sqe(
            sq_base => ASQ_BASE,
            entry_idx => 4,
            opc => ADMIN_SET_FEATURES,
            cid => x"0005",
            nsid => x"00000000",
            prp1 => (others => '0'),
            cdw10 => x"00000007",  -- FID=0x07 (Number of Queues)
            cdw11 => x"00030003"   -- Request 4 SQs, 4 CQs
        );

        ring_sq_doorbell(0, 5);
        wait_cqe(ACQ_BASE, 4, '1', 5000, cqe_data);

        cqe_status := cqe_data(127 downto 113);
        cqe_cid := cqe_data(111 downto 96);
        check(cqe_cid = x"0005", "CQE CID matches (Set Features)");
        check(cqe_status(14 downto 12) = "000" and cqe_status(11 downto 4) = x"00",
              "Set Features completed with SUCCESS");
        report "Admin Set Features: PASSED" severity note;

        ring_cq_doorbell(0, 5);
        wait for CLK_PERIOD * 10;

        -----------------------------------------------------------------------
        -- Final
        -----------------------------------------------------------------------
        report "=== ALL NVME INTEGRATION TESTS PASSED ===" severity note;
        wait for CLK_PERIOD * 10;
        std.env.stop(0);
    end process;

    -- Debug monitor: trace AXI write transactions
    p_debug_axi : process(clk)
        variable aw_count : natural := 0;
        variable w_count  : natural := 0;
        variable b_count  : natural := 0;
    begin
        if rising_edge(clk) then
            if m_axi_awvalid = '1' and m_axi_awready = '1' then
                aw_count := aw_count + 1;
                report "DEBUG AW#" & integer'image(aw_count) &
                       " addr=" & to_hstring(m_axi_awaddr) &
                       " len=" & integer'image(to_integer(unsigned(m_axi_awlen)))
                    severity note;
            end if;
            if m_axi_wvalid = '1' and m_axi_wready = '1' then
                w_count := w_count + 1;
                if w_count <= 3 or m_axi_wlast = '1' then
                    report "DEBUG W#" & integer'image(w_count) &
                           " last=" & std_logic'image(m_axi_wlast)
                        severity note;
                end if;
            end if;
            if m_axi_bvalid = '1' and m_axi_bready = '1' then
                b_count := b_count + 1;
                report "DEBUG B#" & integer'image(b_count) severity note;
            end if;
            if m_axi_arvalid = '1' and m_axi_arready = '1' then
                report "DEBUG AR addr=" & to_hstring(m_axi_araddr) &
                       " len=" & integer'image(to_integer(unsigned(m_axi_arlen)))
                    severity note;
            end if;
        end if;
    end process;

end architecture sim;
