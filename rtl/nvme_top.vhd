-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- nvme_top.vhd
-- Standard: VHDL-2008
-- NVMe 1.3 Controller Top-level integrator
-- Reference: NVM Express Base Specification 1.3c

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.nvme_pkg.all;
use work.nvme_regs_pkg.all;
use work.flash_pkg.all;
use work.flash_ftl_pkg.all;
use work.axi4lite_pkg.all;
use work.axi_dma_pkg.all;
use work.axi4_pkg.all;
use work.safe_numeric_pkg.all;

entity nvme_top is
    generic (
        -- Media size in sectors (LBA count)
        MEDIA_SECTORS       : positive := 2048;
        -- Set true for synthesis to use hardware-appropriate timeouts
        SYNTHESIS           : boolean := false;
        -- Flash PHY selection
        FLASH_PHY_TYPE      : flash_phy_type_t := PHY_RAM;
        -- FTL enable (false = direct pass-through, for NOR flash validation)
        ENABLE_FTL          : boolean := true;
        -- Flash geometry
        FLASH_PAGE_SIZE     : positive := 4096;
        FLASH_PAGES_PER_BLK : positive := 64;
        FLASH_SECTOR_SIZE   : positive := 512;
        -- QSPI-specific
        QSPI_CLK_DIV        : natural := 6;
        FLASH_OFFSET         : natural := 16#400000#;
        -- NVMe LBA data size log2 (9=512B, 12=4KB)
        LBA_DATA_SIZE_LOG2   : natural := 9;
        -- NPP DMEM size (words); default matches npp_dmem_pkg
        NPP_DMEM_SIZE        : positive := 16384
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- PCIe configuration interface (flat signals)
        cfg_addr        : in  std_logic_vector(7 downto 0);
        cfg_wdata       : in  std_logic_vector(31 downto 0);
        cfg_wen         : in  std_logic;
        cfg_be          : in  std_logic_vector(3 downto 0);
        cfg_rdata       : out std_logic_vector(31 downto 0);
        cfg_ren         : in  std_logic;

        -- BAR0 MMIO interface (simple register access)
        reg_addr        : in  std_logic_vector(15 downto 0);
        reg_wdata       : in  std_logic_vector(31 downto 0);
        reg_wen         : in  std_logic;
        reg_be          : in  std_logic_vector(3 downto 0);
        reg_rdata       : out std_logic_vector(31 downto 0);
        reg_ren         : in  std_logic;

        -- AXI4 master (DMA)
        m_axi_awaddr    : out std_logic_vector(63 downto 0);
        m_axi_awlen     : out std_logic_vector(7 downto 0);
        m_axi_awsize    : out std_logic_vector(2 downto 0);
        m_axi_awburst   : out std_logic_vector(1 downto 0);
        m_axi_awvalid   : out std_logic;
        m_axi_awready   : in  std_logic;

        m_axi_wdata     : out std_logic_vector(127 downto 0);
        m_axi_wstrb     : out std_logic_vector(15 downto 0);
        m_axi_wlast     : out std_logic;
        m_axi_wvalid    : out std_logic;
        m_axi_wready    : in  std_logic;

        m_axi_bresp     : in  std_logic_vector(1 downto 0);
        m_axi_bvalid    : in  std_logic;
        m_axi_bready    : out std_logic;

        m_axi_araddr    : out std_logic_vector(63 downto 0);
        m_axi_arlen     : out std_logic_vector(7 downto 0);
        m_axi_arsize    : out std_logic_vector(2 downto 0);
        m_axi_arburst   : out std_logic_vector(1 downto 0);
        m_axi_arvalid   : out std_logic;
        m_axi_arready   : in  std_logic;

        m_axi_rdata     : in  std_logic_vector(127 downto 0);
        m_axi_rresp     : in  std_logic_vector(1 downto 0);
        m_axi_rlast     : in  std_logic;
        m_axi_rvalid    : in  std_logic;
        m_axi_rready    : out std_logic;

        -- AXI4-Lite master (MSI-X writes)
        msi_axi_awaddr  : out std_logic_vector(63 downto 0);
        msi_axi_awvalid : out std_logic;
        msi_axi_awready : in  std_logic;

        msi_axi_wdata   : out std_logic_vector(31 downto 0);
        msi_axi_wstrb   : out std_logic_vector(3 downto 0);
        msi_axi_wvalid  : out std_logic;
        msi_axi_wready  : in  std_logic;

        msi_axi_bresp   : in  std_logic_vector(1 downto 0);
        msi_axi_bvalid  : in  std_logic;
        msi_axi_bready  : out std_logic;

        -- Legacy INTx interrupt (active when MSI-X disabled)
        intx_irq        : out std_logic;

        -- QSPI NOR flash signals (active when FLASH_PHY_TYPE = PHY_QSPI)
        spi_sclk        : out std_logic;
        spi_cs_n        : out std_logic;
        spi_io_o        : out std_logic_vector(3 downto 0);
        spi_io_i        : in  std_logic_vector(3 downto 0) := "0000";
        spi_io_t        : out std_logic_vector(3 downto 0)
    );
end entity nvme_top;

