-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- nvme_queue_mgr.vhd
-- Standard: VHDL-2008
-- NVMe queue context manager: tracks SQ/CQ base, size, head/tail, phase
-- Reference: NVM Express Base Specification 1.3c, Section 4.1

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.nvme_pkg.all;
use work.safe_numeric_pkg.all;

entity nvme_queue_mgr is
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- Controller state
        ctrl_enabled    : in  std_logic;
        init_admin_queue: in  std_logic;  -- Pulse to initialize admin queues

        -- Admin queue config from registers
        aqa_asqs        : in  std_logic_vector(11 downto 0);
        aqa_acqs        : in  std_logic_vector(11 downto 0);
        asq_addr        : in  std_logic_vector(63 downto 0);
        acq_addr        : in  std_logic_vector(63 downto 0);

        -- Doorbell updates
        sq_tail         : in  std_logic_vector(16*NVME_TOTAL_QUEUES-1 downto 0);
        sq_tail_update  : in  std_logic_vector(NVME_TOTAL_QUEUES-1 downto 0);
        cq_head         : in  std_logic_vector(16*NVME_TOTAL_QUEUES-1 downto 0);
        cq_head_update  : in  std_logic_vector(NVME_TOTAL_QUEUES-1 downto 0);

        -- Queue create/delete interface (from admin command processor)
        create_sq_valid : in  std_logic;
        create_sq_qid   : in  std_logic_vector(15 downto 0);
        create_sq_base  : in  std_logic_vector(63 downto 0);
        create_sq_size  : in  std_logic_vector(15 downto 0);
        create_sq_cqid  : in  std_logic_vector(15 downto 0);
        create_sq_done  : out std_logic;
        create_sq_status: out std_logic_vector(15 downto 0);

        create_cq_valid : in  std_logic;
        create_cq_qid   : in  std_logic_vector(15 downto 0);
        create_cq_base  : in  std_logic_vector(63 downto 0);
        create_cq_size  : in  std_logic_vector(15 downto 0);
        create_cq_iv    : in  std_logic_vector(15 downto 0);
        create_cq_ien   : in  std_logic;
        create_cq_done  : out std_logic;
        create_cq_status: out std_logic_vector(15 downto 0);

        delete_sq_valid : in  std_logic;
        delete_sq_qid   : in  std_logic_vector(15 downto 0);
        delete_sq_done  : out std_logic;
        delete_sq_status: out std_logic_vector(15 downto 0);

        delete_cq_valid : in  std_logic;
        delete_cq_qid   : in  std_logic_vector(15 downto 0);
        delete_cq_done  : out std_logic;
        delete_cq_status: out std_logic_vector(15 downto 0);

        -- Queue context lookup interface (for command fetch/completion)
        sq_lookup_qid   : in  std_logic_vector(3 downto 0);
        sq_lookup_valid : out std_logic;
        sq_lookup_base  : out std_logic_vector(63 downto 0);
        sq_lookup_size  : out std_logic_vector(15 downto 0);
        sq_lookup_head  : out std_logic_vector(15 downto 0);
        sq_lookup_tail  : out std_logic_vector(15 downto 0);
        sq_lookup_cqid  : out std_logic_vector(15 downto 0);

        cq_lookup_qid   : in  std_logic_vector(3 downto 0);
        cq_lookup_valid : out std_logic;
        cq_lookup_base  : out std_logic_vector(63 downto 0);
        cq_lookup_size  : out std_logic_vector(15 downto 0);
        cq_lookup_head  : out std_logic_vector(15 downto 0);
        cq_lookup_tail  : out std_logic_vector(15 downto 0);
        cq_lookup_phase : out std_logic;
        cq_lookup_iv    : out std_logic_vector(15 downto 0);
        cq_lookup_ien   : out std_logic;

        -- Queue head update interface (from command fetch)
        sq_head_update_qid  : in  std_logic_vector(3 downto 0);
        sq_head_update_val  : in  std_logic_vector(15 downto 0);
        sq_head_update_en   : in  std_logic;

        -- Queue tail/phase update interface (from completion writer)
        cq_tail_update_qid  : in  std_logic_vector(3 downto 0);
        cq_tail_update_val  : in  std_logic_vector(15 downto 0);
        cq_tail_update_en   : in  std_logic;
        cq_phase_toggle_qid : in  std_logic_vector(3 downto 0);
        cq_phase_toggle_en  : in  std_logic;

        -- Status: which queues have pending work
        sq_has_work     : out std_logic_vector(NVME_TOTAL_QUEUES-1 downto 0)
    );
