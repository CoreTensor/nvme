-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- nvme_ident_dma.vhd
-- Standard: VHDL-2008
-- Thin wrapper around dmem_dma_engine for NVMe identify/log DMA.
-- Uses burst splitter mode, max_idx-based trigger, no WSTRB.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity nvme_ident_dma is
    generic (
        G_ADDR_WIDTH     : positive := 64;
        G_DATA_WIDTH     : positive := 128;
        G_MEM_ADDR_WIDTH : positive := 14;
        G_MAX_IDX_WIDTH  : positive := 8
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- Trigger interface (from npp_core)
        trigger_valid   : in  std_logic;
        trigger_ready   : out std_logic;
        trigger_addr    : in  std_logic_vector(G_ADDR_WIDTH-1 downto 0);
        trigger_max_idx : in  std_logic_vector(G_MAX_IDX_WIDTH-1 downto 0);

        -- Done pulse (to npp_core)
        done            : out std_logic;
        done_error      : out std_logic;

        -- DMEM read port (from npp_core)
        dmem_rd_addr    : out std_logic_vector(G_MEM_ADDR_WIDTH-1 downto 0);
        dmem_rd_data    : in  std_logic_vector(G_DATA_WIDTH-1 downto 0);

        -- DMEM DMA base word address (from npp_core CSR 0x26)
        dmem_base       : in  std_logic_vector(G_MEM_ADDR_WIDTH-1 downto 0);

        -- DMA arbiter write channel (via burst splitter)
        dma_req_valid   : out std_logic;
        dma_req_addr    : out std_logic_vector(G_ADDR_WIDTH-1 downto 0);
        dma_req_len     : out std_logic_vector(8 downto 0);
        dma_req_ready   : in  std_logic;

        dma_data_valid  : out std_logic;
        dma_data        : out std_logic_vector(G_DATA_WIDTH-1 downto 0);
        dma_data_last   : out std_logic;
        dma_data_ready  : in  std_logic;

        -- B-channel response (from arbiter, consumed by burst splitter)
        dma_bresp_valid : in  std_logic;
        dma_bresp_error : in  std_logic;
        dma_bresp_ready : out std_logic
    );
end entity nvme_ident_dma;

architecture rtl of nvme_ident_dma is

begin

    u_engine : entity work.dmem_dma_engine
        generic map (
            G_ADDR_WIDTH         => G_ADDR_WIDTH,
            G_DATA_WIDTH         => G_DATA_WIDTH,
            G_MEM_ADDR_WIDTH     => G_MEM_ADDR_WIDTH,
            G_MAX_IDX_WIDTH      => G_MAX_IDX_WIDTH,
            G_USE_BURST_SPLITTER => true,
            G_IDX_IS_DWORDS      => false
        )
        port map (
            clk             => clk,
            rst             => rst,
            trigger_valid   => trigger_valid,
            trigger_ready   => trigger_ready,
            trigger_addr    => trigger_addr,
            trigger_max_idx => trigger_max_idx,
            done            => done,
            done_error      => done_error,
            dmem_rd_addr    => dmem_rd_addr,
            dmem_rd_data    => dmem_rd_data,
            dmem_base       => dmem_base,
            -- req/grant interface (tied off internally)
            dma_req         => open,
            dma_addr        => open,
            dma_len         => open,
            dma_grant       => '0',
            dma_wr_data     => open,
            dma_wr_strb     => open,
            dma_wr_valid    => open,
            dma_wr_last     => open,
            dma_wr_ready    => '0',
            dma_wr_resp_err => '0',
            -- burst splitter interface (active)
            dma_req_valid   => dma_req_valid,
            dma_req_addr    => dma_req_addr,
            dma_req_len     => dma_req_len,
            dma_req_ready   => dma_req_ready,
            dma_data_valid  => dma_data_valid,
            dma_data        => dma_data,
            dma_data_last   => dma_data_last,
            dma_data_ready  => dma_data_ready,
            dma_bresp_valid => dma_bresp_valid,
            dma_bresp_error => dma_bresp_error,
            dma_bresp_ready => dma_bresp_ready
        );

end architecture rtl;
