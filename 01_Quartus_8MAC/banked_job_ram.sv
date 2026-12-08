// Generated stage2 isolated memory candidate. Logical ABI2 addresses unchanged.
module banked_job_ram(input logic clk,resetn,load_bank,run_bank,run_enable,
 input logic cpu_valid,output logic cpu_ready,input logic [31:0] cpu_addr,cpu_wdata,
 input logic [3:0] cpu_wstrb,output logic [31:0] cpu_rdata,
 input logic acc_valid,output logic acc_ready,input logic [31:0] acc_addr,acc_wdata,
 input logic [3:0] acc_wstrb,output logic [31:0] acc_rdata,
 input logic prep_valid,output logic prep_ready,input logic [31:0] prep_addr,prep_data,
 input logic [3:0] prep_wstrb,output logic access_fault,input logic tx_bank,cpu_result_select,host_valid,output logic host_ready,input logic [11:0] host_index,output logic [31:0] host_data);
 localparam [31:0] BASE=32'h10000000,CBASE=32'h1000a208,DESC=32'h1000e400,DONE=32'h1000e20c;
 function automatic bit operand(input logic [31:0] address);
  operand=(address>=BASE && address<CBASE) || (address>=DESC && address<DESC+96) || address==DONE;
 endfunction
 function automatic logic [31:0] bank_address(input logic [31:0] address);
  if(address>=DESC && address<DESC+96)bank_address=CBASE+(address-DESC);
  else if(address==DONE)bank_address=CBASE+96;
  else bank_address=address;
 endfunction
 wire cp=operand(cpu_addr),ap=operand(acc_addr);
 wire [1:0] cr,ar;wire [31:0] cq[0:1],aq[0:1];
 wire [1:0] formatter_ready,engine_ready;
 wire tr,ta,tail_fault;wire [31:0] tq,tb;
 logic cpu_response_operand,acc_response_operand,cpu_response_bank,acc_response_bank;
 logic local_fault;
 assign access_fault=local_fault || tail_fault;
 genvar b;
 generate for(b=0;b<2;b=b+1)begin:bank
  wire formatter=load_bank==b;
  wire engine=run_bank==b;
  wire bank_acc_valid=(formatter && prep_valid) || (engine && ap && acc_valid);
  logic response_formatter;
  always_ff @(posedge clk)begin
   if(!resetn)response_formatter<=0;
   else if(bank_acc_valid && !ar[b])response_formatter<=formatter && prep_valid;
  end
  assign formatter_ready[b]=ar[b] && response_formatter;
  assign engine_ready[b]=ar[b] && !response_formatter;
  stage2_packed_operand memory(
   .clk(clk),.resetn(resetn),.cpu_valid(cpu_valid && cp && engine),.cpu_ready(cr[b]),
   .cpu_addr(bank_address(cpu_addr)),.cpu_wdata(cpu_wdata),.cpu_wstrb(cpu_wstrb),.cpu_rdata(cq[b]),
   .acc_valid(bank_acc_valid),.acc_ready(ar[b]),
   .acc_addr(formatter && prep_valid ? bank_address(prep_addr) : bank_address(acc_addr)),
   .acc_wdata(formatter && prep_valid ? prep_data : acc_wdata),
   .acc_wstrb(formatter && prep_valid ? prep_wstrb : acc_wstrb),.acc_rdata(aq[b]));
 end endgenerate
 stage2_result_memory #(.RESULT_BANKS(2),.COMPACT(1)) shared_result_tail(
  .clk(clk),.resetn(resetn),.run_bank(run_bank),.host_valid(host_valid),.host_ready(host_ready),.host_index(host_index),.host_data(host_data),.tx_bank(tx_bank),
  .cpu_bank(cpu_result_select ? tx_bank : run_bank),
  .cpu_valid(cpu_valid && !cp),.cpu_ready(tr),.cpu_addr(cpu_addr),.cpu_wdata(cpu_wdata),.cpu_wstrb(cpu_wstrb),.cpu_rdata(tq),
  .acc_valid(acc_valid && !ap),.acc_ready(ta),.acc_addr(acc_addr),.acc_wdata(acc_wdata),.acc_wstrb(acc_wstrb),.acc_rdata(tb),
  .access_fault(tail_fault));
 // Child ready pulses already register accepted transactions. Response
 // tags capture on the same acceptance edge, never from the next live address.
 assign cpu_ready=(|cr) || tr;
 assign cpu_rdata=cpu_response_operand?cq[cpu_response_bank]:tq;
 assign acc_ready=(|engine_ready) || ta;
 assign acc_rdata=acc_response_operand?aq[acc_response_bank]:tb;
 assign prep_ready=|formatter_ready;
 always_ff @(posedge clk)begin
  if(!resetn)begin
   cpu_response_operand<=0;acc_response_operand<=0;cpu_response_bank<=0;acc_response_bank<=0;
  end else begin
   if(cpu_valid && cpu_addr[1:0]==0)begin
    if(cp && !cr[run_bank])begin cpu_response_operand<=1;cpu_response_bank<=run_bank;end
    else if(!cp && !tr)cpu_response_operand<=0;
   end
   if(acc_valid && acc_addr[1:0]==0)begin
    if(ap && !ar[run_bank] && !(prep_valid && load_bank==run_bank))begin
     acc_response_operand<=1;acc_response_bank<=run_bank;
    end else if(!ap && !ta)acc_response_operand<=0;
   end
  end
 end
 always_ff @(posedge clk)begin
  if(!resetn)local_fault<=0;
  else if((cpu_valid && (cpu_addr[1:0]!=0 || cpu_addr<BASE || cpu_addr>=32'h1001330c)) ||
    (acc_valid && (acc_addr[1:0]!=0 || acc_addr<BASE || acc_addr>=32'h1001330c)) ||
    (prep_valid && (!operand(prep_addr) || prep_addr[1:0]!=0)) ||
    (prep_valid && run_enable && load_bank==run_bank) ||
    (prep_valid && acc_valid && ap && load_bank==run_bank))local_fault<=1;
 end
endmodule

module stage2_result_memory #(parameter integer RESULT_BANKS=1,COMPACT=1)(
 input logic clk,resetn,run_bank,cpu_bank,tx_bank,host_valid,output logic host_ready,input logic [11:0] host_index,output logic [31:0] host_data,
 input logic cpu_valid,output logic cpu_ready,input logic [31:0] cpu_addr,cpu_wdata,
 input logic [3:0] cpu_wstrb,output logic [31:0] cpu_rdata,
 input logic acc_valid,output logic acc_ready,input logic [31:0] acc_addr,acc_wdata,
 input logic [3:0] acc_wstrb,output logic [31:0] acc_rdata,output logic access_fault);
 localparam [31:0] CBASE=32'h1000a208,CEND=32'h1000e208,CTRL=32'h1000e208,
   STACK=32'h10012f00,ENDRAM=32'h1001330c;
 function automatic bit is_c(input logic [31:0] a);is_c=a>=CBASE && a<CEND && a[1:0]==0;endfunction
 function automatic bit is_stack(input logic [31:0] a);
  is_stack=a>=(COMPACT ? STACK : CEND) && a<ENDRAM && a[1:0]==0;
 endfunction
 wire cc=is_c(cpu_addr),ac=is_c(acc_addr);
 wire cs=is_stack(cpu_addr) && (COMPACT || cpu_addr!=CTRL);
 wire az=is_stack(acc_addr) && (COMPACT || acc_addr!=CTRL);
 wire cx=cpu_addr==CTRL,ax=acc_addr==CTRL;
 wire [RESULT_BANKS-1:0] ccr,car;wire [31:0] ccq[0:RESULT_BANKS-1],caq[0:RESULT_BANKS-1];
 wire sr,sa,xr,xa;wire [31:0] sq,sb,xq,xb;
 wire cpu_sel=RESULT_BANKS==1 ? 1'b0 : cpu_bank;
 wire acc_sel=RESULT_BANKS==1 ? 1'b0 : run_bank;
 logic [1:0] cpu_response_region,acc_response_region;
 logic cpu_response_bank,acc_response_bank;
 genvar c;
 generate for(c=0;c<RESULT_BANKS;c=c+1)begin:result_bank
  data_bram #(.BASE(CBASE),.WORDS(4096)) result(
   .clk(clk),.resetn(resetn),.cpu_valid(host_valid && tx_bank==c),.cpu_ready(ccr[c]),
   .cpu_addr(CBASE+{18'b0,host_index,2'b00}),.cpu_wdata(32'b0),.cpu_wstrb(4'b0),.cpu_rdata(ccq[c]),
   .acc_valid(acc_valid && ac && acc_sel==c),.acc_ready(car[c]),.acc_addr(acc_addr),
   .acc_wdata(acc_wdata),.acc_wstrb(acc_wstrb),.acc_rdata(caq[c]));
 end endgenerate
 data_bram #(.BASE(COMPACT ? STACK : CEND),.WORDS(COMPACT ? 259 : 5185)) stack(
  .clk(clk),.resetn(resetn),.cpu_valid(cpu_valid && cs),.cpu_ready(sr),.cpu_addr(cpu_addr),
  .cpu_wdata(cpu_wdata),.cpu_wstrb(cpu_wstrb),.cpu_rdata(sq),
  .acc_valid(acc_valid && az),.acc_ready(sa),.acc_addr(acc_addr),
  .acc_wdata(acc_wdata),.acc_wstrb(acc_wstrb),.acc_rdata(sb));
 // Two physical words keep data_bram's $clog2(WORDS) address width >=1;
 // decode above deliberately exposes only the single CTRL word.
 data_bram #(.BASE(CTRL),.WORDS(2)) control(
  .clk(clk),.resetn(resetn),.cpu_valid(cpu_valid && cx),.cpu_ready(xr),.cpu_addr(cpu_addr),
  .cpu_wdata(cpu_wdata),.cpu_wstrb(cpu_wstrb),.cpu_rdata(xq),
  .acc_valid(acc_valid && ax),.acc_ready(xa),.acc_addr(acc_addr),
  .acc_wdata(acc_wdata),.acc_wstrb(acc_wstrb),.acc_rdata(xb));
 logic host_response_bank;
 assign host_ready=|ccr;assign host_data=ccq[host_response_bank];
 always_ff @(posedge clk)begin
  if(!resetn)host_response_bank<=0;
  else if(host_valid && !host_ready)host_response_bank<=tx_bank;
 end
 assign cpu_ready=sr || xr;
 assign cpu_rdata=cpu_response_region==1?sq:xq;
 assign acc_ready=(|car) || sa || xa;
 assign acc_rdata=acc_response_region==0?caq[acc_response_bank]:acc_response_region==1?sb:xb;
 always_ff @(posedge clk)begin
  if(!resetn)begin
   cpu_response_region<=0;acc_response_region<=0;cpu_response_bank<=0;acc_response_bank<=0;
  end else begin
   if(cpu_valid)begin
    if(cc && !ccr[cpu_sel])begin cpu_response_region<=0;cpu_response_bank<=cpu_sel;end
    else if(cs && !sr)cpu_response_region<=1;
    else if(cx && !xr)cpu_response_region<=2;
   end
   if(acc_valid)begin
    if(ac && !car[acc_sel])begin acc_response_region<=0;acc_response_bank<=acc_sel;end
    else if(az && !sa)acc_response_region<=1;
    else if(ax && !xa)acc_response_region<=2;
   end
  end
 end
 always_ff @(posedge clk)begin
  if(!resetn)access_fault<=0;
  else if((cpu_valid && !(cs || cx)) || (acc_valid && !(ac || az || ax)))access_fault<=1;
 end
