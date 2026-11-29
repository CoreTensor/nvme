-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- nvme_doorbells.vhd
-- Standard: VHDL-2008
-- NVMe doorbell registers: SQ Tail and CQ Head doorbells
-- Reference: NVM Express Base Specification 1.3c, Section 3.1.1

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.nvme_pkg.all;
use work.nvme_regs_pkg.all;

entity nvme_doorbells is
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- Controller enable (doorbells only work when enabled)
        ctrl_enabled    : in  std_logic;

        -- Doorbell register access (from AXI-Lite slave)
        db_addr         : in  std_logic_vector(15 downto 0);  -- Full BAR0 byte address
        db_wdata        : in  std_logic_vector(31 downto 0);
        db_wen          : in  std_logic;
        db_rdata        : out std_logic_vector(31 downto 0);
        db_ren          : in  std_logic;

        -- SQ Tail doorbell outputs (one per queue, 0=Admin, 1-8=I/O)
        sq_tail         : out std_logic_vector(16*NVME_TOTAL_QUEUES-1 downto 0);
        sq_tail_update  : out std_logic_vector(NVME_TOTAL_QUEUES-1 downto 0);

        -- CQ Head doorbell outputs
        cq_head         : out std_logic_vector(16*NVME_TOTAL_QUEUES-1 downto 0);
        cq_head_update  : out std_logic_vector(NVME_TOTAL_QUEUES-1 downto 0)
    );
end entity nvme_doorbells;

architecture rtl of nvme_doorbells is

    -- Internal doorbell registers (16-bit per queue)
    type doorbell_array_t is array (0 to NVME_TOTAL_QUEUES-1) of std_logic_vector(15 downto 0);
    signal sq_tail_r    : doorbell_array_t := (others => (others => '0'));
    signal cq_head_r    : doorbell_array_t := (others => (others => '0'));

    -- Update pulse registers
    signal sq_update_r  : std_logic_vector(NVME_TOTAL_QUEUES-1 downto 0) := (others => '0');
    signal cq_update_r  : std_logic_vector(NVME_TOTAL_QUEUES-1 downto 0) := (others => '0');

    -- Read data
    signal rdata_r      : std_logic_vector(31 downto 0) := (others => '0');

    -- Edge detection for write enable (single clock domain)
    signal db_wen_prev  : std_logic := '0';

begin

    ---------------------------------------------------------------------------
    -- Edge detection for write enable (single clock domain)
    ---------------------------------------------------------------------------
    p_wen_edge : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                db_wen_prev <= '0';
            else
                db_wen_prev <= db_wen;
            end if;
        end if;
    end process p_wen_edge;

    -- Output assignments
    db_rdata <= rdata_r;
    sq_tail_update <= sq_update_r;
    cq_head_update <= cq_update_r;

    -- Flatten arrays to output vectors
    gen_outputs: for i in 0 to NVME_TOTAL_QUEUES-1 generate
        sq_tail(16*i+15 downto 16*i) <= sq_tail_r(i);
        cq_head(16*i+15 downto 16*i) <= cq_head_r(i);
    end generate;

    -- Doorbell access process (uses synchronized write enable for CDC safety)
    process(clk)
        variable addr_v     : natural;
        variable qid_v      : natural;
        variable is_sq_v    : boolean;
        variable is_db_v    : boolean;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                sq_tail_r  <= (others => (others => '0'));
                cq_head_r  <= (others => (others => '0'));
                sq_update_r <= (others => '0');
                cq_update_r <= (others => '0');
                rdata_r    <= (others => '0');
            else
                -- Clear update pulses
                sq_update_r <= (others => '0');
                cq_update_r <= (others => '0');

                -- Decode address directly (single clock domain)
                addr_v := to_integer(unsigned(db_addr));
                is_db_v := is_doorbell_addr(addr_v);

                if is_db_v then
                    qid_v := get_doorbell_qid(addr_v);
                    is_sq_v := is_sq_doorbell(addr_v);

                    -- Validate queue ID
                    if qid_v < NVME_TOTAL_QUEUES then
                        -- Read
                        if db_ren = '1' then
                            if is_sq_v then
                                rdata_r <= x"0000" & sq_tail_r(qid_v);
                            else
                                rdata_r <= x"0000" & cq_head_r(qid_v);
                            end if;
                        end if;

                        -- Write on rising edge of db_wen
                        if db_wen = '1' and db_wen_prev = '0' and ctrl_enabled = '1' then
                            if is_sq_v then
                                sq_tail_r(qid_v) <= db_wdata(15 downto 0);
                                sq_update_r(qid_v) <= '1';
                            else
                                cq_head_r(qid_v) <= db_wdata(15 downto 0);
                                cq_update_r(qid_v) <= '1';
                            end if;
                        end if;
                    else
                        -- Invalid queue ID, return 0
                        if db_ren = '1' then
                            rdata_r <= (others => '0');
                        end if;
                    end if;
                else
                    -- Not a doorbell address
                    if db_ren = '1' then
                        rdata_r <= (others => '0');
                    end if;
                end if;
            end if;
        end if;
    end process;

end architecture rtl;
