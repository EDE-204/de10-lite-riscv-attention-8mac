// Experimental column-tile kernel. Logical ABI2 is unchanged.
// B columns are cached once per LANES-column tile; A is cached per row.
// Writes are tile-major in time but use normal row-major C addresses/stride.
// Each lane owns an independent INT8 MAC/INT32 ACC and sparse merge cursors.
module spgemm_accel_top #(parameter integer LANES=1) (
 input logic clk,rst, input logic job_valid, output logic job_ready,
 input logic [767:0] job_config,
 output logic busy,done,error, output logic [31:0] error_code,
 output logic [31:0] kernel_cycles,executed_MAC,nnz_c,
 output logic [31:0] memory_transactions,value_word_reads,
 output logic [31:0] merge_comparisons,cache_hits,
 output logic [31:0] active_engine_cfg,active_mode,active_job_id,
 output logic [31:0] memory_reads,memory_writes,c_words_written,
 output logic [31:0] a_ptr_reads,a_idx_reads,a_val_reads,
 output logic [31:0] b_ptr_reads,b_idx_reads,b_val_reads,
 output logic [31:0] counter_overflow_mask,
 output logic mem_valid,mem_write, output logic [31:0] mem_addr,mem_wdata,
 output logic [3:0] mem_wstrb, input logic mem_ready,mem_error,
 input logic [31:0] mem_rdata
);
 localparam [4:0] IDLE=0,VAL_1=1,VAL_2=2,TILE_BEGIN=3,B_SELECT=4,
  B_DENSE=5,B_PTR0=6,B_PTR1=7,B_IDX=8,B_VALUE=9,B_NEXT=10,
  A_SELECT=11,A_DENSE=12,A_PTR0=13,A_PTR1=14,A_IDX=15,A_VALUE=16,
  DOT_INIT=17,DOT=18,WRITE_C=19,ROW_NEXT=20,ABORT=21,FINISHED=22,FAILED=23,
  VAL_3=24;
 logic [4:0] state;
 logic [31:0] cfg[0:23],incoming[0:23];
 logic [13:0] mk,kn,mn;
 logic [6:0] rounded_k,row_i,j_base,load_lane,write_lane;
 localparam integer LANE_BITS=LANES>1?$clog2(LANES):1;
 wire [LANE_BITS-1:0] load_slot=LANE_BITS'(load_lane);
 wire [LANE_BITS-1:0] write_slot=LANE_BITS'(write_lane);
 logic [31:0] origin;
 // Bounds and strides are registered only after full-width ABI validation.
 // Runtime address checks must not include descriptor multipliers in the
 // high-fanout cache-write enable/ABORT path.
 logic [31:0] a_ptr_end,a_idx_end,a_data_end,b_ptr_end,b_idx_end,b_data_end,c_end;
 logic [31:0] c_row_base;
 logic [6:0] a_stride,b_stride;
 logic [8:0] c_stride;
 logic [4:0] word_number,word_count;
 logic [12:0] cursor,finish;
 logic [6:0] element,a_count,b_count[0:LANES-1];
 logic [31:0] previous_index,word_tag,word_data;
 logic [5:0] index_reg;
 logic word_valid;
 // These small caches intentionally allow independent combinational reads.
 // They are not a claim of eight native M9K ports. Fitter resource mapping
 // and timing must be qualified for every LANES value before a kit run.
 (* ramstyle="logic" *) logic [5:0] a_indices[0:63];
 (* ramstyle="logic" *) logic signed [7:0] a_values[0:63];
 (* ramstyle="logic" *) logic [5:0] b_indices[0:LANES-1][0:63];
 (* ramstyle="logic" *) logic signed [7:0] b_values[0:LANES-1][0:63];
 logic [6:0] p_a[0:LANES-1],p_b[0:LANES-1];
 logic [LANES-1:0] lane_active,lane_finished,pair_valid,pair_ready;
 logic [LANES-1:0] lane_pending,lane_commit,lane_compare;
 logic signed [7:0] lane_a[0:LANES-1],lane_b[0:LANES-1];
 wire signed [31:0] lane_acc[0:LANES-1];
 logic dense_mode,spmm_mode,spgemm_mode,accept_job;
 logic issue,issue_write,pending,lat_write,address_bad,complete,address_fault_pending;
 logic [31:0] issue_addr,issue_data,lat_addr,lat_data;
 logic [4:0] issue_class,lat_class;
 logic [31:0] stats[0:20];
 logic [4:0] inc[0:20];
 logic [4:0] commits,comparisons;
 integer c,q,l,t,n,u;

 assign dense_mode=cfg[17]==0;
 assign spmm_mode=cfg[17]==1;
 assign spgemm_mode=cfg[17]==2;
 assign active_engine_cfg=cfg[15];
 assign active_mode=cfg[17];
 assign active_job_id=cfg[21];
 assign job_ready=!rst && !pending && (state==IDLE || state==FINISHED || state==FAILED);
 assign accept_job=job_valid && job_ready;
 always_comb for(c=0;c<24;c=c+1) incoming[c]=job_config[32*c+:32];

 // A single outstanding request, stable through ACK, with a low-valid gap.
 // Prefetch and C serialization share this port; no duplicate ACK consumption.
 assign mem_valid=pending && !rst;
 assign mem_write=lat_write;
 assign mem_addr=lat_addr;
 assign mem_wdata=lat_data;
 assign mem_wstrb=lat_write ? 4'hf : 4'h0;
 assign complete=mem_valid && mem_ready;
 always_comb begin
  issue=0;issue_write=0;issue_addr=0;issue_data=0;issue_class=20;
  case(state)
   B_DENSE:begin issue=1;issue_addr=origin+{25'b0,word_number,2'b00};issue_class=19;end
   B_PTR0:begin issue=1;issue_addr=cfg[6]+(({25'b0,j_base}+{25'b0,load_lane})<<2);issue_class=17;end
   B_PTR1:begin issue=1;issue_addr=cfg[6]+(({25'b0,j_base}+{25'b0,load_lane}+32'd1)<<2);issue_class=17;end
   B_IDX:begin issue=1;issue_addr=cfg[7]+{17'b0,cursor,2'b00};issue_class=18;end
   B_VALUE:begin issue=1;issue_addr=cfg[8]+{19'b0,cursor[12:2],2'b00};issue_class=19;end
   A_DENSE:begin issue=1;issue_addr=origin+{25'b0,word_number,2'b00};issue_class=16;end
   A_PTR0:begin issue=1;issue_addr=cfg[3]+{23'b0,row_i,2'b00};issue_class=14;end
   A_PTR1:begin issue=1;issue_addr=cfg[3]+({23'b0,row_i,2'b00}+32'd4);issue_class=14;end
   A_IDX:begin issue=1;issue_addr=cfg[4]+{17'b0,cursor,2'b00};issue_class=15;end
   A_VALUE:begin issue=1;issue_addr=cfg[5]+{19'b0,cursor[12:2],2'b00};issue_class=16;end
   WRITE_C:begin
    issue=1;issue_write=1;issue_class=20;
    issue_addr=c_row_base+(({25'b0,j_base}+{25'b0,write_lane})<<2);
    issue_data=lane_acc[write_slot];
   end
   default:;
  endcase
  address_bad=1;
  if(issue_addr[1:0]==0)case(issue_class)
   14:address_bad=!(issue_addr>=cfg[3] && issue_addr<a_ptr_end);
   15:address_bad=!(issue_addr>=cfg[4] && issue_addr<a_idx_end);
   16:address_bad=!(issue_addr>=cfg[5] && issue_addr<a_data_end);
   17:address_bad=!(issue_addr>=cfg[6] && issue_addr<b_ptr_end);
   18:address_bad=!(issue_addr>=cfg[7] && issue_addr<b_idx_end);
   19:address_bad=!(issue_addr>=cfg[8] && issue_addr<b_data_end);
   20:address_bad=!(issue_write && issue_addr>=cfg[11] && issue_addr<c_end);
   default:;
  endcase
 end
 always_ff @(posedge clk)begin
  if(rst)begin
   pending<=0;lat_write<=0;lat_addr<=0;lat_data<=0;lat_class<=20;address_fault_pending<=0;
  end
  else begin
   if(accept_job)address_fault_pending<=0;
   if(complete)pending<=0;
   if(!pending && issue && busy && state!=ABORT && !address_fault_pending)begin
    if(address_bad)address_fault_pending<=1;
    else begin
     pending<=1;lat_write<=issue_write;lat_addr<=issue_addr;lat_data<=issue_data;lat_class<=issue_class;
    end
   end
  end
 end

 genvar g;
 generate for(g=0;g<LANES;g=g+1)begin:gen_lane
  mac_lane mac(.clk(clk),.rst(rst),.clear(state==DOT_INIT),
   .flush(accept_job || state==ABORT),.pair_valid(pair_valid[g]),.pair_ready(pair_ready[g]),
   .a(lane_a[g]),.b(lane_b[g]),.acc(lane_acc[g]),.pending(lane_pending[g]),.commit(lane_commit[g]));
 end endgenerate
 always_comb begin
  commits=0;comparisons=0;
  for(l=0;l<LANES;l=l+1)begin
   lane_active[l]=({25'b0,j_base}+32'(l))<cfg[2];
   pair_valid[l]=0;lane_compare[l]=0;lane_a[l]=0;lane_b[l]=0;
   if(state==DOT && lane_active[l] && !lane_finished[l])begin
    if(p_a[l]<a_count)begin
     lane_a[l]=a_values[p_a[l][5:0]];
     if(!spgemm_mode)begin
      lane_b[l]=b_values[l][a_indices[p_a[l][5:0]]];
      pair_valid[l]=1;
     end else if(p_b[l]<b_count[l])begin
      lane_b[l]=b_values[l][p_b[l][5:0]];
      lane_compare[l]=1;
      pair_valid[l]=a_indices[p_a[l][5:0]]==b_indices[l][p_b[l][5:0]];
     end
    end
   end
   if(state==DOT && lane_commit[l])commits=commits+5'd1;
   if(lane_compare[l])comparisons=comparisons+5'd1;
  end
 end

 function automatic [31:0] sat_add(input logic [31:0] value,input logic [4:0] amount);
  logic [32:0] total;
  begin total={1'b0,value}+{28'b0,amount};sat_add=total[32]?32'hffffffff:total[31:0];end
 endfunction
 assign kernel_cycles=stats[1];assign executed_MAC=stats[2];
 assign memory_reads=stats[8];assign memory_writes=stats[9];
 assign merge_comparisons=stats[10];assign cache_hits=stats[11];
 assign a_ptr_reads=stats[14];assign a_idx_reads=stats[15];assign a_val_reads=stats[16];
 assign b_ptr_reads=stats[17];assign b_idx_reads=stats[18];assign b_val_reads=stats[19];
 always_comb begin
  for(t=0;t<21;t=t+1)inc[t]=0;
  inc[1]={4'b0,busy};inc[2]=commits;inc[10]=comparisons;
  // Cache hits mean committed dot operands supplied from local B-column cache.
  inc[11]=commits;
  if(complete)begin
   if(lat_write)inc[9]=1;else inc[8]=1;
   inc[lat_class]=1;
  end
 end
 always_ff @(posedge clk)begin
  if(rst || accept_job)begin
   for(u=0;u<21;u=u+1)stats[u]<=0;
   memory_transactions<=0;value_word_reads<=0;counter_overflow_mask<=0;
  end else begin
   for(u=0;u<21;u=u+1)begin
    stats[u]<=sat_add(stats[u],inc[u]);
    if({1'b0,stats[u]}+{28'b0,inc[u]}>33'h0ffffffff)counter_overflow_mask[u]<=1;
   end
   if(complete)begin
    memory_transactions<=sat_add(memory_transactions,5'd1);
    if(!lat_write && (lat_class==16 || lat_class==19))
     value_word_reads<=sat_add(value_word_reads,5'd1);
   end
  end
 end

 always_ff @(posedge clk)begin
  if(rst)begin
   state<=IDLE;busy<=0;done<=0;error<=0;error_code<=0;
   row_i<=0;j_base<=0;load_lane<=0;write_lane<=0;origin<=0;
   a_ptr_end<=0;a_idx_end<=0;a_data_end<=0;b_ptr_end<=0;b_idx_end<=0;b_data_end<=0;c_end<=0;
   c_row_base<=0;a_stride<=0;b_stride<=0;c_stride<=0;
   word_number<=0;word_count<=0;cursor<=0;finish<=0;element<=0;
   previous_index<=0;index_reg<=0;word_valid<=0;word_tag<=0;word_data<=0;
   a_count<=0;lane_finished<=0;c_words_written<=0;nnz_c<=0;
   mk<=0;kn<=0;mn<=0;rounded_k<=0;
   for(q=0;q<24;q=q+1)cfg[q]<=0;
   for(q=0;q<LANES;q=q+1)begin p_a[q]<=0;p_b[q]<=0;b_count[q]<=0;end
  end else if(accept_job)begin
   for(q=0;q<24;q=q+1)cfg[q]<=incoming[q];
   state<=VAL_1;busy<=1;done<=0;error<=0;error_code<=0;
   row_i<=0;j_base<=0;load_lane<=0;write_lane<=0;a_count<=0;
   c_words_written<=0;nnz_c<=0;word_valid<=0;lane_finished<=0;
  end else if(busy && state!=ABORT &&
              ((complete && mem_error) || address_fault_pending))begin
   state<=ABORT;error_code<=complete && mem_error ? 32'h1003 : 32'h1001;
  end else case(state)
   VAL_1:begin
    mk<=cfg[0][6:0]*cfg[1][6:0];kn<=cfg[1][6:0]*cfg[2][6:0];
    mn<=cfg[0][6:0]*cfg[2][6:0];rounded_k<=(cfg[1][6:0]+7'd3)&7'h7c;
    if(cfg[0]<1 || cfg[0]>64 || cfg[1]<1 || cfg[1]>64 || cfg[2]<1 || cfg[2]>64 ||
       cfg[12]>4096 || cfg[13]>4096 || cfg[5]!=32'h10004104 || cfg[8]!=32'h10009208 ||
       cfg[11]!=32'h1000a208 || cfg[9]!=0 || cfg[10]!=0 || cfg[15]!=4 || cfg[16]!=2 ||
       cfg[17]>2 || cfg[22]!=0 || cfg[23]!=0 || cfg[20][1:0]!=0 || cfg[20]>256)begin
     state<=FAILED;busy<=0;error<=1;error_code<=32'h1000;
    end else state<=VAL_2;
   end
   VAL_2:begin
    if(cfg[12]>{18'b0,mk} || cfg[13]>{18'b0,kn} || cfg[14]!={18'b0,mn} ||
       cfg[20]<{23'b0,cfg[2][6:0],2'b00} ||
       (dense_mode && (cfg[3]!=0 || cfg[4]!=0 || cfg[6]!=0 || cfg[7]!=0 || cfg[12]!=0 ||
        cfg[13]!=0 || cfg[18][1:0]!=0 || cfg[19][1:0]!=0 ||
        cfg[18]<{25'b0,rounded_k} || cfg[18]>64 || cfg[19]<{25'b0,rounded_k} || cfg[19]>64)) ||
       (spmm_mode && (cfg[3]!=32'h10000000 || cfg[4]!=32'h10000104 || cfg[6]!=0 || cfg[7]!=0 ||
        cfg[13]!=0 || cfg[18]!=0 || cfg[19][1:0]!=0 || cfg[19]<{25'b0,rounded_k} || cfg[19]>64)) ||
       (spgemm_mode && (cfg[3]!=32'h10000000 || cfg[4]!=32'h10000104 ||
        cfg[6]!=32'h10005104 || cfg[7]!=32'h10005208 || cfg[18]!=0 || cfg[19]!=0)))begin
     state<=FAILED;busy<=0;error<=1;error_code<=32'h1000;
    end else state<=VAL_3;
   end
   VAL_3:begin
    // All narrowed operands below have already passed full-width checks.
    a_stride<=cfg[18][6:0];b_stride<=cfg[19][6:0];c_stride<=cfg[20][8:0];
    a_ptr_end<=cfg[3]+(({25'b0,cfg[0][6:0]}+32'd1)<<2);
    a_idx_end<=cfg[4]+{17'b0,cfg[12][12:0],2'b00};
    a_data_end<=cfg[5]+(dense_mode ?
     ({25'b0,cfg[0][6:0]}*{25'b0,cfg[18][6:0]}) :
     (({19'b0,cfg[12][12:0]}+32'd3)&32'hfffffffc));
    b_ptr_end<=cfg[6]+(({25'b0,cfg[2][6:0]}+32'd1)<<2);
    b_idx_end<=cfg[7]+{17'b0,cfg[13][12:0],2'b00};
    b_data_end<=cfg[8]+(!spgemm_mode ?
     ({25'b0,cfg[2][6:0]}*{25'b0,cfg[19][6:0]}) :
     (({19'b0,cfg[13][12:0]}+32'd3)&32'hfffffffc));
    c_end<=cfg[11]+({25'b0,cfg[0][6:0]}*{23'b0,cfg[20][8:0]});
    state<=TILE_BEGIN;
   end
   TILE_BEGIN:begin load_lane<=0;state<=B_SELECT;end
   B_SELECT:begin
    if({25'b0,j_base}+{25'b0,load_lane}>=cfg[2])begin b_count[load_slot]<=0;state<=B_NEXT;end
    else if(!spgemm_mode)begin
     origin<=cfg[8]+({25'b0,j_base}+{25'b0,load_lane})*{25'b0,b_stride};
     word_number<=0;word_count<=5'((cfg[1][6:0]+7'd3)>>2);
     b_count[load_slot]<=cfg[1][6:0];state<=B_DENSE;
    end else begin word_valid<=0;state<=B_PTR0;end
   end
   B_DENSE:if(complete)begin
    for(n=0;n<4;n=n+1)if(32'(word_number)*4+32'(n)<cfg[1])begin
     b_indices[load_slot][32'(word_number)*4+n]<=6'(32'(word_number)*4+n);
     b_values[load_slot][32'(word_number)*4+n]<=mem_rdata[8*n+:8];
    end
    if(word_number+5'd1==word_count)state<=B_NEXT;else word_number<=word_number+5'd1;
   end
   B_PTR0:if(complete)begin
    if(mem_rdata>cfg[13] || mem_rdata>4096 || (j_base==0 && load_lane==0 && mem_rdata!=0))begin
     state<=ABORT;error_code<=32'h1002;
    end else begin cursor<=mem_rdata[12:0];state<=B_PTR1;end
   end
   B_PTR1:if(complete)begin
    if(mem_rdata>cfg[13] || mem_rdata>4096 || mem_rdata<{19'b0,cursor} ||
       mem_rdata-{19'b0,cursor}>cfg[1] ||
       ({25'b0,j_base}+{25'b0,load_lane}+1==cfg[2] && mem_rdata!=cfg[13]))begin
     state<=ABORT;error_code<=32'h1002;
    end else begin
     finish<=mem_rdata[12:0];b_count[load_slot]<=7'(mem_rdata-{19'b0,cursor});
     element<=0;previous_index<=0;state<=mem_rdata=={19'b0,cursor}?B_NEXT:B_IDX;
    end
   end
   B_IDX:if(complete)begin
    if(mem_rdata>=cfg[1] || (element!=0 && mem_rdata<=previous_index))begin
     state<=ABORT;error_code<=32'h1002;
    end else begin
     b_indices[load_slot][element[5:0]]<=mem_rdata[5:0];index_reg<=mem_rdata[5:0];
     previous_index<=mem_rdata;
     if(word_valid && word_tag==(cfg[8]+{19'b0,cursor[12:2],2'b00}))begin
      b_values[load_slot][element[5:0]]<=word_data[8*cursor[1:0]+:8];
      cursor<=cursor+13'd1;element<=element+7'd1;
      state<=cursor+13'd1==finish?B_NEXT:B_IDX;
     end else state<=B_VALUE;
    end
   end
   B_VALUE:if(complete)begin
    word_valid<=1;word_tag<=cfg[8]+{19'b0,cursor[12:2],2'b00};word_data<=mem_rdata;
    b_values[load_slot][element[5:0]]<=mem_rdata[8*cursor[1:0]+:8];
    cursor<=cursor+13'd1;element<=element+7'd1;state<=cursor+13'd1==finish?B_NEXT:B_IDX;
   end
   B_NEXT:begin
    if(load_lane+7'd1<7'(LANES))begin load_lane<=load_lane+7'd1;state<=B_SELECT;end
    else begin row_i<=0;c_row_base<=cfg[11];state<=A_SELECT;end
   end
   A_SELECT:begin
    if(dense_mode)begin
     origin<=cfg[5]+{25'b0,row_i}*{25'b0,a_stride};word_number<=0;
     word_count<=5'((cfg[1][6:0]+7'd3)>>2);a_count<=cfg[1][6:0];state<=A_DENSE;
    end else begin word_valid<=0;state<=A_PTR0;end
   end
   A_DENSE:if(complete)begin
    for(n=0;n<4;n=n+1)if(32'(word_number)*4+32'(n)<cfg[1])begin
     a_indices[32'(word_number)*4+n]<=6'(32'(word_number)*4+n);
     a_values[32'(word_number)*4+n]<=mem_rdata[8*n+:8];
    end
    if(word_number+5'd1==word_count)state<=DOT_INIT;else word_number<=word_number+5'd1;
   end
   A_PTR0:if(complete)begin
    if(mem_rdata>cfg[12] || mem_rdata>4096 || (row_i==0 && mem_rdata!=0))begin
     state<=ABORT;error_code<=32'h1002;
    end else begin cursor<=mem_rdata[12:0];state<=A_PTR1;end
   end
   A_PTR1:if(complete)begin
    if(mem_rdata>cfg[12] || mem_rdata>4096 || mem_rdata<{19'b0,cursor} ||
       mem_rdata-{19'b0,cursor}>cfg[1] || ({25'b0,row_i}+1==cfg[0] && mem_rdata!=cfg[12]))begin
     state<=ABORT;error_code<=32'h1002;
    end else begin
     finish<=mem_rdata[12:0];a_count<=7'(mem_rdata-{19'b0,cursor});element<=0;previous_index<=0;
     state<=mem_rdata=={19'b0,cursor}?DOT_INIT:A_IDX;
    end
   end
   A_IDX:if(complete)begin
    if(mem_rdata>=cfg[1] || (element!=0 && mem_rdata<=previous_index))begin
     state<=ABORT;error_code<=32'h1002;
    end else begin
     a_indices[element[5:0]]<=mem_rdata[5:0];index_reg<=mem_rdata[5:0];previous_index<=mem_rdata;
     if(word_valid && word_tag==(cfg[5]+{19'b0,cursor[12:2],2'b00}))begin
      a_values[element[5:0]]<=word_data[8*cursor[1:0]+:8];
      cursor<=cursor+13'd1;element<=element+7'd1;state<=cursor+13'd1==finish?DOT_INIT:A_IDX;
     end else state<=A_VALUE;
    end
   end
   A_VALUE:if(complete)begin
    word_valid<=1;word_tag<=cfg[5]+{19'b0,cursor[12:2],2'b00};word_data<=mem_rdata;
    a_values[element[5:0]]<=mem_rdata[8*cursor[1:0]+:8];
    cursor<=cursor+13'd1;element<=element+7'd1;state<=cursor+13'd1==finish?DOT_INIT:A_IDX;
   end
   DOT_INIT:begin
    for(q=0;q<LANES;q=q+1)begin p_a[q]<=0;p_b[q]<=0;lane_finished[q]<=!lane_active[q];end
    state<=DOT;
   end
   DOT:begin
    for(q=0;q<LANES;q=q+1)if(lane_active[q] && !lane_finished[q])begin
     if(p_a[q]>=a_count || (spgemm_mode && p_b[q]>=b_count[q]))lane_finished[q]<=1;
     else if(!spgemm_mode)begin
      if(pair_valid[q] && pair_ready[q])begin
       p_a[q]<=p_a[q]+7'd1;
       if(p_a[q]+7'd1==a_count)lane_finished[q]<=1;
      end
     end else if(a_indices[p_a[q][5:0]]<b_indices[q][p_b[q][5:0]])p_a[q]<=p_a[q]+7'd1;
     else if(a_indices[p_a[q][5:0]]>b_indices[q][p_b[q][5:0]])p_b[q]<=p_b[q]+7'd1;
     else if(pair_valid[q] && pair_ready[q])begin p_a[q]<=p_a[q]+7'd1;p_b[q]<=p_b[q]+7'd1;end
    end
    if((&lane_finished) && !(|lane_pending))begin write_lane<=0;state<=WRITE_C;end
   end
   WRITE_C:if(complete)begin
    c_words_written<=c_words_written+32'd1;
    if(lat_data!=0)nnz_c<=nnz_c+32'd1;
    if(write_lane+7'd1>=7'(LANES) || {25'b0,j_base}+{25'b0,write_lane}+1>=cfg[2])state<=ROW_NEXT;
    else write_lane<=write_lane+7'd1;
   end
   ROW_NEXT:begin
    if({25'b0,row_i}+1<cfg[0])begin
     row_i<=row_i+7'd1;c_row_base<=c_row_base+{23'b0,c_stride};state<=A_SELECT;
    end
    else if({25'b0,j_base}+32'(LANES)<cfg[2])begin j_base<=j_base+7'(LANES);state<=TILE_BEGIN;end
    else if(c_words_written=={18'b0,mn})begin state<=FINISHED;busy<=0;done<=1;end
    else begin state<=ABORT;error_code<=32'h1004;end
   end
   ABORT:if(!pending)begin state<=FAILED;busy<=0;done<=0;error<=1;end
   default:;
  endcase
 end
 initial if(!(LANES==1 || LANES==2 || LANES==4 || LANES==8))$error("LANES must be1,2,4or8");
endmodule
