// MAX 10 implementation of the existing SoC accepted-transaction interface.
// Store return data is unused. Concurrent accesses to the same address are
// allowed only when both ports read. CPU/accelerator firmware obeys this rule.
module data_bram #(
    parameter [31:0] BASE = 32'h10000000,
    parameter integer WORDS = 19651
)(
    input logic clk, resetn,
    input logic cpu_valid,
    output logic cpu_ready,
    input logic [31:0] cpu_addr, cpu_wdata,
    input logic [3:0] cpu_wstrb,
    output wire [31:0] cpu_rdata,
    input logic acc_valid,
    output logic acc_ready,
    input logic [31:0] acc_addr, acc_wdata,
    input logic [3:0] acc_wstrb,
    output wire [31:0] acc_rdata
);
    localparam integer AW = $clog2(WORDS);
    wire cpu_range = cpu_addr >= BASE &&
        ({1'b0,cpu_addr} < ({1'b0,BASE} + WORDS*4)) && cpu_addr[1:0] == 0;
    wire acc_range = acc_addr >= BASE &&
        ({1'b0,acc_addr} < ({1'b0,BASE} + WORDS*4)) && acc_addr[1:0] == 0;
    wire [31:0] cpu_offset = (cpu_addr - BASE) >> 2;
    wire [31:0] acc_offset = (acc_addr - BASE) >> 2;
    wire cpu_accept = resetn && cpu_valid && !cpu_ready && cpu_range;
    wire acc_accept = resetn && acc_valid && !acc_ready && acc_range;
    wire [31:0] cpu_q, acc_q;
    logic cpu_has_read, acc_has_read;
    assign cpu_rdata = cpu_has_read ? cpu_q : 32'b0;
    assign acc_rdata = acc_has_read ? acc_q : 32'b0;

    // Synchronous address capture with unregistered RAM outputs: the accepted
    // read completes in the same bus cycle as in the original implementation.
    altsyncram #(
        .intended_device_family("MAX 10"), .operation_mode("BIDIR_DUAL_PORT"),
        .ram_block_type("M9K"), .lpm_type("altsyncram"),
        .width_a(32), .widthad_a(AW), .numwords_a(WORDS), .width_byteena_a(4),
        .width_b(32), .widthad_b(AW), .numwords_b(WORDS), .width_byteena_b(4),
        .byte_size(8), .outdata_reg_a("UNREGISTERED"), .outdata_reg_b("UNREGISTERED"),
        .address_reg_b("CLOCK1"), .indata_reg_b("CLOCK1"),
        .wrcontrol_wraddress_reg_b("CLOCK1"), .byteena_reg_b("CLOCK1"),
        .rdcontrol_reg_b("CLOCK1"),
        .clock_enable_input_a("NORMAL"), .clock_enable_input_b("NORMAL"),
        .clock_enable_output_a("BYPASS"), .clock_enable_output_b("BYPASS"),
        .read_during_write_mode_port_a("NEW_DATA_NO_NBE_READ"),
        .read_during_write_mode_port_b("NEW_DATA_NO_NBE_READ"),
        .read_during_write_mode_mixed_ports("DONT_CARE"),
        .power_up_uninitialized("TRUE")
    ) ram_primitive (
        .clock0(clk), .clock1(clk), .clocken0(cpu_accept), .clocken1(acc_accept),
        .clocken2(1'b1), .clocken3(1'b1), .aclr0(1'b0), .aclr1(1'b0),
        .address_a(cpu_offset[AW-1:0]), .address_b(acc_offset[AW-1:0]),
        .data_a(cpu_wdata), .data_b(acc_wdata),
        .byteena_a(cpu_wstrb), .byteena_b(acc_wstrb),
        .wren_a(cpu_accept && (|cpu_wstrb)), .wren_b(acc_accept && (|acc_wstrb)),
        .rden_a(cpu_accept && !(|cpu_wstrb)), .rden_b(acc_accept && !(|acc_wstrb)),
        .addressstall_a(1'b0), .addressstall_b(1'b0),
        .q_a(cpu_q), .q_b(acc_q), .eccstatus()
    );
    always_ff @(posedge clk) begin
        if (!resetn) begin
            cpu_ready <= 0; acc_ready <= 0;
            cpu_has_read <= 0; acc_has_read <= 0;
        end else begin
            cpu_ready <= cpu_accept; acc_ready <= acc_accept;
            if (cpu_accept && cpu_wstrb == 0) cpu_has_read <= 1;
            if (acc_accept && acc_wstrb == 0) acc_has_read <= 1;
        end
    end
    // synthesis translate_off
    // Testbench backdoors into Intel's actual simulation model, not a second
    // behavioral substitute. These have no hardware implementation.
    task sim_write_word(input integer index, input logic [31:0] value);
        ram_primitive.m_default.altsyncram_inst.mem_data[index] = value;
    endtask
    function automatic logic [31:0] sim_read_word(input integer index);
        return ram_primitive.m_default.altsyncram_inst.mem_data[index];
    endfunction
    always @(posedge clk) begin
        if (cpu_accept && acc_accept && cpu_offset == acc_offset &&
            ((|cpu_wstrb) || (|acc_wstrb)))
            $fatal(1,"Unsupported cross-port RAM collision");
    end
    // synthesis translate_on
endmodule