end entity nvme_queue_mgr;

architecture rtl of nvme_queue_mgr is

    -- SQ context array
    type sq_ctx_array_t is array (0 to NVME_TOTAL_QUEUES-1) of queue_ctx_t;
    signal sq_ctx       : sq_ctx_array_t;

    -- CQ context array
    type cq_ctx_array_t is array (0 to NVME_TOTAL_QUEUES-1) of queue_ctx_t;
    signal cq_ctx       : cq_ctx_array_t;

    -- Combinational status (15-bit, matching build_cqe_status return type)
    signal success_status : std_logic_vector(14 downto 0);
    signal qid_invalid_status : std_logic_vector(14 downto 0);
    signal queue_exists_status : std_logic_vector(14 downto 0);
    signal queue_del_invalid_status : std_logic_vector(14 downto 0);
    signal queue_size_invalid_status : std_logic_vector(14 downto 0);

    -- Queue size limits (NVMe 1.3c Section 4.1.3)
    -- Size field is 0-based: value N means N+1 entries
    -- Minimum queue size: 2 entries (size value >= 1)
    -- Maximum queue size: MQES+1 entries (size value <= MQES = 2047)
    constant MQES : unsigned(15 downto 0) :=
        to_unsigned(NVME_MAX_QUEUE_ENTRIES - 1, 16);