architecture rtl of nvme_top is

    -- Select enable timeout: ~20s at 24MHz for synthesis, 256 cycles for sim
    -- Max VHDL positive = 2^31-1 = 2,147,483,647
    function select_timeout(syn : boolean) return positive is
    begin
        if syn then return 480_000_000;  -- 20s @ 24MHz
        else return 256; end if;
    end function;

    constant ENABLE_TIMEOUT_VAL : positive := select_timeout(SYNTHESIS);

    ---------------------------------------------------------------------------
    -- Reset Synchronizer (2FF for metastability protection)
    ---------------------------------------------------------------------------
    signal rst_sync_ff1     : std_logic := '1';
    signal rst_sync_ff2     : std_logic := '1';
    signal rst_sync         : std_logic := '1';

    -- PCIe config outputs
    signal bus_master_en    : std_logic := '0';
    signal msix_enable      : std_logic := '0';
    signal msix_func_mask   : std_logic := '0';
    signal irq_pending      : std_logic := '0';

    -- MMIO registers interface
    signal mmio_rdata       : std_logic_vector(31 downto 0) := (others => '0');
    signal mmio_cc_en       : std_logic := '0';
    signal mmio_cc_shn      : std_logic_vector(1 downto 0) := (others => '0');
    signal mmio_cc_mps      : std_logic_vector(3 downto 0) := (others => '0');
    signal mmio_cc_iosqes   : std_logic_vector(3 downto 0) := (others => '0');
    signal mmio_cc_iocqes   : std_logic_vector(3 downto 0) := (others => '0');
    signal mmio_aqa_asqs    : std_logic_vector(11 downto 0) := (others => '0');
    signal mmio_aqa_acqs    : std_logic_vector(11 downto 0) := (others => '0');
    signal mmio_asq_addr    : std_logic_vector(63 downto 0) := (others => '0');
    signal mmio_acq_addr    : std_logic_vector(63 downto 0) := (others => '0');

    -- FSM interface
    signal fsm_csts_rdy     : std_logic := '0';
    signal fsm_csts_cfs     : std_logic := '0';
    signal fsm_csts_shst    : std_logic_vector(1 downto 0) := (others => '0');
    signal fsm_ctrl_enabled : std_logic := '0';
    signal fsm_init_admin   : std_logic := '0';
    signal fsm_drain_queues : std_logic := '0';
    signal queues_drained   : std_logic := '0';
    signal exec_cmd_idle    : std_logic := '0';

    -- Fatal error aggregation
    -- bit 0: npp watchdog (Fix 8)
    -- bit 1: AXI error (Fix 9)
    -- bit 2-3: reserved
    signal fatal_error_sources : std_logic_vector(3 downto 0) := (others => '0');
    signal fatal_error         : std_logic := '0';

    -- NPP watchdog: detect stuck admin pipeline
    signal npp_watchdog      : unsigned(23 downto 0) := (others => '0');
    constant NPP_WATCHDOG_LIMIT : unsigned(23 downto 0) := x"FFFFFF"; -- ~16M cycles

    -- AXI error from DMA arbiter
    signal dma_axi_error     : std_logic := '0';

    -- Doorbell interface
    signal db_rdata         : std_logic_vector(31 downto 0) := (others => '0');
    signal db_sq_tail       : std_logic_vector(16*NVME_TOTAL_QUEUES-1 downto 0) := (others => '0');
    signal db_cq_head       : std_logic_vector(16*NVME_TOTAL_QUEUES-1 downto 0) := (others => '0');
    signal db_sq_tail_upd   : std_logic_vector(NVME_TOTAL_QUEUES-1 downto 0) := (others => '0');
    signal db_cq_head_upd   : std_logic_vector(NVME_TOTAL_QUEUES-1 downto 0) := (others => '0');

    -- Queue manager interface
    signal sq_has_work      : std_logic_vector(NVME_TOTAL_QUEUES-1 downto 0) := (others => '0');

    -- Queue manager - create/delete SQ
    signal qmgr_create_sq_valid : std_logic := '0';
    signal qmgr_create_sq_qid   : std_logic_vector(15 downto 0) := (others => '0');
    signal qmgr_create_sq_base  : std_logic_vector(63 downto 0) := (others => '0');
    signal qmgr_create_sq_size  : std_logic_vector(15 downto 0) := (others => '0');
    signal qmgr_create_sq_cqid  : std_logic_vector(15 downto 0) := (others => '0');
    signal qmgr_create_sq_done  : std_logic := '0';
    signal qmgr_create_sq_status: std_logic_vector(15 downto 0) := (others => '0');

    signal qmgr_delete_sq_valid : std_logic := '0';
    signal qmgr_delete_sq_qid   : std_logic_vector(15 downto 0) := (others => '0');
    signal qmgr_delete_sq_done  : std_logic := '0';
    signal qmgr_delete_sq_status: std_logic_vector(15 downto 0) := (others => '0');

    -- Queue manager - create/delete CQ
    signal qmgr_create_cq_valid : std_logic := '0';
    signal qmgr_create_cq_qid   : std_logic_vector(15 downto 0) := (others => '0');
    signal qmgr_create_cq_base  : std_logic_vector(63 downto 0) := (others => '0');
    signal qmgr_create_cq_size  : std_logic_vector(15 downto 0) := (others => '0');
    signal qmgr_create_cq_iv    : std_logic_vector(15 downto 0) := (others => '0');
    signal qmgr_create_cq_ien   : std_logic := '0';
    signal qmgr_create_cq_done  : std_logic := '0';
    signal qmgr_create_cq_status: std_logic_vector(15 downto 0) := (others => '0');

    signal qmgr_delete_cq_valid : std_logic := '0';
    signal qmgr_delete_cq_qid   : std_logic_vector(15 downto 0) := (others => '0');
    signal qmgr_delete_cq_done  : std_logic := '0';
    signal qmgr_delete_cq_status: std_logic_vector(15 downto 0) := (others => '0');

    -- Queue manager - SQ lookup
    signal sq_lookup_qid    : std_logic_vector(3 downto 0) := (others => '0');
    signal sq_lookup_valid  : std_logic := '0';
    signal sq_lookup_base   : std_logic_vector(63 downto 0) := (others => '0');
    signal sq_lookup_size   : std_logic_vector(15 downto 0) := (others => '0');
    signal sq_lookup_head   : std_logic_vector(15 downto 0) := (others => '0');
    signal sq_lookup_tail   : std_logic_vector(15 downto 0) := (others => '0');
    signal sq_lookup_cqid   : std_logic_vector(15 downto 0) := (others => '0');

    -- Queue manager - CQ lookup
    signal cq_lookup_qid    : std_logic_vector(3 downto 0) := (others => '0');
    signal cq_lookup_valid  : std_logic := '0';
    signal cq_lookup_base   : std_logic_vector(63 downto 0) := (others => '0');
    signal cq_lookup_size   : std_logic_vector(15 downto 0) := (others => '0');
    signal cq_lookup_head   : std_logic_vector(15 downto 0) := (others => '0');
    signal cq_lookup_tail   : std_logic_vector(15 downto 0) := (others => '0');
    signal cq_lookup_phase  : std_logic := '0';
    signal cq_lookup_iv     : std_logic_vector(15 downto 0) := (others => '0');
    signal cq_lookup_ien    : std_logic := '0';

    -- Queue manager - head/tail updates
    signal sq_head_update_qid : std_logic_vector(3 downto 0) := (others => '0');
    signal sq_head_update_val : std_logic_vector(15 downto 0) := (others => '0');
    signal sq_head_update_en  : std_logic := '0';
    signal cq_tail_update_qid : std_logic_vector(3 downto 0) := (others => '0');
    signal cq_tail_update_val : std_logic_vector(15 downto 0) := (others => '0');
    signal cq_tail_update_en  : std_logic := '0';
    signal cq_phase_toggle_qid: std_logic_vector(3 downto 0) := (others => '0');
    signal cq_phase_toggle_en : std_logic := '0';

    -- Command fetch interface
    signal fetch_cmd_valid  : std_logic := '0';
    signal fetch_cmd_sqid   : std_logic_vector(15 downto 0) := (others => '0');
    signal fetch_cmd_cqid   : std_logic_vector(15 downto 0) := (others => '0');
    signal fetch_cmd_sqe    : nvme_sqe_t := (
        opc => (others => '0'), fuse => (others => '0'), psdt => (others => '0'),
        cid => (others => '0'), nsid => (others => '0'), mptr => (others => '0'),
        prp1 => (others => '0'), prp2 => (others => '0'),
        cdw10 => (others => '0'), cdw11 => (others => '0'), cdw12 => (others => '0'),
        cdw13 => (others => '0'), cdw14 => (others => '0'), cdw15 => (others => '0'));
    signal fetch_cmd_ready  : std_logic := '0';

    -- Command exec completion interface
    signal exec_cpl_valid   : std_logic := '0';
    signal exec_cpl_cqid    : std_logic_vector(15 downto 0) := (others => '0');
    signal exec_cpl_sqid    : std_logic_vector(15 downto 0) := (others => '0');
    signal exec_cpl_cid     : std_logic_vector(15 downto 0) := (others => '0');
    signal exec_cpl_sqhd    : std_logic_vector(15 downto 0) := (others => '0');
    signal exec_cpl_status  : std_logic_vector(14 downto 0) := (others => '0');
    signal exec_cpl_dw0     : std_logic_vector(31 downto 0) := (others => '0');
    signal exec_cpl_ready   : std_logic := '0';

    -- Admin processor interface
    signal admin_cmd_valid  : std_logic := '0';
    signal admin_cmd_sqe    : nvme_sqe_t := (
        opc => (others => '0'), fuse => (others => '0'), psdt => (others => '0'),
        cid => (others => '0'), nsid => (others => '0'), mptr => (others => '0'),
        prp1 => (others => '0'), prp2 => (others => '0'),
        cdw10 => (others => '0'), cdw11 => (others => '0'), cdw12 => (others => '0'),
        cdw13 => (others => '0'), cdw14 => (others => '0'), cdw15 => (others => '0'));
    signal admin_cmd_ready  : std_logic := '0';
    signal admin_cpl_valid  : std_logic := '0';
    signal admin_cpl_status : std_logic_vector(14 downto 0) := (others => '0');
    signal admin_cpl_dw0    : std_logic_vector(31 downto 0) := (others => '0');

    -- Admin-to-queue-manager interface
    signal admin_qmgr_create_sq : std_logic := '0';
    signal admin_qmgr_create_cq : std_logic := '0';
    signal admin_qmgr_delete_sq : std_logic := '0';
    signal admin_qmgr_delete_cq : std_logic := '0';
    signal admin_qmgr_qid       : std_logic_vector(3 downto 0) := (others => '0');
    signal admin_qmgr_size      : std_logic_vector(15 downto 0) := (others => '0');
    signal admin_qmgr_base      : std_logic_vector(63 downto 0) := (others => '0');
    signal admin_qmgr_cqid      : std_logic_vector(3 downto 0) := (others => '0');
    signal admin_qmgr_iv        : std_logic_vector(3 downto 0) := (others => '0');
    signal admin_qmgr_ready     : std_logic := '0';
    signal admin_qmgr_error     : std_logic := '0';

    -- Media backend interface (NVMe side)
    signal media_cmd_valid  : std_logic := '0';
    signal media_cmd_opcode : std_logic_vector(7 downto 0) := (others => '0');
    signal media_cmd_lba    : std_logic_vector(63 downto 0) := (others => '0');
    signal media_cmd_count  : std_logic_vector(15 downto 0) := (others => '0');
    signal media_cmd_prp1   : std_logic_vector(63 downto 0) := (others => '0');
    signal media_cmd_prp2   : std_logic_vector(63 downto 0) := (others => '0');
    signal media_cmd_ready  : std_logic := '0';
    signal media_cpl_valid  : std_logic := '0';
    signal media_cpl_status : std_logic_vector(14 downto 0) := (others => '0');

    -- FTL interface records (replaces 14 loose blk_* signals)
    signal ftl_log_m : blk_master_t := BLK_MASTER_INIT;  -- media_adapter -> FTL
    signal ftl_log_s : blk_slave_t  := BLK_SLAVE_INIT;   -- FTL -> media_adapter
    signal ftl_phy_m : blk_master_t := BLK_MASTER_INIT;  -- FTL -> flash_ctrl
    signal ftl_phy_s : blk_slave_t  := BLK_SLAVE_INIT;   -- flash_ctrl -> FTL

    -- DMA interface for adapter
    signal adp_dma_rd_req   : std_logic := '0';
    signal adp_dma_rd_addr  : std_logic_vector(63 downto 0) := (others => '0');
    signal adp_dma_rd_len   : std_logic_vector(8 downto 0) := (others => '0');
    signal adp_dma_rd_ready : std_logic := '0';
    signal adp_dma_rd_data  : std_logic_vector(127 downto 0) := (others => '0');
    signal adp_dma_rd_valid : std_logic := '0';
    signal adp_dma_rd_last  : std_logic := '0';
    signal adp_dma_wr_req   : std_logic := '0';
    signal adp_dma_wr_addr  : std_logic_vector(63 downto 0) := (others => '0');
    signal adp_dma_wr_len   : std_logic_vector(8 downto 0) := (others => '0');
    signal adp_dma_wr_ready : std_logic := '0';
    signal adp_dma_wr_data  : std_logic_vector(127 downto 0) := (others => '0');
    signal adp_dma_wr_valid : std_logic := '0';
    signal adp_dma_wr_last  : std_logic := '0';
    signal adp_dma_rd_data_ready : std_logic := '0';
    signal adp_dma_wr_data_ready : std_logic := '0';

    -- MSI-X table access
    signal msix_tbl_addr    : std_logic_vector(7 downto 0) := (others => '0');
    signal msix_tbl_wr_en   : std_logic := '0';
    signal msix_tbl_wr_data : std_logic_vector(31 downto 0) := (others => '0');
    signal msix_tbl_rd_data : std_logic_vector(31 downto 0) := (others => '0');
    signal msix_pba_rd_data : std_logic_vector(31 downto 0) := (others => '0');

    -- IRQ signals
    signal irq_req          : std_logic_vector(8 downto 0) := (others => '0');
    signal irq_ack          : std_logic_vector(8 downto 0) := (others => '0');

    -- MSI-X engine AXI-Lite bridge (record <-> flat ports)
    signal msi_m_axi_out    : axi4lite_master_out_t;
    signal msi_m_axi_in     : axi4lite_master_in_t;

    -- Identify DMA signals (from admin processor)
    signal admin_ident_dma_valid : std_logic := '0';
    signal admin_ident_dma_addr  : std_logic_vector(63 downto 0) := (others => '0');
    signal admin_ident_max_idx   : std_logic_vector(7 downto 0) := (others => '0');
    signal admin_ident_dma_ready : std_logic := '0';
    signal admin_ident_dma_done  : std_logic := '0';

    -- DMEM read port signals (npp_core <-> nvme_ident_dma)
    signal dmem_ext_rd_addr      : std_logic_vector(13 downto 0) := (others => '0');
    signal dmem_ext_rd_data      : std_logic_vector(127 downto 0) := (others => '0');
    signal dmem_dma_base         : std_logic_vector(13 downto 0) := (others => '0');

    -- Identify DMA writer to arbiter signals
    signal ident_dma_req_valid   : std_logic := '0';
    signal ident_dma_req_addr    : std_logic_vector(63 downto 0) := (others => '0');
    signal ident_dma_req_len     : std_logic_vector(8 downto 0) := (others => '0');
    signal ident_dma_req_ready   : std_logic := '0';
    signal ident_dma_data_valid  : std_logic := '0';
    signal ident_dma_data        : std_logic_vector(127 downto 0) := (others => '0');
    signal ident_dma_data_last   : std_logic := '0';
    signal ident_dma_data_ready  : std_logic := '0';
    signal ident_dma_bresp_valid : std_logic := '0';
    signal ident_dma_bresp_error : std_logic := '0';
    signal ident_dma_bresp_ready : std_logic := '0';
    signal ident_dma_done_error  : std_logic := '0';

    -- DMA arbiter array + AXI record signals (3R + 3W)
    signal arb_rd_req_a  : dma_rd_req_array_t(0 to 2)  := (others => DMA_RD_REQ_INIT);
    signal arb_rd_resp_a : dma_rd_resp_array_t(0 to 2);
    signal arb_wr_req_a  : dma_wr_req_array_t(0 to 2)  := (others => DMA_WR_REQ_INIT);
    signal arb_wr_data_a : dma_wr_data_array_t(0 to 2) := (others => DMA_WR_DATA_INIT);
    signal arb_wr_resp_a : dma_wr_resp_array_t(0 to 2);
    signal arb_axi_out   : axi4_m2s_t;
    signal arb_axi_in    : axi4_s2m_t;

    -- Completion writer bresp signals (from arbiter)
    signal cpl_dma_bresp_valid   : std_logic := '0';
    signal cpl_dma_bresp_error   : std_logic := '0';
    signal cpl_dma_bresp_ready   : std_logic := '1';  -- Always accept

    -- Data write bresp signals (from arbiter)
    signal data_wr_bresp_valid   : std_logic := '0';
    signal data_wr_bresp_error   : std_logic := '0';
    signal data_wr_bresp_ready   : std_logic := '1';  -- Always accept

    -- NPP core status
    signal admin_cmd_deferred : std_logic := '0';

    -- AER signals
    signal aer_events         : std_logic_vector(7 downto 0) := (others => '0');
    signal feat_temp_thresh   : std_logic_vector(15 downto 0) := (others => '0');
    signal aer_cpl_valid      : std_logic := '0';
    signal aer_cpl_cid        : std_logic_vector(15 downto 0) := (others => '0');
    signal aer_cpl_dw0        : std_logic_vector(31 downto 0) := (others => '0');
    signal cnt_errors_prev    : std_logic_vector(31 downto 0) := (others => '0');

    -- Error log capture signals
    signal err_capture_valid  : std_logic := '0';
    signal err_capture_count  : std_logic_vector(63 downto 0) := (others => '0');
    signal err_capture_sqid   : std_logic_vector(15 downto 0) := (others => '0');
    signal err_capture_cid    : std_logic_vector(15 downto 0) := (others => '0');
    signal err_capture_status : std_logic_vector(15 downto 0) := (others => '0');
    signal err_capture_lba    : std_logic_vector(63 downto 0) := (others => '0');
    signal err_capture_nsid   : std_logic_vector(31 downto 0) := (others => '0');
    signal err_count_total    : unsigned(63 downto 0) := (others => '0');

    -- Latched I/O command fields (from nvme_cmd_exec)
    signal exec_io_lat_sqid   : std_logic_vector(15 downto 0) := (others => '0');
    signal exec_io_lat_cid    : std_logic_vector(15 downto 0) := (others => '0');
    signal exec_io_lat_lba    : std_logic_vector(63 downto 0) := (others => '0');
    signal exec_io_lat_nsid   : std_logic_vector(31 downto 0) := (others => '0');

    -- Hardware counters (internal)
    signal cnt_rd_cmds        : std_logic_vector(31 downto 0) := (others => '0');
    signal cnt_wr_cmds        : std_logic_vector(31 downto 0) := (others => '0');
    signal cnt_data_units_read  : std_logic_vector(31 downto 0) := (others => '0');
    signal cnt_data_units_written : std_logic_vector(31 downto 0) := (others => '0');
    signal cnt_errors         : std_logic_vector(31 downto 0) := (others => '0');
    signal cnt_media_errors   : std_logic_vector(31 downto 0) := (others => '0');

    -- Command fetch DMA interface
    signal fetch_dma_req_valid  : std_logic := '0';
    signal fetch_dma_req_addr   : std_logic_vector(63 downto 0) := (others => '0');
    signal fetch_dma_req_len    : std_logic_vector(5 downto 0) := (others => '0');
    signal fetch_dma_req_ready  : std_logic := '0';
    signal fetch_dma_data_valid : std_logic := '0';
    signal fetch_dma_data       : std_logic_vector(127 downto 0) := (others => '0');
    signal fetch_dma_data_last  : std_logic := '0';
    signal fetch_dma_data_ready : std_logic := '0';

    -- Completion writer DMA interface
    signal cpl_dma_req_valid    : std_logic := '0';
    signal cpl_dma_req_addr     : std_logic_vector(63 downto 0) := (others => '0');
    signal cpl_dma_req_len      : std_logic_vector(5 downto 0) := (others => '0');
    signal cpl_dma_req_ready    : std_logic := '0';
    signal cpl_dma_data_valid   : std_logic := '0';
    signal cpl_dma_data         : std_logic_vector(127 downto 0) := (others => '0');
    signal cpl_dma_data_last    : std_logic := '0';
    signal cpl_dma_data_ready   : std_logic := '0';

    -- Completion writer IRQ interface
    signal cpl_irq_valid        : std_logic := '0';
    signal cpl_irq_vector       : std_logic_vector(15 downto 0) := (others => '0');
    signal cpl_irq_ready        : std_logic := '0';

    -- PRP walker DMA interface
    signal prp_dma_req_valid    : std_logic := '0';
    signal prp_dma_req_addr     : std_logic_vector(63 downto 0) := (others => '0');
    signal prp_dma_req_len      : std_logic_vector(5 downto 0) := (others => '0');
    signal prp_dma_req_ready    : std_logic := '0';
    signal prp_dma_data_valid   : std_logic := '0';
    signal prp_dma_data         : std_logic_vector(127 downto 0) := (others => '0');
    signal prp_dma_data_last    : std_logic := '0';
    signal prp_dma_data_ready   : std_logic := '0';

    -- PRP walker control (from media adapter)
    signal walk_start_s         : std_logic := '0';
    signal walk_prp1_s          : std_logic_vector(63 downto 0) := (others => '0');
    signal walk_prp2_s          : std_logic_vector(63 downto 0) := (others => '0');
    signal walk_length_s        : std_logic_vector(31 downto 0) := (others => '0');
    signal walk_ready_s         : std_logic := '0';
    signal seg_valid_s          : std_logic := '0';
    signal seg_addr_s           : std_logic_vector(63 downto 0) := (others => '0');
    signal seg_len_s            : std_logic_vector(15 downto 0) := (others => '0');
    signal seg_last_s           : std_logic := '0';
    signal seg_ready_s          : std_logic := '0';

    -- MMIO decode
    signal is_ctrl_reg      : std_logic := '0';
    signal is_doorbell      : std_logic := '0';
    signal is_msix_tbl      : std_logic := '0';
    signal is_msix_pba      : std_logic := '0';

