// Board-only FT245 clock compensation. This file is always the hardware path.
// V10/CLK6p supplies 60 MHz; NORMAL CLK0 compensation removes global-clock
// insertion delay from the FT245 sampling/launch relationship to that pin.
// A separate tests/de10_ft_clock_pll_sim.sv is selected explicitly for portable
// behavioral regressions; it is never a synthesis input.
module de10_ft_clock_pll (
    input wire refclk,
    input wire resetn,
    output wire outclk,
    output wire locked
);
    wire [4:0] pll_clocks;
    altpll #(
        .intended_device_family("MAX 10"),
        .operation_mode("NORMAL"),
        .compensate_clock("CLK0"),
        .inclk0_input_frequency(16667),
        .clk0_multiply_by(1),
        .clk0_divide_by(1),
        .clk0_duty_cycle(50),
        // Advance launches by about 0.83 ns; the input setup budget is closed by
        // precomputed FIFO control, while output hold remains fully checked.
        .clk0_phase_shift("-833"),
        .bandwidth_type("AUTO"),
        .pll_type("AUTO"),
        .width_clock(5),
        .lpm_type("altpll"),
        .port_areset("PORT_USED"),
        .port_inclk0("PORT_USED"),
        .port_locked("PORT_USED"),
        .port_clk0("PORT_USED"),
        .port_inclk1("PORT_UNUSED"),
        .port_clkswitch("PORT_UNUSED"),
        .port_configupdate("PORT_UNUSED"),
        .port_fbin("PORT_UNUSED"),
        .port_pfdena("PORT_UNUSED"),
        .port_phasecounterselect("PORT_UNUSED"),
        .port_phasedone("PORT_UNUSED"),
        .port_phasestep("PORT_UNUSED"),
        .port_phaseupdown("PORT_UNUSED"),
        .port_pllena("PORT_UNUSED"),
        .port_scanaclr("PORT_UNUSED"),
        .port_scanclk("PORT_UNUSED"),
        .port_scanclkena("PORT_UNUSED"),
        .port_scandata("PORT_UNUSED"),
        .port_scandataout("PORT_UNUSED"),
        .port_scandone("PORT_UNUSED"),
        .port_scanread("PORT_UNUSED"),
        .port_scanwrite("PORT_UNUSED"),
        .port_clk1("PORT_UNUSED"),
        .port_clk2("PORT_UNUSED"),
        .port_clk3("PORT_UNUSED"),
        .port_clk4("PORT_UNUSED"),
        .port_clk5("PORT_UNUSED"),
        .port_clkena0("PORT_UNUSED"),
        .port_clkena1("PORT_UNUSED"),
        .port_clkena2("PORT_UNUSED"),
        .port_clkena3("PORT_UNUSED"),
        .port_clkena4("PORT_UNUSED"),
        .port_clkena5("PORT_UNUSED"),
        .port_extclkena0("PORT_UNUSED"),
        .port_extclkena1("PORT_UNUSED"),
        .port_extclkena2("PORT_UNUSED"),
        .port_extclkena3("PORT_UNUSED")
    ) pll (
        .inclk({1'b0, refclk}),
        .areset(!resetn),
        .clk(pll_clocks),
        .locked(locked),
        .clkena(6'b111111),
        .extclkena(4'b1111),
        .pllena(1'b1),
        .pfdena(1'b1),
        .clkswitch(1'b0),
        .fbin(1'b1),
        .configupdate(1'b0),
        .phasecounterselect(4'b0000),
        .phasestep(1'b0),
        .phaseupdown(1'b0),
        .scanaclr(1'b0),
        .scanclk(1'b0),
        .scanclkena(1'b0),
        .scandata(1'b0),
        .scanread(1'b0),
        .scanwrite(1'b0)
    );
    assign outclk = pll_clocks[0];
endmodule
