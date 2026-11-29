-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- nvme_cmd_exec.vhd
-- Standard: VHDL-2008
-- NVMe command executor: dispatches commands to admin processor or I/O path
-- Reference: NVM Express Base Specification 1.3c

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.nvme_pkg.all;

entity nvme_cmd_exec is
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- Controller state
        ctrl_enabled    : in  std_logic;
        mps             : in  std_logic_vector(3 downto 0);

        -- Fetched command input
        cmd_valid       : in  std_logic;
        cmd_sqid        : in  std_logic_vector(15 downto 0);
        cmd_cqid        : in  std_logic_vector(15 downto 0);
        cmd_sqe         : in  nvme_sqe_t;
        cmd_ready       : out std_logic;

        -- Completion output
        cpl_req_valid   : out std_logic;
        cpl_req_cqid    : out std_logic_vector(15 downto 0);
        cpl_req_sqid    : out std_logic_vector(15 downto 0);
        cpl_req_cid     : out std_logic_vector(15 downto 0);
        cpl_req_sqhd    : out std_logic_vector(15 downto 0);
        cpl_req_status  : out std_logic_vector(14 downto 0);
        cpl_req_dw0     : out std_logic_vector(31 downto 0);
        cpl_req_ready   : in  std_logic;

        -- Queue manager interface for SQ head
        sq_lookup_head  : in  std_logic_vector(15 downto 0);

        -- Media backend interface
        media_cmd_valid : out std_logic;
        media_cmd_opcode: out std_logic_vector(7 downto 0);
        media_cmd_lba   : out std_logic_vector(63 downto 0);
        media_cmd_count : out std_logic_vector(15 downto 0);
        media_cmd_prp1  : out std_logic_vector(63 downto 0);
        media_cmd_prp2  : out std_logic_vector(63 downto 0);
        media_cmd_ready : in  std_logic;

        media_cpl_valid : in  std_logic;
        media_cpl_status: in  std_logic_vector(14 downto 0);

        -- Admin command interface (to NPP core)
        admin_cmd_valid : out std_logic;
        admin_cmd_sqe   : out nvme_sqe_t;
        admin_cmd_ready : in  std_logic;

        admin_cpl_valid : in  std_logic;
        admin_cpl_status: in  std_logic_vector(14 downto 0);
        admin_cpl_dw0   : in  std_logic_vector(31 downto 0);
        admin_cmd_deferred : in std_logic;

        -- AER completion input (from npp_core, bypasses normal admin flow)
        aer_cpl_valid   : in  std_logic;
        aer_cpl_cid     : in  std_logic_vector(15 downto 0);
        aer_cpl_dw0     : in  std_logic_vector(31 downto 0);

        -- Idle status (for queue drain tracking)
        cmd_idle        : out std_logic;

        -- Latched I/O command fields (for error log capture in nvme_top)
        io_lat_sqid     : out std_logic_vector(15 downto 0);
        io_lat_cid      : out std_logic_vector(15 downto 0);
        io_lat_lba      : out std_logic_vector(63 downto 0);
        io_lat_nsid     : out std_logic_vector(31 downto 0)
    );
end entity nvme_cmd_exec;

architecture rtl of nvme_cmd_exec is

    type exec_state_t is (
        ST_IDLE,
        ST_DISPATCH,
        ST_ADMIN_WAIT,
        ST_IO_WAIT,
        ST_COMPLETE
    );

    signal state        : exec_state_t := ST_IDLE;

    -- Latched command
    signal lat_sqid     : std_logic_vector(15 downto 0) := (others => '0');
    signal lat_cqid     : std_logic_vector(15 downto 0) := (others => '0');
    signal lat_sqe      : nvme_sqe_t := (
        opc => (others => '0'), fuse => (others => '0'), psdt => (others => '0'),
        cid => (others => '0'), nsid => (others => '0'), mptr => (others => '0'),
        prp1 => (others => '0'), prp2 => (others => '0'),
        cdw10 => (others => '0'), cdw11 => (others => '0'), cdw12 => (others => '0'),
        cdw13 => (others => '0'), cdw14 => (others => '0'), cdw15 => (others => '0'));

    -- Completion data
    signal cpl_status_r : std_logic_vector(14 downto 0) := (others => '0');
    signal cpl_dw0_r    : std_logic_vector(31 downto 0) := (others => '0');

    -- Latched SQ head (avoid port contention with cmd_fetch on sq_lookup)
    signal lat_sqhd     : std_logic_vector(15 downto 0) := (others => '0');

