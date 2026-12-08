`timescale 1ns/1ps
// Transport reset is global, independent of per-job compute reset.
// tx_last marks the final CRC byte. tx_ready only means enqueue capacity;
// tx_drained pulses after the marked byte crosses the FT pins and SIWU# flush.
// Clock contract: core_clk = 50 MHz, ft_clk = 60 MHz. The PHY introduces >= 3
// FT cycles between end markers, so the two-flop toggle crossing cannot lose
// acknowledgements at this clock ratio. USB delivery still needs host read/CRC.
module ft232h_link #(
    parameter integer FIFO_ADDR_BITS = 9,
    parameter integer MAX_BURST = 64
)(
    input wire core_clk, input wire ft_clk, input wire resetn,
    output wire core_resetn,
    inout wire [7:0] ft_data,
    input wire ft_rxf_n, input wire ft_txe_n,
    output wire ft_rd_n, output wire ft_wr_n, output wire ft_oe_n, output wire ft_siwu_n,
    output wire rx_valid, input wire rx_ready, output wire [7:0] rx_data,
    input wire tx_valid, output wire tx_ready, input wire [7:0] tx_data,
    input wire tx_last, output wire tx_drained
);
    wire ft_resetn;
    reset_sync core_rst(.clk(core_clk), .arstn(resetn), .resetn(core_resetn));
    reset_sync ft_rst(.clk(ft_clk), .arstn(resetn), .resetn(ft_resetn));
    wire phy_rx_valid, phy_rx_ready;
    wire [7:0] phy_rx_data;
    wire phy_tx_valid, phy_tx_ready;
    wire [8:0] phy_tx_data;
    wire drain_toggle_ft;
    async_byte_fifo #(.WIDTH(8), .ADDR_BITS(FIFO_ADDR_BITS)) rx_fifo(
        .wclk(ft_clk), .wrstn(ft_resetn), .wvalid(phy_rx_valid), .wready(phy_rx_ready), .wdata(phy_rx_data),
        .rclk(core_clk), .rrstn(core_resetn), .rvalid(rx_valid), .rready(rx_ready), .rdata(rx_data));
    async_byte_fifo #(.WIDTH(9), .ADDR_BITS(FIFO_ADDR_BITS)) tx_fifo(
        .wclk(core_clk), .wrstn(core_resetn), .wvalid(tx_valid), .wready(tx_ready), .wdata({tx_last, tx_data}),
        .rclk(ft_clk), .rrstn(ft_resetn), .rvalid(phy_tx_valid), .rready(phy_tx_ready), .rdata(phy_tx_data));
    ft245_sync_phy #(.MAX_BURST(MAX_BURST)) phy(
        .ft_clk(ft_clk), .resetn(ft_resetn), .ft_data(ft_data), .ft_rxf_n(ft_rxf_n), .ft_txe_n(ft_txe_n),
        .ft_rd_n(ft_rd_n), .ft_wr_n(ft_wr_n), .ft_oe_n(ft_oe_n), .ft_siwu_n(ft_siwu_n),
        .rx_valid(phy_rx_valid), .rx_ready(phy_rx_ready), .rx_data(phy_rx_data),
        .tx_valid(phy_tx_valid), .tx_ready(phy_tx_ready), .tx_data(phy_tx_data[7:0]),
        .tx_last(phy_tx_data[8]), .tx_drained_toggle(drain_toggle_ft));
    (* ASYNC_REG = "TRUE", altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    reg drain_meta_core, drain_sync_core;
    reg drain_seen_core;
    always @(posedge core_clk or negedge core_resetn) begin
        if (!core_resetn) begin drain_meta_core <= 0; drain_sync_core <= 0; drain_seen_core <= 0; end
        else begin
            drain_meta_core <= drain_toggle_ft;
            drain_sync_core <= drain_meta_core;
            drain_seen_core <= drain_sync_core;
        end
    end
    assign tx_drained = core_resetn && (drain_sync_core != drain_seen_core);
endmodule
