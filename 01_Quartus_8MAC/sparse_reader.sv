module sparse_reader #(parameter bit FAST=1'b0)
 (input logic clk,rst,flush,start,stream_start,reuse_enable,
 input logic [31:0] ptr_base,idx_base,val_base,nnz,inner_size,
 input logic [6:0] segment,
 output logic req,output logic [31:0] addr,output logic value_request,
 input logic ack,input logic [31:0] rdata,
 output logic token_valid,input logic token_ready,output logic [40:0] token,
 output logic idle,fault,output logic cache_hit,bounds_ready,
 // ram_inflight is the arbiter's accepted request for THIS reader, not req.
 // Cancellation must not destroy a request already owned by the RAM bridge.
 input logic abort_stream,ram_inflight);
 localparam [3:0] IDLE=0, PTR0=1, PTR1=2, IDX=3, PROBE=4, VALUE=5, PUSH=6, EOS=7, BAD=8, WAIT_STREAM=9,CANCEL=10;
 logic [3:0] state;
 logic [12:0] cursor,finish;
 logic [31:0] index_reg,word_reg,tag;
 logic [7:0] value_reg;
 logic word_valid;
 logic [31:0] value_addr,cancel_addr;
 logic [3:0] cancel_state;
 logic abort_active,request_bad;
 // Explicit tied-low ports on A retain its original scheduling. A floating
 // legacy test connection cannot accidentally request an abort.
 assign abort_active=(abort_stream===1'b1) && state!=IDLE && state!=EOS && state!=BAD;
 assign request_bad=ack &&
     (((state==IDX || (state==CANCEL && cancel_state==IDX)) && rdata>=inner_size) ||
      ((state==PTR0 || (state==CANCEL && cancel_state==PTR0)) && (rdata>nnz || rdata>4096)) ||
      ((state==PTR1 || (state==CANCEL && cancel_state==PTR1)) &&
       (rdata>nnz || rdata>4096 || rdata<{19'b0,cursor})));
 assign value_addr=val_base+{19'b0,cursor[12:2],2'b00};
 assign idle=(state==IDLE);assign fault=(state==BAD);
 assign bounds_ready=(state==WAIT_STREAM);
 assign value_request=(state==VALUE || (state==CANCEL && cancel_state==VALUE));
 assign token_valid=(state==PUSH||state==EOS) && !abort_active;
 assign token=(state==EOS)?{1'b1,40'b0}:{1'b0,index_reg,value_reg};
 assign cache_hit=!abort_active && word_valid && tag==value_addr &&
                  (FAST ? (state==IDX && ack && rdata<inner_size && reuse_enable) : state==PROBE);
 always_comb begin
  req=0;addr=0;
  case(state)
   PTR0:begin req=1;addr=ptr_base+{23'b0,segment,2'b0};end
   PTR1:begin req=1;addr=ptr_base+({23'b0,segment,2'b0}+32'd4);end
   IDX:begin req=1;addr=idx_base+{17'b0,cursor,2'b0};end
   VALUE:begin req=1;addr=value_addr;end
   // While retiring a registered token, offer the next index read. If RAM
   // chooses another owner this edge, IDX holds that same address afterwards.
   PUSH:if(FAST && token_ready && cursor+1'b1!=finish)begin
    req=1;addr=idx_base+({17'b0,cursor,2'b0}+32'd4);
   end
   CANCEL:begin req=ram_inflight;addr=cancel_addr;end
   default:;
  endcase
  if(abort_active && !ram_inflight)req=0;
 end
 always_ff @(posedge clk) begin
  if(rst||flush) begin state<=IDLE;cursor<=0;finish<=0;index_reg<=0;value_reg<=0;word_valid<=0;word_reg<=0;tag<=0;cancel_addr<=0;cancel_state<=IDLE;end
  else if(abort_active && state!=CANCEL)begin
   // A late invalid response is still an error. Top-level RAM errors also
   // retain priority over cancellation. Do not send EOS before accepted ACK.
   cancel_addr<=addr;cancel_state<=state;word_valid<=0;
   if(request_bad)state<=BAD;
   else if(ram_inflight && !ack)state<=CANCEL;
   else state<=EOS;
  end
  else case(state)
   IDLE:if(start) begin state<=PTR0;word_valid<=0;end
   PTR0:if(ack) begin
    if(rdata>nnz||rdata>4096)state<=BAD;
    else begin cursor<=rdata[12:0];state<=PTR1;end
   end
   PTR1:if(ack) begin
    if(rdata>nnz||rdata>4096||rdata<{19'b0,cursor})state<=BAD;
    else begin finish<=rdata[12:0];state<=WAIT_STREAM;end
   end
   WAIT_STREAM:if(stream_start)state<=(cursor==finish)?EOS:IDX;
   IDX:if(ack) begin
    if(rdata>=inner_size)state<=BAD;
    else begin
     index_reg<=rdata;
     if(FAST)begin
      // Cache decision at index ACK; the output remains registered for timing.
      if(reuse_enable && word_valid && tag==value_addr)begin
       value_reg<=word_reg[8*cursor[1:0]+:8];state<=PUSH;
      end else state<=VALUE;
     end else state<=reuse_enable?PROBE:VALUE;
    end
   end
   PROBE:if(word_valid&&tag==value_addr)begin
    value_reg<=word_reg[8*cursor[1:0]+:8];state<=PUSH;
   end else state<=VALUE;
   VALUE:if(ack)begin
    value_reg<=rdata[8*cursor[1:0]+:8];
    if(reuse_enable)begin word_reg<=rdata;tag<=value_addr;word_valid<=1;end
    state<=PUSH;
   end
   PUSH:if(token_ready)begin cursor<=cursor+1'b1;state<=(cursor+1'b1==finish)?EOS:IDX;end
   EOS:if(token_ready)state<=IDLE;
   CANCEL:if(request_bad)state<=BAD;
          else if(ack || !ram_inflight)state<=EOS;
   default:;
  endcase
 end
endmodule