endmodule

module stage2_packed_operand(
 input logic clk,resetn,
 input logic cpu_valid,output logic cpu_ready,input logic [31:0] cpu_addr,cpu_wdata,
 input logic [3:0] cpu_wstrb,output logic [31:0] cpu_rdata,
 input logic acc_valid,output logic acc_ready,input logic [31:0] acc_addr,acc_wdata,
 input logic [3:0] acc_wstrb,output logic [31:0] acc_rdata);
 localparam [31:0] BASE=32'h10000000,AI=32'h10000104,AV=32'h10004104,
  BI=32'h10005208,BV=32'h10009208;
 function automatic bit ix(input logic [31:0] a);
  ix=(a>=AI && a<AV)||(a>=BI && a<BV);
 endfunction
 function automatic [12:0] ix_address(input logic [31:0] a);
  ix_address=a>=BI ? 13'd4096+13'((a-BI)>>2) : 13'((a-AI)>>2);
 endfunction
 function automatic [31:0] normal(input logic [31:0] a);
  normal=a>=BV ? a-32'h8000 : a>=AV ? a-32'h4000 : a;
 endfunction
 wire ci=ix(cpu_addr),ai=ix(acc_addr);
 wire cr,ar,cir,air;wire [31:0] cq,aq,ciq,aiq;
 function automatic bit regular_range(input logic [31:0] a);
  regular_range=a[1:0]==0 && ((a>=32'h10000000 && a<32'h10000104) ||
   (a>=32'h10004104 && a<32'h10005208) ||
   (a>=32'h10009208 && a<32'h1000a280));
 endfunction
 logic cpu_response_index,acc_response_index;
 stage2_regular_memory regular(
  .clk(clk),.resetn(resetn),.cpu_valid(cpu_valid && !ci),.cpu_ready(cr),
  .cpu_addr(cpu_addr),.cpu_wdata(cpu_wdata),.cpu_wstrb(cpu_wstrb),.cpu_rdata(cq),
  .acc_valid(acc_valid && !ai),.acc_ready(ar),.acc_addr(acc_addr),
  .acc_wdata(acc_wdata),.acc_wstrb(acc_wstrb),.acc_rdata(aq));
 stage2_index_memory indices(
  .clk(clk),.resetn(resetn),.cpu_valid(cpu_valid && ci && cpu_addr[1:0]==0),.cpu_ready(cir),
  .cpu_index(ix_address(cpu_addr)),.cpu_wdata(cpu_wdata),.cpu_wstrb(cpu_wstrb),.cpu_rdata(ciq),
  .acc_valid(acc_valid && ai && acc_addr[1:0]==0),.acc_ready(air),.acc_index(ix_address(acc_addr)),
  .acc_wdata(acc_wdata),.acc_wstrb(acc_wstrb),.acc_rdata(aiq));
 assign cpu_ready=cir || cr;assign acc_ready=air || ar;
 assign cpu_rdata=cpu_response_index?ciq:cq;assign acc_rdata=acc_response_index?aiq:aq;
 always_ff @(posedge clk)begin
  if(!resetn)begin cpu_response_index<=0;acc_response_index<=0;end
  else begin
   if(cpu_valid && cpu_addr[1:0]==0)begin
    if(ci && !cir)cpu_response_index<=1;
    else if(!ci && !cr && regular_range(cpu_addr))cpu_response_index<=0;
   end
   if(acc_valid && acc_addr[1:0]==0)begin
    if(ai && !air)acc_response_index<=1;
    else if(!ai && !ar && regular_range(acc_addr))acc_response_index<=0;
   end
  end
 end
