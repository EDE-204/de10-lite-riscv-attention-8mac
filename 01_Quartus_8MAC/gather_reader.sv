// Candidate: whole-V column prefetch cache, 64 valid bits.
// SpMM B gather: one requested k -> one {EOS,k,INT8} token, including B=0.
// A is enqueued by the caller on the SAME handshake as its gather index.
// Cache hits bypass directly to the output; PUSH retains stalled responses.
module gather_reader (
    input logic clk, rst, flush, start, stream_start,
    input logic [31:0] base, stride, inner_size,
    input logic [6:0] segment,
    input logic index_valid,
    output logic index_ready,
    input logic [31:0] index_k,
    input logic index_eos,
    output logic req,
    output logic [31:0] addr,
    input logic ack,
    input logic [31:0] rdata,
    output logic token_valid,
    input logic token_ready,
    output logic [40:0] token,
    output logic idle, fault, cache_hit, bounds_ready
);

    typedef enum logic [3:0] {IDLE, WAIT_STREAM, WAIT_INDEX,
                              READ_WORD, PUSH, EOS, BAD, HIT_PUSH, PREFETCH} state_t;
    state_t state;
    logic [31:0] origin, limit, k, cached_word, cached_base, cached_stride;
    logic [31:0] cached_limit, memory_q;
    logic [5:0] column_index;
    logic [3:0] cached_index_word;
    logic [7:0] value;
    logic cache_valid, descriptor_valid, index_legal, index_hit;
    logic take_index, bypass, resident_hit;
    logic [63:0] valid_columns;
    logic [4:0] fill_word, word_count;
    (* ramstyle="M9K" *) logic [31:0] words [0:1023];
    wire [9:0] read_slot={column_index,index_k[5:2]};
    wire [9:0] fill_slot={column_index,state==PREFETCH ? fill_word[3:0] : k[5:2]};
    wire [31:0] resident_word=state==HIT_PUSH ? memory_q : cached_word;
    wire [3:0] resident_index=state==HIT_PUSH ? k[5:2] : cached_index_word;

    // The 32-bit bound check dominates all uses of truncated indices.
    assign addr=origin+(state==PREFETCH ? {26'b0,fill_word[3:0],2'b00} : {26'b0,k[5:2],2'b00});
    assign index_legal=index_k<limit;
    assign resident_hit=(cache_valid || state==HIT_PUSH) && resident_index==index_k[5:2];
    assign index_hit=resident_hit || valid_columns[column_index];
    assign index_ready=(state==WAIT_INDEX || ((state==PUSH || state==HIT_PUSH) && token_ready)) &&
                       !rst && !flush;
    assign take_index=index_valid && index_ready;
    assign req=(state==READ_WORD || state==PREFETCH) && !rst && !flush;
    assign bypass=state==WAIT_INDEX && index_valid &&
                  (index_eos || (index_legal && resident_hit));
    assign token_valid=(state==PUSH || state==HIT_PUSH || state==EOS || bypass) && !rst && !flush;
    assign token=state==EOS ? {1'b1,40'b0} : state==WAIT_INDEX ?
        (index_eos ? {1'b1,40'b0} :
         {1'b0,index_k,resident_word[8*index_k[1:0] +: 8]}) :
         state==HIT_PUSH ? {1'b0,k,memory_q[8*k[1:0] +: 8]} : {1'b0,k,value};
    assign idle=state==IDLE;
    assign fault=state==BAD;
    assign bounds_ready=state==WAIT_STREAM;
    assign cache_hit=take_index && !index_eos && index_legal && index_hit;

    // No reset of the memory array, allowing native synchronous block RAM.
    // Data is read only after a legal, accepted index with a valid entry.
    always_ff @(posedge clk) begin
        if (!rst && !flush) begin
            if ((state==READ_WORD || state==PREFETCH) && ack) words[fill_slot]<=rdata;
            if (take_index && !index_eos && index_legal && !resident_hit && valid_columns[column_index])
                memory_q<=words[read_slot];
        end
    end

    always_ff @(posedge clk) begin
        if (rst || flush) begin
            state<=IDLE; origin<=0; limit<=0; k<=0; value<=0;
            cached_index_word<=0; cached_word<=0; cache_valid<=0;
            descriptor_valid<=0; cached_base<=0; cached_stride<=0; cached_limit<=0;
            valid_columns<=0; column_index<=0; fill_word<=0; word_count<=0;
        end else case (state)
            IDLE: if (start) begin
                origin<=base+{25'b0,segment}*stride;
                limit<=inner_size; cache_valid<=0; column_index<=segment[5:0];
                fill_word<=0; word_count<=(inner_size+3)>>2;
                if (!descriptor_valid || cached_base!=base || cached_stride!=stride || cached_limit!=inner_size)
                    valid_columns<=0;
                descriptor_valid<=1; cached_base<=base; cached_stride<=stride; cached_limit<=inner_size;
                if (inner_size<1 || inner_size>64 || segment>63 ||
                    base[1:0]!=0 || stride[1:0]!=0 || stride>64 ||
                    stride<((inner_size+3)&32'hfffffffc)) state<=BAD;
                else if (descriptor_valid && cached_base==base && cached_stride==stride &&
                         cached_limit==inner_size && valid_columns[segment[5:0]]) state<=WAIT_STREAM;
                else state<=PREFETCH;
            end
            PREFETCH: if (ack) begin
                if (fill_word+5'd1==word_count) begin
                    valid_columns[column_index]<=1; state<=WAIT_STREAM;
                end else fill_word<=fill_word+5'd1;
            end
            WAIT_STREAM: if (stream_start) state<=WAIT_INDEX;
            WAIT_INDEX, PUSH, HIT_PUSH: begin
                if (state==HIT_PUSH) begin
                    cached_word<=memory_q; cached_index_word<=k[5:2]; cache_valid<=1;
                end
                if ((state==PUSH || state==HIT_PUSH) && token_ready) state<=WAIT_INDEX;
                if (take_index) begin
                    if (index_eos) begin
                        if (state==WAIT_INDEX && token_ready) state<=IDLE;
                        else state<=EOS;
                    end else if (!index_legal) state<=BAD;
                    else begin
                        k<=index_k;
                        if (resident_hit) begin
                            value<=resident_word[8*index_k[1:0] +: 8];
                            if (state==WAIT_INDEX && token_ready) state<=WAIT_INDEX;
                            else state<=PUSH;
                        end else if (valid_columns[column_index]) state<=HIT_PUSH;
                        else state<=READ_WORD;
                    end
                end
            end
            READ_WORD: if (ack) begin
                cached_word<=rdata; cached_index_word<=k[5:2]; cache_valid<=1;
                valid_columns[column_index]<=1;
                value<=rdata[8*k[1:0] +: 8];
                state<=PUSH;
            end
            EOS: if (token_ready) state<=IDLE;
            default: ;
        endcase
    end
endmodule
