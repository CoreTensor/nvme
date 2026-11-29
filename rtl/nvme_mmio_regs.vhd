-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- nvme_mmio_regs.vhd
-- Standard: VHDL-2008
-- NVMe BAR0 controller registers: CAP, VS, CC, CSTS, AQA, ASQ, ACQ
-- Reference: NVM Express Base Specification 1.3c, Section 3

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.nvme_pkg.all;
use work.nvme_regs_pkg.all;

entity nvme_mmio_regs is
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- Register access (word-aligned, 32-bit)
        reg_addr        : in  std_logic_vector(11 downto 0);  -- Byte address
        reg_wdata       : in  std_logic_vector(31 downto 0);
        reg_wen         : in  std_logic;
        reg_be          : in  std_logic_vector(3 downto 0);
        reg_rdata       : out std_logic_vector(31 downto 0);
        reg_ren         : in  std_logic;

        -- Controller configuration outputs
        cc_en           : out std_logic;
        cc_shn          : out std_logic_vector(1 downto 0);
        cc_mps          : out std_logic_vector(3 downto 0);
        cc_iosqes       : out std_logic_vector(3 downto 0);
        cc_iocqes       : out std_logic_vector(3 downto 0);

        -- Controller status inputs
        csts_rdy        : in  std_logic;
        csts_cfs        : in  std_logic;
        csts_shst       : in  std_logic_vector(1 downto 0);

        -- Admin queue configuration outputs
        aqa_asqs        : out std_logic_vector(11 downto 0);  -- Admin SQ size
        aqa_acqs        : out std_logic_vector(11 downto 0);  -- Admin CQ size
        asq_addr        : out std_logic_vector(63 downto 0);  -- Admin SQ base
        acq_addr        : out std_logic_vector(63 downto 0);  -- Admin CQ base

        -- Interrupt mask (directly readable/settable)
        int_mask        : out std_logic_vector(8 downto 0)    -- 9 vectors
    );
end entity nvme_mmio_regs;

architecture rtl of nvme_mmio_regs is

    -- Controller registers
    signal reg_cc         : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_aqa        : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_asq_lo     : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_asq_hi     : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_acq_lo     : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_acq_hi     : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_intms      : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_nssr       : std_logic_vector(31 downto 0) := (others => '0');

    -- Controller status (computed)
    signal csts_reg       : std_logic_vector(31 downto 0) := (others => '0');

    -- Read data register
    signal rdata_r        : std_logic_vector(31 downto 0) := (others => '0');