endmodule

module stage2_index_memory(
 input logic clk,resetn,
 input logic cpu_valid,output logic cpu_ready,input logic [12:0] cpu_index,
 input logic [31:0] cpu_wdata,input logic [3:0] cpu_wstrb,output logic [31:0] cpu_rdata,
 input logic acc_valid,output logic acc_ready,input logic [12:0] acc_index,
 input logic [31:0] acc_wdata,input logic [3:0] acc_wstrb,output logic [31:0] acc_rdata);
 wire ca=resetn && cpu_valid && !cpu_ready,aa=resetn && acc_valid && !acc_ready;
 wire [7:0] cl,al;wire [2:0] ch,ah;
 logic chr,ahr;
 stage2_index_lane #(.WIDTH(8)) low_byte(.clk(clk),.ca(ca),.aa(aa),
  .ci(cpu_index),.ai(acc_index),.cd(cpu_wdata[7:0]),.ad(acc_wdata[7:0]),
  .cw(cpu_wstrb[0]),.aw(acc_wstrb[0]),.cq(cl),.aq(al));
 genvar h;
 generate for(h=0;h<3;h=h+1)begin:high_byte
  stage2_index_lane #(.WIDTH(1)) nonzero(.clk(clk),.ca(ca),.aa(aa),
   .ci(cpu_index),.ai(acc_index),.cd(|cpu_wdata[8*(h+1)+:8]),.ad(|acc_wdata[8*(h+1)+:8]),
   .cw(cpu_wstrb[h+1]),.aw(acc_wstrb[h+1]),.cq(ch[h]),.aq(ah[h]));
 end endgenerate
 assign cpu_rdata=chr ? {7'b0,ch[2],7'b0,ch[1],7'b0,ch[0],cl}:32'b0;
 assign acc_rdata=ahr ? {7'b0,ah[2],7'b0,ah[1],7'b0,ah[0],al}:32'b0;
 always_ff @(posedge clk)begin
  if(!resetn)begin cpu_ready<=0;acc_ready<=0;chr<=0;ahr<=0;end
  else begin cpu_ready<=ca;acc_ready<=aa;
   if(ca && cpu_wstrb==0)chr<=1;if(aa && acc_wstrb==0)ahr<=1;
  end
 end
 // synthesis translate_off
 always @(posedge clk)if(ca && aa && cpu_index==acc_index && ((|cpu_wstrb)||(|acc_wstrb)))
  $fatal(1,"Unsupported packed cross-port collision");
 // synthesis translate_on
endmodule

module stage2_index_lane #(parameter integer WIDTH=8)(
 input logic clk,ca,aa,input logic [12:0] ci,ai,
 input logic [WIDTH-1:0] cd,ad,input logic cw,aw,
 output logic [WIDTH-1:0] cq,aq);
`ifdef STAGE2_BEHAVIORAL_RAM
 // Unit/native simulation only; the production branch is Intel's M9K primitive.
 logic [WIDTH-1:0] words[0:8191];logic [12:0] cr,ar;
 initial for(integer i=0;i<8192;i=i+1)words[i]=WIDTH'(32'hc0def00d ^ i);
 always_ff @(posedge clk)begin
  if(ca)begin cr<=ci;if(cw)words[ci]<=cd;end
  if(aa)begin ar<=ai;if(aw)words[ai]<=ad;end
 end
 assign cq=words[cr];assign aq=words[ar];
`else
 altsyncram #(.intended_device_family("MAX 10"),.operation_mode("BIDIR_DUAL_PORT"),
  .ram_block_type("M9K"),.lpm_type("altsyncram"),
  .width_a(WIDTH),.widthad_a(13),.numwords_a(8192),.width_byteena_a(1),
  .width_b(WIDTH),.widthad_b(13),.numwords_b(8192),.width_byteena_b(1),
  .outdata_reg_a("UNREGISTERED"),.outdata_reg_b("UNREGISTERED"),
  .address_reg_b("CLOCK1"),.indata_reg_b("CLOCK1"),.wrcontrol_wraddress_reg_b("CLOCK1"),
  .byteena_reg_b("CLOCK1"),.rdcontrol_reg_b("CLOCK1"),
  .clock_enable_input_a("NORMAL"),.clock_enable_input_b("NORMAL"),
  .clock_enable_output_a("BYPASS"),.clock_enable_output_b("BYPASS"),
  .read_during_write_mode_port_a("NEW_DATA_NO_NBE_READ"),
  .read_during_write_mode_port_b("NEW_DATA_NO_NBE_READ"),
  .read_during_write_mode_mixed_ports("DONT_CARE"),.power_up_uninitialized("TRUE")) ram_primitive(
  .clock0(clk),.clock1(clk),.clocken0(ca),.clocken1(aa),.clocken2(1'b1),.clocken3(1'b1),
  .aclr0(1'b0),.aclr1(1'b0),.address_a(ci),.address_b(ai),.data_a(cd),.data_b(ad),
  .byteena_a(1'b1),.byteena_b(1'b1),.wren_a(ca && cw),.wren_b(aa && aw),
  .rden_a(ca && !cw),.rden_b(aa && !aw),.addressstall_a(1'b0),.addressstall_b(1'b0),
  .q_a(cq),.q_b(aq),.eccstatus());
