// Isolated load-time statistics for the frozen V60 cost-aware selector.
// No RAM, MAC, external features, or performance outcomes enter this module.
// load_accepted is a one-cycle event from the actual raw-RAM load handshake.
// A frame is exactly addresses 0..2047, packed four signed INT8 bytes per word:
// A first (1024 words), then V (1024 words), both row-major 64 x 64.
// After the final acceptance: sixteen column-mask reduction cycles, then one
// registered guard/tree decision. Result stays stable until a fresh frame.
module three_mode_load_stats (
    input logic clk, resetn,
    input logic frame_begin,
    input logic load_accepted,
    input logic [10:0] load_addr,
    input logic [31:0] load_data,
    output logic frame_ready, frame_error, busy,
    output logic [11:0] accepted_words,
    output logic [31:0] postload_cycles, decision_cycles,
    output logic result_in_range,
    output logic [1:0] result_mode,
    output logic [12:0] result_NNZ_A, result_NNZ_V,
    output logic [10:0] result_A_groups,
    output logic [6:0] result_empty_V_columns, result_A_row_max
);
    localparam logic [2:0] IDLE=0, LOAD=1, REDUCE=2, DECIDE=3, READY=4, ERROR=5;
    logic [2:0] state;
    logic [3:0] reduce_index;
    logic [6:0] row_count;
    logic [63:0] V_columns_seen;
    logic [3:0] byte_nonzero;
    logic [2:0] word_nnz, column_zeros;
    logic [6:0] row_next;
    logic guard_in_range;
    // J=sum_k nnz(A[:,k])*nnz(V[k,:]). Computed on accepted input words.
    // The 0..4 scale is shifts/adds, never an extra AV multiplier/MAC.
    logic [6:0] A_column_count[0:63];
    logic [18:0] joint_products;
    logic [8:0] joint_word;
    wire [8:0] joint_column={2'b0,A_column_count[load_addr[9:4]]};
    always_comb begin
      case(word_nnz)
       0:joint_word=0;1:joint_word=joint_column;2:joint_word=joint_column<<1;
       3:joint_word=(joint_column<<1)+joint_column;4:joint_word=joint_column<<2;
       default:joint_word=0;
      endcase
    end
    integer j;
    always_ff @(posedge clk)begin
      if(!resetn)begin
       joint_products<=0;for(j=0;j<64;j=j+1)A_column_count[j]<=0;
      end else if(frame_begin)begin
       joint_products<=0;for(j=0;j<64;j=j+1)A_column_count[j]<=0;
       if(load_accepted && load_addr==0 && state!=LOAD && state!=REDUCE && state!=DECIDE)
        for(j=0;j<4;j=j+1)A_column_count[j]<={6'b0,byte_nonzero[j]};
      end else if(state==LOAD && load_accepted && {1'b0,load_addr}==accepted_words)begin
       if(!load_addr[10])begin
        for(j=0;j<4;j=j+1)A_column_count[{load_addr[3:0],2'b00}+j]<=A_column_count[{load_addr[3:0],2'b00}+j]+byte_nonzero[j];
       end else joint_products<=joint_products+{10'b0,joint_word};
      end
    end


    function automatic logic [2:0] pop4(input logic [3:0] value);
        pop4 = {2'b0,value[0]} + {2'b0,value[1]} +
               {2'b0,value[2]} + {2'b0,value[3]};
    endfunction
    assign byte_nonzero = {load_data[31:24]!=0, load_data[23:16]!=0,
                           load_data[15:8]!=0, load_data[7:0]!=0};
    assign word_nnz = pop4(byte_nonzero);
    assign row_next = row_count + {4'b0,word_nnz};
    assign column_zeros = pop4(~V_columns_seen[{reduce_index,2'b00} +: 4]);
    // Measured8MAC candidate frozen SHA256 9433a2411fa87b9bf2e26ad172aa66275551a9b927cf295fcfd72973cfd3a033.
    assign guard_in_range = result_NNZ_A>=13'd0 && result_NNZ_A<=13'd4096 &&
        result_NNZ_V>=13'd0 && result_NNZ_V<=13'd4096 &&
        result_A_groups>=11'd0 && result_A_groups<=11'd1024 &&
        result_empty_V_columns>=7'd0 && result_empty_V_columns<=7'd64 &&
        result_A_row_max>=7'd0 && result_A_row_max<=7'd64;
    assign frame_ready = resetn && state==READY;
    assign frame_error = resetn && state==ERROR;
    assign busy = resetn && (state==LOAD || state==REDUCE || state==DECIDE);

    always_ff @(posedge clk) begin
        if (!resetn) begin
            state<=IDLE; accepted_words<=0; reduce_index<=0; row_count<=0;
            V_columns_seen<=0; postload_cycles<=0; decision_cycles<=0;
            result_mode<=2'd1; result_in_range<=0;
            result_NNZ_A<=0; result_NNZ_V<=0; result_A_groups<=0;
            result_empty_V_columns<=0; result_A_row_max<=0;
        end else if (frame_begin) begin
            if (state==LOAD || state==REDUCE || state==DECIDE) begin
                // An overlapping frame cannot silently replace partially loaded RAM.
                state<=ERROR;
            end else begin
                state<=LOAD; accepted_words<=0; reduce_index<=0; row_count<=0;
                V_columns_seen<=0; postload_cycles<=0; decision_cycles<=0;
                result_mode<=2'd1; result_in_range<=0;
                result_NNZ_A<=0; result_NNZ_V<=0; result_A_groups<=0;
                result_empty_V_columns<=0; result_A_row_max<=0;
                if (load_accepted) begin
                    if (load_addr!=11'd0) state<=ERROR;
                    else begin
                        accepted_words<=12'd1;
                        result_NNZ_A<={10'b0,word_nnz};
                        result_A_groups<={10'b0,(|byte_nonzero)};
                        row_count<={4'b0,word_nnz};
                    end
                end
            end
        end else case (state)
            IDLE: if (load_accepted) state<=ERROR;
            LOAD: if (load_accepted) begin
                if ({1'b0,load_addr}!=accepted_words) state<=ERROR;
                else begin
                    accepted_words<=accepted_words+1;
                    if (!load_addr[10]) begin
                        result_NNZ_A<=result_NNZ_A+{10'b0,word_nnz};
                        result_A_groups<=result_A_groups+{10'b0,(|byte_nonzero)};
                        if (load_addr[3:0]==4'd15) begin
                            if (row_next>result_A_row_max) result_A_row_max<=row_next;
                            row_count<=0;
                        end else row_count<=row_next;
                    end else begin
                        result_NNZ_V<=result_NNZ_V+{10'b0,word_nnz};
                        V_columns_seen[{load_addr[3:0],2'b00} +: 4]
                            <=V_columns_seen[{load_addr[3:0],2'b00} +: 4] | byte_nonzero;
                    end
                    if (load_addr==11'd2047) state<=REDUCE;
                end
            end
            REDUCE: begin
                if (load_accepted) state<=ERROR;
                else begin
                    postload_cycles<=postload_cycles+1;
                    result_empty_V_columns<=result_empty_V_columns+{4'b0,column_zeros};
                    if (reduce_index==4'd15) state<=DECIDE;
                    else reduce_index<=reduce_index+1;
                end
            end
            DECIDE: begin
                if (load_accepted) state<=ERROR;
                else begin
                    result_in_range<=guard_in_range;
                    result_mode<=guard_in_range ? (result_NNZ_A<=13'd1455 ? (result_NNZ_V<=13'd205 ? 2'd2 : 2'd1) : 2'd0) : 2'd1;
                    postload_cycles<=postload_cycles+1;
                    decision_cycles<=32'd1;
                    state<=READY;
                end
            end
            READY: if (load_accepted) state<=ERROR;
            ERROR: state<=ERROR;
            default: state<=ERROR;
        endcase
    end
endmodule
