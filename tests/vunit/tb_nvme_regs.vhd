-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- tb_nvme_regs.vhd
-- Standard: VHDL-2008
-- Testbench for NVMe MMIO registers and PCIe configuration

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.nvme_pkg.all;
use work.nvme_regs_pkg.all;
use work.pci_nvme_pkg.all;

entity tb_nvme_regs is
end entity tb_nvme_regs;

architecture sim of tb_nvme_regs is
    signal clk          : std_logic := '0';
    signal rst          : std_logic := '0';

    -- MMIO register interface
    signal reg_addr     : std_logic_vector(11 downto 0) := (others => '0');
    signal reg_wdata    : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_wen      : std_logic := '0';
    signal reg_be       : std_logic_vector(3 downto 0) := "1111";
    signal reg_rdata    : std_logic_vector(31 downto 0);
    signal reg_ren      : std_logic := '0';

    -- Controller config outputs
    signal cc_en        : std_logic;
    signal cc_shn       : std_logic_vector(1 downto 0);
    signal cc_mps       : std_logic_vector(3 downto 0);
    signal cc_iosqes    : std_logic_vector(3 downto 0);
    signal cc_iocqes    : std_logic_vector(3 downto 0);

    -- Status inputs
    signal csts_rdy     : std_logic := '0';
    signal csts_cfs     : std_logic := '0';
    signal csts_shst    : std_logic_vector(1 downto 0) := "00";

    -- Admin queue outputs
    signal aqa_asqs     : std_logic_vector(11 downto 0);
    signal aqa_acqs     : std_logic_vector(11 downto 0);
    signal asq_addr     : std_logic_vector(63 downto 0);
    signal acq_addr     : std_logic_vector(63 downto 0);

    signal int_mask     : std_logic_vector(8 downto 0);

    -- PCIe config interface
    signal cfg_addr     : std_logic_vector(7 downto 0) := (others => '0');
    signal cfg_wdata    : std_logic_vector(31 downto 0) := (others => '0');
    signal cfg_wen      : std_logic := '0';
    signal cfg_be_p     : std_logic_vector(3 downto 0) := "1111";
    signal cfg_rdata    : std_logic_vector(31 downto 0);
    signal cfg_ren      : std_logic := '0';

    signal bar0_base    : std_logic_vector(63 downto 0);
    signal bar0_enabled : std_logic;
    signal bus_master_en: std_logic;
    signal msix_enable  : std_logic;
    signal msix_func_mask: std_logic;

    procedure check(cond : boolean; msg : string) is
    begin
        assert cond report "FAIL: " & msg severity failure;
    end procedure;

    procedure mmio_write(
        addr : natural;
        data : std_logic_vector(31 downto 0);
        signal reg_addr  : out std_logic_vector(11 downto 0);
        signal reg_wdata : out std_logic_vector(31 downto 0);
        signal reg_wen   : out std_logic
    ) is
    begin
        reg_addr  <= std_logic_vector(to_unsigned(addr, 12));
        reg_wdata <= data;
        reg_wen   <= '1';
        wait for 10 ns;
        reg_wen   <= '0';
        wait for 10 ns;
    end procedure;

    procedure mmio_read(
        addr : natural;
        signal reg_addr  : out std_logic_vector(11 downto 0);
        signal reg_ren   : out std_logic
    ) is
    begin
        reg_addr  <= std_logic_vector(to_unsigned(addr, 12));
        reg_ren   <= '1';
        wait for 10 ns;
        reg_ren   <= '0';
        wait for 10 ns;
    end procedure;

    procedure pci_write(
        addr : natural;
        data : std_logic_vector(31 downto 0);
        signal cfg_addr  : out std_logic_vector(7 downto 0);
        signal cfg_wdata : out std_logic_vector(31 downto 0);
        signal cfg_wen   : out std_logic
    ) is
    begin
        cfg_addr  <= std_logic_vector(to_unsigned(addr, 8));
        cfg_wdata <= data;
        cfg_wen   <= '1';
        wait for 10 ns;
        cfg_wen   <= '0';
        wait for 10 ns;
    end procedure;

    procedure pci_read(
        addr : natural;
        signal cfg_addr  : out std_logic_vector(7 downto 0);
        signal cfg_ren   : out std_logic
    ) is
    begin
        cfg_addr  <= std_logic_vector(to_unsigned(addr, 8));
        cfg_ren   <= '1';
        wait for 10 ns;
        cfg_ren   <= '0';
        wait for 10 ns;
    end procedure;

