// SystemVerilog. One buffered INT32 result; one outstanding write.
// Feed results in (row, column) order, including zero results.
module dense_writer (
    input logic clk, rst, flush, start,
    input logic [6:0] rows, cols,
    input logic [31:0] c_base, ldc_bytes,
    input logic result_valid,
    output logic result_ready,
    input logic signed [31:0] result_data,
    output logic req,
    output logic [31:0] addr, wdata,
    input logic ack, ack_error,
    output logic busy, done, error,
    output logic last_ack,
    output logic [12:0] words_written, nonzero_words
);
    logic pending;
    logic [6:0] column, ncols;
    logic [12:0] total_words;
    logic [31:0] row_base, next_addr, stride, data_reg;
    logic cfg_ok;
    assign cfg_ok = rows >= 1 && rows <= 64 &&
                    cols >= 1 && cols <= 64 &&
                    c_base == 32'h1000a208 &&
                    ldc_bytes[1:0] == 0 &&
                    ldc_bytes >= {23'b0, cols, 2'b00} &&
                    ldc_bytes <= 256;
    assign result_ready = busy && !pending && !rst && !flush;
    assign req = busy && pending && !rst && !flush;
    assign addr = next_addr;
    assign wdata = data_reg;
    // Combinational handshake indicator sampled at the write-completion edge.
    assign last_ack = req && ack && !ack_error &&
                      (words_written + 13'd1 == total_words);

    always_ff @(posedge clk) begin
        if (rst || flush) begin
            busy <= 0; done <= 0; error <= 0; pending <= 0;
            column <= 0; ncols <= 0; total_words <= 0;
            row_base <= 0; next_addr <= 0; stride <= 0; data_reg <= 0;
            words_written <= 0; nonzero_words <= 0;
        end else if (start && !busy) begin
            $display("dense_writer start: cfg_ok=%b rows=%d cols=%d c_base=%h ldc=%d | check=%b", cfg_ok, rows, cols, c_base, ldc_bytes, ldc_bytes >= {23'b0, cols, 2'b00});
            busy <= cfg_ok; done <= 0; error <= !cfg_ok; pending <= 0;
            column <= 0; ncols <= cols;
            total_words <= {6'b0, rows} * {6'b0, cols};
            row_base <= c_base; next_addr <= c_base; stride <= ldc_bytes;
            words_written <= 0; nonzero_words <= 0;
        end else begin
            if (result_valid && result_ready) begin
                data_reg <= result_data;
                pending <= 1;
            end
            if (req && ack) begin
                pending <= 0;
                if (ack_error) begin
                    $display("dense_writer ack_error! req=%b ack=%b", req, ack);
                    busy <= 0; done <= 0; error <= 1;
                end else begin
                    words_written <= words_written + 13'd1;
                    if (data_reg != 0)
                        nonzero_words <= nonzero_words + 13'd1;
                    if (last_ack) begin
                        busy <= 0; done <= 1;
                    end else if (column + 7'd1 == ncols) begin
                        column <= 0;
                        row_base <= row_base + stride;
                        next_addr <= row_base + stride;
                    end else begin
                        column <= column + 7'd1;
                        next_addr <= next_addr + 32'd4;
                    end
                end
            end
        end
    end
endmodule
