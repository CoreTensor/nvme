-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_nvme_flash_overwrite.vhd
-- Standard: VHDL-2008
-- Full-stack NVMe -> FTL -> flash_ctrl overwrite correctness test
-- Verifies that the FTL correctly handles out-of-place writes:
--   write DATA_A to LBA 0, read back -> DATA_A
--   write DATA_B to LBA 0, read back -> DATA_B (overwrite!)
--   write DATA_C to LBA 0, read back -> DATA_C (triple overwrite!)
--   verify adjacent LBA 1 is unaffected

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.nvme_pkg.all;
use work.nvme_regs_pkg.all;

entity tb_nvme_flash_overwrite is
end entity;

architecture sim of tb_nvme_flash_overwrite is

    constant CLK_PERIOD : time := 10 ns;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    -- PCIe config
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
    ---------------------------------------------------------------------------
    constant HOST_MEM_DEPTH : natural := 1024;
    type host_mem_t is array (0 to HOST_MEM_DEPTH-1) of std_logic_vector(127 downto 0);
    signal host_mem : host_mem_t := (others => (others => '0'));

    signal hmem_wr_en   : std_logic := '0';
    signal hmem_wr_idx  : natural range 0 to HOST_MEM_DEPTH-1 := 0;
    signal hmem_wr_data : std_logic_vector(127 downto 0) := (others => '0');

    -- Queue base addresses
    constant ASQ_BASE   : unsigned(63 downto 0) := x"0000000000000000";
    constant IOSQ1_BASE : unsigned(63 downto 0) := x"0000000000000800";
    constant ACQ_BASE   : unsigned(63 downto 0) := x"0000000000001000";
    constant IOCQ1_BASE : unsigned(63 downto 0) := x"0000000000001200";

    -- Data areas (each 512B = 32 words)
    constant DATA_A_BASE : unsigned(63 downto 0) := x"0000000000001800";
    constant DATA_B_BASE : unsigned(63 downto 0) := x"0000000000001C00";
    constant DATA_C_BASE : unsigned(63 downto 0) := x"0000000000002000";
    constant DATA_D_BASE : unsigned(63 downto 0) := x"0000000000002400";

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

    -- DUT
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
            intx_irq => open
        );

    ---------------------------------------------------------------------------
    -- AXI Memory Responder (same as tb_nvme_flash_e2e)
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
                m_axi_arready <= '0'; m_axi_rvalid <= '0';
                m_axi_rdata <= (others => '0'); m_axi_rlast <= '0';
                m_axi_awready <= '0'; m_axi_wready <= '0';
                m_axi_bvalid <= '0';
                rd_active := false; wr_active := false; wr_resp := false;
            else
                m_axi_arready <= '0'; m_axi_awready <= '0';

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
                            m_axi_rvalid <= '0'; m_axi_rlast <= '0';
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
                    m_axi_bvalid <= '1'; m_axi_bresp <= "00";
                    if m_axi_bready = '1' and m_axi_bvalid = '1' then
                        m_axi_bvalid <= '0'; wr_resp := false;
                    end if;
                end if;

                -- MSI-X write response
                if msi_axi_bvalid = '0' and msi_axi_wvalid = '1' and msi_axi_wready = '1' then
                    msi_axi_bvalid <= '1';
                elsif msi_axi_bvalid = '1' and msi_axi_bready = '1' then
                    msi_axi_bvalid <= '0';
                end if;

                -- Host memory write from stim
                if hmem_wr_en = '1' then
                    host_mem(hmem_wr_idx) <= hmem_wr_data;
                end if;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Main Test
    ---------------------------------------------------------------------------
    stim : process

        procedure mmio_write(addr : natural; data : std_logic_vector(31 downto 0)) is
        begin
            wait until rising_edge(clk);
            reg_addr <= std_logic_vector(to_unsigned(addr, 16));
            reg_wdata <= data; reg_wen <= '1';
            wait until rising_edge(clk);
            reg_wen <= '0';
        end procedure;

        procedure mmio_read(addr : natural) is
        begin
            wait until rising_edge(clk);
            reg_addr <= std_logic_vector(to_unsigned(addr, 16));
            reg_ren <= '1';
            wait until rising_edge(clk);
            reg_ren <= '0';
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
            hmem_wr_data <= x"000000000000000000000000" & cdw12;
            hmem_wr_en <= '1'; wait until rising_edge(clk); hmem_wr_en <= '0';
        end procedure;

        procedure ring_sq_doorbell(qid : natural; tail : natural) is
            variable db_offset : natural;
        begin
            db_offset := NVME_DOORBELL_BASE + qid * NVME_DOORBELL_STRIDE;
            mmio_write(db_offset, std_logic_vector(to_unsigned(tail, 32)));
        end procedure;

        procedure ring_cq_doorbell(qid : natural; head : natural) is
            variable db_offset : natural;
        begin
            db_offset := NVME_DOORBELL_BASE + qid * NVME_DOORBELL_STRIDE + 4;
            mmio_write(db_offset, std_logic_vector(to_unsigned(head, 32)));
        end procedure;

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
                    cqe_out := cqe; return;
                end if;
            end loop;
            cqe_out := host_mem(idx);
            check(false, "Timeout waiting for CQE at index " & integer'image(entry_idx));
        end procedure;

        procedure check_cqe_ok(cqe : std_logic_vector(127 downto 0);
                               exp_cid : std_logic_vector(15 downto 0);
                               test_name : string) is
        begin
            check(cqe(111 downto 96) = exp_cid, test_name & ": CID mismatch");
            check(cqe(127 downto 113) = "000" & x"000",
                  test_name & ": expected SUCCESS status");
        end procedure;

        procedure setup_pcie is
        begin
            cfg_addr <= x"04"; cfg_wdata <= x"00000006";
            cfg_wen <= '1'; wait until rising_edge(clk); cfg_wen <= '0';
            wait until rising_edge(clk);
        end procedure;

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
                hmem_wr_idx <= idx; hmem_wr_data <= pat;
                hmem_wr_en <= '1'; wait until rising_edge(clk); hmem_wr_en <= '0';
            end loop;
        end procedure;

        -- Clear a data area
        procedure clear_data(base_addr : unsigned(63 downto 0); num_words : natural) is
            variable idx : natural;
        begin
            for w in 0 to num_words - 1 loop
                idx := addr_to_idx(base_addr + w * 16);
                hmem_wr_idx <= idx; hmem_wr_data <= (others => '0');
                hmem_wr_en <= '1'; wait until rising_edge(clk); hmem_wr_en <= '0';
            end loop;
        end procedure;

        variable admin_sq_tail : natural := 0;
        variable admin_cq_idx  : natural := 0;
        variable io_sq_tail    : natural := 0;
        variable io_cq_idx     : natural := 0;
        variable cqe_data      : std_logic_vector(127 downto 0);
        variable idx_a, idx_b  : natural;
        variable hmem_word     : std_logic_vector(127 downto 0);
        variable exp_word      : std_logic_vector(127 downto 0);

    begin
        report "=== NVMe Flash Overwrite Test ===" severity note;

        rst <= '1'; wait for CLK_PERIOD * 10;
        rst <= '0'; wait for CLK_PERIOD * 10;
        setup_pcie; wait for CLK_PERIOD * 5;

        -- Configure controller
        mmio_write(NVME_REG_AQA, x"001F001F");
        mmio_write(NVME_REG_ASQ_LO, std_logic_vector(ASQ_BASE(31 downto 0)));
        mmio_write(NVME_REG_ASQ_HI, std_logic_vector(ASQ_BASE(63 downto 32)));
        mmio_write(NVME_REG_ACQ_LO, std_logic_vector(ACQ_BASE(31 downto 0)));
        mmio_write(NVME_REG_ACQ_HI, std_logic_vector(ACQ_BASE(63 downto 32)));
        mmio_write(NVME_REG_CC, x"00460001");
        wait_ready(500);

        -- Create I/O CQ 1
        write_sqe(ASQ_BASE, admin_sq_tail, ADMIN_CREATE_CQ, x"0010",
                  x"00000000", std_logic_vector(IOCQ1_BASE),
                  x"001F0001", x"00010003");
        admin_sq_tail := admin_sq_tail + 1;
        ring_sq_doorbell(0, admin_sq_tail);
        wait_cqe(ACQ_BASE, admin_cq_idx, '1', 5000, cqe_data);
        check_cqe_ok(cqe_data, x"0010", "Create CQ");
        admin_cq_idx := admin_cq_idx + 1;
        ring_cq_doorbell(0, admin_cq_idx);
        wait for CLK_PERIOD * 10;

        -- Create I/O SQ 1
        write_sqe(ASQ_BASE, admin_sq_tail, ADMIN_CREATE_SQ, x"0011",
                  x"00000000", std_logic_vector(IOSQ1_BASE),
                  x"001F0001", x"00010001");
        admin_sq_tail := admin_sq_tail + 1;
        ring_sq_doorbell(0, admin_sq_tail);
        wait_cqe(ACQ_BASE, admin_cq_idx, '1', 5000, cqe_data);
        check_cqe_ok(cqe_data, x"0011", "Create SQ");
        admin_cq_idx := admin_cq_idx + 1;
        ring_cq_doorbell(0, admin_cq_idx);
        wait for CLK_PERIOD * 10;

        -----------------------------------------------------------------------
        -- Test 1: Write DATA_A to LBA 0, read back, verify
        -----------------------------------------------------------------------
        report "Test 1: Write DATA_A to LBA 0" severity note;
        fill_data_pattern(DATA_A_BASE, 32, unsigned'(x"0AA00000"));

        write_sqe(IOSQ1_BASE, io_sq_tail, IO_WRITE, x"0200",
                  x"00000001", std_logic_vector(DATA_A_BASE),
                  x"00000000", x"00000000", x"00000000");
        io_sq_tail := io_sq_tail + 1;
        ring_sq_doorbell(1, io_sq_tail);
        wait_cqe(IOCQ1_BASE, io_cq_idx, '1', 20000, cqe_data);
        check_cqe_ok(cqe_data, x"0200", "Write DATA_A");
        io_cq_idx := io_cq_idx + 1;
        ring_cq_doorbell(1, io_cq_idx);
        wait for CLK_PERIOD * 10;

        -- Read back to DATA_B area
        clear_data(DATA_B_BASE, 32);
        write_sqe(IOSQ1_BASE, io_sq_tail, IO_READ, x"0201",
                  x"00000001", std_logic_vector(DATA_B_BASE),
                  x"00000000", x"00000000", x"00000000");
        io_sq_tail := io_sq_tail + 1;
        ring_sq_doorbell(1, io_sq_tail);
        wait_cqe(IOCQ1_BASE, io_cq_idx, '1', 20000, cqe_data);
        check_cqe_ok(cqe_data, x"0201", "Read DATA_A back");
        io_cq_idx := io_cq_idx + 1;
        ring_cq_doorbell(1, io_cq_idx);
        wait for CLK_PERIOD * 10;

        -- Verify
        for w in 0 to 31 loop
            idx_a := addr_to_idx(DATA_A_BASE + w * 16);
            idx_b := addr_to_idx(DATA_B_BASE + w * 16);
            check(host_mem(idx_b) = host_mem(idx_a),
                  "Test 1: word " & integer'image(w) & " mismatch");
        end loop;
        report "  Test 1: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 2: Overwrite LBA 0 with DATA_B pattern, read back
        -----------------------------------------------------------------------
        report "Test 2: Overwrite LBA 0 with new data" severity note;
        fill_data_pattern(DATA_A_BASE, 32, unsigned'(x"0BB00000"));

        write_sqe(IOSQ1_BASE, io_sq_tail, IO_WRITE, x"0202",
                  x"00000001", std_logic_vector(DATA_A_BASE),
                  x"00000000", x"00000000", x"00000000");
        io_sq_tail := io_sq_tail + 1;
        ring_sq_doorbell(1, io_sq_tail);
        wait_cqe(IOCQ1_BASE, io_cq_idx, '1', 20000, cqe_data);
        check_cqe_ok(cqe_data, x"0202", "Overwrite LBA 0");
        io_cq_idx := io_cq_idx + 1;
        ring_cq_doorbell(1, io_cq_idx);
        wait for CLK_PERIOD * 10;

        -- Read back
        clear_data(DATA_B_BASE, 32);
        write_sqe(IOSQ1_BASE, io_sq_tail, IO_READ, x"0203",
                  x"00000001", std_logic_vector(DATA_B_BASE),
                  x"00000000", x"00000000", x"00000000");
        io_sq_tail := io_sq_tail + 1;
        ring_sq_doorbell(1, io_sq_tail);
        wait_cqe(IOCQ1_BASE, io_cq_idx, '1', 20000, cqe_data);
        check_cqe_ok(cqe_data, x"0203", "Read overwritten LBA 0");
        io_cq_idx := io_cq_idx + 1;
        ring_cq_doorbell(1, io_cq_idx);
        wait for CLK_PERIOD * 10;

        -- Verify overwritten data
        for w in 0 to 31 loop
            idx_a := addr_to_idx(DATA_A_BASE + w * 16);
            idx_b := addr_to_idx(DATA_B_BASE + w * 16);
            check(host_mem(idx_b) = host_mem(idx_a),
                  "Test 2: word " & integer'image(w) & " mismatch after overwrite");
        end loop;
        report "  Test 2: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 3: Triple overwrite LBA 0
        -----------------------------------------------------------------------
        report "Test 3: Triple overwrite LBA 0" severity note;
        fill_data_pattern(DATA_A_BASE, 32, unsigned'(x"0CC00000"));

        write_sqe(IOSQ1_BASE, io_sq_tail, IO_WRITE, x"0204",
                  x"00000001", std_logic_vector(DATA_A_BASE),
                  x"00000000", x"00000000", x"00000000");
        io_sq_tail := io_sq_tail + 1;
        ring_sq_doorbell(1, io_sq_tail);
        wait_cqe(IOCQ1_BASE, io_cq_idx, '1', 20000, cqe_data);
        check_cqe_ok(cqe_data, x"0204", "Triple overwrite LBA 0");
        io_cq_idx := io_cq_idx + 1;
        ring_cq_doorbell(1, io_cq_idx);
        wait for CLK_PERIOD * 10;

        -- Read back
        clear_data(DATA_B_BASE, 32);
        write_sqe(IOSQ1_BASE, io_sq_tail, IO_READ, x"0205",
                  x"00000001", std_logic_vector(DATA_B_BASE),
                  x"00000000", x"00000000", x"00000000");
        io_sq_tail := io_sq_tail + 1;
        ring_sq_doorbell(1, io_sq_tail);
        wait_cqe(IOCQ1_BASE, io_cq_idx, '1', 20000, cqe_data);
        check_cqe_ok(cqe_data, x"0205", "Read triple-overwritten LBA 0");
        io_cq_idx := io_cq_idx + 1;
        ring_cq_doorbell(1, io_cq_idx);
        wait for CLK_PERIOD * 10;

        for w in 0 to 31 loop
            idx_a := addr_to_idx(DATA_A_BASE + w * 16);
            idx_b := addr_to_idx(DATA_B_BASE + w * 16);
            check(host_mem(idx_b) = host_mem(idx_a),
                  "Test 3: word " & integer'image(w) & " mismatch after triple overwrite");
        end loop;
        report "  Test 3: PASSED" severity note;

        -----------------------------------------------------------------------
        -- Test 4: Adjacent LBA unaffected
        -- Write DATA_D to LBA 8, then verify LBA 0 still has CCC pattern
        -----------------------------------------------------------------------
        report "Test 4: Adjacent LBA unaffected" severity note;
        fill_data_pattern(DATA_C_BASE, 32, unsigned'(x"0DD00000"));

        write_sqe(IOSQ1_BASE, io_sq_tail, IO_WRITE, x"0206",
                  x"00000001", std_logic_vector(DATA_C_BASE),
                  x"00000008", x"00000000", x"00000000");  -- LBA=8
        io_sq_tail := io_sq_tail + 1;
        ring_sq_doorbell(1, io_sq_tail);
        wait_cqe(IOCQ1_BASE, io_cq_idx, '1', 20000, cqe_data);
        check_cqe_ok(cqe_data, x"0206", "Write adjacent LBA 8");
        io_cq_idx := io_cq_idx + 1;
        ring_cq_doorbell(1, io_cq_idx);
        wait for CLK_PERIOD * 10;

        -- Re-read LBA 0 to verify it still has CCC pattern
        clear_data(DATA_D_BASE, 32);
        write_sqe(IOSQ1_BASE, io_sq_tail, IO_READ, x"0207",
                  x"00000001", std_logic_vector(DATA_D_BASE),
                  x"00000000", x"00000000", x"00000000");  -- LBA=0
        io_sq_tail := io_sq_tail + 1;
        ring_sq_doorbell(1, io_sq_tail);
        wait_cqe(IOCQ1_BASE, io_cq_idx, '1', 20000, cqe_data);
        check_cqe_ok(cqe_data, x"0207", "Re-read LBA 0");
        io_cq_idx := io_cq_idx + 1;
        ring_cq_doorbell(1, io_cq_idx);
        wait for CLK_PERIOD * 10;

        -- DATA_D should match DATA_A (which still has CCC pattern)
        for w in 0 to 31 loop
            idx_a := addr_to_idx(DATA_A_BASE + w * 16);
            idx_b := addr_to_idx(DATA_D_BASE + w * 16);
            check(host_mem(idx_b) = host_mem(idx_a),
                  "Test 4: LBA 0 corrupted at word " & integer'image(w));
        end loop;
        report "  Test 4: PASSED" severity note;

        -----------------------------------------------------------------------
        report "=== ALL OVERWRITE TESTS PASSED ===" severity note;
        wait for CLK_PERIOD * 10;
        std.env.stop(0);
    end process;

end architecture sim;
