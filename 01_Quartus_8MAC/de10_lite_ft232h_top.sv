// DE10-Lite board shell for the unchanged canonical FT232H one-MAC SoC.
// LEDR[0:5] show activity, error, selected mode, busy and CPU completion.
// FT245 pins and clocks are assigned by the separate board build project.
module de10_lite_ft232h_top #(
    parameter ROM_FILE="firmware_integrated.hex"
)(
    input wire clk50,
    input wire resetn,
    input wire ft_clk,
    inout wire [7:0] ft_data,
    input wire ft_rxf_n,
    input wire ft_txe_n,
    output wire ft_rd_n,
    output wire ft_wr_n,
    output wire ft_oe_n,
    output wire ft_siwu_n,
    output wire [5:0] led
);
    wire active, error_sticky, engine_busy, cpu_done;
    wire [1:0] selected_mode;
    wire ft_clk60, pll_locked;
    // Assert both domains' resets together until the compensated clock locks.
    // Existing link reset synchronizers independently release on each clock.
    wire soc_resetn = resetn & pll_locked;
    de10_ft_clock_pll ft_clock_pll (
        .refclk(ft_clk), .resetn(resetn), .outclk(ft_clk60), .locked(pll_locked)
    );
    ft232h_auto_top #(.ROM_FILE(ROM_FILE), .FIXED_SPMM_ONLY(0), .FIFO_ADDR_BITS(9)) soc (
        .clk50(clk50), .resetn(soc_resetn), .ft_clk(ft_clk60), .ft_data(ft_data),
        .ft_rxf_n(ft_rxf_n), .ft_txe_n(ft_txe_n), .ft_rd_n(ft_rd_n),
        .ft_wr_n(ft_wr_n), .ft_oe_n(ft_oe_n), .ft_siwu_n(ft_siwu_n),
        .active(active), .error_sticky(error_sticky), .selected_mode(selected_mode),
        .engine_busy(engine_busy), .cpu_done(cpu_done)
    );
    assign led = {cpu_done, engine_busy, selected_mode, error_sticky, active};
endmodule
