`timescale 1ns/1ps
// Global link reset: asynchronous assertion, two-edge synchronous release.
// Do not drive arstn from the protocol bridge's per-job compute reset.
module reset_sync(input wire clk, input wire arstn, output wire resetn);
    (* ASYNC_REG = "TRUE", altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    reg [1:0] sync_ff;
    always @(posedge clk or negedge arstn)
        if (!arstn) sync_ff <= 2'b00;
        else sync_ff <= {sync_ff[0], 1'b1};
    assign resetn = sync_ff[1];
endmodule