begin

    -- Status codes
    success_status <= build_cqe_status(SCT_GENERIC, SC_SUCCESS, '0', '0');
    qid_invalid_status <= build_cqe_status(SCT_CMD_SPECIFIC, SC_QID_INVALID, '0', '0');
    queue_exists_status <= build_cqe_status(SCT_CMD_SPECIFIC, SC_QID_INVALID, '0', '0');
    queue_del_invalid_status <= build_cqe_status(SCT_CMD_SPECIFIC, SC_INVALID_QUEUE_DEL, '0', '0');
    queue_size_invalid_status <= build_cqe_status(SCT_CMD_SPECIFIC, SC_QUEUE_SIZE, '0', '0');

    -- SQ lookup outputs (combinational, safe_to_int avoids delta-0 metavalue warnings)
    sq_lookup_valid <= sq_ctx(safe_to_int(sq_lookup_qid)).valid
                       when safe_to_int(sq_lookup_qid) < NVME_TOTAL_QUEUES
                       else '0';
    sq_lookup_base  <= sq_ctx(safe_to_int(sq_lookup_qid)).base
                       when safe_to_int(sq_lookup_qid) < NVME_TOTAL_QUEUES
                       else (others => '0');
    sq_lookup_size  <= sq_ctx(safe_to_int(sq_lookup_qid)).size
                       when safe_to_int(sq_lookup_qid) < NVME_TOTAL_QUEUES
                       else (others => '0');
    sq_lookup_head  <= sq_ctx(safe_to_int(sq_lookup_qid)).head
                       when safe_to_int(sq_lookup_qid) < NVME_TOTAL_QUEUES
                       else (others => '0');
    sq_lookup_tail  <= sq_ctx(safe_to_int(sq_lookup_qid)).tail
                       when safe_to_int(sq_lookup_qid) < NVME_TOTAL_QUEUES
                       else (others => '0');
    sq_lookup_cqid  <= sq_ctx(safe_to_int(sq_lookup_qid)).cqid
                       when safe_to_int(sq_lookup_qid) < NVME_TOTAL_QUEUES
                       else (others => '0');

    -- CQ lookup outputs (combinational, safe_to_int avoids delta-0 metavalue warnings)
    cq_lookup_valid <= cq_ctx(safe_to_int(cq_lookup_qid)).valid
                       when safe_to_int(cq_lookup_qid) < NVME_TOTAL_QUEUES
                       else '0';
    cq_lookup_base  <= cq_ctx(safe_to_int(cq_lookup_qid)).base
                       when safe_to_int(cq_lookup_qid) < NVME_TOTAL_QUEUES
                       else (others => '0');
    cq_lookup_size  <= cq_ctx(safe_to_int(cq_lookup_qid)).size
                       when safe_to_int(cq_lookup_qid) < NVME_TOTAL_QUEUES
                       else (others => '0');
    cq_lookup_head  <= cq_ctx(safe_to_int(cq_lookup_qid)).head
                       when safe_to_int(cq_lookup_qid) < NVME_TOTAL_QUEUES
                       else (others => '0');
    cq_lookup_tail  <= cq_ctx(safe_to_int(cq_lookup_qid)).tail
                       when safe_to_int(cq_lookup_qid) < NVME_TOTAL_QUEUES
                       else (others => '0');
    cq_lookup_phase <= cq_ctx(safe_to_int(cq_lookup_qid)).phase
                       when safe_to_int(cq_lookup_qid) < NVME_TOTAL_QUEUES
                       else '0';
    cq_lookup_iv    <= cq_ctx(safe_to_int(cq_lookup_qid)).iv
                       when safe_to_int(cq_lookup_qid) < NVME_TOTAL_QUEUES
                       else (others => '0');
    cq_lookup_ien   <= cq_ctx(safe_to_int(cq_lookup_qid)).ien
                       when safe_to_int(cq_lookup_qid) < NVME_TOTAL_QUEUES
                       else '0';

    -- Generate sq_has_work: SQ has work if valid and head != tail
    gen_has_work: for i in 0 to NVME_TOTAL_QUEUES-1 generate
        sq_has_work(i) <= sq_ctx(i).valid when sq_ctx(i).head /= sq_ctx(i).tail else '0';
    end generate;

    -- Main queue management process
    process(clk)
        variable qid_v : natural;
        variable cq_in_use_v : boolean;
    begin
        if rising_edge(clk) then
            if rst = '1' or ctrl_enabled = '0' then
                -- Reset all queues
                for i in 0 to NVME_TOTAL_QUEUES-1 loop
                    sq_ctx(i).valid <= '0';
                    sq_ctx(i).base  <= (others => '0');
                    sq_ctx(i).size  <= (others => '0');
                    sq_ctx(i).head  <= (others => '0');
                    sq_ctx(i).tail  <= (others => '0');
                    sq_ctx(i).phase <= '0';
                    sq_ctx(i).cqid  <= (others => '0');
                    sq_ctx(i).iv    <= (others => '0');
                    sq_ctx(i).ien   <= '0';

                    cq_ctx(i).valid <= '0';
                    cq_ctx(i).base  <= (others => '0');
                    cq_ctx(i).size  <= (others => '0');
                    cq_ctx(i).head  <= (others => '0');
                    cq_ctx(i).tail  <= (others => '0');
                    cq_ctx(i).phase <= '1';  -- Initial phase is 1
                    cq_ctx(i).cqid  <= (others => '0');
                    cq_ctx(i).iv    <= (others => '0');
                    cq_ctx(i).ien   <= '0';
                end loop;

                create_sq_done   <= '0';
                create_sq_status <= (others => '0');
                create_cq_done   <= '0';
                create_cq_status <= (others => '0');
                delete_sq_done   <= '0';
                delete_sq_status <= (others => '0');
                delete_cq_done   <= '0';
                delete_cq_status <= (others => '0');
            else
                -- Default: clear done pulses
                create_sq_done <= '0';
                create_cq_done <= '0';
                delete_sq_done <= '0';
                delete_cq_done <= '0';

                -- Initialize admin queues (queue 0)
                if init_admin_queue = '1' then
                    -- Admin SQ
                    sq_ctx(0).valid <= '1';
                    sq_ctx(0).base  <= asq_addr;
                    sq_ctx(0).size  <= "0000" & aqa_asqs;
                    sq_ctx(0).head  <= (others => '0');
                    sq_ctx(0).tail  <= (others => '0');
                    sq_ctx(0).cqid  <= (others => '0'); -- Admin CQ

                    -- Admin CQ
                    cq_ctx(0).valid <= '1';
                    cq_ctx(0).base  <= acq_addr;
                    cq_ctx(0).size  <= "0000" & aqa_acqs;
                    cq_ctx(0).head  <= (others => '0');
                    cq_ctx(0).tail  <= (others => '0');
                    cq_ctx(0).phase <= '1';
                    cq_ctx(0).iv    <= (others => '0'); -- Admin uses vector 0
                    cq_ctx(0).ien   <= '1';
                end if;

                -- Update SQ tails from doorbells
                for i in 0 to NVME_TOTAL_QUEUES-1 loop
                    if sq_tail_update(i) = '1' and sq_ctx(i).valid = '1' then
                        if unsigned(sq_tail(16*i+15 downto 16*i)) <= unsigned(sq_ctx(i).size) then
                            sq_ctx(i).tail <= sq_tail(16*i+15 downto 16*i);
                        end if;
                    end if;
                end loop;

                -- Update CQ heads from doorbells
                for i in 0 to NVME_TOTAL_QUEUES-1 loop
                    if cq_head_update(i) = '1' and cq_ctx(i).valid = '1' then
                        if unsigned(cq_head(16*i+15 downto 16*i)) <= unsigned(cq_ctx(i).size) then
                            cq_ctx(i).head <= cq_head(16*i+15 downto 16*i);
                        end if;
                    end if;
                end loop;

                -- Update SQ head from command fetch
                if sq_head_update_en = '1' then
                    qid_v := safe_to_nat(sq_head_update_qid);
                    if qid_v < NVME_TOTAL_QUEUES and sq_ctx(qid_v).valid = '1' then
                        sq_ctx(qid_v).head <= sq_head_update_val;
                    end if;
                end if;

                -- Update CQ tail from completion writer
                if cq_tail_update_en = '1' then
                    qid_v := safe_to_nat(cq_tail_update_qid);
                    if qid_v < NVME_TOTAL_QUEUES and cq_ctx(qid_v).valid = '1' then
                        cq_ctx(qid_v).tail <= cq_tail_update_val;
                    end if;
                end if;

                -- Toggle CQ phase
                if cq_phase_toggle_en = '1' then
                    qid_v := safe_to_nat(cq_phase_toggle_qid);
                    if qid_v < NVME_TOTAL_QUEUES and cq_ctx(qid_v).valid = '1' then
                        cq_ctx(qid_v).phase <= not cq_ctx(qid_v).phase;
                    end if;
                end if;

                -- Create SQ
                if create_sq_valid = '1' then
                    qid_v := safe_to_nat(create_sq_qid);
                    if qid_v = 0 or qid_v >= NVME_TOTAL_QUEUES then
                        create_sq_status <= '0' & qid_invalid_status;
                    elsif sq_ctx(qid_v).valid = '1' then
                        create_sq_status <= '0' & queue_exists_status;
                    elsif unsigned(create_sq_size) < 1 or
                          unsigned(create_sq_size) > MQES then
                        -- Size < 2 entries (0-based < 1) or > MQES+1 entries (0-based > MQES)
                        create_sq_status <= '0' & queue_size_invalid_status;
                    else
                        sq_ctx(qid_v).valid <= '1';
                        sq_ctx(qid_v).base  <= create_sq_base;
                        sq_ctx(qid_v).size  <= create_sq_size;
                        sq_ctx(qid_v).head  <= (others => '0');
                        sq_ctx(qid_v).tail  <= (others => '0');
                        sq_ctx(qid_v).cqid  <= create_sq_cqid;
                        create_sq_status <= '0' & success_status;
                    end if;
                    create_sq_done <= '1';
                end if;

                -- Create CQ
                if create_cq_valid = '1' then
                    qid_v := safe_to_nat(create_cq_qid);
                    if qid_v = 0 or qid_v >= NVME_TOTAL_QUEUES then
                        create_cq_status <= '0' & qid_invalid_status;
                    elsif cq_ctx(qid_v).valid = '1' then
                        create_cq_status <= '0' & queue_exists_status;
                    elsif unsigned(create_cq_size) < 1 or
                          unsigned(create_cq_size) > MQES then
                        -- Size < 2 entries (0-based < 1) or > MQES+1 entries (0-based > MQES)
                        create_cq_status <= '0' & queue_size_invalid_status;
                    else
                        cq_ctx(qid_v).valid <= '1';
                        cq_ctx(qid_v).base  <= create_cq_base;
                        cq_ctx(qid_v).size  <= create_cq_size;
                        cq_ctx(qid_v).head  <= (others => '0');
                        cq_ctx(qid_v).tail  <= (others => '0');
                        cq_ctx(qid_v).phase <= '1';
                        cq_ctx(qid_v).iv    <= create_cq_iv;
                        cq_ctx(qid_v).ien   <= create_cq_ien;
                        create_cq_status <= '0' & success_status;
                    end if;
                    create_cq_done <= '1';
                end if;

                -- Delete SQ
                if delete_sq_valid = '1' then
                    qid_v := safe_to_nat(delete_sq_qid);
                    if qid_v = 0 or qid_v >= NVME_TOTAL_QUEUES then
                        delete_sq_status <= '0' & qid_invalid_status;
                    elsif sq_ctx(qid_v).valid = '0' then
                        delete_sq_status <= '0' & qid_invalid_status;
                    else
                        -- Fix: Clear all context fields on delete to prevent stale data
                        sq_ctx(qid_v).valid <= '0';
                        sq_ctx(qid_v).base  <= (others => '0');
                        sq_ctx(qid_v).size  <= (others => '0');
                        sq_ctx(qid_v).head  <= (others => '0');
                        sq_ctx(qid_v).tail  <= (others => '0');
                        sq_ctx(qid_v).cqid  <= (others => '0');
                        delete_sq_status <= '0' & success_status;
                    end if;
                    delete_sq_done <= '1';
                end if;

                -- Delete CQ
                if delete_cq_valid = '1' then
                    qid_v := safe_to_nat(delete_cq_qid);
                    if qid_v = 0 or qid_v >= NVME_TOTAL_QUEUES then
                        delete_cq_status <= '0' & qid_invalid_status;
                    elsif cq_ctx(qid_v).valid = '0' then
                        delete_cq_status <= '0' & qid_invalid_status;
                    else
                        -- NVMe 1.3c Section 5.4: reject if any SQ references this CQ
                        cq_in_use_v := false;
                        for i in 0 to NVME_TOTAL_QUEUES-1 loop
                            if sq_ctx(i).valid = '1' and
                               sq_ctx(i).cqid = delete_cq_qid then
                                cq_in_use_v := true;
                            end if;
                        end loop;

                        if cq_in_use_v then
                            delete_cq_status <= '0' & queue_del_invalid_status;
                        else
                            cq_ctx(qid_v).valid <= '0';
                            cq_ctx(qid_v).base  <= (others => '0');
                            cq_ctx(qid_v).size  <= (others => '0');
                            cq_ctx(qid_v).head  <= (others => '0');
                            cq_ctx(qid_v).tail  <= (others => '0');
                            cq_ctx(qid_v).phase <= '1';
                            cq_ctx(qid_v).iv    <= (others => '0');
                            cq_ctx(qid_v).ien   <= '0';
                            delete_cq_status <= '0' & success_status;
                        end if;
                    end if;
                    delete_cq_done <= '1';
                end if;
            end if;
        end if;
    end process;

end architecture rtl;
