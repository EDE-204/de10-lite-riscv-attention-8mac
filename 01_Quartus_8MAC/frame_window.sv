// stage2 packet_compact: 16384 M9K bytes + 36 register bytes = 2 * 8210.
// Experimental two-frame admission window. Buffers whole v2 request frames;
// the unchanged core formatter still loads/replays RAW sequentially.
// Legacy response_drained receives frame_consumed/release_window in overlap_AUTO.
// Byte slots are released after request consumption; C lifetime is independent.
module frame_window #(parameter integer RX_TIMEOUT_CYCLES=50000000)(
 input logic clk,resetn,input logic [7:0] in_data,input logic in_valid,output logic in_ready,
 output logic [7:0] out_data,output logic out_valid,input logic out_ready,
 input logic response_drained,input logic engine_busy,
 output logic fault,output logic [1:0] occupied,
 output logic [31:0] received_frames,replayed_frames,overlap_bytes
);
 localparam integer FRAME_BYTES=8210;
 (* ramstyle="M9K" *) logic [7:0] packet_ram[0:16383];
 (* ramstyle="logic" *) logic [7:0] packet_tail[0:1][0:17];
 logic [7:0] packet_q,tail_q;
 logic packet_tail_select,packet_output_initialized;
 logic [1:0] full;
 logic write_bank,read_bank;
 logic [13:0] write_index,fetch_index,sent_count;
 logic [13:0] lengths[0:1];
 logic [31:0] request_length,idle_count;
 logic malformed[0:1];
 typedef enum logic [1:0] {IDLE,REPLAY,WAIT_DRAIN} state_t;
 state_t state;
 wire receive=in_valid && in_ready;
 wire send=out_valid && out_ready;
 // Both paths capture on exactly the original replay-fetch edge.
 // The M9K q has no reset or pre-output mux, preserving Quartus inference.
 wire packet_fetch=resetn && state==REPLAY && (!out_valid || out_ready) && fetch_index<lengths[read_bank];
 always_ff @(posedge clk)begin
  if(receive && !write_index[13])packet_ram[{write_bank,write_index[12:0]}]<=in_data;
  if(packet_fetch && !fetch_index[13])packet_q<=packet_ram[{read_bank,fetch_index[12:0]}];
 end
 always_ff @(posedge clk)begin
  if(!resetn)begin packet_tail_select<=0;tail_q<=0;packet_output_initialized<=0;end
  else if(packet_fetch)begin
   packet_tail_select<=fetch_index[13];packet_output_initialized<=1;
   if(fetch_index[13])tail_q<=packet_tail[read_bank][fetch_index[4:0]];
  end
  if(receive && write_index[13])packet_tail[write_bank][write_index[4:0]]<=in_data;
 end
 assign out_data=!packet_output_initialized ? 8'b0 : packet_tail_select ? tail_q : packet_q;
 wire invalid_length=write_index==11 && {in_data,request_length[23:0]}!=32'd8196;
 assign occupied={1'b0,full[0]}+{1'b0,full[1]};
 assign in_ready=resetn && !fault && !full[write_bank];
 always_ff @(posedge clk) begin
  if(!resetn)begin
   full<=0;write_bank<=0;read_bank<=0;write_index<=0;fetch_index<=0;sent_count<=0;
   out_valid<=0;state<=IDLE;fault<=0;request_length<=0;idle_count<=0;
   received_frames<=0;replayed_frames<=0;overlap_bytes<=0;
   lengths[0]<=0;lengths[1]<=0;malformed[0]<=0;malformed[1]<=0;
  end else begin
   if(write_index!=0 && !receive && !fault)begin
    if(idle_count==RX_TIMEOUT_CYCLES-1)fault<=1;else idle_count<=idle_count+1;
   end else idle_count<=0;
   if(receive)begin
    
    if(engine_busy)overlap_bytes<=overlap_bytes+1;
    if(write_index>=8 && write_index<=11)request_length[8*(write_index-8)+:8]<=in_data;
    // Unknown lengths retain exactly the header; the core rejects/locks. Do
    // not scan untrusted trailing bytes for a new sync word or alter the CRC.
    if(write_index==FRAME_BYTES-1 || invalid_length)begin
     full[write_bank]<=1;lengths[write_bank]<=write_index+1;
     malformed[write_bank]<=invalid_length;write_index<=0;write_bank<=!write_bank;
     received_frames<=received_frames+1;
     if(invalid_length)fault<=1;
    end else write_index<=write_index+1;
   end
   case(state)
    IDLE:begin
     out_valid<=0;
     if(full[read_bank])begin fetch_index<=0;sent_count<=0;state<=REPLAY;end
    end
    REPLAY:begin
     if(!out_valid || out_ready)begin
      if(fetch_index<lengths[read_bank])begin
       out_valid<=1;fetch_index<=fetch_index+1;
      end else out_valid<=0;
     end
     if(send)begin
      sent_count<=sent_count+1;
      if(sent_count==lengths[read_bank]-1)begin out_valid<=0;state<=WAIT_DRAIN;replayed_frames<=replayed_frames+1;end
     end
    end
    WAIT_DRAIN:if(response_drained)begin
     full[read_bank]<=0;read_bank<=!read_bank;state<=IDLE;
    end
    default:begin state<=IDLE;fault<=1;end
   endcase
  end
 end
endmodule
