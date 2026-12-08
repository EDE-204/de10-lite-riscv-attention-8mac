// One row of A, or one column of column-major B, per start.
// Token: {EOS, uint32 k, INT8 bits}. Zero values are ordinary tokens.
module dense_reader (
    input logic clk, rst, flush, start, stream_start,
    input logic [31:0] base, stride, inner_size,
    input logic [6:0] segment,
    output logic req,
    output logic [31:0] addr,
    input logic ack,
    input logic [31:0] rdata,
    output logic token_valid,
    input logic token_ready,
    output logic [40:0] token,
    output logic idle, fault, cache_hit, bounds_ready
);
    typedef enum logic [2:0] {IDLE, WAIT_STREAM, STREAM, EOS, BAD} state_t;
    state_t state;
    logic [6:0] k, count;
    logic [31:0] origin;
    // Alternate two aligned words: the consumer drains one while the RAM
    // request fills the other. There is still only one outstanding request.
    logic [31:0] words [0:1];
    logic [1:0] word_valid;
    logic [4:0] next_word, word_count;
    logic read_pending, read_slot;
    logic [31:0] read_addr;
    logic take_token;

    assign addr = read_addr;
    assign req = read_pending && !rst && !flush;
    assign token_valid = ((state==STREAM && word_valid[k[2]]) || state==EOS)
                         && !rst && !flush;
    assign token = state==EOS ? {1'b1,40'b0} :
                   {1'b0,25'b0,k,words[k[2]][8*k[1:0] +: 8]};
    assign take_token = token_valid && token_ready;
    assign idle = state==IDLE;
    assign fault = state==BAD;
    assign bounds_ready = state==WAIT_STREAM;
    // Count each byte reused from its word once, not every stalled cycle.
    // The first byte of each aligned word is charged to its RAM read.
    assign cache_hit = state==STREAM && take_token && k[1:0]!=0;

    always_ff @(posedge clk) begin
        if (rst || flush) begin
            state<=IDLE; k<=0; count<=0; origin<=0;
            words[0]<=0; words[1]<=0; word_valid<=0;
            next_word<=0; word_count<=0;
            read_pending<=0; read_slot<=0; read_addr<=0;
        end else begin
            if (state==STREAM) begin
                if (read_pending && ack) begin
                    words[read_slot]<=rdata;
                    word_valid[read_slot]<=1;
                    read_pending<=0;
                    next_word<=next_word+5'd1;
                end
                if (!read_pending && next_word<word_count &&
                    !word_valid[next_word[0]]) begin
                    read_pending<=1;
                    read_slot<=next_word[0];
                    read_addr<=origin+{25'b0,next_word,2'b00};
                end
            end
            case (state)
            IDLE: if (start) begin
                k<=0; count<=inner_size[6:0]; word_valid<=0;
                next_word<=0; word_count<=(inner_size[6:0]+7'd3)>>2;
                read_pending<=0;
                origin<=base + {25'b0,segment}*stride;
                if (inner_size<1 || inner_size>64 || segment>63 ||
                    base[1:0]!=0 || stride[1:0]!=0 || stride>64 ||
                    stride<((inner_size+3)&32'hfffffffc)) state<=BAD;
                else state<=WAIT_STREAM;
            end
            WAIT_STREAM: if (stream_start) state<=STREAM;
            STREAM: if (take_token) begin
                if (k[1:0]==3 || k+7'd1==count) word_valid[k[2]]<=0;
                if (k+7'd1==count) state<=EOS;
                else k<=k+7'd1;
            end
            EOS: if (token_ready) state<=IDLE;
            default: ;
            endcase
        end
    end
endmodule
