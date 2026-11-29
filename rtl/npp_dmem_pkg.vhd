-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- npp_dmem_pkg.vhd
-- Standard: VHDL-2008
-- NPP DMEM region constants and elaboration-time initialization
-- Pre-populates all NVMe identify/log/SMART data in 64KB DMEM

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.nvme_pkg.all;
use work.pci_nvme_pkg.all;

package npp_dmem_pkg is

    constant NPP_DMEM_SIZE_WORDS : positive := 16384;  -- 64KB = 16384 x 32-bit

    -- DMEM region base addresses (32-bit word addresses)
    constant DMEM_IDENT_CTRL_BASE : natural := 16#0000#;  -- 0x0000: 4KB
    constant DMEM_IDENT_NS_BASE   : natural := 16#0400#;  -- 0x0400: 4KB
    constant DMEM_NSID_LIST_BASE  : natural := 16#0800#;  -- 0x0800: 4KB
    constant DMEM_NS_ID_DESC_BASE : natural := 16#0C00#;  -- 0x0C00: 4KB
    constant DMEM_FW_SLOT_BASE    : natural := 16#1000#;  -- 0x1000: 512B
    constant DMEM_ERRLOG_BASE     : natural := 16#1080#;  -- 0x1080: 512B
    constant DMEM_SMART_WS_BASE   : natural := 16#1100#;  -- 0x1100: 512B
    constant DMEM_CSE_LOG_BASE    : natural := 16#1180#;  -- 0x1180: 4KB (CSE log)

    constant DMEM_ERRLOG_ENTRIES     : natural := 8;
    constant DMEM_ERRLOG_ENTRY_WORDS : natural := 16; -- 64 bytes per entry

    type dmem_t is array (0 to NPP_DMEM_SIZE_WORDS-1) of std_logic_vector(31 downto 0);

    function init_npp_dmem(
        lba_data_size_log2 : natural := 9;      -- LBADS: 9=512B, 12=4KB
        media_sectors      : positive := 2048    -- Total LBA count
    ) return dmem_t;

end package npp_dmem_pkg;

