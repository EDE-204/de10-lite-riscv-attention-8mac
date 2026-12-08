`timescale 1ns/1ps
// Board-only derivative: precompute pointer arithmetic before external fire.
// Canonical reference remains hardware/ft232h/rtl/async_byte_fifo.sv.
// Dual-clock ready/valid FIFO. WIDTH may include an end-of-frame bit.
// 2**ADDR_BITS memory entries plus one registered read output. Memory is not
// reset; valid/pointer reset prevents stale data from becoming visible.
// Both resets MUST derive from the same global link reset. Resetting only one
// side while traffic is live is unsupported. Gray bus timing/skew constraints
// to the first synchronizer stage are required in addition to simulation.
module async_byte_fifo #(
    parameter integer WIDTH = 8,
    parameter integer ADDR_BITS = 9
)(
    input wire wclk, input wire wrstn,
    input wire wvalid, output wire wready, input wire [WIDTH-1:0] wdata,
    input wire rclk, input wire rrstn,
    output reg rvalid, input wire rready, output reg [WIDTH-1:0] rdata
);
    localparam integer PTR_BITS = ADDR_BITS + 1;
    reg [WIDTH-1:0] mem [0:(1<<ADDR_BITS)-1];
    reg [PTR_BITS-1:0] wbin, wgray, rbin, rgray;
    (* ASYNC_REG = "TRUE", altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    reg [PTR_BITS-1:0] rgray_wmeta, rgray_wsync, wgray_rmeta, wgray_rsync;
    reg wfull;
    wire write_fire = wvalid && wready;
    // Keep arithmetic/comparison cones independent of the late FTDI flag.
    // A byte handshake only selects precomputed values at the final mux/enable.
    (* keep = "true" *) wire [PTR_BITS-1:0] winc = wbin + 1'b1;
    (* keep = "true" *) wire [PTR_BITS-1:0] winc_gray = (winc >> 1) ^ winc;
    wire [PTR_BITS-1:0] full_target = {~rgray_wsync[PTR_BITS-1:PTR_BITS-2], rgray_wsync[PTR_BITS-3:0]};
    (* keep = "true" *) wire full_after_write = winc_gray == full_target;
    (* keep = "true" *) wire full_without_write = wgray == full_target;
    wire mem_empty = rgray == wgray_rsync;
    wire refill = (!rvalid || rready) && !mem_empty;
    (* keep = "true" *) wire [PTR_BITS-1:0] rinc = rbin + 1'b1;
    (* keep = "true" *) wire [PTR_BITS-1:0] rinc_gray = (rinc >> 1) ^ rinc;
    wire [PTR_BITS-1:0] rnext = refill ? rinc : rbin;
    assign wready = wrstn && !wfull;

    always @(posedge wclk or negedge wrstn) begin
        if (!wrstn) begin
            wbin <= 0; wgray <= 0; wfull <= 0;
            rgray_wmeta <= 0; rgray_wsync <= 0;
        end else begin
            rgray_wmeta <= rgray;
            rgray_wsync <= rgray_wmeta;
            if (write_fire) begin
                wbin <= winc;
                wgray <= winc_gray;
            end
            wfull <= write_fire ? full_after_write : full_without_write;
        end
    end
    always @(posedge wclk)
        if (wvalid && wready) mem[wbin[ADDR_BITS-1:0]] <= wdata;

    always @(posedge rclk or negedge rrstn) begin
        if (!rrstn) begin
            rbin <= 0; rgray <= 0; rvalid <= 0; rdata <= 0;
            wgray_rmeta <= 0; wgray_rsync <= 0;
        end else begin
            wgray_rmeta <= wgray;
            wgray_rsync <= wgray_rmeta;
            if (refill) begin
                rdata <= mem[rbin[ADDR_BITS-1:0]];
                rvalid <= 1;
                rbin <= rinc;
                rgray <= rinc_gray;
            end else if (rready) rvalid <= 0;
        end
    end
    initial begin
        if (ADDR_BITS < 2) $error("async_byte_fifo ADDR_BITS must be >= 2");
        if (WIDTH < 1) $error("async_byte_fifo WIDTH must be positive");
    end
endmodule