begin

    -- Output assignments
    reg_rdata   <= rdata_r;

    cc_en       <= reg_cc(CC_EN_BIT);
    cc_shn      <= reg_cc(CC_SHN_HI downto CC_SHN_LO);
    cc_mps      <= reg_cc(CC_MPS_HI downto CC_MPS_LO);
    cc_iosqes   <= reg_cc(CC_IOSQES_HI downto CC_IOSQES_LO);
    cc_iocqes   <= reg_cc(CC_IOCQES_HI downto CC_IOCQES_LO);

    aqa_asqs    <= reg_aqa(AQA_ASQS_HI downto AQA_ASQS_LO);
    aqa_acqs    <= reg_aqa(AQA_ACQS_HI downto AQA_ACQS_LO);
    asq_addr    <= reg_asq_hi & reg_asq_lo(31 downto 12) & x"000";
    acq_addr    <= reg_acq_hi & reg_acq_lo(31 downto 12) & x"000";

    int_mask    <= reg_intms(8 downto 0);

    -- Build CSTS register
    csts_reg <= (CSTS_RDY_BIT => csts_rdy,
                 CSTS_CFS_BIT => csts_cfs,
                 CSTS_SHST_HI => csts_shst(1),
                 CSTS_SHST_LO => csts_shst(0),
                 others => '0');

    -- Register access
    process(clk)
        variable addr_v : natural;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                reg_cc     <= (others => '0');
                reg_aqa    <= (others => '0');
                reg_asq_lo <= (others => '0');
                reg_asq_hi <= (others => '0');
                reg_acq_lo <= (others => '0');
                reg_acq_hi <= (others => '0');
                reg_intms  <= (others => '0');
                reg_nssr   <= (others => '0');
                rdata_r    <= (others => '0');
            else
                addr_v := to_integer(unsigned(reg_addr(11 downto 2) & "00"));

                -- Read
                if reg_ren = '1' then
                    case addr_v is
                        when NVME_REG_CAP_LO =>
                            rdata_r <= NVME_CAP_LO;

                        when NVME_REG_CAP_HI =>
                            rdata_r <= NVME_CAP_HI;

                        when NVME_REG_VS =>
                            rdata_r <= NVME_VERSION;

                        when NVME_REG_INTMS =>
                            rdata_r <= reg_intms;

                        when NVME_REG_INTMC =>
                            rdata_r <= reg_intms;  -- Read returns current mask

                        when NVME_REG_CC =>
                            rdata_r <= reg_cc;

                        when NVME_REG_CSTS =>
                            rdata_r <= csts_reg;

                        when NVME_REG_NSSR =>
                            rdata_r <= reg_nssr;

                        when NVME_REG_AQA =>
                            rdata_r <= reg_aqa;

                        when NVME_REG_ASQ_LO =>
                            rdata_r <= reg_asq_lo;

                        when NVME_REG_ASQ_HI =>
                            rdata_r <= reg_asq_hi;

                        when NVME_REG_ACQ_LO =>
                            rdata_r <= reg_acq_lo;

                        when NVME_REG_ACQ_HI =>
                            rdata_r <= reg_acq_hi;

                        when NVME_REG_CMBLOC =>
                            rdata_r <= (others => '0');  -- No CMB

                        when NVME_REG_CMBSZ =>
                            rdata_r <= (others => '0');  -- No CMB

                        when others =>
                            rdata_r <= (others => '0');
                    end case;
                end if;

                -- Write
                if reg_wen = '1' then
                    case addr_v is
                        when NVME_REG_INTMS =>
                            -- RW1S: Set bits
                            if reg_be(0) = '1' then
                                reg_intms(7 downto 0) <= reg_intms(7 downto 0) or reg_wdata(7 downto 0);
                            end if;
                            if reg_be(1) = '1' then
                                reg_intms(8) <= reg_intms(8) or reg_wdata(8);
                            end if;

                        when NVME_REG_INTMC =>
                            -- RW1C: Clear bits
                            if reg_be(0) = '1' then
                                reg_intms(7 downto 0) <= reg_intms(7 downto 0) and not reg_wdata(7 downto 0);
                            end if;
                            if reg_be(1) = '1' then
                                reg_intms(8) <= reg_intms(8) and not reg_wdata(8);
                            end if;

                        when NVME_REG_CC =>
                            -- CC is writable, apply mask
                            if reg_be(0) = '1' then
                                reg_cc(7 downto 0) <= reg_wdata(7 downto 0) and CC_WRITE_MASK(7 downto 0);
                            end if;
                            if reg_be(1) = '1' then
                                reg_cc(15 downto 8) <= reg_wdata(15 downto 8) and CC_WRITE_MASK(15 downto 8);
                            end if;
                            if reg_be(2) = '1' then
                                reg_cc(23 downto 16) <= reg_wdata(23 downto 16) and CC_WRITE_MASK(23 downto 16);
                            end if;
                            if reg_be(3) = '1' then
                                reg_cc(31 downto 24) <= reg_wdata(31 downto 24) and CC_WRITE_MASK(31 downto 24);
                            end if;

                        when NVME_REG_NSSR =>
                            -- NVM Subsystem Reset (if supported)
                            if reg_be(0) = '1' then
                                reg_nssr(7 downto 0) <= reg_wdata(7 downto 0);
                            end if;
                            if reg_be(1) = '1' then
                                reg_nssr(15 downto 8) <= reg_wdata(15 downto 8);
                            end if;
                            if reg_be(2) = '1' then
                                reg_nssr(23 downto 16) <= reg_wdata(23 downto 16);
                            end if;
                            if reg_be(3) = '1' then
                                reg_nssr(31 downto 24) <= reg_wdata(31 downto 24);
                            end if;

                        when NVME_REG_AQA =>
                            -- Admin Queue Attributes (only when CC.EN=0)
                            if reg_cc(CC_EN_BIT) = '0' then
                                if reg_be(0) = '1' then
                                    reg_aqa(7 downto 0) <= reg_wdata(7 downto 0);
                                end if;
                                if reg_be(1) = '1' then
                                    reg_aqa(15 downto 8) <= reg_wdata(15 downto 8);
                                end if;
                                if reg_be(2) = '1' then
                                    reg_aqa(23 downto 16) <= reg_wdata(23 downto 16);
                                end if;
                                if reg_be(3) = '1' then
                                    reg_aqa(31 downto 24) <= reg_wdata(31 downto 24);
                                end if;
                            end if;

                        when NVME_REG_ASQ_LO =>
                            -- Admin SQ Base (only when CC.EN=0)
                            if reg_cc(CC_EN_BIT) = '0' then
                                if reg_be(0) = '1' then
                                    reg_asq_lo(7 downto 0) <= reg_wdata(7 downto 0);
                                end if;
                                if reg_be(1) = '1' then
                                    reg_asq_lo(15 downto 8) <= reg_wdata(15 downto 8);
                                end if;
                                if reg_be(2) = '1' then
                                    reg_asq_lo(23 downto 16) <= reg_wdata(23 downto 16);
                                end if;
                                if reg_be(3) = '1' then
                                    reg_asq_lo(31 downto 24) <= reg_wdata(31 downto 24);
                                end if;
                            end if;

                        when NVME_REG_ASQ_HI =>
                            if reg_cc(CC_EN_BIT) = '0' then
                                if reg_be(0) = '1' then
                                    reg_asq_hi(7 downto 0) <= reg_wdata(7 downto 0);
                                end if;
                                if reg_be(1) = '1' then
                                    reg_asq_hi(15 downto 8) <= reg_wdata(15 downto 8);
                                end if;
                                if reg_be(2) = '1' then
                                    reg_asq_hi(23 downto 16) <= reg_wdata(23 downto 16);
                                end if;
                                if reg_be(3) = '1' then
                                    reg_asq_hi(31 downto 24) <= reg_wdata(31 downto 24);
                                end if;
                            end if;

                        when NVME_REG_ACQ_LO =>
                            if reg_cc(CC_EN_BIT) = '0' then
                                if reg_be(0) = '1' then
                                    reg_acq_lo(7 downto 0) <= reg_wdata(7 downto 0);
                                end if;
                                if reg_be(1) = '1' then
                                    reg_acq_lo(15 downto 8) <= reg_wdata(15 downto 8);
                                end if;
                                if reg_be(2) = '1' then
                                    reg_acq_lo(23 downto 16) <= reg_wdata(23 downto 16);
                                end if;
                                if reg_be(3) = '1' then
                                    reg_acq_lo(31 downto 24) <= reg_wdata(31 downto 24);
                                end if;
                            end if;

                        when NVME_REG_ACQ_HI =>
                            if reg_cc(CC_EN_BIT) = '0' then
                                if reg_be(0) = '1' then
                                    reg_acq_hi(7 downto 0) <= reg_wdata(7 downto 0);
                                end if;
                                if reg_be(1) = '1' then
                                    reg_acq_hi(15 downto 8) <= reg_wdata(15 downto 8);
                                end if;
                                if reg_be(2) = '1' then
                                    reg_acq_hi(23 downto 16) <= reg_wdata(23 downto 16);
                                end if;
                                if reg_be(3) = '1' then
                                    reg_acq_hi(31 downto 24) <= reg_wdata(31 downto 24);
                                end if;
                            end if;

                        when others =>
                            null;
                    end case;
                end if;
            end if;
        end if;
    end process;

end architecture rtl;
