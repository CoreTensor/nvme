-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_nvme_e2e_driver.vhd
-- Standard: VHDL-2008
-- NVMe E2E driver-path test: byte-addressable protected-type host memory,
-- driver-like procedure abstractions, complete init-through-I/O sequence.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

use work.nvme_pkg.all;
use work.nvme_regs_pkg.all;

entity tb_nvme_e2e_driver is
end entity;

architecture sim of tb_nvme_e2e_driver is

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
    -- Host memory model (64KB, byte-addressable, protected type)
    ---------------------------------------------------------------------------
    type host_mem_pt is protected
        procedure wr(addr : natural; data : std_logic_vector(7 downto 0));
        impure function rd(addr : natural) return std_logic_vector;
    end protected host_mem_pt;

    type host_mem_pt is protected body
        type mem_arr_t is array (0 to 65535) of std_logic_vector(7 downto 0);
        variable mem : mem_arr_t := (others => (others => '0'));

        procedure wr(addr : natural; data : std_logic_vector(7 downto 0)) is
        begin
            mem(addr) := data;
        end procedure;

        impure function rd(addr : natural) return std_logic_vector is
        begin
            return mem(addr);
        end function;
    end protected body host_mem_pt;

    shared variable host_mem : host_mem_pt;

    ---------------------------------------------------------------------------
    -- Host memory layout constants
    ---------------------------------------------------------------------------
    constant ASQ_BASE    : natural := 16#0000#;  -- Admin SQ: 2KB
    constant IOSQ1_BASE  : natural := 16#0800#;  -- I/O SQ 1: 2KB
    constant ACQ_BASE    : natural := 16#1000#;  -- Admin CQ: 512B
    constant IOCQ1_BASE  : natural := 16#1200#;  -- I/O CQ 1: 512B
    constant IDENT_BUF   : natural := 16#2000#;  -- Identify buffer: 4KB
    constant DATA_A_BASE : natural := 16#4000#;  -- Write source: 2KB
    constant DATA_B_BASE : natural := 16#4800#;  -- Read dest: 2KB

    ---------------------------------------------------------------------------
    -- NVMe spec constants
    ---------------------------------------------------------------------------
    constant SECTOR_SIZE  : natural := NVME_LBA_SIZE;  -- 512 bytes
    constant NSID_1       : std_logic_vector(31 downto 0) := x"00000001";
    constant NO_NSID      : std_logic_vector(31 downto 0) := x"00000000";
    constant NO_PRP       : std_logic_vector(63 downto 0) := (others => '0');
    constant ZERO_DW      : std_logic_vector(31 downto 0) := (others => '0');

    -- PCI config space
    constant PCI_CMD_REG   : natural := 16#04#;
    constant PCI_CMD_BUSMASTER_MEMSPACE : std_logic_vector(31 downto 0) := x"00000006";

    -- CC register value: EN=1, CSS=0(NVM), MPS=0(4KB), IOSQES=6(64B), IOCQES=4(16B)
    constant CC_ENABLE_NVM : std_logic_vector(31 downto 0) := x"00460001";

    -- AQA: ASQS=31, ACQS=31 (32 entries each, 0-based)
    constant QUEUE_DEPTH   : natural := 32;
    constant AQA_32_32     : std_logic_vector(31 downto 0) := x"001F001F";

    -- SQE dword byte offsets (NVMe 1.3c Figure 10)
    constant SQE_DW0_OFF   : natural := 0;   -- OPC, CID
    constant SQE_DW1_OFF   : natural := 4;   -- NSID
    constant SQE_DW2_OFF   : natural := 8;   -- reserved
    constant SQE_DW3_OFF   : natural := 12;  -- reserved
    constant SQE_DW4_OFF   : natural := 16;  -- MPTR low
    constant SQE_DW5_OFF   : natural := 20;  -- MPTR high
    constant SQE_DW6_OFF   : natural := 24;  -- PRP1 low
    constant SQE_DW7_OFF   : natural := 28;  -- PRP1 high
    constant SQE_DW8_OFF   : natural := 32;  -- PRP2 low
    constant SQE_DW9_OFF   : natural := 36;  -- PRP2 high
    constant SQE_DW10_OFF  : natural := 40;
    constant SQE_DW11_OFF  : natural := 44;
    constant SQE_DW12_OFF  : natural := 48;
    constant SQE_DW13_OFF  : natural := 52;
    constant SQE_DW14_OFF  : natural := 56;
    constant SQE_DW15_OFF  : natural := 60;

    -- CQE dword byte offsets and field positions (NVMe 1.3c Figure 33)
    constant CQE_DW3_OFF      : natural := 12;
    constant CQE_PHASE_BIT    : natural := 16;  -- Phase bit in DW3
    constant CQE_STATUS_HI    : natural := 31;  -- Status field [31:17] in DW3
    constant CQE_STATUS_LO    : natural := 17;
    constant CQE_CID_HI       : natural := 15;  -- CID [15:0] in DW3
    constant CQE_STATUS_SUCCESS : std_logic_vector(14 downto 0) := (others => '0');

    -- Create I/O CQ CDW11 flags
    constant IOCQ_PC_IEN : std_logic_vector(15 downto 0) := x"0003";  -- PC=1, IEN=1
    constant IOSQ_PC     : std_logic_vector(15 downto 0) := x"0001";  -- PC=1

    -- Identify Controller data offsets (NVMe 1.3c Section 5.15.2.1)
    constant IDENT_OFF_NN : natural := 516;  -- Number of Namespaces (bytes 516-519)

    ---------------------------------------------------------------------------
    -- Host memory backdoor helpers
    ---------------------------------------------------------------------------
    procedure host_write_dword(
        constant addr : in natural;
        constant data : in std_logic_vector(31 downto 0)
    ) is
    begin
        host_mem.wr(addr + 0, data(7 downto 0));
        host_mem.wr(addr + 1, data(15 downto 8));
        host_mem.wr(addr + 2, data(23 downto 16));
        host_mem.wr(addr + 3, data(31 downto 24));
    end procedure;

    procedure host_write_qword(
        constant addr : in natural;
        constant data : in std_logic_vector(63 downto 0)
    ) is
    begin
        host_write_dword(addr, data(31 downto 0));
        host_write_dword(addr + 4, data(63 downto 32));
    end procedure;

    impure function host_read_dword(addr : natural) return std_logic_vector is
        variable v : std_logic_vector(31 downto 0);
    begin
        v(7 downto 0)   := host_mem.rd(addr + 0);
        v(15 downto 8)  := host_mem.rd(addr + 1);
        v(23 downto 16) := host_mem.rd(addr + 2);
        v(31 downto 24) := host_mem.rd(addr + 3);
        return v;
    end function;

    ---------------------------------------------------------------------------
    -- Utility
    ---------------------------------------------------------------------------
    procedure check(cond : boolean; msg : string) is
    begin
        assert cond report "FAIL: " & msg severity failure;
    end procedure;