begin

    -- Idle when no command is being processed
    cmd_idle <= '1' when state = ST_IDLE else '0';

    -- Expose latched I/O command fields for error log capture
    io_lat_sqid <= lat_sqid;
    io_lat_cid  <= lat_sqe.cid;
    io_lat_lba  <= lat_sqe.cdw11 & lat_sqe.cdw10;
    io_lat_nsid <= lat_sqe.nsid;

    -- Command executor state machine
    process(clk)
        variable is_admin_v : boolean;
        variable opcode_v : std_logic_vector(7 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' or ctrl_enabled = '0' then
                state <= ST_IDLE;
                lat_sqid <= (others => '0');
                lat_cqid <= (others => '0');
                cpl_status_r <= (others => '0');
                cpl_dw0_r <= (others => '0');
                cmd_ready <= '0';
                cpl_req_valid <= '0';
                media_cmd_valid <= '0';
                admin_cmd_valid <= '0';
            else
                case state is
                    when ST_IDLE =>
                        cmd_ready <= '1';
                        cpl_req_valid <= '0';
                        media_cmd_valid <= '0';
                        admin_cmd_valid <= '0';

                        -- AER completion from hardware (priority over new commands)
                        if aer_cpl_valid = '1' then
                            cmd_ready <= '0';
                            lat_sqid <= x"0000";  -- Admin SQ
                            lat_cqid <= x"0000";  -- Admin CQ
                            lat_sqe.cid <= aer_cpl_cid;
                            lat_sqhd <= sq_lookup_head;
                            cpl_status_r <= build_cqe_status(SCT_GENERIC, SC_SUCCESS, '0', '0');
                            cpl_dw0_r <= aer_cpl_dw0;
                            state <= ST_COMPLETE;
                        elsif cmd_valid = '1' then
                            lat_sqid <= cmd_sqid;
                            lat_cqid <= cmd_cqid;
                            lat_sqe <= cmd_sqe;
                            lat_sqhd <= sq_lookup_head;
                            cmd_ready <= '0';
                            state <= ST_DISPATCH;
                        end if;

                    when ST_DISPATCH =>
                        cmd_ready <= '0';
                        is_admin_v := (lat_sqid = x"0000");
                        opcode_v := lat_sqe.opc;

                        if is_admin_v then
                            -- Admin command
                            admin_cmd_valid <= '1';
                            admin_cmd_sqe <= lat_sqe;
                            -- Transition to ADMIN_WAIT - handshake checked there
                            state <= ST_ADMIN_WAIT;
                        elsif (opcode_v = IO_READ or opcode_v = IO_WRITE or
                              opcode_v = IO_WRITE_ZEROES or opcode_v = IO_DSM) and
                             lat_sqe.nsid /= x"00000001" and
                             lat_sqe.nsid /= x"FFFFFFFF" then
                            -- Namespace-specific I/O with invalid NSID
                            media_cmd_valid <= '0';
                            cpl_status_r <= build_cqe_status(SCT_GENERIC, SC_INVALID_NS, '0', '0');
                            cpl_dw0_r <= (others => '0');
                            state <= ST_COMPLETE;
                        else
                            -- I/O command
                            case opcode_v is
                                when IO_READ | IO_WRITE =>
                                    -- Assert media command - keep valid high until handshake
                                    media_cmd_valid <= '1';
                                    media_cmd_opcode <= opcode_v;
                                    -- LBA is in CDW10/11 (64-bit)
                                    media_cmd_lba <= lat_sqe.cdw11 & lat_sqe.cdw10;
                                    -- Count is in CDW12 (16-bit, 0-based)
                                    media_cmd_count <= lat_sqe.cdw12(15 downto 0);
                                    media_cmd_prp1 <= lat_sqe.prp1;
                                    media_cmd_prp2 <= lat_sqe.prp2;
                                    state <= ST_IO_WAIT;

                                when IO_WRITE_ZEROES =>
                                    -- Write Zeroes: map to erase at flash level
                                    media_cmd_valid <= '1';
                                    media_cmd_opcode <= opcode_v;
                                    media_cmd_lba <= lat_sqe.cdw11 & lat_sqe.cdw10;
                                    media_cmd_count <= lat_sqe.cdw12(15 downto 0);
                                    media_cmd_prp1 <= (others => '0');
                                    media_cmd_prp2 <= (others => '0');
                                    state <= ST_IO_WAIT;

                                when IO_DSM =>
                                    -- Dataset Management (TRIM): pass to media adapter
                                    media_cmd_valid <= '1';
                                    media_cmd_opcode <= opcode_v;
                                    media_cmd_lba <= (others => '0');
                                    media_cmd_count <= lat_sqe.cdw10(7 downto 0) & x"00";
                                    media_cmd_prp1 <= lat_sqe.prp1;
                                    media_cmd_prp2 <= lat_sqe.prp2;
                                    state <= ST_IO_WAIT;

                                when IO_FLUSH =>
                                    -- Flush is a no-op (no volatile cache)
                                    media_cmd_valid <= '0';
                                    cpl_status_r <= build_cqe_status(SCT_GENERIC, SC_SUCCESS, '0', '0');
                                    cpl_dw0_r <= (others => '0');
                                    state <= ST_COMPLETE;

                                when others =>
                                    -- Invalid opcode
                                    media_cmd_valid <= '0';
                                    cpl_status_r <= build_cqe_status(SCT_GENERIC, SC_INVALID_OPCODE, '0', '0');
                                    cpl_dw0_r <= (others => '0');
                                    state <= ST_COMPLETE;
                            end case;
                        end if;

                    when ST_ADMIN_WAIT =>
                        cmd_ready <= '0';
                        -- Keep admin_cmd_valid high until ready handshake completes
                        if admin_cmd_ready = '1' then
                            admin_cmd_valid <= '0';
                        end if;
                        -- Wait for completion from admin processor
                        if admin_cpl_valid = '1' then
                            cpl_status_r <= admin_cpl_status;
                            cpl_dw0_r <= admin_cpl_dw0;
                            state <= ST_COMPLETE;
                        elsif admin_cmd_deferred = '1' then
                            -- Deferred command (e.g. AER): no CQE posted
                            state <= ST_IDLE;
                        end if;

                    when ST_IO_WAIT =>
                        cmd_ready <= '0';
                        -- Keep media_cmd_valid high until ready handshake completes
                        if media_cmd_ready = '1' then
                            media_cmd_valid <= '0';
                        end if;
                        -- Wait for completion from media backend
                        if media_cpl_valid = '1' then
                            cpl_status_r <= media_cpl_status;
                            cpl_dw0_r <= (others => '0');
                            state <= ST_COMPLETE;
                        end if;

                    when ST_COMPLETE =>
                        -- Post completion
                        cmd_ready <= '0';
                        media_cmd_valid <= '0';
                        admin_cmd_valid <= '0';
                        cpl_req_valid <= '1';
                        cpl_req_cqid <= lat_cqid;
                        cpl_req_sqid <= lat_sqid;
                        cpl_req_cid <= lat_sqe.cid;
                        cpl_req_sqhd <= lat_sqhd;
                        cpl_req_status <= cpl_status_r;
                        cpl_req_dw0 <= cpl_dw0_r;
                        -- Stay in ST_COMPLETE - transition handled in ST_CPL_DONE

                        if cpl_req_ready = '1' then
                            state <= ST_IDLE;
                        end if;

                    when others =>
                        state <= ST_IDLE;

                end case;
            end if;
        end if;
    end process;

end architecture rtl;
