-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_nvme_flash_e2e.vhd
-- Standard: VHDL-2008
-- NVMe-to-Flash end-to-end integration test
-- Exercises the complete path: NVMe SQE -> nvme_top -> nvme_cmd_exec ->
--   nvme_media_adapter -> flash_ctrl (PHY_RAM backend) -> completion
-- Tests I/O queue creation, I/O commands (flush, write zeroes, read, write),
-- data integrity (write+read round-trip), and error handling through I/O queues.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.nvme_pkg.all;
use work.nvme_regs_pkg.all;

entity tb_nvme_flash_e2e is
end entity;

architecture sim of tb_nvme_flash_e2e is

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
    -- Simulated Host Memory (16KB, 128-bit words)
    -- Layout:
    --   0x0000: Admin SQ  (32 entries * 64B = 2KB, indices 0-127)
    --   0x0800: I/O SQ 1  (32 entries * 64B = 2KB, indices 128-255)
    --   0x1000: Admin CQ  (32 entries * 16B = 512B, indices 256-287)
    --   0x1200: I/O CQ 1  (32 entries * 16B = 512B, indices 288-319)
    --   0x1800: Data area A (1 sector = 512B = 32 words, indices 384-415)
    --   0x1C00: Data area B (1 sector = 512B = 32 words, indices 448-479)
    --   0x2000: Data area C (1 sector = 512B = 32 words, indices 512-543)
    ---------------------------------------------------------------------------
    constant HOST_MEM_DEPTH : natural := 1024;
    type host_mem_t is array (0 to HOST_MEM_DEPTH-1) of std_logic_vector(127 downto 0);
    signal host_mem : host_mem_t := (others => (others => '0'));

    -- Host write interface (stim -> p_axi_mem)
    signal hmem_wr_en   : std_logic := '0';
    signal hmem_wr_idx  : natural range 0 to HOST_MEM_DEPTH-1 := 0;
    signal hmem_wr_data : std_logic_vector(127 downto 0) := (others => '0');

    -- Queue base addresses
    constant ASQ_BASE   : unsigned(63 downto 0) := x"0000000000000000";
    constant IOSQ1_BASE : unsigned(63 downto 0) := x"0000000000000800";
    constant ACQ_BASE   : unsigned(63 downto 0) := x"0000000000001000";
    constant IOCQ1_BASE : unsigned(63 downto 0) := x"0000000000001200";

    -- Data area base addresses
    constant DATA_A_BASE : unsigned(63 downto 0) := x"0000000000001800";
    constant DATA_B_BASE : unsigned(63 downto 0) := x"0000000000001C00";
    constant DATA_C_BASE : unsigned(63 downto 0) := x"0000000000002000";

    -- Convert 64-bit address to memory index (16-byte granularity)
    function addr_to_idx(addr : unsigned(63 downto 0)) return natural is
    begin
        return to_integer(addr(13 downto 4));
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
    -- DUT: nvme_top with flash_ctrl (PHY_RAM backend)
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
                    if m_axi_arvalid = '1' then
                        m_axi_arready <= '1';
                        rd_addr := unsigned(m_axi_araddr);
                        rd_len := unsigned(m_axi_arlen);
                        rd_cnt := (others => '0');
                        rd_active := true;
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
                    if m_axi_rready = '1' then
                        if rd_cnt = rd_len then
                            m_axi_rvalid <= '0';
                            m_axi_rlast <= '0';
                            rd_active := false;
                        else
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
            wait until rising_edge(clk);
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

        -- Write an SQE into host memory (with cdw12 support for I/O commands)
        -- SQE is 64 bytes = 4 x 128-bit words
        procedure write_sqe(sq_base   : unsigned(63 downto 0);
                           entry_idx  : natural;
                           opc        : std_logic_vector(7 downto 0);
                           cid        : std_logic_vector(15 downto 0);
                           nsid       : std_logic_vector(31 downto 0);
                           prp1       : std_logic_vector(63 downto 0);
                           cdw10      : std_logic_vector(31 downto 0);
                           cdw11      : std_logic_vector(31 downto 0);
                           cdw12      : std_logic_vector(31 downto 0) := x"00000000") is
            variable base_idx : natural;
        begin
            base_idx := addr_to_idx(sq_base + entry_idx * 64);
            -- Word 0: DW0(opc,cid) | DW1(nsid) | DW2-3(rsvd)
            hmem_wr_idx <= base_idx;
            hmem_wr_data <= x"0000000000000000" & nsid & cid & x"00" & opc;
            hmem_wr_en <= '1';
            wait until rising_edge(clk);
            hmem_wr_en <= '0';
            -- Word 1: DW4-5(mptr=0) | DW6-7(prp1)
            hmem_wr_idx <= base_idx + 1;
            hmem_wr_data <= prp1 & x"0000000000000000";
            hmem_wr_en <= '1';
            wait until rising_edge(clk);
            hmem_wr_en <= '0';
            -- Word 2: DW8-9(prp2=0) | DW10(cdw10) | DW11(cdw11)
            hmem_wr_idx <= base_idx + 2;
            hmem_wr_data <= cdw11 & cdw10 & x"0000000000000000";
            hmem_wr_en <= '1';
            wait until rising_edge(clk);
            hmem_wr_en <= '0';
            -- Word 3: DW12(cdw12) | DW13-DW15 (zeros)
            hmem_wr_idx <= base_idx + 3;
            hmem_wr_data <= x"000000000000000000000000" & cdw12;
            hmem_wr_en <= '1';
            wait until rising_edge(clk);
            hmem_wr_en <= '0';
        end procedure;

        -- Ring SQ doorbell (write tail pointer)
        procedure ring_sq_doorbell(qid : natural; tail : natural) is
            variable db_offset : natural;
        begin
            db_offset := NVME_DOORBELL_BASE + qid * NVME_DOORBELL_STRIDE;
            mmio_write(db_offset, std_logic_vector(to_unsigned(tail, 32)));
        end procedure;

        -- Ring CQ head doorbell
        procedure ring_cq_doorbell(qid : natural; head : natural) is
            variable db_offset : natural;
        begin
            db_offset := NVME_DOORBELL_BASE + qid * NVME_DOORBELL_STRIDE + 4;
            mmio_write(db_offset, std_logic_vector(to_unsigned(head, 32)));
        end procedure;

        -- Wait for a CQE to appear (phase bit toggle)
        procedure wait_cqe(cq_base        : unsigned(63 downto 0);
                          entry_idx       : natural;
                          expected_phase  : std_logic;
                          timeout_cycles  : natural;
                          cqe_out         : out std_logic_vector(127 downto 0)) is
            variable cqe : std_logic_vector(127 downto 0);
            variable idx : natural;
        begin
            idx := addr_to_idx(cq_base + entry_idx * 16);
            for i in 0 to timeout_cycles loop
                wait until rising_edge(clk);
                cqe := host_mem(idx);
                if cqe(112) = expected_phase then
                    cqe_out := cqe;
                    return;
                end if;
            end loop;
            cqe_out := host_mem(idx);
            check(false, "Timeout waiting for CQE at index " & integer'image(entry_idx));
        end procedure;

        -- Check CQE status = SUCCESS and CID matches
        procedure check_cqe_ok(cqe       : std_logic_vector(127 downto 0);
                               exp_cid   : std_logic_vector(15 downto 0);
                               test_name : string) is
            variable cqe_status : std_logic_vector(14 downto 0);
            variable cqe_cid    : std_logic_vector(15 downto 0);
        begin
            cqe_status := cqe(127 downto 113);
            cqe_cid := cqe(111 downto 96);
            check(cqe_cid = exp_cid, test_name & ": CID mismatch");
            check(cqe_status(14 downto 12) = "000" and cqe_status(11 downto 4) = x"00",
                  test_name & ": expected SUCCESS status");
        end procedure;

        -- Enable PCIe bus mastering
        procedure setup_pcie is
        begin
            cfg_addr <= x"04";
            cfg_wdata <= x"00000006";
            cfg_wen <= '1';
            wait until rising_edge(clk);
            cfg_wen <= '0';
            wait until rising_edge(clk);
        end procedure;

        -- Fill a host memory data area with a known pattern
        procedure fill_data_pattern(base_addr : unsigned(63 downto 0);
                                   num_words : natural;
                                   seed      : unsigned(31 downto 0)) is
            variable idx : natural;
            variable pat : std_logic_vector(127 downto 0);
        begin
            for w in 0 to num_words - 1 loop
                idx := addr_to_idx(base_addr + w * 16);
                pat := std_logic_vector(seed + w) &
                       std_logic_vector(seed + w + 1000) &
                       std_logic_vector(seed + w + 2000) &
                       std_logic_vector(seed + w + 3000);
                hmem_wr_idx <= idx;
                hmem_wr_data <= pat;
                hmem_wr_en <= '1';
                wait until rising_edge(clk);
                hmem_wr_en <= '0';
            end loop;
        end procedure;

        -- Tracking variables
        variable admin_sq_tail : natural := 0;
        variable admin_cq_idx  : natural := 0;
        variable io_sq_tail    : natural := 0;
        variable io_cq_idx     : natural := 0;
        variable cqe_data      : std_logic_vector(127 downto 0);
        variable cqe_status    : std_logic_vector(14 downto 0);
        variable data_a_idx    : natural;
        variable data_b_idx    : natural;
        variable data_c_idx    : natural;
        variable hmem_word     : std_logic_vector(127 downto 0);
        variable exp_word      : std_logic_vector(127 downto 0);

    begin
        report "=== NVMe-to-Flash End-to-End Integration Test ===" severity note;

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

        -- AQA: ASQS=31, ACQS=31 (32 entries each)
        mmio_write(NVME_REG_AQA, x"001F001F");
        -- ASQ base
        mmio_write(NVME_REG_ASQ_LO, std_logic_vector(ASQ_BASE(31 downto 0)));
        mmio_write(NVME_REG_ASQ_HI, std_logic_vector(ASQ_BASE(63 downto 32)));
        -- ACQ base
        mmio_write(NVME_REG_ACQ_LO, std_logic_vector(ACQ_BASE(31 downto 0)));
        mmio_write(NVME_REG_ACQ_HI, std_logic_vector(ACQ_BASE(63 downto 32)));
        -- CC: EN=1, MPS=0 (4KB), IOSQES=6 (64B), IOCQES=4 (16B)
        mmio_write(NVME_REG_CC, x"00460001");
        -- Wait for ready
        wait_ready(500);
        report "  Controller is READY" severity note;

        -----------------------------------------------------------------------
        -- Test 2: Create I/O Completion Queue 1
        -- Admin command: ADMIN_CREATE_CQ (0x05)
        -- CDW10: QID=1 [15:0], QSIZE=31 [31:16]
        -- CDW11: PC=1 [0], IEN=1 [1], IV=1 [31:16]
        -- PRP1: IOCQ1 base address
        -----------------------------------------------------------------------
        report "Test 2: Create I/O CQ 1" severity note;

        write_sqe(
            sq_base   => ASQ_BASE,
            entry_idx => admin_sq_tail,
            opc       => ADMIN_CREATE_CQ,
            cid       => x"0010",
            nsid      => x"00000000",
            prp1      => std_logic_vector(IOCQ1_BASE),
            cdw10     => x"001F0001",   -- QSIZE=31, QID=1
            cdw11     => x"00010003"    -- IV=1, IEN=1, PC=1
        );
        admin_sq_tail := admin_sq_tail + 1;
        ring_sq_doorbell(0, admin_sq_tail);
        wait_cqe(ACQ_BASE, admin_cq_idx, '1', 5000, cqe_data);
        check_cqe_ok(cqe_data, x"0010", "Create I/O CQ 1");
        admin_cq_idx := admin_cq_idx + 1;
        ring_cq_doorbell(0, admin_cq_idx);
        wait for CLK_PERIOD * 10;
        report "  Create I/O CQ 1: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 3: Create I/O Submission Queue 1
        -- Admin command: ADMIN_CREATE_SQ (0x01)
        -- CDW10: QID=1 [15:0], QSIZE=31 [31:16]
        -- CDW11: PC=1 [0], CQID=1 [31:16]
        -- PRP1: IOSQ1 base address
        -----------------------------------------------------------------------
        report "Test 3: Create I/O SQ 1" severity note;

        write_sqe(
            sq_base   => ASQ_BASE,
            entry_idx => admin_sq_tail,
            opc       => ADMIN_CREATE_SQ,
            cid       => x"0011",
            nsid      => x"00000000",
            prp1      => std_logic_vector(IOSQ1_BASE),
            cdw10     => x"001F0001",   -- QSIZE=31, QID=1
            cdw11     => x"00010001"    -- CQID=1, PC=1
        );
        admin_sq_tail := admin_sq_tail + 1;
        ring_sq_doorbell(0, admin_sq_tail);
        wait_cqe(ACQ_BASE, admin_cq_idx, '1', 5000, cqe_data);
        check_cqe_ok(cqe_data, x"0011", "Create I/O SQ 1");
        admin_cq_idx := admin_cq_idx + 1;
        ring_cq_doorbell(0, admin_cq_idx);
        wait for CLK_PERIOD * 10;
        report "  Create I/O SQ 1: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 4: I/O Flush (via I/O SQ 1)
        -- Flush is handled directly in nvme_cmd_exec (no media interaction)
        -- Validates I/O queue fetch -> dispatch -> completion path
        -----------------------------------------------------------------------
        report "Test 4: I/O Flush via SQ 1" severity note;

        write_sqe(
            sq_base   => IOSQ1_BASE,
            entry_idx => io_sq_tail,
            opc       => IO_FLUSH,
            cid       => x"0100",
            nsid      => x"00000001",
            prp1      => (others => '0'),
            cdw10     => (others => '0'),
            cdw11     => (others => '0')
        );
        io_sq_tail := io_sq_tail + 1;
        ring_sq_doorbell(1, io_sq_tail);
        wait_cqe(IOCQ1_BASE, io_cq_idx, '1', 5000, cqe_data);
        check_cqe_ok(cqe_data, x"0100", "I/O Flush");
        io_cq_idx := io_cq_idx + 1;
        ring_cq_doorbell(1, io_cq_idx);
        wait for CLK_PERIOD * 10;
        report "  I/O Flush: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 5: I/O Write Zeroes (via I/O SQ 1)
        -- Exercises: nvme_cmd_exec -> nvme_media_adapter -> flash_ctrl
        -- Maps to BLK_OP_ERASE on flash_ctrl (no data transfer)
        -- LBA=0, NLB=7 (8 sectors)
        -----------------------------------------------------------------------
        report "Test 5: I/O Write Zeroes via SQ 1 (NVMe -> flash erase)" severity note;

        write_sqe(
            sq_base   => IOSQ1_BASE,
            entry_idx => io_sq_tail,
            opc       => IO_WRITE_ZEROES,
            cid       => x"0101",
            nsid      => x"00000001",
            prp1      => (others => '0'),   -- No data transfer
            cdw10     => x"00000000",       -- Starting LBA [31:0] = 0
            cdw11     => x"00000000",       -- Starting LBA [63:32] = 0
            cdw12     => x"00000007"        -- NLB = 7 (8 sectors, 0-based)
        );
        io_sq_tail := io_sq_tail + 1;
        ring_sq_doorbell(1, io_sq_tail);
        wait_cqe(IOCQ1_BASE, io_cq_idx, '1', 10000, cqe_data);
        check_cqe_ok(cqe_data, x"0101", "I/O Write Zeroes");
        io_cq_idx := io_cq_idx + 1;
        ring_cq_doorbell(1, io_cq_idx);
        wait for CLK_PERIOD * 10;
        report "  I/O Write Zeroes: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 6: I/O Write with data (via I/O SQ 1)
        -- Pre-fill host memory at DATA_A with a known pattern,
        -- issue IO_WRITE with PRP1=DATA_A. DMA reads pattern from host memory
        -- and writes it to flash_ctrl's RAM backend.
        -- LBA=0, NLB=0 (1 sector = 512B = 32 x 128-bit words)
        -----------------------------------------------------------------------
        report "Test 6: I/O Write with data via SQ 1" severity note;

        -- Fill data area A with known pattern (32 words = 1 sector)
        fill_data_pattern(DATA_A_BASE, 32, to_unsigned(16#0AFE0000#, 32));

        write_sqe(
            sq_base   => IOSQ1_BASE,
            entry_idx => io_sq_tail,
            opc       => IO_WRITE,
            cid       => x"0102",
            nsid      => x"00000001",
            prp1      => std_logic_vector(DATA_A_BASE),
            cdw10     => x"00000000",       -- Starting LBA [31:0] = 0
            cdw11     => x"00000000",       -- Starting LBA [63:32] = 0
            cdw12     => x"00000000"        -- NLB = 0 (1 sector, 0-based)
        );
        io_sq_tail := io_sq_tail + 1;
        ring_sq_doorbell(1, io_sq_tail);
        wait_cqe(IOCQ1_BASE, io_cq_idx, '1', 20000, cqe_data);
        check_cqe_ok(cqe_data, x"0102", "I/O Write");
        io_cq_idx := io_cq_idx + 1;
        ring_cq_doorbell(1, io_cq_idx);
        wait for CLK_PERIOD * 10;
        report "  I/O Write with data: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 7: I/O Read with verification (via I/O SQ 1)
        -- Issue IO_READ with PRP1=DATA_B. After completion, verify that host
        -- memory at DATA_B contains the data written in Test 6.
        -- LBA=0, NLB=0 (1 sector)
        -----------------------------------------------------------------------
        report "Test 7: I/O Read with verification via SQ 1" severity note;

        -- Clear data area B first
        for w in 0 to 31 loop
            data_b_idx := addr_to_idx(DATA_B_BASE + w * 16);
            hmem_wr_idx <= data_b_idx;
            hmem_wr_data <= (others => '0');
            hmem_wr_en <= '1';
            wait until rising_edge(clk);
            hmem_wr_en <= '0';
        end loop;

        write_sqe(
            sq_base   => IOSQ1_BASE,
            entry_idx => io_sq_tail,
            opc       => IO_READ,
            cid       => x"0103",
            nsid      => x"00000001",
            prp1      => std_logic_vector(DATA_B_BASE),
            cdw10     => x"00000000",       -- Starting LBA [31:0] = 0
            cdw11     => x"00000000",       -- Starting LBA [63:32] = 0
            cdw12     => x"00000000"        -- NLB = 0 (1 sector, 0-based)
        );
        io_sq_tail := io_sq_tail + 1;
        ring_sq_doorbell(1, io_sq_tail);
        wait_cqe(IOCQ1_BASE, io_cq_idx, '1', 20000, cqe_data);
        check_cqe_ok(cqe_data, x"0103", "I/O Read");
        io_cq_idx := io_cq_idx + 1;
        ring_cq_doorbell(1, io_cq_idx);
        wait for CLK_PERIOD * 10;

        -- Verify data at DATA_B matches what was written from DATA_A
        for w in 0 to 31 loop
            data_a_idx := addr_to_idx(DATA_A_BASE + w * 16);
            data_b_idx := addr_to_idx(DATA_B_BASE + w * 16);
            exp_word := host_mem(data_a_idx);
            hmem_word := host_mem(data_b_idx);
            if hmem_word /= exp_word then
                report "  word " & integer'image(w) &
                       " got=" & to_hstring(hmem_word(31 downto 0)) &
                       " exp=" & to_hstring(exp_word(31 downto 0))
                    severity note;
            end if;
            check(hmem_word = exp_word,
                  "I/O Read verify: word " & integer'image(w) & " mismatch");
        end loop;
        report "  I/O Read with verification: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 8: Write + Read round-trip
        -- Write known data at LBA=8, then read it back to a different host
        -- address and verify byte-exact match.
        -----------------------------------------------------------------------
        report "Test 8: Write + Read round-trip" severity note;

        -- Fill data area A with a different pattern
        fill_data_pattern(DATA_A_BASE, 32, to_unsigned(16#0EAD0000#, 32));

        -- Write to LBA=8
        write_sqe(
            sq_base   => IOSQ1_BASE,
            entry_idx => io_sq_tail,
            opc       => IO_WRITE,
            cid       => x"0104",
            nsid      => x"00000001",
            prp1      => std_logic_vector(DATA_A_BASE),
            cdw10     => x"00000008",       -- Starting LBA [31:0] = 8
            cdw11     => x"00000000",
            cdw12     => x"00000000"        -- NLB = 0 (1 sector)
        );
        io_sq_tail := io_sq_tail + 1;
        ring_sq_doorbell(1, io_sq_tail);
        wait_cqe(IOCQ1_BASE, io_cq_idx, '1', 20000, cqe_data);
        check_cqe_ok(cqe_data, x"0104", "Round-trip Write");
        io_cq_idx := io_cq_idx + 1;
        ring_cq_doorbell(1, io_cq_idx);
        wait for CLK_PERIOD * 10;

        -- Clear data area C
        for w in 0 to 31 loop
            data_c_idx := addr_to_idx(DATA_C_BASE + w * 16);
            hmem_wr_idx <= data_c_idx;
            hmem_wr_data <= (others => '0');
            hmem_wr_en <= '1';
            wait until rising_edge(clk);
            hmem_wr_en <= '0';
        end loop;

        -- Read from LBA=8 to DATA_C
        write_sqe(
            sq_base   => IOSQ1_BASE,
            entry_idx => io_sq_tail,
            opc       => IO_READ,
            cid       => x"0105",
            nsid      => x"00000001",
            prp1      => std_logic_vector(DATA_C_BASE),
            cdw10     => x"00000008",       -- Starting LBA [31:0] = 8
            cdw11     => x"00000000",
            cdw12     => x"00000000"        -- NLB = 0 (1 sector)
        );
        io_sq_tail := io_sq_tail + 1;
        ring_sq_doorbell(1, io_sq_tail);
        wait_cqe(IOCQ1_BASE, io_cq_idx, '1', 20000, cqe_data);
        check_cqe_ok(cqe_data, x"0105", "Round-trip Read");
        io_cq_idx := io_cq_idx + 1;
        ring_cq_doorbell(1, io_cq_idx);
        wait for CLK_PERIOD * 10;

        -- Verify DATA_C matches DATA_A
        for w in 0 to 31 loop
            data_a_idx := addr_to_idx(DATA_A_BASE + w * 16);
            data_c_idx := addr_to_idx(DATA_C_BASE + w * 16);
            exp_word := host_mem(data_a_idx);
            hmem_word := host_mem(data_c_idx);
            check(hmem_word = exp_word,
                  "Round-trip verify: word " & integer'image(w) & " mismatch");
        end loop;
        report "  Write + Read round-trip: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 9: I/O invalid opcode (via I/O SQ 1)
        -- Should return SC_INVALID_OPCODE through cmd_exec
        -----------------------------------------------------------------------
        report "Test 9: I/O invalid opcode via SQ 1" severity note;

        write_sqe(
            sq_base   => IOSQ1_BASE,
            entry_idx => io_sq_tail,
            opc       => x"FF",
            cid       => x"0106",
            nsid      => x"00000001",
            prp1      => (others => '0'),
            cdw10     => (others => '0'),
            cdw11     => (others => '0')
        );
        io_sq_tail := io_sq_tail + 1;
        ring_sq_doorbell(1, io_sq_tail);
        wait_cqe(IOCQ1_BASE, io_cq_idx, '1', 5000, cqe_data);

        -- Check CID matches and status = SC_INVALID_OPCODE
        check(cqe_data(111 downto 96) = x"0106",
              "I/O invalid opcode: CID mismatch");
        cqe_status := cqe_data(127 downto 113);
        check(cqe_status(11 downto 4) = SC_INVALID_OPCODE,
              "I/O invalid opcode: expected SC_INVALID_OPCODE");
        io_cq_idx := io_cq_idx + 1;
        ring_cq_doorbell(1, io_cq_idx);
        wait for CLK_PERIOD * 10;
        report "  I/O invalid opcode: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Final
        -----------------------------------------------------------------------
        report "=== ALL NVME-TO-FLASH E2E TESTS PASSED ===" severity note;
        wait for CLK_PERIOD * 10;
        std.env.stop(0);
    end process;

end architecture sim;