`endif
endmodule

`ifdef STAGE2_BEHAVIORAL_RAM
module stage2_regular_memory(input logic clk, resetn,
 input logic cpu_valid, output logic cpu_ready,
 input logic [31:0] cpu_addr,cpu_wdata,input logic [3:0] cpu_wstrb,
 output logic [31:0] cpu_rdata,
 input logic acc_valid,output logic acc_ready,
 input logic [31:0] acc_addr,acc_wdata,input logic [3:0] acc_wstrb,
 output logic [31:0] acc_rdata);
 localparam integer WORDS=2208;
 function automatic bit regular_range(input logic [31:0] a);
  regular_range=a[1:0]==0 && ((a>=32'h10000000 && a<32'h10000104) ||
   (a>=32'h10004104 && a<32'h10005208) ||
   (a>=32'h10009208 && a<32'h1000a280));
 endfunction

 logic [31:0] words[0:WORDS-1];
 initial for(integer i=0;i<WORDS;i=i+1)words[i]=32'hc0def00d ^ i;
 logic cpu_range; assign cpu_range = regular_range(cpu_addr);
 logic acc_range; assign acc_range = regular_range(acc_addr);
 logic [31:0] cpu_ix; assign cpu_ix = {20'b0,cpu_addr[13:2]};
 logic [31:0] acc_ix; assign acc_ix = {20'b0,acc_addr[13:2]};
 integer b;
 always_ff @(posedge clk) begin
  if(!resetn)begin cpu_ready<=0;acc_ready<=0;cpu_rdata<=0;acc_rdata<=0;end
  else begin
   cpu_ready<=0;acc_ready<=0;
   if(cpu_valid&&!cpu_ready&&cpu_range)begin
    cpu_rdata<=words[cpu_ix];
    for(b=0;b<4;b=b+1)if(cpu_wstrb[b])words[cpu_ix][8*b+:8]<=cpu_wdata[8*b+:8];
    cpu_ready<=1;
   end
   if(acc_valid&&!acc_ready&&acc_range)begin
    acc_rdata<=words[acc_ix];
    for(b=0;b<4;b=b+1)if(acc_wstrb[b])words[acc_ix][8*b+:8]<=acc_wdata[8*b+:8];
    acc_ready<=1;
   end
  end
 end
endmodule

`else
// MAX 10 implementation of the existing SoC accepted-transaction interface.
// Store return data is unused. Concurrent accesses to the same address are
// allowed only when both ports read. CPU/accelerator firmware obeys this rule.
module stage2_regular_memory(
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
 localparam integer WORDS=2208;
 function automatic bit regular_range(input logic [31:0] a);
  regular_range=a[1:0]==0 && ((a>=32'h10000000 && a<32'h10000104) ||
   (a>=32'h10004104 && a<32'h10005208) ||
   (a>=32'h10009208 && a<32'h1000a280));
 endfunction

    localparam integer AW = $clog2(WORDS);
    wire cpu_range=regular_range(cpu_addr);
    wire acc_range=regular_range(acc_addr);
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
        .address_a(cpu_addr[13:2]), .address_b(acc_addr[13:2]),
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
endmodule

`endif