begin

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
    -- AXI4 Memory Model — Write channel
    ---------------------------------------------------------------------------
    p_axi_wr : process(clk)
        variable wr_addr   : unsigned(63 downto 0);
        variable wr_len    : unsigned(7 downto 0);
        variable wr_active : boolean := false;
        variable wr_resp   : boolean := false;
        variable byte_addr : natural;
        variable lane      : natural;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                m_axi_awready <= '0';
                m_axi_wready  <= '0';
                m_axi_bvalid  <= '0';
                wr_active := false;
                wr_resp := false;
            else
                m_axi_awready <= '0';

                -- Accept write address
                if not wr_active and not wr_resp then
                    if m_axi_awvalid = '1' then
                        m_axi_awready <= '1';
                        wr_addr := unsigned(m_axi_awaddr);
                        wr_active := true;
                        m_axi_wready <= '1';
                    end if;
                end if;

                -- Accept write data beats
                if wr_active then
                    m_axi_wready <= '1';
                    if m_axi_wvalid = '1' then
                        -- Write bytes according to strobe
                        for i in 0 to 15 loop
                            if m_axi_wstrb(i) = '1' then
                                byte_addr := to_integer(wr_addr(15 downto 0)) + i;
                                host_mem.wr(byte_addr,
                                    m_axi_wdata(i*8+7 downto i*8));
                            end if;
                        end loop;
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
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- AXI4 Memory Model — Read channel
    ---------------------------------------------------------------------------
    p_axi_rd : process(clk)
        variable rd_addr   : unsigned(63 downto 0);
        variable rd_len    : unsigned(7 downto 0);
        variable rd_cnt    : unsigned(7 downto 0);
        variable rd_active : boolean := false;
        variable byte_addr : natural;
        variable rdata     : std_logic_vector(127 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                m_axi_arready <= '0';
                m_axi_rvalid  <= '0';
                m_axi_rlast   <= '0';
                m_axi_rdata   <= (others => '0');
                rd_active := false;
            else
                m_axi_arready <= '0';

                if not rd_active then
                    if m_axi_arvalid = '1' then
                        m_axi_arready <= '1';
                        rd_addr := unsigned(m_axi_araddr);
                        rd_len := unsigned(m_axi_arlen);
                        rd_cnt := (others => '0');
                        rd_active := true;
                        -- First beat
                        for i in 0 to 15 loop
                            byte_addr := to_integer(unsigned(m_axi_araddr(15 downto 0))) + i;
                            rdata(i*8+7 downto i*8) := host_mem.rd(byte_addr);
                        end loop;
                        m_axi_rdata <= rdata;
                        m_axi_rvalid <= '1';
                        m_axi_rlast <= '1' when unsigned(m_axi_arlen) = 0 else '0';
                    end if;
                else
                    if m_axi_rready = '1' then
                        if rd_cnt = rd_len then
                            m_axi_rvalid <= '0';
                            m_axi_rlast <= '0';
                            rd_active := false;
                        else
                            rd_cnt := rd_cnt + 1;
                            for i in 0 to 15 loop
                                byte_addr := to_integer(rd_addr(15 downto 0)) +
                                             to_integer(rd_cnt) * 16 + i;
                                rdata(i*8+7 downto i*8) := host_mem.rd(byte_addr);
                            end loop;
                            m_axi_rdata <= rdata;
                            m_axi_rvalid <= '1';
                            m_axi_rlast <= '1' when rd_cnt = rd_len else '0';
                        end if;
                    end if;
                end if;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- MSI-X sink: auto-accept, auto-complete
    ---------------------------------------------------------------------------
    p_msix : process(clk)
    begin
        if rising_edge(clk) then
            if msi_axi_bvalid = '0' and msi_axi_wvalid = '1' and msi_axi_wready = '1' then
                msi_axi_bvalid <= '1';
            elsif msi_axi_bvalid = '1' and msi_axi_bready = '1' then
                msi_axi_bvalid <= '0';
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Main Test Process
    ---------------------------------------------------------------------------
    stim : process

        -- PCI config space write
        procedure pci_cfg_write(offset : natural; data : std_logic_vector(31 downto 0)) is
        begin
            wait until rising_edge(clk);
            cfg_addr <= std_logic_vector(to_unsigned(offset, 8));
            cfg_wdata <= data;
            cfg_wen <= '1';
            wait until rising_edge(clk);
            cfg_wen <= '0';
        end procedure;

        -- BAR0 MMIO write
        procedure reg_write(addr : natural; data : std_logic_vector(31 downto 0)) is
        begin
            wait until rising_edge(clk);
            reg_addr <= std_logic_vector(to_unsigned(addr, 16));
            reg_wdata <= data;
            reg_wen <= '1';
            wait until rising_edge(clk);
            reg_wen <= '0';
        end procedure;

        -- BAR0 MMIO read (result in reg_rdata after return)
        procedure reg_read(addr : natural) is
        begin
            wait until rising_edge(clk);
            reg_addr <= std_logic_vector(to_unsigned(addr, 16));
            reg_ren <= '1';
            wait until rising_edge(clk);
            reg_ren <= '0';
            wait until rising_edge(clk);
        end procedure;

        -- Build a 64-byte SQE in host memory using dword writes
        procedure build_sqe(
            sq_base : natural;
            idx     : natural;
            opc     : std_logic_vector(7 downto 0);
            cid     : std_logic_vector(15 downto 0);
            nsid    : std_logic_vector(31 downto 0);
            prp1    : std_logic_vector(63 downto 0);
            cdw10   : std_logic_vector(31 downto 0);
            cdw11   : std_logic_vector(31 downto 0);
            cdw12   : std_logic_vector(31 downto 0) := ZERO_DW
        ) is
            variable base : natural;
        begin
            base := sq_base + idx * NVME_SQE_SIZE;
            host_write_dword(base + SQE_DW0_OFF,  cid & x"00" & opc);
            host_write_dword(base + SQE_DW1_OFF,  nsid);
            host_write_dword(base + SQE_DW2_OFF,  ZERO_DW);
            host_write_dword(base + SQE_DW3_OFF,  ZERO_DW);
            host_write_dword(base + SQE_DW4_OFF,  ZERO_DW);
            host_write_dword(base + SQE_DW5_OFF,  ZERO_DW);
            host_write_dword(base + SQE_DW6_OFF,  prp1(31 downto 0));
            host_write_dword(base + SQE_DW7_OFF,  prp1(63 downto 32));
            host_write_dword(base + SQE_DW8_OFF,  ZERO_DW);
            host_write_dword(base + SQE_DW9_OFF,  ZERO_DW);
            host_write_dword(base + SQE_DW10_OFF, cdw10);
            host_write_dword(base + SQE_DW11_OFF, cdw11);
            host_write_dword(base + SQE_DW12_OFF, cdw12);
            host_write_dword(base + SQE_DW13_OFF, ZERO_DW);
            host_write_dword(base + SQE_DW14_OFF, ZERO_DW);
            host_write_dword(base + SQE_DW15_OFF, ZERO_DW);
        end procedure;

        -- Ring SQ doorbell
        procedure ring_sq_doorbell(qid : natural; tail : natural) is
        begin
            reg_write(NVME_DOORBELL_BASE + qid * NVME_DOORBELL_STRIDE,
                      std_logic_vector(to_unsigned(tail, 32)));
        end procedure;

        -- Ring CQ head doorbell
        procedure ring_cq_doorbell(qid : natural; head : natural) is
        begin
            reg_write(NVME_DOORBELL_BASE + qid * NVME_DOORBELL_STRIDE + 4,
                      std_logic_vector(to_unsigned(head, 32)));
        end procedure;

        -- Poll CQE: wait for phase bit match in host memory
        procedure poll_cqe(
            cq_base        : natural;
            idx            : natural;
            expected_phase : std_logic;
            timeout_cycles : natural;
            cqe_dw0        : out std_logic_vector(31 downto 0);
            cqe_dw1        : out std_logic_vector(31 downto 0);
            cqe_dw2        : out std_logic_vector(31 downto 0);
            cqe_dw3        : out std_logic_vector(31 downto 0)
        ) is
            variable addr : natural;
            variable d3   : std_logic_vector(31 downto 0);
        begin
            addr := cq_base + idx * NVME_CQE_SIZE;
            for i in 0 to timeout_cycles loop
                wait until rising_edge(clk);
                d3 := host_read_dword(addr + CQE_DW3_OFF);
                if d3(CQE_PHASE_BIT) = expected_phase then
                    cqe_dw0 := host_read_dword(addr + 0);
                    cqe_dw1 := host_read_dword(addr + 4);
                    cqe_dw2 := host_read_dword(addr + 8);
                    cqe_dw3 := d3;
                    return;
                end if;
            end loop;
            cqe_dw0 := host_read_dword(addr + 0);
            cqe_dw1 := host_read_dword(addr + 4);
            cqe_dw2 := host_read_dword(addr + 8);
            cqe_dw3 := host_read_dword(addr + CQE_DW3_OFF);
            check(false, "Timeout waiting for CQE at index " & integer'image(idx));
        end procedure;

        -- Check CQE success: status field in DW3[31:17], CID in DW3[15:0]
        procedure check_cqe_ok(
            cqe_dw3   : std_logic_vector(31 downto 0);
            exp_cid   : std_logic_vector(15 downto 0);
            test_name : string
        ) is
            variable status : std_logic_vector(14 downto 0);
            variable cid    : std_logic_vector(15 downto 0);
        begin
            status := cqe_dw3(CQE_STATUS_HI downto CQE_STATUS_LO);
            cid := cqe_dw3(CQE_CID_HI downto 0);
            check(cid = exp_cid, test_name & ": CID mismatch, got 0x" & to_hstring(cid));
            check(status = CQE_STATUS_SUCCESS,
                  test_name & ": expected SUCCESS, got status 0x" & to_hstring("0" & status));
        end procedure;

        -----------------------------------------------------------------------
        -- High-level driver procedures
        -----------------------------------------------------------------------

        variable admin_sq_tail : natural := 0;
        variable admin_cq_head : natural := 0;
        variable io_sq_tail    : natural := 0;
        variable io_cq_head    : natural := 0;
        variable dw0, dw1, dw2, dw3 : std_logic_vector(31 downto 0);

        -- nvme_init: PCI bus master, AQA/ASQ/ACQ, CC.EN=1, poll CSTS.RDY
        procedure nvme_init is
        begin
            pci_cfg_write(PCI_CMD_REG, PCI_CMD_BUSMASTER_MEMSPACE);
            wait for CLK_PERIOD * 5;

            reg_write(NVME_REG_AQA, AQA_32_32);
            reg_write(NVME_REG_ASQ_LO, std_logic_vector(to_unsigned(ASQ_BASE, 32)));
            reg_write(NVME_REG_ASQ_HI, ZERO_DW);
            reg_write(NVME_REG_ACQ_LO, std_logic_vector(to_unsigned(ACQ_BASE, 32)));
            reg_write(NVME_REG_ACQ_HI, ZERO_DW);
            reg_write(NVME_REG_CC, CC_ENABLE_NVM);
            -- Poll CSTS.RDY
            for i in 0 to 500 loop
                reg_read(NVME_REG_CSTS);
                if reg_rdata(CSTS_RDY_BIT) = '1' then
                    return;
                end if;
            end loop;
            check(false, "nvme_init: timeout waiting for CSTS.RDY");
        end procedure;

        -- Submit admin command and poll for completion
        procedure admin_submit_poll(
            opc   : std_logic_vector(7 downto 0);
            cid   : std_logic_vector(15 downto 0);
            nsid  : std_logic_vector(31 downto 0);
            prp1  : std_logic_vector(63 downto 0);
            cdw10 : std_logic_vector(31 downto 0);
            cdw11 : std_logic_vector(31 downto 0);
            cdw12 : std_logic_vector(31 downto 0) := ZERO_DW;
            name  : string
        ) is
        begin
            build_sqe(ASQ_BASE, admin_sq_tail, opc, cid, nsid, prp1, cdw10, cdw11, cdw12);
            admin_sq_tail := admin_sq_tail + 1;
            ring_sq_doorbell(0, admin_sq_tail);
            poll_cqe(ACQ_BASE, admin_cq_head, '1', 10000, dw0, dw1, dw2, dw3);
            check_cqe_ok(dw3, cid, name);
            admin_cq_head := admin_cq_head + 1;
            ring_cq_doorbell(0, admin_cq_head);
            wait for CLK_PERIOD * 5;
        end procedure;

        -- Identify Controller
        procedure admin_identify_ctrl(
            cid  : std_logic_vector(15 downto 0);
            prp1 : std_logic_vector(63 downto 0)
        ) is
        begin
            -- CDW10[7:0] = CNS (Controller=0x01)
            admin_submit_poll(ADMIN_IDENTIFY, cid, NO_NSID, prp1,
                             ZERO_DW(31 downto 8) & CNS_CONTROLLER,
                             ZERO_DW, ZERO_DW,
                             "Identify Controller");
        end procedure;

        -- Set Features: Number of Queues
        procedure admin_set_features_num_queues(
            cid : std_logic_vector(15 downto 0);
            nsq : natural;
            ncq : natural
        ) is
            variable cdw11_val : std_logic_vector(31 downto 0);
        begin
            -- CDW10[7:0] = FID, CDW11: NCQR[31:16] | NSQR[15:0] (0-based)
            cdw11_val := std_logic_vector(to_unsigned(ncq - 1, 16)) &
                         std_logic_vector(to_unsigned(nsq - 1, 16));
            admin_submit_poll(ADMIN_SET_FEATURES, cid, NO_NSID,
                             NO_PRP,
                             ZERO_DW(31 downto 8) & FID_NUM_QUEUES,
                             cdw11_val, ZERO_DW,
                             "Set Features Num Queues");
        end procedure;

        -- Create I/O CQ
        procedure admin_create_io_cq(
            cid    : std_logic_vector(15 downto 0);
            qid    : natural;
            base   : natural;
            qsize  : natural;
            iv     : natural
        ) is
            variable cdw10_val : std_logic_vector(31 downto 0);
            variable cdw11_val : std_logic_vector(31 downto 0);
        begin
            -- CDW10: QSIZE[31:16] | QID[15:0]
            cdw10_val := std_logic_vector(to_unsigned(qsize, 16)) &
                         std_logic_vector(to_unsigned(qid, 16));
            -- CDW11: IV[31:16] | rsvd[15:2] | IEN[1] | PC[0]
            cdw11_val := std_logic_vector(to_unsigned(iv, 16)) & IOCQ_PC_IEN;
            admin_submit_poll(ADMIN_CREATE_CQ, cid, NO_NSID,
                             std_logic_vector(to_unsigned(base, 64)),
                             cdw10_val, cdw11_val, ZERO_DW,
                             "Create IO CQ " & integer'image(qid));
        end procedure;

        -- Create I/O SQ
        procedure admin_create_io_sq(
            cid    : std_logic_vector(15 downto 0);
            qid    : natural;
            base   : natural;
            qsize  : natural;
            cqid   : natural
        ) is
            variable cdw10_val : std_logic_vector(31 downto 0);
            variable cdw11_val : std_logic_vector(31 downto 0);
        begin
            -- CDW10: QSIZE[31:16] | QID[15:0]
            cdw10_val := std_logic_vector(to_unsigned(qsize, 16)) &
                         std_logic_vector(to_unsigned(qid, 16));
            -- CDW11: CQID[31:16] | rsvd[15:1] | PC[0]
            cdw11_val := std_logic_vector(to_unsigned(cqid, 16)) & IOSQ_PC;
            admin_submit_poll(ADMIN_CREATE_SQ, cid, NO_NSID,
                             std_logic_vector(to_unsigned(base, 64)),
                             cdw10_val, cdw11_val, ZERO_DW,
                             "Create IO SQ " & integer'image(qid));
        end procedure;

        -- I/O Write command
        procedure submit_io_write(
            cid  : std_logic_vector(15 downto 0);
            lba  : natural;
            nlb  : natural;
            prp1 : natural
        ) is
        begin
            build_sqe(IOSQ1_BASE, io_sq_tail, IO_WRITE, cid, NSID_1,
                     std_logic_vector(to_unsigned(prp1, 64)),
                     std_logic_vector(to_unsigned(lba, 32)),
                     ZERO_DW,
                     std_logic_vector(to_unsigned(nlb, 32)));
            io_sq_tail := io_sq_tail + 1;
            ring_sq_doorbell(1, io_sq_tail);
            poll_cqe(IOCQ1_BASE, io_cq_head, '1', 20000, dw0, dw1, dw2, dw3);
            check_cqe_ok(dw3, cid, "IO Write CID=0x" & to_hstring(cid));
            io_cq_head := io_cq_head + 1;
            ring_cq_doorbell(1, io_cq_head);
            wait for CLK_PERIOD * 5;
        end procedure;

        -- I/O Read command
        procedure submit_io_read(
            cid  : std_logic_vector(15 downto 0);
            lba  : natural;
            nlb  : natural;
            prp1 : natural
        ) is
        begin
            build_sqe(IOSQ1_BASE, io_sq_tail, IO_READ, cid, NSID_1,
                     std_logic_vector(to_unsigned(prp1, 64)),
                     std_logic_vector(to_unsigned(lba, 32)),
                     ZERO_DW,
                     std_logic_vector(to_unsigned(nlb, 32)));
            io_sq_tail := io_sq_tail + 1;
            ring_sq_doorbell(1, io_sq_tail);
            poll_cqe(IOCQ1_BASE, io_cq_head, '1', 20000, dw0, dw1, dw2, dw3);
            check_cqe_ok(dw3, cid, "IO Read CID=0x" & to_hstring(cid));
            io_cq_head := io_cq_head + 1;
            ring_cq_doorbell(1, io_cq_head);
            wait for CLK_PERIOD * 5;
        end procedure;

        variable ident_vid  : std_logic_vector(31 downto 0);
        variable ident_nn   : std_logic_vector(31 downto 0);
        variable byte_a, byte_b : std_logic_vector(7 downto 0);

    begin
        report "=== NVMe E2E Driver Test ===" severity note;

        -- Reset
        rst <= '1';
        wait for CLK_PERIOD * 10;
        rst <= '0';
        wait for CLK_PERIOD * 10;

        -------------------------------------------------------------------
        -- Test 1: Hardware Discovery + Init
        -------------------------------------------------------------------
        report "Test 1: Hardware Discovery + Init" severity note;

        -- Read CAP to verify MQES
        reg_read(NVME_REG_CAP_LO);
        check(reg_rdata(15 downto 0) = NVME_CAP_LO(15 downto 0),
              "CAP.MQES mismatch");

        -- Read Version
        reg_read(NVME_REG_VS);
        check(reg_rdata = NVME_VERSION,
              "VS mismatch: got 0x" & to_hstring(reg_rdata));

        -- Full controller init
        nvme_init;
        report "  Controller READY" severity note;

        -------------------------------------------------------------------
        -- Test 2: Admin — Identify Controller
        -------------------------------------------------------------------
        report "Test 2: Identify Controller" severity note;

        admin_identify_ctrl(x"0001",
            std_logic_vector(to_unsigned(IDENT_BUF, 64)));

        -- Check VID (bytes 0-1) and NN
        ident_vid := host_read_dword(IDENT_BUF);
        report "  Identify VID=0x" & to_hstring(ident_vid(15 downto 0)) severity note;

        ident_nn := host_read_dword(IDENT_BUF + IDENT_OFF_NN);
        check(ident_nn = IDENT_CTRL_NN,
              "Identify NN mismatch: got 0x" & to_hstring(ident_nn));
        report "  Identify Controller: PASSED" severity note;

        -------------------------------------------------------------------
        -- Test 3: Admin — Set Features (Number of Queues)
        -------------------------------------------------------------------
        report "Test 3: Set Features Num Queues" severity note;

        admin_set_features_num_queues(x"0002", 1, 1);
        -- DW0 in CQE returns allocated counts
        report "  Set Features DW0=0x" & to_hstring(dw0) severity note;
        report "  Set Features Num Queues: PASSED" severity note;

        -------------------------------------------------------------------
        -- Test 4: Admin — Create I/O Queues
        -------------------------------------------------------------------
        report "Test 4: Create I/O Queues" severity note;

        admin_create_io_cq(x"0003", 1, IOCQ1_BASE, 31, 1);
        admin_create_io_sq(x"0004", 1, IOSQ1_BASE, 31, 1);
        report "  Create I/O Queues: PASSED" severity note;

        -------------------------------------------------------------------
        -- Test 5: I/O Write (single sector)
        -------------------------------------------------------------------
        report "Test 5: I/O Write single sector" severity note;

        -- Fill Data buf A with pattern: byte = (addr + seed) mod 256
        for i in 0 to SECTOR_SIZE - 1 loop
            host_mem.wr(DATA_A_BASE + i,
                std_logic_vector(to_unsigned((i + 165) mod 256, 8)));
        end loop;

        submit_io_write(x"0100", 0, 0, DATA_A_BASE);
        report "  I/O Write single sector: PASSED" severity note;

        -------------------------------------------------------------------
        -- Test 6: I/O Read + Verify (single sector)
        -------------------------------------------------------------------
        report "Test 6: I/O Read + Verify single sector" severity note;

        -- Clear Data buf B
        for i in 0 to SECTOR_SIZE - 1 loop
            host_mem.wr(DATA_B_BASE + i, x"00");
        end loop;

        submit_io_read(x"0101", 0, 0, DATA_B_BASE);

        -- Byte-exact compare
        for i in 0 to SECTOR_SIZE - 1 loop
            byte_a := host_mem.rd(DATA_A_BASE + i);
            byte_b := host_mem.rd(DATA_B_BASE + i);
            if byte_a /= byte_b then
                report "  byte " & integer'image(i) &
                       " exp=0x" & to_hstring(byte_a) &
                       " got=0x" & to_hstring(byte_b) severity note;
            end if;
            check(byte_a = byte_b,
                  "Read verify: byte " & integer'image(i) & " mismatch");
        end loop;
        report "  I/O Read + Verify: PASSED" severity note;

        -------------------------------------------------------------------
        -- Test 7: Multi-sector Write + Read round-trip (4 sectors)
        -------------------------------------------------------------------
        report "Test 7: Multi-sector round-trip (4 sectors)" severity note;

        -- Fill Data buf A with different pattern (4 sectors)
        for i in 0 to 4 * SECTOR_SIZE - 1 loop
            host_mem.wr(DATA_A_BASE + i,
                std_logic_vector(to_unsigned((i + 55) mod 256, 8)));
        end loop;

        submit_io_write(x"0102", 8, 3, DATA_A_BASE);

        -- Clear Data buf B
        for i in 0 to 4 * SECTOR_SIZE - 1 loop
            host_mem.wr(DATA_B_BASE + i, x"00");
        end loop;

        submit_io_read(x"0103", 8, 3, DATA_B_BASE);

        -- Byte-exact compare (4 sectors)
        for i in 0 to 4 * SECTOR_SIZE - 1 loop
            byte_a := host_mem.rd(DATA_A_BASE + i);
            byte_b := host_mem.rd(DATA_B_BASE + i);
            check(byte_a = byte_b,
                  "Multi-sector verify: byte " & integer'image(i) & " mismatch");
        end loop;
        report "  Multi-sector round-trip: PASSED" severity note;

        -------------------------------------------------------------------
        -- Final
        -------------------------------------------------------------------
        report "=== ALL NVMe E2E DRIVER TESTS PASSED ===" severity note;
        wait for CLK_PERIOD * 10;
        std.env.stop(0);
    end process;

end architecture sim;
