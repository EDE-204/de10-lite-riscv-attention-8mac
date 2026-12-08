// Primary protocol-v2 byte-stream bridge for FT245 synchronous FIFO.
// Ready/valid RX, final RAM drain, explicit physical TX end acknowledgement.
// Compute metadata retains RUN-to-completion semantics; finalization gap is separate.
// CRC-16/CCITT-FALSE excludes sync bytes. Never starts before CRC acceptance.
module fifo_auto_bridge #(
 parameter integer FIXED_SPMM_ONLY=0,
 parameter integer RX_TIMEOUT_CYCLES=50000000,JOB_TIMEOUT_CYCLES=500000000
) (input logic clk,resetn,compute_tick,
 input logic [7:0] rx_data,input logic rx_valid,output logic rx_ready,
 output logic [7:0] tx_data,output logic tx_valid,tx_last,input logic tx_ready,tx_drained,
 output logic core_resetn,output logic raw_load_valid,input logic raw_load_ready,
 output logic [10:0] raw_load_addr,output logic [31:0] raw_load_data,
 output logic start_valid,input logic start_ready,output logic force_valid,
 output logic [1:0] force_mode,output logic [31:0] request_id,
 output logic c_read_valid,output logic [11:0] c_read_index,
 input logic c_read_ready,input logic [31:0] c_read_data,
 input logic cpu_done,trap,engine_busy,engine_done,engine_error,stats_ready,stats_error,
 input logic [1:0] selected_mode,
 input logic [31:0] engine_cycles,engine_mac,engine_reads,engine_writes,
 input logic [12:0] nnz_a,nnz_v,input logic [10:0] groups_a,
 input logic [6:0] empty_v_columns,max_a_row,
 input logic [31:0] load_postcycles,load_decision_cycles,format_cycles,prep_cycles,raw_reads,format_writes,
 input logic [11:0] accepted_loads,
 input logic engine_job_accept,input logic [31:0] overflow_mask,engine_error_code,
 output logic active,error_sticky,output logic frame_consumed,rejected_frame,
 output logic [31:0] launches,compute_elapsed,c_read_cycles,c_read_count,finalize_cycles
);
 localparam integer INPUT_BYTES=8196,RESPONSE_LENGTH=16480;
 typedef enum logic[4:0] {SYNC0,SYNC1,HEADER,PAYLOAD,CRC0,CRC1,START_JOB,WAIT_CPU,
  TX_HEADER,TX_META,TX_READ,TX_WORD,TX_CRC0,TX_CRC1,TX_DRAIN,LOCKED,LOAD_DRAIN} state_t;
 state_t state;
 logic [7:0] version,command_byte,crc_low;
 logic rx_fire;
 logic [31:0] tx_wait;
 logic [31:0] request_length,policy,response_status,response_length;
 logic [15:0] rx_crc,tx_crc;
 logic [13:0] payload_byte;
 logic [4:0] header_byte,meta_index;
 logic [1:0] byte_index;
 logic [31:0] pack_word,read_word,prefetch_word,timeout_count,job_wait;
 logic prefetch_valid;
 logic write_pending,framing_fault,invalid_header,load_fault,fatal_lock,crc_accepted;
 logic [12:0] c_index;
 logic [31:0] saved_meta[0:23];
 logic receiving;
 assign receiving=state==SYNC1 || state==HEADER || state==PAYLOAD || state==CRC0 || state==CRC1;
 // Pack the next word while the previous RAM write is outstanding. Only its
 // final byte needs the pending-write slot; simultaneous ACK/replacement is
 // safe because both words are sampled at the same rising edge.
 assign rx_ready=resetn && (state==SYNC0 || receiving) &&
  !(state==PAYLOAD && payload_byte[1:0]==3 && write_pending && !raw_load_ready);
 assign rx_fire=rx_valid && rx_ready;
 assign tx_last=state==TX_CRC1;
 // A fresh packet resets the compute domain, not the FT245 transport. A rejected frame
 // cannot leak accepted_words, FINISHED, cpu_done, features or mode to the next.
 assign core_resetn=resetn && state!=SYNC0;
 assign raw_load_valid=core_resetn && write_pending;
 assign start_valid=state==START_JOB && crc_accepted && !write_pending;
 assign force_valid=FIXED_SPMM_ONLY || policy!=3;
 assign force_mode=FIXED_SPMM_ONLY?2'd1:policy[1:0];
 // Prefetch one C word while serializing the current word's four bytes. The
 // registered RAM still has only one outstanding transaction. Hold its index
 // until ACK, including when TX stalls or falls back to TX_READ.
 assign c_read_valid=response_status==0 &&
  (state==TX_READ || (state==TX_WORD && c_index<4095 && !prefetch_valid));
 assign c_read_index=state==TX_WORD ? c_index[11:0]+12'd1 : c_index[11:0];
 assign active=state!=SYNC0;
 assign frame_consumed=rx_fire && (state==CRC1 || (state==HEADER && header_byte==9 && {rx_data,request_length[23:0]}!=INPUT_BYTES));
 assign rejected_frame=state==TX_HEADER && response_status!=0;
 function automatic [15:0] crc_byte(input [15:0] crc,input [7:0] data);
  reg [15:0] c;integer b;
  begin c=crc^{data,8'b0};for(b=0;b<8;b=b+1)c=c[15]?(c<<1)^16'h1021:c<<1;crc_byte=c;end
 endfunction
 task automatic respond(input [31:0] status);
  begin
   response_status<=status;response_length<=status==0?RESPONSE_LENGTH:0;
   header_byte<=0;byte_index<=0;meta_index<=0;c_index<=0;prefetch_valid<=0;tx_crc<=16'hffff;state<=TX_HEADER;
   if(status!=0)error_sticky<=1;
   if(status>=32'h80)fatal_lock<=1;
   saved_meta[0]<={30'b0,selected_mode};saved_meta[1]<=engine_cycles;saved_meta[2]<=engine_mac;
   saved_meta[3]<=engine_reads;saved_meta[4]<=engine_writes;
   saved_meta[5]<={19'b0,nnz_a};saved_meta[6]<={19'b0,nnz_v};saved_meta[7]<={21'b0,groups_a};
   saved_meta[8]<={25'b0,empty_v_columns};saved_meta[9]<={25'b0,max_a_row};
   saved_meta[10]<=load_postcycles;saved_meta[11]<=load_decision_cycles;
   saved_meta[12]<=format_cycles;saved_meta[13]<=prep_cycles;saved_meta[14]<=raw_reads;
   saved_meta[15]<=format_writes;saved_meta[16]<=compute_elapsed+1-prep_cycles-engine_cycles;
   saved_meta[17]<=0; // C port occupancy is observed after this snapshot.
   saved_meta[18]<={20'b0,accepted_loads};saved_meta[19]<=launches;
   saved_meta[20]<=overflow_mask;saved_meta[21]<=engine_error_code;
   saved_meta[22]<=compute_elapsed+1;saved_meta[23]<={31'b0,stats_ready};
  end
 endtask
 always_comb begin
  tx_valid=0;tx_data=8'hff;
  case(state)
   TX_HEADER:begin
    tx_valid=1;
    case(header_byte)
     0:tx_data=8'h5a;1:tx_data=8'ha5;2:tx_data=2;3:tx_data=8'h82;
     4,5,6,7:tx_data=request_id[8*(header_byte-4)+:8];
     8,9,10,11:tx_data=response_status[8*(header_byte-8)+:8];
     12,13,14,15:tx_data=response_length[8*(header_byte-12)+:8];
     default:tx_data=0;
    endcase
   end
   TX_META:begin tx_valid=1;tx_data=saved_meta[meta_index][8*byte_index+:8];end
   TX_WORD:begin tx_valid=1;tx_data=read_word[8*byte_index+:8];end
   TX_CRC0:begin tx_valid=1;tx_data=tx_crc[7:0];end
   TX_CRC1:begin tx_valid=1;tx_data=tx_crc[15:8];end
   default:begin end
  endcase
 end
 integer i;
 always_ff @(posedge clk)begin
  if(!resetn)begin
   state<=SYNC0;request_id<=0;request_length<=0;policy<=3;version<=0;command_byte<=0;
   rx_crc<=16'hffff;tx_crc<=16'hffff;crc_low<=0;payload_byte<=0;header_byte<=0;meta_index<=0;byte_index<=0;
   pack_word<=0;read_word<=0;prefetch_word<=0;prefetch_valid<=0;raw_load_addr<=0;raw_load_data<=0;write_pending<=0;
   framing_fault<=0;invalid_header<=0;load_fault<=0;fatal_lock<=0;crc_accepted<=0;
   timeout_count<=0;job_wait<=0;launches<=0;compute_elapsed<=0;c_read_cycles<=0;c_read_count<=0;c_index<=0;finalize_cycles<=0;tx_wait<=0;
   response_status<=0;response_length<=0;error_sticky<=0;
   for(i=0;i<24;i=i+1)saved_meta[i]<=0;
  end else begin
   if(write_pending && raw_load_ready)write_pending<=0;
   if(core_resetn && engine_job_accept)launches<=launches+1;
   if(c_read_valid)begin c_read_cycles<=c_read_cycles+1;if(c_read_ready)c_read_count<=c_read_count+1;end
   if(state==TX_WORD && c_read_valid && c_read_ready)begin
    prefetch_word<=c_read_data;prefetch_valid<=1;
   end
   if(receiving && !rx_fire)timeout_count<=timeout_count+1;else timeout_count<=0;

   if(receiving && timeout_count==RX_TIMEOUT_CYCLES-1)begin
    timeout_count<=0;write_pending<=0;
    respond(5);fatal_lock<=1; // A late USB suffix must never become another frame.
   end else case(state)
    SYNC0:begin
     write_pending<=0;crc_accepted<=0;launches<=0;compute_elapsed<=0;c_read_cycles<=0;c_read_count<=0;
     if(rx_fire && rx_data==8'ha5)begin state<=SYNC1;request_id<=0;framing_fault<=0;load_fault<=0;invalid_header<=0;fatal_lock<=0;end
    end
    SYNC1:if(rx_fire)begin
     if(rx_data==8'h5a)begin state<=HEADER;header_byte<=0;rx_crc<=16'hffff;end
     else if(rx_data!=8'ha5)state<=SYNC0;
    end
    HEADER:if(rx_fire)begin
     rx_crc<=crc_byte(rx_crc,rx_data);header_byte<=header_byte+1;
     case(header_byte)
      0:version<=rx_data;1:command_byte<=rx_data;
      2,3,4,5:request_id[8*(header_byte-2)+:8]<=rx_data;
      6,7,8,9:request_length[8*(header_byte-6)+:8]<=rx_data;
      default:begin end
     endcase
     if(header_byte==9)begin
      // Unknown lengths are rejected and lock until reset: no uncontrolled
      // stream can be misinterpreted as the next trusted raw frame.
      if({rx_data,request_length[23:0]}!=INPUT_BYTES)begin respond(2);fatal_lock<=1;end
      else begin invalid_header<=version!=2 || command_byte!=2;state<=PAYLOAD;payload_byte<=0;pack_word<=0;end
     end
    end
    PAYLOAD:if(rx_fire)begin
     rx_crc<=crc_byte(rx_crc,rx_data);pack_word<={rx_data,pack_word[31:8]};payload_byte<=payload_byte+1;
     if(payload_byte[1:0]==3)begin
      if(payload_byte==3)policy<={rx_data,pack_word[31:8]};
      else if(!invalid_header && !load_fault)begin
       if(write_pending && !raw_load_ready)begin load_fault<=1;error_sticky<=1;end
       else begin raw_load_addr<=payload_byte[12:2]-1;raw_load_data<={rx_data,pack_word[31:8]};write_pending<=1;end
      end
     end
     if(payload_byte==INPUT_BYTES-1)state<=CRC0;
    end
    CRC0:if(rx_fire)begin crc_low<=rx_data;state<=CRC1;end
    CRC1:if(rx_fire)begin
     if(framing_fault)respond(4);
     else if({rx_data,crc_low}!=rx_crc)respond(1);
     else if(invalid_header || policy>3 || (FIXED_SPMM_ONLY && policy!=3 && policy!=1))respond(2);
     else if(load_fault || stats_error)respond(3);
     else begin crc_accepted<=1;state<=LOAD_DRAIN;job_wait<=0;finalize_cycles<=0;end
    end
    LOAD_DRAIN:begin
     job_wait<=job_wait+1;finalize_cycles<=finalize_cycles+1;
     if(stats_error)respond(3);
     else if(!write_pending)begin
      if(accepted_loads!=2048)respond(3);else state<=START_JOB;
     end else if(job_wait==JOB_TIMEOUT_CYCLES-1)respond(32'h81);
    end
    START_JOB:begin
     finalize_cycles<=finalize_cycles+1;
     job_wait<=job_wait+1;
     if(stats_error)respond(3);
     else if(start_valid && start_ready)begin compute_elapsed<=0;state<=WAIT_CPU;end
     else if(job_wait==JOB_TIMEOUT_CYCLES-1)respond(32'h81);
    end
    WAIT_CPU:begin
     if(compute_tick)compute_elapsed<=compute_elapsed+1;job_wait<=job_wait+1;
     if(trap)respond(32'h80);
     else if(engine_error)respond(32'h82);
     else if(cpu_done && engine_done && !engine_busy)respond(0);
     else if(job_wait==JOB_TIMEOUT_CYCLES-1)respond(32'h81);
    end
    TX_HEADER:if(tx_valid && tx_ready)begin
     if(header_byte>=2)tx_crc<=crc_byte(tx_crc,tx_data);
     if(header_byte==15)begin header_byte<=0;state<=response_status==0?TX_META:TX_CRC0;end
     else header_byte<=header_byte+1;
    end
    TX_META:if(tx_valid && tx_ready)begin
     tx_crc<=crc_byte(tx_crc,tx_data);byte_index<=byte_index+1;
     if(byte_index==3)begin if(meta_index==23)state<=TX_READ;else meta_index<=meta_index+1;end
    end
    TX_READ:if(c_read_ready)begin read_word<=c_read_data;prefetch_valid<=0;byte_index<=0;state<=TX_WORD;end
    TX_WORD:if(tx_valid && tx_ready)begin
     tx_crc<=crc_byte(tx_crc,tx_data);byte_index<=byte_index+1;
     if(byte_index==3)begin
      if(c_index==4095)state<=TX_CRC0;
      else begin
       c_index<=c_index+1;
       if(prefetch_valid)begin read_word<=prefetch_word;prefetch_valid<=0;end
       else if(c_read_valid && c_read_ready)begin read_word<=c_read_data;prefetch_valid<=0;end
       else state<=TX_READ;
      end
     end
    end
    TX_CRC0:if(tx_ready)state<=TX_CRC1;
    TX_CRC1:if(tx_ready)state<=TX_DRAIN;
    TX_DRAIN:if(tx_drained)state<=fatal_lock?LOCKED:SYNC0;
    LOCKED:begin end
    default:state<=LOCKED;
   endcase
   // A stalled USB link cannot leave an apparently reusable half-frame session.
   // No automatic retransmission. Global reset and a new host session required.
   if(state>=TX_HEADER && state<=TX_DRAIN)begin
    if((tx_valid && tx_ready) || tx_drained)tx_wait<=0;
    else if(tx_wait==RX_TIMEOUT_CYCLES-1)begin state<=LOCKED;error_sticky<=1;end
    else tx_wait<=tx_wait+1;
   end else tx_wait<=0;
  end
 end
endmodule