package body npp_dmem_pkg is

    -- Helper: write a 128-bit value into 4 consecutive 32-bit DMEM words (LE)
    procedure write_qword(
        variable mem  : inout dmem_t;
        base_word     : natural;
        data          : std_logic_vector(127 downto 0)
    ) is
    begin
        mem(base_word)     := data(31 downto 0);
        mem(base_word + 1) := data(63 downto 32);
        mem(base_word + 2) := data(95 downto 64);
        mem(base_word + 3) := data(127 downto 96);
    end procedure;

    -- Helper: write one byte at a byte offset from base_word (LE byte lanes)
    procedure write_byte(
        variable mem  : inout dmem_t;
        base_word     : natural;
        byte_offset   : natural;
        data          : std_logic_vector(7 downto 0)
    ) is
        constant w    : natural := base_word + byte_offset / 4;
        constant lane : natural := byte_offset mod 4;
    begin
        mem(w)(lane * 8 + 7 downto lane * 8) := data;
    end procedure;

    -- Helper: write an ASCII string into a field of field_len bytes at
    -- byte_offset, padded with pad (NVMe: spaces for SN/MN/FR, NUL for NQN)
    procedure write_ascii(
        variable mem  : inout dmem_t;
        base_word     : natural;
        byte_offset   : natural;
        field_len     : natural;
        s             : string;
        pad           : character := ' '
    ) is
    begin
        for i in 0 to field_len - 1 loop
            if i < s'length then
                write_byte(mem, base_word, byte_offset + i,
                           std_logic_vector(to_unsigned(character'pos(s(s'low + i)), 8)));
            else
                write_byte(mem, base_word, byte_offset + i,
                           std_logic_vector(to_unsigned(character'pos(pad), 8)));
            end if;
        end loop;
    end procedure;

    function init_npp_dmem(
        lba_data_size_log2 : natural := 9;
        media_sectors      : positive := 2048
    ) return dmem_t is
        variable mem : dmem_t := (others => (others => '0'));
        variable tmp : std_logic_vector(127 downto 0);
        variable nsze_val : std_logic_vector(63 downto 0);
        variable nvmcap_val : std_logic_vector(63 downto 0);
    begin
        -----------------------------------------------------------------------
        -- IDENT_CTRL (4KB = 256 x 128-bit = 1024 words at 0x0000)
        -----------------------------------------------------------------------
        -- rom(4): RAB, MDTS, CNTLID (bytes 72-79; FR bytes 64-71 written below)
        tmp := (others => '0');
        tmp(71 downto 64) := IDENT_CTRL_RAB;
        tmp(111 downto 104) := IDENT_CTRL_MDTS;
        tmp(127 downto 112) := IDENT_CTRL_CNTLID;
        write_qword(mem, DMEM_IDENT_CTRL_BASE + 4*4, tmp);

        -- Bytes 0-1 VID, 2-3 SSVID: same IDs as the PCI config space
        write_byte(mem, DMEM_IDENT_CTRL_BASE, 0, NVME_VENDOR_ID(7 downto 0));
        write_byte(mem, DMEM_IDENT_CTRL_BASE, 1, NVME_VENDOR_ID(15 downto 8));
        write_byte(mem, DMEM_IDENT_CTRL_BASE, 2, NVME_SUBSYS_VENDOR(7 downto 0));
        write_byte(mem, DMEM_IDENT_CTRL_BASE, 3, NVME_SUBSYS_VENDOR(15 downto 8));
        -- Bytes 4-23 SN, 24-63 MN, 64-71 FR (ASCII, space padded)
        write_ascii(mem, DMEM_IDENT_CTRL_BASE, 4, 20, "CT-NVMe-Ctrl");
        write_ascii(mem, DMEM_IDENT_CTRL_BASE, 24, 40, "CoreTensor NVMe");
        write_ascii(mem, DMEM_IDENT_CTRL_BASE, 64, 8, "1.0.0");

        -- rom(5): VER = NVMe 1.3.0
        tmp := (others => '0');
        tmp(31 downto 0) := NVME_VERSION;
        write_qword(mem, DMEM_IDENT_CTRL_BASE + 5*4, tmp);

        -- rom(16): OACS, ACL, AERL, FRMW, LPA, ELPE, ONCS
        tmp := (others => '0');
        tmp(15 downto 0)  := IDENT_CTRL_OACS;
        tmp(23 downto 16) := IDENT_CTRL_ACL;
        tmp(31 downto 24) := IDENT_CTRL_AERL;
        tmp(39 downto 32) := IDENT_CTRL_FRMW;
        tmp(47 downto 40) := x"02"; -- LPA: bit 1 = CSE log supported
        tmp(55 downto 48) := x"07"; -- ELPE: 8 error log entries (0-based)
        tmp(79 downto 64) := IDENT_CTRL_ONCS;
        write_qword(mem, DMEM_IDENT_CTRL_BASE + 16*4, tmp);

        -- rom(32): SQES, CQES, NN
        tmp := (others => '0');
        tmp(7 downto 0)   := IDENT_CTRL_SQES;
        tmp(15 downto 8)  := IDENT_CTRL_CQES;
        tmp(63 downto 32) := IDENT_CTRL_NN;
        write_qword(mem, DMEM_IDENT_CTRL_BASE + 32*4, tmp);

        -- Bytes 768-1023: SUBNQN (ASCII, NUL padded)
        write_ascii(mem, DMEM_IDENT_CTRL_BASE, 768, 256,
                    "nqn.2026-11.com.coretensor:nvme:1", NUL);

        -- rom(128): PSD0
        tmp := (others => '0');
        tmp(15 downto 0) := IDENT_CTRL_PSD0_MP;
        write_qword(mem, DMEM_IDENT_CTRL_BASE + 128*4, tmp);

        -----------------------------------------------------------------------
        -- IDENT_NS (4KB = 256 x 128-bit = 1024 words at 0x0400)
        -----------------------------------------------------------------------
        -- NSZE and NCAP (use media_sectors parameter)
        nsze_val := std_logic_vector(to_unsigned(media_sectors, 64));
        tmp := (others => '0');
        tmp(63 downto 0) := nsze_val;       -- NSZE (bytes 0-7)
        tmp(127 downto 64) := nsze_val;     -- NCAP (bytes 8-15)
        write_qword(mem, DMEM_IDENT_NS_BASE + 0*4, tmp);
        -- NUSE + FLBAS
        tmp := (others => '0');
        tmp(31 downto 0) := nsze_val(31 downto 0);  -- NUSE
        tmp(23 downto 16) := x"00";  -- FLBAS byte 26
        write_qword(mem, DMEM_IDENT_NS_BASE + 1*4, tmp);
        -- EUI64
        tmp := (others => '0');
        tmp(127 downto 64) := x"4354000000000001";  -- "CT" + 1
        write_qword(mem, DMEM_IDENT_NS_BASE + 7*4, tmp);
        -- NLBAF, LBAF0 (use lba_data_size_log2 for LBADS)
        tmp := (others => '0');
        tmp(23 downto 16) := std_logic_vector(to_unsigned(lba_data_size_log2, 8));
        write_qword(mem, DMEM_IDENT_NS_BASE + 8*4, tmp);
        -- NVMCAP (bytes 280-295): media_sectors * 2^lba_data_size_log2
        -- Byte 280 is at 128-bit word 17, byte offset 8 (bits 71:64)
        nvmcap_val := std_logic_vector(
            shift_left(to_unsigned(media_sectors, 64), lba_data_size_log2));
        tmp := (others => '0');
        tmp(95 downto 64) := nvmcap_val(31 downto 0);   -- NVMCAP low 32
        tmp(127 downto 96) := nvmcap_val(63 downto 32);  -- NVMCAP high 32
        write_qword(mem, DMEM_IDENT_NS_BASE + 17*4, tmp);

        -----------------------------------------------------------------------
        -- NSID_LIST (4KB at 0x0800)
        -----------------------------------------------------------------------
        tmp := (others => '0');
        tmp(31 downto 0) := x"00000001";
        write_qword(mem, DMEM_NSID_LIST_BASE, tmp);

        -----------------------------------------------------------------------
        -- NS_ID_DESC (4KB at 0x0C00)
        -----------------------------------------------------------------------
        tmp := (others => '0');
        tmp(7 downto 0)    := x"03";   -- NIDT = UUID
        tmp(15 downto 8)   := x"10";   -- NIDL = 16
        tmp(127 downto 32) := x"00000000000000000000" & x"0001";
        write_qword(mem, DMEM_NS_ID_DESC_BASE, tmp);
        tmp := (others => '0');
        tmp(31 downto 0) := x"00000001";
        write_qword(mem, DMEM_NS_ID_DESC_BASE + 1*4, tmp);

        -----------------------------------------------------------------------
        -- FW_SLOT (512B at 0x1000)
        -----------------------------------------------------------------------
        tmp := (others => '0');
        tmp(7 downto 0) := x"01";  -- AFI = slot 1 active
        tmp(127 downto 64) := x"2020302E302E3100";  -- "1.0.0   " (LE)
        write_qword(mem, DMEM_FW_SLOT_BASE, tmp);

        -----------------------------------------------------------------------
        -- SMART workspace (512B at 0x1100)
        -- Pre-populate static fields; dynamic counters updated by microcode
        -----------------------------------------------------------------------
        -- Word 0 (bytes 0-15): Critical Warning(0) | Temperature | Spare | Threshold
        tmp := (others => '0');
        tmp(15 downto 8)  := SMART_TEMPERATURE(7 downto 0);
        tmp(23 downto 16) := SMART_TEMPERATURE(15 downto 8);
        tmp(31 downto 24) := SMART_AVAIL_SPARE;
        tmp(39 downto 32) := SMART_SPARE_THRESH;
        write_qword(mem, DMEM_SMART_WS_BASE, tmp);

        -----------------------------------------------------------------------
        -- Commands Supported & Effects Log (4KB at 0x1180)
        -- Admin commands: dwords 0-255, I/O commands: dwords 256-511
        -- Each entry: bit 0 = CSUPP, bit 1 = LBCC, bit 2 = NCC, bit 3 = NIC
        -----------------------------------------------------------------------
        -- Admin: Delete SQ (0x00) - CSUPP
        mem(DMEM_CSE_LOG_BASE + 16#00#) := x"00000001";
        -- Admin: Create SQ (0x01) - CSUPP
        mem(DMEM_CSE_LOG_BASE + 16#01#) := x"00000001";
        -- Admin: Get Log Page (0x02) - CSUPP
        mem(DMEM_CSE_LOG_BASE + 16#02#) := x"00000001";
        -- Admin: Delete CQ (0x04) - CSUPP
        mem(DMEM_CSE_LOG_BASE + 16#04#) := x"00000001";
        -- Admin: Create CQ (0x05) - CSUPP
        mem(DMEM_CSE_LOG_BASE + 16#05#) := x"00000001";
        -- Admin: Identify (0x06) - CSUPP
        mem(DMEM_CSE_LOG_BASE + 16#06#) := x"00000001";
        -- Admin: Abort (0x08) - CSUPP
        mem(DMEM_CSE_LOG_BASE + 16#08#) := x"00000001";
        -- Admin: Set Features (0x09) - CSUPP
        mem(DMEM_CSE_LOG_BASE + 16#09#) := x"00000001";
        -- Admin: Get Features (0x0A) - CSUPP
        mem(DMEM_CSE_LOG_BASE + 16#0A#) := x"00000001";
        -- Admin: Async Event Request (0x0C) - CSUPP
        mem(DMEM_CSE_LOG_BASE + 16#0C#) := x"00000001";

        -- I/O: Flush (0x00) - CSUPP
        mem(DMEM_CSE_LOG_BASE + 256 + 16#00#) := x"00000001";
        -- I/O: Write (0x01) - CSUPP | LBCC
        mem(DMEM_CSE_LOG_BASE + 256 + 16#01#) := x"00000003";
        -- I/O: Read (0x02) - CSUPP
        mem(DMEM_CSE_LOG_BASE + 256 + 16#02#) := x"00000001";
        -- I/O: Write Zeroes (0x08) - CSUPP | LBCC
        mem(DMEM_CSE_LOG_BASE + 256 + 16#08#) := x"00000003";
        -- I/O: Dataset Management (0x09) - CSUPP | LBCC
        mem(DMEM_CSE_LOG_BASE + 256 + 16#09#) := x"00000003";

        return mem;
    end function;

end package body npp_dmem_pkg;
