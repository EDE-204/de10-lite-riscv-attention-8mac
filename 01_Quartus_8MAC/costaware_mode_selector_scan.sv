// Isolated V60 frozen-rule scanner. Raw row-major 64x64 INT8 A, then V.
// Model SHA256 e608083bf56e795e7aa9c73d4d2b58b485f32316f97bd4bf43ad642a57ad7d46.
// All five range guards are applied before the NNZ_A <= 1809 tree split.
// Scan cycles include source stalls, 16 column-reduction cycles and exactly
// one registered decision cycle; start/result backpressure are excluded.
module costaware_mode_selector_scan (
    input logic clk, resetn,
    input logic start_valid,
    output logic start_ready,
    input logic word_valid,
    output logic word_ready,
    input logic [31:0] word_data,
    output logic result_valid,
    input logic result_ready,
    output logic [1:0] result_mode,
    output logic [12:0] result_NNZ_A, result_NNZ_V,
    output logic [10:0] result_A_groups,
    output logic [6:0] result_empty_V_columns, result_A_row_max,
    output logic [31:0] result_cycles,
    output logic [31:0] decision_cycles,
    output logic busy
);
    localparam logic [2:0] IDLE=0, SCAN=1, REDUCE=2, DECIDE=3, RESULT=4;
    logic [2:0] state;
    logic [10:0] word_index;
    logic [3:0] reduce_index;
    logic [31:0] elapsed;
    logic [6:0] row_count;
    logic [63:0] V_columns_seen;
    logic [3:0] byte_nonzero;
    logic [2:0] word_nnz, column_zeros;
    logic [6:0] row_next;

    function automatic logic [2:0] pop4(input logic [3:0] value);
        pop4 = {2'b0,value[0]} + {2'b0,value[1]} +
               {2'b0,value[2]} + {2'b0,value[3]};
    endfunction
    function automatic logic [1:0] frozen_mode(
        input logic [12:0] nnz_a, nnz_v,
        input logic [10:0] groups,
        input logic [6:0] empty_columns, row_max
    );
        if (nnz_a < 13'd64 || nnz_a > 13'd3520 || nnz_v != 13'd1639 ||
            groups < 11'd64 || groups > 11'd896 || empty_columns > 7'd21 ||
            row_max < 7'd1 || row_max > 7'd55)
            frozen_mode = 2'd1;
        else frozen_mode = nnz_a <= 13'd1809 ? 2'd1 : 2'd0;
    endfunction
    assign byte_nonzero = {word_data[31:24]!=0, word_data[23:16]!=0,
                           word_data[15:8]!=0, word_data[7:0]!=0};
    assign word_nnz = pop4(byte_nonzero);
    assign row_next = row_count + {4'b0,word_nnz};
    assign column_zeros = pop4(~V_columns_seen[{reduce_index,2'b00} +: 4]);
    assign start_ready = resetn && state==IDLE;
    assign word_ready = resetn && state==SCAN;
    assign result_valid = resetn && state==RESULT;
    assign busy = resetn && state!=IDLE;

    always_ff @(posedge clk) begin
        if (!resetn) begin
            state<=IDLE; word_index<=0; reduce_index<=0; elapsed<=0;
            row_count<=0; V_columns_seen<=0;
            result_mode<=0; result_NNZ_A<=0; result_NNZ_V<=0;
            result_A_groups<=0; result_empty_V_columns<=0;
            result_A_row_max<=0; result_cycles<=0; decision_cycles<=0;
        end else case(state)
            IDLE: if (start_valid && start_ready) begin
                state<=SCAN; word_index<=0; reduce_index<=0; elapsed<=0;
                row_count<=0; V_columns_seen<=0;
                result_mode<=0; result_NNZ_A<=0; result_NNZ_V<=0;
                result_A_groups<=0; result_empty_V_columns<=0;
                result_A_row_max<=0; result_cycles<=0; decision_cycles<=0;
            end
            SCAN: begin
                elapsed<=elapsed+1;
                if (word_valid && word_ready) begin
                    if (!word_index[10]) begin
                        result_NNZ_A<=result_NNZ_A+{10'b0,word_nnz};
                        result_A_groups<=result_A_groups+{10'b0,(|byte_nonzero)};
                        if (word_index[3:0]==4'd15) begin
                            if (row_next>result_A_row_max) result_A_row_max<=row_next;
                            row_count<=0;
                        end else row_count<=row_next;
                    end else begin
                        result_NNZ_V<=result_NNZ_V+{10'b0,word_nnz};
                        V_columns_seen[{word_index[3:0],2'b00} +: 4]
                            <=V_columns_seen[{word_index[3:0],2'b00} +: 4] | byte_nonzero;
                    end
                    if (word_index==11'd2047) state<=REDUCE;
                    else word_index<=word_index+1;
                end
            end
            REDUCE: begin
                elapsed<=elapsed+1;
                result_empty_V_columns<=result_empty_V_columns+{4'b0,column_zeros};
                if (reduce_index==4'd15) state<=DECIDE;
                else reduce_index<=reduce_index+1;
            end
            DECIDE: begin
                decision_cycles<=decision_cycles+1;
                result_mode<=frozen_mode(result_NNZ_A,result_NNZ_V,result_A_groups,
                                        result_empty_V_columns,result_A_row_max);
                result_cycles<=elapsed+1; state<=RESULT;
            end
            RESULT: if (result_valid && result_ready) state<=IDLE;
            default: state<=IDLE;
        endcase
    end
endmodule