begin
    clk <= not clk after 5 ns;

    -- DUT: NVMe MMIO registers
    dut_mmio : entity work.nvme_mmio_regs
        port map (
            clk         => clk,
            rst         => rst,
            reg_addr    => reg_addr,
            reg_wdata   => reg_wdata,
            reg_wen     => reg_wen,
            reg_be      => reg_be,
            reg_rdata   => reg_rdata,
            reg_ren     => reg_ren,
            cc_en       => cc_en,
            cc_shn      => cc_shn,
            cc_mps      => cc_mps,
            cc_iosqes   => cc_iosqes,
            cc_iocqes   => cc_iocqes,
            csts_rdy    => csts_rdy,
            csts_cfs    => csts_cfs,
            csts_shst   => csts_shst,
            aqa_asqs    => aqa_asqs,
            aqa_acqs    => aqa_acqs,
            asq_addr    => asq_addr,
            acq_addr    => acq_addr,
            int_mask    => int_mask
        );

    -- DUT: PCIe config
    dut_pci : entity work.pci_cfg_msix
        generic map (
            G_VENDOR_ID         => x"1234",
            G_DEVICE_ID         => x"0108",
            G_REVISION          => x"01",
            G_CLASS_CODE        => x"010802",
            G_SUBSYS_VENDOR     => x"1234",
            G_SUBSYS_ID         => x"0001",
            G_BAR0_MASK         => x"FFFFC000",
            G_BAR0_IS_64BIT     => true,
            G_NUM_MSIX_VECTORS  => 9,
            G_MSIX_CAP_OFFSET   => 16#50#,
            G_MSIX_NEXT_CAP     => 16#60#,
            G_MSIX_TABLE_OFFSET => 16#2000#,
            G_MSIX_PBA_OFFSET   => 16#3000#,
            G_HAS_PM_CAP        => true,
            G_PM_CAP_OFFSET     => 16#60#,
            G_CAP_PTR           => 16#50#
        )
        port map (
            clk           => clk,
            rst           => rst,
            cfg_addr      => cfg_addr,
            cfg_wdata     => cfg_wdata,
            cfg_wen       => cfg_wen,
            cfg_ren       => cfg_ren,
            cfg_be        => cfg_be_p,
            cfg_rdata     => cfg_rdata,
            bar0_base     => bar0_base,
            bar0_enabled  => bar0_enabled,
            bar2_base     => open,
            bar2_enabled  => open,
            cmd_mem_en    => open,
            bus_master_en => bus_master_en,
            intx_disable  => open,
            msix_enable   => msix_enable,
            msix_func_mask=> msix_func_mask,
            irq_pending   => '0'
        );

    stim : process
    begin
        rst <= '1';
        wait for 30 ns;
        rst <= '0';
        wait for 20 ns;

        report "=== Testing PCIe Config Space ===" severity note;

        -- Read Vendor/Device ID
        pci_read(PCI_CFG_VENDOR_ID, cfg_addr, cfg_ren);
        check(cfg_rdata(15 downto 0) = NVME_VENDOR_ID, "Vendor ID");
        check(cfg_rdata(31 downto 16) = NVME_DEVICE_ID, "Device ID");

        -- Read Class Code
        pci_read(PCI_CFG_REV_ID, cfg_addr, cfg_ren);
        check(cfg_rdata(31 downto 8) = NVME_CLASS_CODE, "Class Code");

        -- Read Capabilities pointer
        pci_read(PCI_CFG_CAP_PTR, cfg_addr, cfg_ren);
        check(cfg_rdata(7 downto 0) = x"50", "Cap Pointer -> MSI-X");

        -- Read MSI-X Capability
        pci_read(NVME_MSIX_CAP_OFFSET, cfg_addr, cfg_ren);
        check(cfg_rdata(7 downto 0) = x"11", "MSI-X Cap ID");
        check(cfg_rdata(26 downto 16) = "00000001000", "MSI-X Table Size = 8 (9 vectors)");

        -- Enable MSI-X
        pci_write(NVME_MSIX_CAP_OFFSET, x"80000000", cfg_addr, cfg_wdata, cfg_wen);
        pci_read(NVME_MSIX_CAP_OFFSET, cfg_addr, cfg_ren);
        check(cfg_rdata(31) = '1', "MSI-X Enable");
        check(msix_enable = '1', "MSI-X Enable output");

        -- Setup BAR0
        pci_write(PCI_CFG_BAR0, x"FFFFFFFF", cfg_addr, cfg_wdata, cfg_wen);
        pci_read(PCI_CFG_BAR0, cfg_addr, cfg_ren);
        check(cfg_rdata = (NVME_BAR0_MASK or x"00000004"), "BAR0 sizing mask (64-bit type)");

        pci_write(PCI_CFG_BAR0, x"80000000", cfg_addr, cfg_wdata, cfg_wen);
        pci_read(PCI_CFG_BAR0, cfg_addr, cfg_ren);
        check(cfg_rdata(31 downto 14) = x"8000" & "00", "BAR0 base address");

        -- Enable memory space and bus master
        pci_write(PCI_CFG_COMMAND, x"00000006", cfg_addr, cfg_wdata, cfg_wen);
        check(bar0_enabled = '1', "BAR0 enabled");
        check(bus_master_en = '1', "Bus master enabled");

        report "=== Testing NVMe MMIO Registers ===" severity note;

        -- Read CAP register
        mmio_read(NVME_REG_CAP_LO, reg_addr, reg_ren);
        check(reg_rdata = NVME_CAP_LO, "CAP low");

        mmio_read(NVME_REG_CAP_HI, reg_addr, reg_ren);
        check(reg_rdata = NVME_CAP_HI, "CAP high");

        -- Read VS register
        mmio_read(NVME_REG_VS, reg_addr, reg_ren);
        check(reg_rdata = NVME_VERSION, "Version = 1.3.0");

        -- Verify CC is initially 0
        mmio_read(NVME_REG_CC, reg_addr, reg_ren);
        check(reg_rdata = x"00000000", "CC initial = 0");
        check(cc_en = '0', "CC.EN = 0");

        -- Write AQA (Admin Queue Attributes)
        mmio_write(NVME_REG_AQA, x"001F001F", reg_addr, reg_wdata, reg_wen);
        mmio_read(NVME_REG_AQA, reg_addr, reg_ren);
        check(reg_rdata = x"001F001F", "AQA readback");
        check(aqa_asqs = x"01F", "ASQS = 31");
        check(aqa_acqs = x"01F", "ACQS = 31");

        -- Write ASQ (Admin SQ Base Address)
        mmio_write(NVME_REG_ASQ_LO, x"00100000", reg_addr, reg_wdata, reg_wen);
        mmio_write(NVME_REG_ASQ_HI, x"00000000", reg_addr, reg_wdata, reg_wen);
        check(asq_addr = x"0000000000100000", "ASQ address");

        -- Write ACQ (Admin CQ Base Address)
        mmio_write(NVME_REG_ACQ_LO, x"00200000", reg_addr, reg_wdata, reg_wen);
        mmio_write(NVME_REG_ACQ_HI, x"00000000", reg_addr, reg_wdata, reg_wen);
        check(acq_addr = x"0000000000200000", "ACQ address");

        -- Write CC to enable controller
        -- IOSQES=6 (64 bytes), IOCQES=4 (16 bytes), MPS=0 (4KB), CSS=0, EN=1
        mmio_write(NVME_REG_CC, x"00460001", reg_addr, reg_wdata, reg_wen);
        mmio_read(NVME_REG_CC, reg_addr, reg_ren);
        check(reg_rdata(0) = '1', "CC.EN = 1");
        check(cc_en = '1', "CC.EN output");
        check(cc_iosqes = "0110", "CC.IOSQES = 6");
        check(cc_iocqes = "0100", "CC.IOCQES = 4");
        check(cc_mps = "0000", "CC.MPS = 0");

        -- After CC.EN=1, AQA/ASQ/ACQ should be read-only
        mmio_write(NVME_REG_AQA, x"00FF00FF", reg_addr, reg_wdata, reg_wen);
        mmio_read(NVME_REG_AQA, reg_addr, reg_ren);
        check(reg_rdata = x"001F001F", "AQA unchanged after enable");

        -- Test CSTS (read-only, driven by inputs)
        csts_rdy <= '1';
        wait for 20 ns;
        mmio_read(NVME_REG_CSTS, reg_addr, reg_ren);
        check(reg_rdata(CSTS_RDY_BIT) = '1', "CSTS.RDY = 1");

        -- Test shutdown
        mmio_write(NVME_REG_CC, x"00464001", reg_addr, reg_wdata, reg_wen); -- SHN=01
        check(cc_shn = "01", "CC.SHN = normal shutdown");

        csts_shst <= "10";  -- Shutdown complete
        wait for 20 ns;
        mmio_read(NVME_REG_CSTS, reg_addr, reg_ren);
        check(reg_rdata(CSTS_SHST_HI downto CSTS_SHST_LO) = "10", "CSTS.SHST = complete");

        -- Test interrupt mask set/clear
        mmio_write(NVME_REG_INTMS, x"0000001F", reg_addr, reg_wdata, reg_wen); -- Set bits 4:0
        mmio_read(NVME_REG_INTMS, reg_addr, reg_ren);
        check(reg_rdata(4 downto 0) = "11111", "INTMS set");
        check(int_mask(4 downto 0) = "11111", "int_mask output");

        mmio_write(NVME_REG_INTMC, x"0000000A", reg_addr, reg_wdata, reg_wen); -- Clear bits 3,1
        mmio_read(NVME_REG_INTMS, reg_addr, reg_ren);
        check(reg_rdata(4 downto 0) = "10101", "INTMC cleared bits");

        -----------------------------------------------------------------------
        -- Test 17: AQA writable again after CC.EN=0
        -----------------------------------------------------------------------
        report "=== Test 17: AQA writable after CC.EN=0 ===" severity note;

        -- First disable: CC.EN=0
        mmio_write(NVME_REG_CC, x"00000000", reg_addr, reg_wdata, reg_wen);
        check(cc_en = '0', "T17: CC.EN = 0");
        csts_rdy <= '0';
        csts_shst <= "00";
        wait for 20 ns;

        -- AQA should be writable again
        mmio_write(NVME_REG_AQA, x"003F003F", reg_addr, reg_wdata, reg_wen);
        mmio_read(NVME_REG_AQA, reg_addr, reg_ren);
        check(reg_rdata = x"003F003F", "T17: AQA writable after CC.EN=0");
        check(aqa_asqs = x"03F", "T17: ASQS = 63 after re-write");

        -- Restore original AQA
        mmio_write(NVME_REG_AQA, x"001F001F", reg_addr, reg_wdata, reg_wen);

        -----------------------------------------------------------------------
        -- Test 18: Byte-enable partial writes on CC
        -----------------------------------------------------------------------
        report "=== Test 18: Byte-enable partial writes ===" severity note;

        -- Start with CC=0
        mmio_write(NVME_REG_CC, x"00000000", reg_addr, reg_wdata, reg_wen);

        -- Write only byte 0 (CC.EN bit): reg_be = "0001"
        reg_be <= "0001";
        mmio_write(NVME_REG_CC, x"FFFFFF01", reg_addr, reg_wdata, reg_wen);
        reg_be <= "1111"; -- restore

        -- Read back: only byte 0 should have changed (CC.EN=1), rest zero
        mmio_read(NVME_REG_CC, reg_addr, reg_ren);
        check(reg_rdata(0) = '1', "T18: CC.EN set via byte enable");
        -- Upper bytes should be 0 (not written)
        check(reg_rdata(31 downto 8) = x"000000", "T18: upper bytes unchanged");

        -- Clean up
        mmio_write(NVME_REG_CC, x"00000000", reg_addr, reg_wdata, reg_wen);

        -----------------------------------------------------------------------
        -- Test 19: CC write mask (reserved bits)
        -----------------------------------------------------------------------
        report "=== Test 19: CC write mask ===" severity note;

        -- Write all 1s to CC
        mmio_write(NVME_REG_CC, x"FFFFFFFF", reg_addr, reg_wdata, reg_wen);
        mmio_read(NVME_REG_CC, reg_addr, reg_ren);

        -- CC_WRITE_MASK = 0x00FFFF71 (writable bits)
        -- Bits not in mask should be 0
        check((reg_rdata and (not CC_WRITE_MASK)) = x"00000000",
              "T19: reserved bits are zero after writing all 1s");
        -- Writable bits should be 1
        check((reg_rdata and CC_WRITE_MASK) = CC_WRITE_MASK,
              "T19: writable bits set correctly");

        -- Clean up
        mmio_write(NVME_REG_CC, x"00000000", reg_addr, reg_wdata, reg_wen);

        report "=== ALL NVME REGS TESTS PASSED ===" severity note;
        wait for 20 ns;
        std.env.stop(0);
    end process;

end architecture sim;