begin

    -- Queue drain tracking: pipeline is drained when cmd_exec is idle
    queues_drained <= exec_cmd_idle;

    -- Fatal error: any source triggers CSTS.CFS
    fatal_error_sources(1) <= dma_axi_error;
    fatal_error_sources(2) <= '0';  -- reserved: must be explicitly driven
    fatal_error_sources(3) <= '0';  -- reserved: must be explicitly driven
    fatal_error <= fatal_error_sources(0) or fatal_error_sources(1);

    ---------------------------------------------------------------------------
    -- Reset Synchronizer Process (async assert, sync deassert)
    ---------------------------------------------------------------------------
    p_rst_sync : process(clk, rst)
    begin
        if rst = '1' then
            rst_sync_ff1 <= '1';
            rst_sync_ff2 <= '1';
            rst_sync     <= '1';
        elsif rising_edge(clk) then
            rst_sync_ff1 <= '0';
            rst_sync_ff2 <= rst_sync_ff1;
            rst_sync     <= rst_sync_ff2;
        end if;
    end process p_rst_sync;

    -- Address decode: BAR0 16KB split into 4 x 4KB regions by bits 13:12
    -- (bits 15:14 always zero in this design)
    -- Explicit bit checks instead of unsigned comparisons for synthesis safety
    is_ctrl_reg <= not reg_addr(13) and not reg_addr(12);
    is_doorbell <= not reg_addr(13) and     reg_addr(12);
    is_msix_tbl <=     reg_addr(13) and not reg_addr(12);
    is_msix_pba <=     reg_addr(13) and     reg_addr(12);

    -- Read data mux
    reg_rdata <= mmio_rdata when is_ctrl_reg = '1' else
                 db_rdata when is_doorbell = '1' else
                 msix_tbl_rd_data when is_msix_tbl = '1' else
                 msix_pba_rd_data when is_msix_pba = '1' else
                 (others => '0');

    -- MSI-X table access decode
    msix_tbl_addr <= reg_addr(7 downto 0);
    msix_tbl_wr_en <= reg_wen and is_msix_tbl;
    msix_tbl_wr_data <= reg_wdata;

    -- PCIe configuration
    u_pci_cfg : entity work.pci_cfg_msix
        generic map (
            G_VENDOR_ID        => x"1234",
            G_DEVICE_ID        => x"0108",
            G_REVISION         => x"01",
            G_CLASS_CODE       => x"010802",
            G_SUBSYS_VENDOR    => x"1234",
            G_SUBSYS_ID        => x"0001",
            G_BAR0_MASK        => x"FFFFC000",
            G_BAR0_IS_64BIT    => true,
            G_NUM_MSIX_VECTORS => 9,
            G_MSIX_CAP_OFFSET  => 16#50#,
            G_MSIX_NEXT_CAP    => 16#60#,
            G_MSIX_TABLE_OFFSET => 16#2000#,
            G_MSIX_PBA_OFFSET  => 16#3000#,
            G_HAS_PM_CAP       => true,
            G_PM_CAP_OFFSET    => 16#60#,
            G_CAP_PTR          => 16#50#
        )
        port map (
            clk            => clk,
            rst            => rst_sync,
            cfg_addr       => cfg_addr,
            cfg_wdata      => cfg_wdata,
            cfg_wen        => cfg_wen,
            cfg_ren        => cfg_ren,
            cfg_be         => cfg_be,
            cfg_rdata      => cfg_rdata,
            bar0_base      => open,
            bar0_enabled   => open,
            bar2_base      => open,
            bar2_enabled   => open,
            cmd_mem_en     => open,
            bus_master_en  => bus_master_en,
            intx_disable   => open,
            msix_enable    => msix_enable,
            msix_func_mask => msix_func_mask,
            irq_pending    => irq_pending
        );

    -- Controller registers
    u_mmio_regs : entity work.nvme_mmio_regs
        port map (
            clk             => clk,
            rst             => rst_sync,
            reg_addr        => reg_addr(11 downto 0),
            reg_wdata       => reg_wdata,
            reg_wen         => reg_wen and is_ctrl_reg,
            reg_be          => reg_be,
            reg_rdata       => mmio_rdata,
            reg_ren         => reg_ren and is_ctrl_reg,
            cc_en           => mmio_cc_en,
            cc_shn          => mmio_cc_shn,
            cc_mps          => mmio_cc_mps,
            cc_iosqes       => mmio_cc_iosqes,
            cc_iocqes       => mmio_cc_iocqes,
            csts_rdy        => fsm_csts_rdy,
            csts_cfs        => fsm_csts_cfs,
            csts_shst       => fsm_csts_shst,
            aqa_asqs        => mmio_aqa_asqs,
            aqa_acqs        => mmio_aqa_acqs,
            asq_addr        => mmio_asq_addr,
            acq_addr        => mmio_acq_addr
        );

    -- Controller FSM
    u_ctrl_fsm : entity work.nvme_ctrl_fsm
        generic map (
            ENABLE_TIMEOUT_CYCLES => ENABLE_TIMEOUT_VAL
        )
        port map (
            clk             => clk,
            rst             => rst_sync,
            cc_en           => mmio_cc_en,
            cc_shn          => mmio_cc_shn,
            cc_mps          => mmio_cc_mps,
            cc_iosqes       => mmio_cc_iosqes,
            cc_iocqes       => mmio_cc_iocqes,
            aqa_asqs        => mmio_aqa_asqs,
            aqa_acqs        => mmio_aqa_acqs,
            asq_addr        => mmio_asq_addr,
            acq_addr        => mmio_acq_addr,
            fatal_error     => fatal_error,
            csts_rdy        => fsm_csts_rdy,
            csts_cfs        => fsm_csts_cfs,
            csts_shst       => fsm_csts_shst,
            init_admin_queue=> fsm_init_admin,
            drain_queues    => fsm_drain_queues,
            queues_drained  => queues_drained,
            ctrl_enabled    => fsm_ctrl_enabled
        );

    -- Doorbells
    u_doorbells : entity work.nvme_doorbells
        port map (
            clk             => clk,
            rst             => rst_sync,
            ctrl_enabled    => fsm_ctrl_enabled,
            db_addr         => reg_addr,
            db_wdata        => reg_wdata,
            db_wen          => reg_wen and is_doorbell,
            db_rdata        => db_rdata,
            db_ren          => reg_ren and is_doorbell,
            sq_tail         => db_sq_tail,
            sq_tail_update  => db_sq_tail_upd,
            cq_head         => db_cq_head,
            cq_head_update  => db_cq_head_upd
        );

    -- Queue manager
    u_queue_mgr : entity work.nvme_queue_mgr
        port map (
            clk             => clk,
            rst             => rst_sync,
            ctrl_enabled    => fsm_ctrl_enabled,
            init_admin_queue=> fsm_init_admin,
            aqa_asqs        => mmio_aqa_asqs,
            aqa_acqs        => mmio_aqa_acqs,
            asq_addr        => mmio_asq_addr,
            acq_addr        => mmio_acq_addr,
            sq_tail         => db_sq_tail,
            sq_tail_update  => db_sq_tail_upd,
            cq_head         => db_cq_head,
            cq_head_update  => db_cq_head_upd,
            -- Create SQ
            create_sq_valid => qmgr_create_sq_valid,
            create_sq_qid   => qmgr_create_sq_qid,
            create_sq_base  => qmgr_create_sq_base,
            create_sq_size  => qmgr_create_sq_size,
            create_sq_cqid  => qmgr_create_sq_cqid,
            create_sq_done  => qmgr_create_sq_done,
            create_sq_status=> qmgr_create_sq_status,
            -- Create CQ
            create_cq_valid => qmgr_create_cq_valid,
            create_cq_qid   => qmgr_create_cq_qid,
            create_cq_base  => qmgr_create_cq_base,
            create_cq_size  => qmgr_create_cq_size,
            create_cq_iv    => qmgr_create_cq_iv,
            create_cq_ien   => qmgr_create_cq_ien,
            create_cq_done  => qmgr_create_cq_done,
            create_cq_status=> qmgr_create_cq_status,
            -- Delete SQ
            delete_sq_valid => qmgr_delete_sq_valid,
            delete_sq_qid   => qmgr_delete_sq_qid,
            delete_sq_done  => qmgr_delete_sq_done,
            delete_sq_status=> qmgr_delete_sq_status,
            -- Delete CQ
            delete_cq_valid => qmgr_delete_cq_valid,
            delete_cq_qid   => qmgr_delete_cq_qid,
            delete_cq_done  => qmgr_delete_cq_done,
            delete_cq_status=> qmgr_delete_cq_status,
            -- SQ lookup
            sq_lookup_qid   => sq_lookup_qid,
            sq_lookup_valid => sq_lookup_valid,
            sq_lookup_base  => sq_lookup_base,
            sq_lookup_size  => sq_lookup_size,
            sq_lookup_head  => sq_lookup_head,
            sq_lookup_tail  => sq_lookup_tail,
            sq_lookup_cqid  => sq_lookup_cqid,
            -- CQ lookup
            cq_lookup_qid   => cq_lookup_qid,
            cq_lookup_valid => cq_lookup_valid,
            cq_lookup_base  => cq_lookup_base,
            cq_lookup_size  => cq_lookup_size,
            cq_lookup_head  => cq_lookup_head,
            cq_lookup_tail  => cq_lookup_tail,
            cq_lookup_phase => cq_lookup_phase,
            cq_lookup_iv    => cq_lookup_iv,
            cq_lookup_ien   => cq_lookup_ien,
            -- SQ head update
            sq_head_update_qid => sq_head_update_qid,
            sq_head_update_val => sq_head_update_val,
            sq_head_update_en  => sq_head_update_en,
            -- CQ tail update
            cq_tail_update_qid => cq_tail_update_qid,
            cq_tail_update_val => cq_tail_update_val,
            cq_tail_update_en  => cq_tail_update_en,
            cq_phase_toggle_qid=> cq_phase_toggle_qid,
            cq_phase_toggle_en => cq_phase_toggle_en,
            -- Status
            sq_has_work     => sq_has_work
        );

    -- Admin-to-queue-manager adapter
    -- The admin processor uses simple signals; queue manager has per-op signals
    qmgr_create_sq_valid <= admin_qmgr_create_sq;
    qmgr_create_sq_qid   <= x"000" & admin_qmgr_qid;
    qmgr_create_sq_base  <= admin_qmgr_base;
    qmgr_create_sq_size  <= admin_qmgr_size;
    qmgr_create_sq_cqid  <= x"000" & admin_qmgr_cqid;

    qmgr_create_cq_valid <= admin_qmgr_create_cq;
    qmgr_create_cq_qid   <= x"000" & admin_qmgr_qid;
    qmgr_create_cq_base  <= admin_qmgr_base;
    qmgr_create_cq_size  <= admin_qmgr_size;
    qmgr_create_cq_iv    <= x"000" & admin_qmgr_iv;
    qmgr_create_cq_ien   <= '1';  -- Always enable interrupts

    qmgr_delete_sq_valid <= admin_qmgr_delete_sq;
    qmgr_delete_sq_qid   <= x"000" & admin_qmgr_qid;

    qmgr_delete_cq_valid <= admin_qmgr_delete_cq;
    qmgr_delete_cq_qid   <= x"000" & admin_qmgr_qid;

    -- Queue manager done/error to admin processor
    admin_qmgr_ready <= qmgr_create_sq_done or qmgr_create_cq_done or
                        qmgr_delete_sq_done or qmgr_delete_cq_done;
    admin_qmgr_error <= '1' when (qmgr_create_sq_done = '1' and qmgr_create_sq_status(14 downto 12) /= "000") or
                                 (qmgr_create_cq_done = '1' and qmgr_create_cq_status(14 downto 12) /= "000") or
                                 (qmgr_delete_sq_done = '1' and qmgr_delete_sq_status(14 downto 12) /= "000") or
                                 (qmgr_delete_cq_done = '1' and qmgr_delete_cq_status(14 downto 12) /= "000")
                        else '0';

    -- Command executor
    u_cmd_exec : entity work.nvme_cmd_exec
        port map (
            clk             => clk,
            rst             => rst_sync,
            ctrl_enabled    => fsm_ctrl_enabled,
            mps             => mmio_cc_mps,
            cmd_valid       => fetch_cmd_valid,
            cmd_sqid        => fetch_cmd_sqid,
            cmd_cqid        => fetch_cmd_cqid,
            cmd_sqe         => fetch_cmd_sqe,
            cmd_ready       => fetch_cmd_ready,
            cpl_req_valid   => exec_cpl_valid,
            cpl_req_cqid    => exec_cpl_cqid,
            cpl_req_sqid    => exec_cpl_sqid,
            cpl_req_cid     => exec_cpl_cid,
            cpl_req_sqhd    => exec_cpl_sqhd,
            cpl_req_status  => exec_cpl_status,
            cpl_req_dw0     => exec_cpl_dw0,
            cpl_req_ready   => exec_cpl_ready,
            sq_lookup_head  => sq_lookup_head,
            media_cmd_valid => media_cmd_valid,
            media_cmd_opcode=> media_cmd_opcode,
            media_cmd_lba   => media_cmd_lba,
            media_cmd_count => media_cmd_count,
            media_cmd_prp1  => media_cmd_prp1,
            media_cmd_prp2  => media_cmd_prp2,
            media_cmd_ready => media_cmd_ready,
            media_cpl_valid => media_cpl_valid,
            media_cpl_status=> media_cpl_status,
            admin_cmd_valid => admin_cmd_valid,
            admin_cmd_sqe   => admin_cmd_sqe,
            admin_cmd_ready => admin_cmd_ready,
            admin_cpl_valid => admin_cpl_valid,
            admin_cpl_status=> admin_cpl_status,
            admin_cpl_dw0   => admin_cpl_dw0,
            admin_cmd_deferred => admin_cmd_deferred,
            aer_cpl_valid   => aer_cpl_valid,
            aer_cpl_cid     => aer_cpl_cid,
            aer_cpl_dw0     => aer_cpl_dw0,
            cmd_idle        => exec_cmd_idle,
            io_lat_sqid     => exec_io_lat_sqid,
            io_lat_cid      => exec_io_lat_cid,
            io_lat_lba      => exec_io_lat_lba,
            io_lat_nsid     => exec_io_lat_nsid
        );

    -- Admin processor (RV32I microcode-driven, IMEM initialized at elaboration)
    u_admin : entity work.npp_core
        generic map (
            DMEM_SIZE_WORDS      => NPP_DMEM_SIZE,
            G_LBA_DATA_SIZE_LOG2 => LBA_DATA_SIZE_LOG2,
            G_MEDIA_SECTORS      => MEDIA_SECTORS
        )
        port map (
            clk             => clk,
            rst             => rst_sync,
            ctrl_enabled    => fsm_ctrl_enabled,
            imem_wr_en      => '0',
            imem_wr_addr    => (others => '0'),
            imem_wr_data    => (others => '0'),
            run             => '1',
            halted          => open,
            cmd_valid       => admin_cmd_valid,
            cmd_sqe         => admin_cmd_sqe,
            cmd_ready       => admin_cmd_ready,
            cpl_valid       => admin_cpl_valid,
            cpl_status      => admin_cpl_status,
            cpl_dw0         => admin_cpl_dw0,
            cmd_deferred    => admin_cmd_deferred,
            qmgr_create_sq  => admin_qmgr_create_sq,
            qmgr_create_cq  => admin_qmgr_create_cq,
            qmgr_delete_sq  => admin_qmgr_delete_sq,
            qmgr_delete_cq  => admin_qmgr_delete_cq,
            qmgr_qid        => admin_qmgr_qid,
            qmgr_size       => admin_qmgr_size,
            qmgr_base       => admin_qmgr_base,
            qmgr_cqid       => admin_qmgr_cqid,
            qmgr_iv         => admin_qmgr_iv,
            qmgr_ready      => admin_qmgr_ready,
            qmgr_error      => admin_qmgr_error,
            ident_dma_valid     => admin_ident_dma_valid,
            ident_dma_addr      => admin_ident_dma_addr,
            ident_dma_ready     => admin_ident_dma_ready,
            ident_dma_max_idx   => admin_ident_max_idx,
            ident_dma_done      => admin_ident_dma_done,
            ident_dma_error     => ident_dma_done_error,
            dmem_ext_rd_addr    => dmem_ext_rd_addr,
            dmem_ext_rd_data    => dmem_ext_rd_data,
            dmem_dma_base       => dmem_dma_base,
            cnt_read_cmds       => cnt_rd_cmds,
            cnt_write_cmds      => cnt_wr_cmds,
            cnt_data_units_read   => cnt_data_units_read,
            cnt_data_units_written=> cnt_data_units_written,
            cnt_errors            => cnt_errors,
            cnt_media_errors      => cnt_media_errors,
            err_capture_valid  => err_capture_valid,
            err_capture_count  => err_capture_count,
            err_capture_sqid   => err_capture_sqid,
            err_capture_cid    => err_capture_cid,
            err_capture_status => err_capture_status,
            err_capture_lba    => err_capture_lba,
            err_capture_nsid   => err_capture_nsid,
            aer_events       => aer_events,
            feat_temp_thresh => feat_temp_thresh,
            aer_cpl_valid    => aer_cpl_valid,
            aer_cpl_cid      => aer_cpl_cid,
            aer_cpl_dw0      => aer_cpl_dw0
        );

    ---------------------------------------------------------------------------
    -- Identify DMA Writer - pure DMEM DMA engine
    ---------------------------------------------------------------------------
    u_ident_dma : entity work.nvme_ident_dma
        port map (
            clk             => clk,
            rst             => rst_sync,
            trigger_valid   => admin_ident_dma_valid,
            trigger_ready   => admin_ident_dma_ready,
            trigger_addr    => admin_ident_dma_addr,
            trigger_max_idx => admin_ident_max_idx,
            done            => admin_ident_dma_done,
            done_error      => ident_dma_done_error,
            dmem_rd_addr    => dmem_ext_rd_addr,
            dmem_rd_data    => dmem_ext_rd_data,
            dmem_base       => dmem_dma_base,
            dma_req_valid   => ident_dma_req_valid,
            dma_req_addr    => ident_dma_req_addr,
            dma_req_len     => ident_dma_req_len,
            dma_req_ready   => ident_dma_req_ready,
            dma_data_valid  => ident_dma_data_valid,
            dma_data        => ident_dma_data,
            dma_data_last   => ident_dma_data_last,
            dma_data_ready  => ident_dma_data_ready,
            dma_bresp_valid => ident_dma_bresp_valid,
            dma_bresp_error => ident_dma_bresp_error,
            dma_bresp_ready => ident_dma_bresp_ready
        );

    ---------------------------------------------------------------------------
    -- Media Adapter - bridges NVMe interface to flash_ctrl
    ---------------------------------------------------------------------------
    u_media_adapter : entity work.nvme_media_adapter
        generic map (
            G_TOTAL_SECTORS    => MEDIA_SECTORS,
            G_SECTOR_SIZE_LOG2 => LBA_DATA_SIZE_LOG2
        )
        port map (
            clk             => clk,
            rst             => rst_sync,
            -- NVMe side
            nvme_cmd_valid  => media_cmd_valid,
            nvme_cmd_opcode => media_cmd_opcode,
            nvme_cmd_lba    => media_cmd_lba,
            nvme_cmd_count  => media_cmd_count,
            nvme_cmd_prp1   => media_cmd_prp1,
            nvme_cmd_prp2   => media_cmd_prp2,
            nvme_cmd_ready  => media_cmd_ready,
            nvme_cpl_valid  => media_cpl_valid,
            nvme_cpl_status => media_cpl_status,
            -- Flash controller side (through FTL)
            blk_cmd_valid   => ftl_log_m.cmd_valid,
            blk_cmd_opcode  => ftl_log_m.cmd_opcode,
            blk_cmd_lba     => ftl_log_m.cmd_lba,
            blk_cmd_count   => ftl_log_m.cmd_count,
            blk_cmd_ready   => ftl_log_s.cmd_ready,
            blk_cpl_valid   => ftl_log_s.cpl_valid,
            blk_cpl_status  => ftl_log_s.cpl_status,
            -- DMA interface (routed through nvme_dma_arbiter)
            dma_rd_req      => adp_dma_rd_req,
            dma_rd_addr     => adp_dma_rd_addr,
            dma_rd_len      => adp_dma_rd_len,
            dma_rd_ready    => adp_dma_rd_ready,
            dma_rd_data     => adp_dma_rd_data,
            dma_rd_valid    => adp_dma_rd_valid,
            dma_rd_last     => adp_dma_rd_last,
            dma_rd_data_ready => adp_dma_rd_data_ready,
            dma_wr_req      => adp_dma_wr_req,
            dma_wr_addr     => adp_dma_wr_addr,
            dma_wr_len      => adp_dma_wr_len,
            dma_wr_ready    => adp_dma_wr_ready,
            dma_wr_data     => adp_dma_wr_data,
            dma_wr_valid    => adp_dma_wr_valid,
            dma_wr_last     => adp_dma_wr_last,
            dma_wr_data_ready => adp_dma_wr_data_ready,
            -- PRP walker
            walk_start      => walk_start_s,
            walk_prp1       => walk_prp1_s,
            walk_prp2       => walk_prp2_s,
            walk_length     => walk_length_s,
            walk_ready      => walk_ready_s,
            seg_valid       => seg_valid_s,
            seg_addr        => seg_addr_s,
            seg_len         => seg_len_s,
            seg_last        => seg_last_s,
            seg_ready       => seg_ready_s,
            mps             => mmio_cc_mps,
            -- Data streaming (through FTL)
            blk_wr_data     => ftl_log_m.wr_data,
            blk_wr_valid    => ftl_log_m.wr_valid,
            blk_wr_ready    => ftl_log_s.wr_ready,
            blk_rd_data     => ftl_log_s.rd_data,
            blk_rd_valid    => ftl_log_s.rd_valid,
            blk_rd_ready    => ftl_log_m.rd_ready
        );

    ---------------------------------------------------------------------------
    -- Flash Translation Layer - page-level mapping with GC
    ---------------------------------------------------------------------------
    gen_with_ftl : if ENABLE_FTL generate
        u_flash_ftl : entity work.flash_ftl
            generic map (
                G_PAGE_SIZE         => FLASH_PAGE_SIZE,
                G_PAGES_PER_BLOCK   => FLASH_PAGES_PER_BLK,
                G_BLOCKS            => MEDIA_SECTORS / FLASH_PAGES_PER_BLK,
                G_SECTOR_SIZE       => FLASH_SECTOR_SIZE,
                G_RESERVE_BLOCKS    => 4
            )
            port map (
                clk     => clk,
                rst     => rst_sync,
                log_m   => ftl_log_m,
                log_s   => ftl_log_s,
                phy_m   => ftl_phy_m,
                phy_s   => ftl_phy_s
            );
    end generate;

    gen_no_ftl : if not ENABLE_FTL generate
        -- Direct pass-through: bypass FTL for NOR flash validation
        ftl_phy_m <= ftl_log_m;
        ftl_log_s <= ftl_phy_s;
    end generate;

    ---------------------------------------------------------------------------
    -- Flash Controller
    ---------------------------------------------------------------------------
    u_flash_ctrl : entity work.flash_ctrl
        generic map (
            G_PHY_TYPE          => FLASH_PHY_TYPE,
            G_PAGE_SIZE         => FLASH_PAGE_SIZE,
            G_PAGES_PER_BLOCK   => FLASH_PAGES_PER_BLK,
            G_BLOCKS            => MEDIA_SECTORS / FLASH_PAGES_PER_BLK,
            G_SECTOR_SIZE       => FLASH_SECTOR_SIZE,
            G_ONFI_MODE         => 4,
            G_QSPI_CLK_DIV     => QSPI_CLK_DIV,
            G_FLASH_OFFSET      => FLASH_OFFSET
        )
        port map (
            clk             => clk,
            rst             => rst_sync,
            -- Block device interface (from FTL physical side)
            blk_cmd_valid   => ftl_phy_m.cmd_valid,
            blk_cmd_opcode  => ftl_phy_m.cmd_opcode,
            blk_cmd_lba     => ftl_phy_m.cmd_lba,
            blk_cmd_count   => ftl_phy_m.cmd_count,
            blk_cmd_ready   => ftl_phy_s.cmd_ready,
            blk_cpl_valid   => ftl_phy_s.cpl_valid,
            blk_cpl_status  => ftl_phy_s.cpl_status,
            -- Data streaming (from FTL physical side)
            blk_wr_data     => ftl_phy_m.wr_data,
            blk_wr_valid    => ftl_phy_m.wr_valid,
            blk_wr_ready    => ftl_phy_s.wr_ready,
            blk_rd_data     => ftl_phy_s.rd_data,
            blk_rd_valid    => ftl_phy_s.rd_valid,
            blk_rd_ready    => ftl_phy_m.rd_ready,
            -- ONFI pins (unused for QSPI/RAM backend)
            nand_ce_n       => open,
            nand_we_n       => open,
            nand_re_n       => open,
            nand_ale        => open,
            nand_cle        => open,
            nand_wp_n       => open,
            nand_rb_n       => '1',
            nand_dq_i       => (others => '0'),
            nand_dq_o       => open,
            nand_dq_t       => open,
            -- QSPI pins
            spi_sclk        => spi_sclk,
            spi_cs_n        => spi_cs_n,
            spi_io_o        => spi_io_o,
            spi_io_i        => spi_io_i,
            spi_io_t        => spi_io_t
        );

    ---------------------------------------------------------------------------
    -- Command Fetch Engine
    ---------------------------------------------------------------------------
    u_cmd_fetch : entity work.nvme_cmd_fetch
        port map (
            clk             => clk,
            rst             => rst_sync,
            ctrl_enabled    => fsm_ctrl_enabled,
            sq_has_work     => sq_has_work,
            sq_lookup_qid   => sq_lookup_qid,
            sq_lookup_valid => sq_lookup_valid,
            sq_lookup_base  => sq_lookup_base,
            sq_lookup_size  => sq_lookup_size,
            sq_lookup_head  => sq_lookup_head,
            sq_lookup_tail  => sq_lookup_tail,
            sq_lookup_cqid  => sq_lookup_cqid,
            sq_head_update_qid => sq_head_update_qid,
            sq_head_update_val => sq_head_update_val,
            sq_head_update_en  => sq_head_update_en,
            dma_req_valid   => fetch_dma_req_valid,
            dma_req_addr    => fetch_dma_req_addr,
            dma_req_len     => fetch_dma_req_len,
            dma_req_ready   => fetch_dma_req_ready,
            dma_data_valid  => fetch_dma_data_valid,
            dma_data        => fetch_dma_data,
            dma_data_last   => fetch_dma_data_last,
            dma_data_ready  => fetch_dma_data_ready,
            cmd_valid       => fetch_cmd_valid,
            cmd_sqid        => fetch_cmd_sqid,
            cmd_cqid        => fetch_cmd_cqid,
            cmd_sqe         => fetch_cmd_sqe,
            cmd_ready       => fetch_cmd_ready
        );

    ---------------------------------------------------------------------------
    -- Completion Writer
    ---------------------------------------------------------------------------
    u_cpl_writer : entity work.nvme_cpl_writer
        port map (
            clk             => clk,
            rst             => rst_sync,
            ctrl_enabled    => fsm_ctrl_enabled,
            cpl_req_valid   => exec_cpl_valid,
            cpl_req_cqid    => exec_cpl_cqid,
            cpl_req_sqid    => exec_cpl_sqid,
            cpl_req_cid     => exec_cpl_cid,
            cpl_req_sqhd    => exec_cpl_sqhd,
            cpl_req_status  => exec_cpl_status,
            cpl_req_dw0     => exec_cpl_dw0,
            cpl_req_ready   => exec_cpl_ready,
            cq_lookup_qid   => cq_lookup_qid,
            cq_lookup_valid => cq_lookup_valid,
            cq_lookup_base  => cq_lookup_base,
            cq_lookup_size  => cq_lookup_size,
            cq_lookup_tail  => cq_lookup_tail,
            cq_lookup_phase => cq_lookup_phase,
            cq_lookup_iv    => cq_lookup_iv,
            cq_lookup_ien   => cq_lookup_ien,
            cq_tail_update_qid => cq_tail_update_qid,
            cq_tail_update_val => cq_tail_update_val,
            cq_tail_update_en  => cq_tail_update_en,
            cq_phase_toggle_qid => cq_phase_toggle_qid,
            cq_phase_toggle_en  => cq_phase_toggle_en,
            dma_req_valid   => cpl_dma_req_valid,
            dma_req_addr    => cpl_dma_req_addr,
            dma_req_len     => cpl_dma_req_len,
            dma_req_ready   => cpl_dma_req_ready,
            dma_data_valid  => cpl_dma_data_valid,
            dma_data        => cpl_dma_data,
            dma_data_last   => cpl_dma_data_last,
            dma_data_ready  => cpl_dma_data_ready,
            irq_req_valid   => cpl_irq_valid,
            irq_req_vector  => cpl_irq_vector,
            irq_req_ready   => cpl_irq_ready
        );

    ---------------------------------------------------------------------------
    -- PRP Walker - translates PRP lists to physical segments
    ---------------------------------------------------------------------------
    u_prp_walker : entity work.nvme_prp_walker
        port map (
            clk             => clk,
            rst             => rst_sync,
            mps             => mmio_cc_mps,
            walk_start      => walk_start_s,
            walk_prp1       => walk_prp1_s,
            walk_prp2       => walk_prp2_s,
            walk_length     => walk_length_s,
            walk_ready      => walk_ready_s,
            seg_valid       => seg_valid_s,
            seg_addr        => seg_addr_s,
            seg_len         => seg_len_s,
            seg_last        => seg_last_s,
            seg_ready       => seg_ready_s,
            dma_req_valid   => prp_dma_req_valid,
            dma_req_addr    => prp_dma_req_addr,
            dma_req_len     => prp_dma_req_len,
            dma_req_ready   => prp_dma_req_ready,
            dma_data_valid  => prp_dma_data_valid,
            dma_data        => prp_dma_data,
            dma_data_last   => prp_dma_data_last,
            dma_data_ready  => prp_dma_data_ready
        );

    ---------------------------------------------------------------------------
    -- DMA Arbiter: flat signals → record array assembly
    -- Read:  0=cmd_fetch, 1=data_rd, 2=prp_walker
    -- Write: 0=cpl_writer, 1=data_wr, 2=ident_dma
    ---------------------------------------------------------------------------
    -- Read channel 0: command fetch (6-bit len → 9-bit)
    arb_rd_req_a(0).valid <= fetch_dma_req_valid and bus_master_en;
    arb_rd_req_a(0).addr  <= fetch_dma_req_addr;
    arb_rd_req_a(0).len   <= "000" & fetch_dma_req_len;
    fetch_dma_req_ready   <= arb_rd_resp_a(0).ready;
    fetch_dma_data_valid  <= arb_rd_resp_a(0).data_valid;
    fetch_dma_data        <= arb_rd_resp_a(0).data;
    fetch_dma_data_last   <= arb_rd_resp_a(0).data_last;

    -- Read channel 1: data read (9-bit len)
    arb_rd_req_a(1).valid <= adp_dma_rd_req and bus_master_en;
    arb_rd_req_a(1).addr  <= adp_dma_rd_addr;
    arb_rd_req_a(1).len   <= adp_dma_rd_len;
    adp_dma_rd_ready      <= arb_rd_resp_a(1).ready;
    adp_dma_rd_valid      <= arb_rd_resp_a(1).data_valid;
    adp_dma_rd_data       <= arb_rd_resp_a(1).data;
    adp_dma_rd_last       <= arb_rd_resp_a(1).data_last;

    -- Read channel 2: PRP walker (6-bit len → 9-bit)
    arb_rd_req_a(2).valid <= prp_dma_req_valid and bus_master_en;
    arb_rd_req_a(2).addr  <= prp_dma_req_addr;
    arb_rd_req_a(2).len   <= "000" & prp_dma_req_len;
    prp_dma_req_ready     <= arb_rd_resp_a(2).ready;
    prp_dma_data_valid    <= arb_rd_resp_a(2).data_valid;
    prp_dma_data          <= arb_rd_resp_a(2).data;
    prp_dma_data_last     <= arb_rd_resp_a(2).data_last;

    -- Write channel 0: completion writer (6-bit len → 9-bit)
    arb_wr_req_a(0).valid  <= cpl_dma_req_valid and bus_master_en;
    arb_wr_req_a(0).addr   <= cpl_dma_req_addr;
    arb_wr_req_a(0).len    <= "000" & cpl_dma_req_len;
    arb_wr_data_a(0).valid <= cpl_dma_data_valid;
    arb_wr_data_a(0).data  <= cpl_dma_data;
    arb_wr_data_a(0).last  <= cpl_dma_data_last;
    cpl_dma_req_ready      <= arb_wr_resp_a(0).req_ready;
    cpl_dma_data_ready     <= arb_wr_resp_a(0).data_ready;
    cpl_dma_bresp_valid    <= arb_wr_resp_a(0).bresp_valid;
    cpl_dma_bresp_error    <= arb_wr_resp_a(0).bresp_error;

    -- Write channel 1: data write (9-bit len)
    arb_wr_req_a(1).valid  <= adp_dma_wr_req and bus_master_en;
    arb_wr_req_a(1).addr   <= adp_dma_wr_addr;
    arb_wr_req_a(1).len    <= adp_dma_wr_len;
    arb_wr_data_a(1).valid <= adp_dma_wr_valid;
    arb_wr_data_a(1).data  <= adp_dma_wr_data;
    arb_wr_data_a(1).last  <= adp_dma_wr_last;
    adp_dma_wr_ready       <= arb_wr_resp_a(1).req_ready;
    adp_dma_wr_data_ready  <= arb_wr_resp_a(1).data_ready;
    data_wr_bresp_valid    <= arb_wr_resp_a(1).bresp_valid;
    data_wr_bresp_error    <= arb_wr_resp_a(1).bresp_error;

    -- Write channel 2: identify DMA (9-bit len)
    arb_wr_req_a(2).valid  <= ident_dma_req_valid and bus_master_en;
    arb_wr_req_a(2).addr   <= ident_dma_req_addr;
    arb_wr_req_a(2).len    <= ident_dma_req_len;
    arb_wr_data_a(2).valid <= ident_dma_data_valid;
    arb_wr_data_a(2).data  <= ident_dma_data;
    arb_wr_data_a(2).last  <= ident_dma_data_last;
    ident_dma_req_ready    <= arb_wr_resp_a(2).req_ready;
    ident_dma_data_ready   <= arb_wr_resp_a(2).data_ready;
    ident_dma_bresp_valid  <= arb_wr_resp_a(2).bresp_valid;
    ident_dma_bresp_error  <= arb_wr_resp_a(2).bresp_error;

    u_dma_arbiter : entity work.dma_arbiter
        generic map (
            G_NUM_RD_CH   => 3,
            G_NUM_WR_CH   => 3,
            G_ROUND_ROBIN => true
        )
        port map (
            clk            => clk,
            rst            => rst_sync,
            rd_req         => arb_rd_req_a,
            rd_resp        => arb_rd_resp_a,
            rd_data_ready  => (fetch_dma_data_ready,
                               adp_dma_rd_data_ready,
                               prp_dma_data_ready),
            wr_req         => arb_wr_req_a,
            wr_data        => arb_wr_data_a,
            wr_resp        => arb_wr_resp_a,
            wr_bresp_ready => (cpl_dma_bresp_ready,
                               data_wr_bresp_ready,
                               ident_dma_bresp_ready),
            m_axi_out      => arb_axi_out,
            m_axi_in       => arb_axi_in,
            axi_error      => dma_axi_error
        );

    -- AXI record → flat output
    m_axi_awvalid <= arb_axi_out.awvalid;
    m_axi_awaddr  <= arb_axi_out.awaddr;
    m_axi_awlen   <= arb_axi_out.awlen;
    m_axi_awsize  <= arb_axi_out.awsize;
    m_axi_awburst <= arb_axi_out.awburst;
    m_axi_wvalid  <= arb_axi_out.wvalid;
    m_axi_wdata   <= arb_axi_out.wdata;
    m_axi_wstrb   <= arb_axi_out.wstrb;
    m_axi_wlast   <= arb_axi_out.wlast;
    m_axi_bready  <= arb_axi_out.bready;
    m_axi_arvalid <= arb_axi_out.arvalid;
    m_axi_araddr  <= arb_axi_out.araddr;
    m_axi_arlen   <= arb_axi_out.arlen;
    m_axi_arsize  <= arb_axi_out.arsize;
    m_axi_arburst <= arb_axi_out.arburst;
    m_axi_rready  <= arb_axi_out.rready;

    -- Flat input → AXI record
    arb_axi_in.awready <= m_axi_awready;
    arb_axi_in.wready  <= m_axi_wready;
    arb_axi_in.bvalid  <= m_axi_bvalid;
    arb_axi_in.bresp   <= m_axi_bresp;
    arb_axi_in.arready <= m_axi_arready;
    arb_axi_in.rvalid  <= m_axi_rvalid;
    arb_axi_in.rdata   <= m_axi_rdata;
    arb_axi_in.rresp   <= m_axi_rresp;
    arb_axi_in.rlast   <= m_axi_rlast;

    ---------------------------------------------------------------------------
    -- Hardware counters: track I/O commands and errors
    ---------------------------------------------------------------------------
    p_counters : process(clk)
    begin
        if rising_edge(clk) then
            if rst_sync = '1' or fsm_ctrl_enabled = '0' then
                cnt_rd_cmds      <= (others => '0');
                cnt_wr_cmds      <= (others => '0');
                cnt_data_units_read    <= (others => '0');
                cnt_data_units_written <= (others => '0');
                cnt_errors       <= (others => '0');
                cnt_media_errors <= (others => '0');
            else
                -- Count media commands on handshake (with saturation)
                if media_cmd_valid = '1' and media_cmd_ready = '1' then
                    if media_cmd_opcode = IO_READ then
                        if unsigned(cnt_rd_cmds) /= x"FFFFFFFF" then
                            cnt_rd_cmds <= std_logic_vector(unsigned(cnt_rd_cmds) + 1);
                        end if;
                        if unsigned(cnt_data_units_read) + unsigned(media_cmd_count) + 1 <=
                           unsigned'(x"FFFFFFFF") then
                            cnt_data_units_read <= std_logic_vector(unsigned(cnt_data_units_read) +
                                unsigned(media_cmd_count) + 1);
                        else
                            cnt_data_units_read <= x"FFFFFFFF";
                        end if;
                    elsif media_cmd_opcode = IO_WRITE then
                        if unsigned(cnt_wr_cmds) /= x"FFFFFFFF" then
                            cnt_wr_cmds <= std_logic_vector(unsigned(cnt_wr_cmds) + 1);
                        end if;
                        if unsigned(cnt_data_units_written) + unsigned(media_cmd_count) + 1 <=
                           unsigned'(x"FFFFFFFF") then
                            cnt_data_units_written <= std_logic_vector(unsigned(cnt_data_units_written) +
                                unsigned(media_cmd_count) + 1);
                        else
                            cnt_data_units_written <= x"FFFFFFFF";
                        end if;
                    end if;
                end if;
                -- Count media errors on completion (with saturation)
                if media_cpl_valid = '1' and media_cpl_status(14 downto 12) /= "000" then
                    if unsigned(cnt_errors) /= x"FFFFFFFF" then
                        cnt_errors <= std_logic_vector(unsigned(cnt_errors) + 1);
                    end if;
                    if unsigned(cnt_media_errors) /= x"FFFFFFFF" then
                        cnt_media_errors <= std_logic_vector(unsigned(cnt_media_errors) + 1);
                    end if;
                end if;
            end if;
        end if;
    end process p_counters;

    ---------------------------------------------------------------------------
    -- Error log capture: on media completion with non-zero status,
    -- capture the latched I/O command fields for the error log buffer
    ---------------------------------------------------------------------------
    p_err_capture : process(clk)
    begin
        if rising_edge(clk) then
            if rst_sync = '1' or fsm_ctrl_enabled = '0' then
                err_capture_valid <= '0';
                err_count_total   <= (others => '0');
            else
                err_capture_valid <= '0';
                if media_cpl_valid = '1' and media_cpl_status(14 downto 12) /= "000" then
                    err_count_total <= err_count_total + 1;
                    err_capture_valid  <= '1';
                    err_capture_count  <= std_logic_vector(err_count_total + 1);
                    err_capture_sqid   <= exec_io_lat_sqid;
                    err_capture_cid    <= exec_io_lat_cid;
                    err_capture_status <= '0' & media_cpl_status;
                    err_capture_lba    <= exec_io_lat_lba;
                    err_capture_nsid   <= exec_io_lat_nsid;
                end if;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- AER event generation
    ---------------------------------------------------------------------------
    -- Temperature over threshold (combinational)
    aer_events(0) <= '1' when unsigned(feat_temp_thresh) /= 0 and
                              unsigned(SMART_TEMPERATURE) >= unsigned(feat_temp_thresh)
                     else '0';
    -- Error event (edge-detected: fires once per new error)
    aer_events(1) <= '1' when cnt_errors /= cnt_errors_prev else '0';
    -- Bits 2-7: reserved
    aer_events(7 downto 2) <= (others => '0');

    -- Track previous error count for edge detection
    p_err_edge : process(clk)
    begin
        if rising_edge(clk) then
            if rst_sync = '1' or fsm_ctrl_enabled = '0' then
                cnt_errors_prev <= (others => '0');
            elsif aer_cpl_valid = '1' then
                -- Update prev when AER fires (consume the edge)
                cnt_errors_prev <= cnt_errors;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- NPP Watchdog: detect stuck admin command pipeline
    ---------------------------------------------------------------------------
    p_npp_watchdog : process(clk)
    begin
        if rising_edge(clk) then
            if rst_sync = '1' or fsm_ctrl_enabled = '0' then
                npp_watchdog <= (others => '0');
                fatal_error_sources(0) <= '0';
            else
                if admin_cmd_valid = '1' and admin_cpl_valid = '0' and admin_cmd_deferred = '0' then
                    -- Admin command outstanding, no completion yet
                    if npp_watchdog = NPP_WATCHDOG_LIMIT then
                        fatal_error_sources(0) <= '1';
                    else
                        npp_watchdog <= npp_watchdog + 1;
                    end if;
                else
                    -- Idle or completed: reset watchdog
                    npp_watchdog <= (others => '0');
                end if;
            end if;
        end if;
    end process p_npp_watchdog;

    ---------------------------------------------------------------------------
    -- IRQ Bridge: convert cpl_writer valid/vector to irq_req bitmask
    ---------------------------------------------------------------------------
    cpl_irq_ready <= '1';  -- Always accept IRQ requests

    p_irq_bridge : process(clk)
    begin
        if rising_edge(clk) then
            if rst_sync = '1' then
                irq_req <= (others => '0');
                irq_pending <= '0';
            else
                irq_req <= (others => '0');
                if cpl_irq_valid = '1' then
                    if unsigned(cpl_irq_vector) < 9 then
                        irq_req(safe_to_nat(cpl_irq_vector(3 downto 0))) <= '1';
                    end if;
                    irq_pending <= '1';
                elsif irq_ack /= (irq_ack'range => '0') then
                    irq_pending <= '0';
                end if;
            end if;
        end if;
    end process p_irq_bridge;

    -- Legacy INTx: assert when pending interrupts exist and MSI-X is disabled
    intx_irq <= irq_pending and not msix_enable;

    -- MSI-X handler
    u_msix : entity work.msix_engine
        generic map (
            NUM_VECTORS     => 9
        )
        port map (
            clk             => clk,
            rst             => rst_sync,
            msix_enable     => msix_enable,
            msix_func_mask  => msix_func_mask,
            tbl_addr        => msix_tbl_addr,
            tbl_wr_en       => msix_tbl_wr_en,
            tbl_wr_data     => msix_tbl_wr_data,
            tbl_rd_data     => msix_tbl_rd_data,
            pba_rd_data     => msix_pba_rd_data,
            irq_req         => irq_req,
            irq_ack         => irq_ack,
            m_axi_out       => msi_m_axi_out,
            m_axi_in        => msi_m_axi_in
        );

    -- Bridge MSI-X engine record to flat top-level ports
    msi_axi_awaddr(31 downto 0)  <= msi_m_axi_out.awaddr;
    msi_axi_awaddr(63 downto 32) <= (others => '0');
    msi_axi_awvalid <= msi_m_axi_out.awvalid;
    msi_axi_wdata   <= msi_m_axi_out.wdata;
    msi_axi_wstrb   <= msi_m_axi_out.wstrb;
    msi_axi_wvalid  <= msi_m_axi_out.wvalid;
    msi_axi_bready  <= msi_m_axi_out.bready;

    msi_m_axi_in.awready <= msi_axi_awready;
    msi_m_axi_in.wready  <= msi_axi_wready;
    msi_m_axi_in.bresp   <= msi_axi_bresp;
    msi_m_axi_in.bvalid  <= msi_axi_bvalid;
    msi_m_axi_in.arready <= '0';
    msi_m_axi_in.rdata   <= (others => '0');
    msi_m_axi_in.rresp   <= "00";
    msi_m_axi_in.rvalid  <= '0';

end architecture rtl;
