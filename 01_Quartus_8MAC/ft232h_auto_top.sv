module ft232h_auto_top #(parameter ROM_FILE="firmware_integrated.hex",
 parameter integer FIXED_SPMM_ONLY=0,FIFO_ADDR_BITS=9)
 (input logic clk50,resetn,ft_clk,inout wire [7:0] ft_data,
 input logic ft_rxf_n,ft_txe_n,output logic ft_rd_n,ft_wr_n,ft_oe_n,ft_siwu_n,
 output logic active,error_sticky,output logic [1:0] selected_mode,output logic engine_busy,cpu_done);
 wire clk=clk50;
 logic link_resetn,input_rx_valid,input_rx_ready,rx_valid,rx_ready;
 logic [7:0] input_rx_data,rx_data,tx_data;logic tx_valid,tx_ready,tx_last,tx_drained;
 logic window_fault;logic [1:0] occupied;logic [31:0] admitted,replayed,overlap_bytes;
 logic load_bank,run_bank,tx_bank,loader_enable,run_enable,release_window;
 logic [1:0] completed;
 logic [31:0] done_cycles[0:1],done_mac[0:1],done_reads[0:1],done_writes[0:1],done_overflow[0:1],done_error_code[0:1];
 logic [31:0] kernel_tx_overlap_cycles;
 logic [1:0] prepared;
 logic [1:0] br_rx_ready,br_tx_valid,br_tx_last,br_tx_ready,br_tx_drained;
 logic [7:0] br_tx_data[0:1];
 logic [1:0] br_resetn,br_load_valid,br_load_ready,br_start_valid,br_start_ready,br_force_valid;
 logic [1:0] br_force_mode[0:1];logic [31:0] br_id[0:1];
 logic [10:0] br_load_addr[0:1];logic [31:0] br_load_data[0:1];
 logic [1:0] br_c_valid,br_c_ready,br_active,br_error,br_consumed,br_rejected;
 logic [11:0] br_c_index[0:1];logic [31:0] br_c_data[0:1];
 logic [31:0] launches[0:1],compute_elapsed[0:1],c_read_cycles[0:1],c_read_count[0:1],finalize_cycles[0:1];
 logic [1:0] saved_mode[0:1];logic [12:0] saved_na[0:1],saved_nv[0:1];
 logic [10:0] saved_g[0:1];logic [6:0] saved_e[0:1],saved_r[0:1];
 logic [31:0] saved_post[0:1],saved_decision[0:1],saved_format[0:1],saved_prep[0:1],saved_raw[0:1],saved_fw[0:1];
 logic [11:0] saved_loads[0:1];logic [1:0] saved_stats;
 logic core_resetn,raw_load_valid,raw_load_ready,start_valid,start_ready,force_valid;
 logic [10:0] raw_load_addr;logic [31:0] raw_load_data,request_id;logic [1:0] force_mode;
 logic c_read_valid,c_read_ready;logic [11:0] c_read_index;logic [31:0] c_read_data;
 logic trap,engine_done,engine_error,stats_ready,stats_error,engine_job_accept,prep_busy,prep_done;
 logic [1:0] loader_mode;logic [12:0] nnz_a,nnz_v;logic [10:0] groups_a;
 logic [6:0] empty_v_columns,max_a_row;logic [11:0] accepted_loads;
 logic [31:0] engine_cycles,engine_mac,engine_reads,engine_writes,load_postcycles,load_decision_cycles;
 logic [31:0] format_cycles,prep_cycles,raw_reads,format_writes,overflow_mask,engine_error_code,active_job_id;
 logic [31:0] overlap_formatter_kernel_cycles,total_cycles;
 wire loader_resetn=link_resetn && loader_enable;
 assign core_resetn=link_resetn;
 assign raw_load_valid=loader_enable && br_load_valid[load_bank];
 assign raw_load_addr=br_load_addr[load_bank];assign raw_load_data=br_load_data[load_bank];
 assign start_valid=loader_enable && br_start_valid[load_bank];
 assign force_valid=br_force_valid[load_bank];assign force_mode=br_force_mode[load_bank];
 assign request_id=br_id[load_bank];
 assign rx_ready=br_rx_ready[load_bank] && !prepared[load_bank] && !(run_enable && load_bank==run_bank);
 assign c_read_valid=br_c_valid[tx_bank];assign c_read_index=br_c_index[tx_bank];
 assign selected_mode=saved_mode[tx_bank];assign active=|br_active;
 assign error_sticky=window_fault || (|br_error);
 assign tx_valid=br_tx_valid[tx_bank];assign tx_last=br_tx_last[tx_bank];assign tx_data=br_tx_data[tx_bank];
 ft232h_link #(.FIFO_ADDR_BITS(FIFO_ADDR_BITS)) link(
  .core_clk(clk50),.ft_clk(ft_clk),.resetn(resetn),.core_resetn(link_resetn),
  .ft_data(ft_data),.ft_rxf_n(ft_rxf_n),.ft_txe_n(ft_txe_n),
  .ft_rd_n(ft_rd_n),.ft_wr_n(ft_wr_n),.ft_oe_n(ft_oe_n),.ft_siwu_n(ft_siwu_n),
  .rx_valid(input_rx_valid),.rx_ready(input_rx_ready),.rx_data(input_rx_data),
  .tx_valid(tx_valid),.tx_ready(tx_ready),.tx_data(tx_data),.tx_last(tx_last),.tx_drained(tx_drained));
 frame_window admission(.clk(clk),.resetn(link_resetn),.in_data(input_rx_data),.in_valid(input_rx_valid),.in_ready(input_rx_ready),
  .out_data(rx_data),.out_valid(rx_valid),.out_ready(rx_ready),.response_drained(release_window),.engine_busy(engine_busy),
  .fault(window_fault),.occupied(occupied),.received_frames(admitted),.replayed_frames(replayed),.overlap_bytes(overlap_bytes));

 assign br_tx_ready[0]=tx_bank==0 && tx_ready;
 assign br_tx_drained[0]=tx_bank==0 && tx_drained;
 assign br_load_ready[0]=loader_enable && load_bank==0 && raw_load_ready;
 assign br_start_ready[0]=loader_enable && load_bank==0 && start_ready;
 assign br_c_ready[0]=tx_bank==0 && c_read_ready;
 assign br_c_data[0]=c_read_data;
 fifo_auto_bridge #(.FIXED_SPMM_ONLY(FIXED_SPMM_ONLY)) bridge(
  .clk(clk),.resetn(link_resetn),.compute_tick(!(prepared[0] && !(run_enable && run_bank==0))),
  .rx_data(rx_data),.rx_valid(rx_valid && load_bank==0 && !prepared[0] && !(run_enable && run_bank==0)),.rx_ready(br_rx_ready[0]),
  .tx_data(br_tx_data[0]),.tx_valid(br_tx_valid[0]),.tx_last(br_tx_last[0]),.tx_ready(br_tx_ready[0]),.tx_drained(br_tx_drained[0]),
  .core_resetn(br_resetn[0]),.raw_load_valid(br_load_valid[0]),.raw_load_ready(br_load_ready[0]),
  .raw_load_addr(br_load_addr[0]),.raw_load_data(br_load_data[0]),
  .start_valid(br_start_valid[0]),.start_ready(br_start_ready[0]),.force_valid(br_force_valid[0]),.force_mode(br_force_mode[0]),.request_id(br_id[0]),
  .c_read_valid(br_c_valid[0]),.c_read_index(br_c_index[0]),.c_read_ready(br_c_ready[0]),.c_read_data(br_c_data[0]),
  .cpu_done(completed[0]),.trap(trap && run_enable && run_bank==0),
  .engine_busy(engine_busy && run_enable && run_bank==0),.engine_done(completed[0]),
  .engine_error(engine_error && run_enable && run_bank==0),
  .stats_ready(loader_enable && load_bank==0?stats_ready:saved_stats[0]),.stats_error(loader_enable && load_bank==0 && stats_error),
  .selected_mode(saved_mode[0]),.engine_cycles(completed[0]?done_cycles[0]:engine_cycles),.engine_mac(completed[0]?done_mac[0]:engine_mac),.engine_reads(completed[0]?done_reads[0]:engine_reads),.engine_writes(completed[0]?done_writes[0]:engine_writes),
  .nnz_a(saved_na[0]),.nnz_v(saved_nv[0]),.groups_a(saved_g[0]),.empty_v_columns(saved_e[0]),.max_a_row(saved_r[0]),
  .load_postcycles(saved_post[0]),.load_decision_cycles(saved_decision[0]),.format_cycles(saved_format[0]),.prep_cycles(saved_prep[0]),
  .raw_reads(saved_raw[0]),.format_writes(saved_fw[0]),
  .accepted_loads(loader_enable && load_bank==0?accepted_loads:saved_loads[0]),
  .engine_job_accept(engine_job_accept && run_enable && run_bank==0),.overflow_mask(completed[0]?done_overflow[0]:overflow_mask),.engine_error_code(completed[0]?done_error_code[0]:engine_error_code),
  .active(br_active[0]),.error_sticky(br_error[0]),.frame_consumed(br_consumed[0]),.rejected_frame(br_rejected[0]),.launches(launches[0]),.compute_elapsed(compute_elapsed[0]),
  .c_read_cycles(c_read_cycles[0]),.c_read_count(c_read_count[0]),.finalize_cycles(finalize_cycles[0]));

 assign br_tx_ready[1]=tx_bank==1 && tx_ready;
 assign br_tx_drained[1]=tx_bank==1 && tx_drained;
 assign br_load_ready[1]=loader_enable && load_bank==1 && raw_load_ready;
 assign br_start_ready[1]=loader_enable && load_bank==1 && start_ready;
 assign br_c_ready[1]=tx_bank==1 && c_read_ready;
 assign br_c_data[1]=c_read_data;
 fifo_auto_bridge #(.FIXED_SPMM_ONLY(FIXED_SPMM_ONLY)) bridge_next(
  .clk(clk),.resetn(link_resetn),.compute_tick(!(prepared[1] && !(run_enable && run_bank==1))),
  .rx_data(rx_data),.rx_valid(rx_valid && load_bank==1 && !prepared[1] && !(run_enable && run_bank==1)),.rx_ready(br_rx_ready[1]),
  .tx_data(br_tx_data[1]),.tx_valid(br_tx_valid[1]),.tx_last(br_tx_last[1]),.tx_ready(br_tx_ready[1]),.tx_drained(br_tx_drained[1]),
  .core_resetn(br_resetn[1]),.raw_load_valid(br_load_valid[1]),.raw_load_ready(br_load_ready[1]),
  .raw_load_addr(br_load_addr[1]),.raw_load_data(br_load_data[1]),
  .start_valid(br_start_valid[1]),.start_ready(br_start_ready[1]),.force_valid(br_force_valid[1]),.force_mode(br_force_mode[1]),.request_id(br_id[1]),
  .c_read_valid(br_c_valid[1]),.c_read_index(br_c_index[1]),.c_read_ready(br_c_ready[1]),.c_read_data(br_c_data[1]),
  .cpu_done(completed[1]),.trap(trap && run_enable && run_bank==1),
  .engine_busy(engine_busy && run_enable && run_bank==1),.engine_done(completed[1]),
  .engine_error(engine_error && run_enable && run_bank==1),
  .stats_ready(loader_enable && load_bank==1?stats_ready:saved_stats[1]),.stats_error(loader_enable && load_bank==1 && stats_error),
  .selected_mode(saved_mode[1]),.engine_cycles(completed[1]?done_cycles[1]:engine_cycles),.engine_mac(completed[1]?done_mac[1]:engine_mac),.engine_reads(completed[1]?done_reads[1]:engine_reads),.engine_writes(completed[1]?done_writes[1]:engine_writes),
  .nnz_a(saved_na[1]),.nnz_v(saved_nv[1]),.groups_a(saved_g[1]),.empty_v_columns(saved_e[1]),.max_a_row(saved_r[1]),
  .load_postcycles(saved_post[1]),.load_decision_cycles(saved_decision[1]),.format_cycles(saved_format[1]),.prep_cycles(saved_prep[1]),
  .raw_reads(saved_raw[1]),.format_writes(saved_fw[1]),
  .accepted_loads(loader_enable && load_bank==1?accepted_loads:saved_loads[1]),
  .engine_job_accept(engine_job_accept && run_enable && run_bank==1),.overflow_mask(completed[1]?done_overflow[1]:overflow_mask),.engine_error_code(completed[1]?done_error_code[1]:engine_error_code),
  .active(br_active[1]),.error_sticky(br_error[1]),.frame_consumed(br_consumed[1]),.rejected_frame(br_rejected[1]),.launches(launches[1]),.compute_elapsed(compute_elapsed[1]),
  .c_read_cycles(c_read_cycles[1]),.c_read_count(c_read_count[1]),.finalize_cycles(finalize_cycles[1]));

 integer k;
 wire load_rejected=br_rejected[load_bank];
 wire rx_frame_last=br_consumed[load_bank];
 always_ff @(posedge clk)begin
  if(!link_resetn)begin
   load_bank<=0;run_bank<=0;tx_bank<=0;completed<=0;kernel_tx_overlap_cycles<=0;loader_enable<=0;run_enable<=0;prepared<=0;release_window<=0;
   overlap_formatter_kernel_cycles<=0;total_cycles<=0;saved_stats<=0;
   for(k=0;k<2;k=k+1)begin
    done_cycles[k]<=0;done_mac[k]<=0;done_reads[k]<=0;done_writes[k]<=0;done_overflow[k]<=0;done_error_code[k]<=0;saved_mode[k]<=0;saved_na[k]<=0;saved_nv[k]<=0;saved_g[k]<=0;saved_e[k]<=0;saved_r[k]<=0;
    saved_post[k]<=0;saved_decision[k]<=0;saved_format[k]<=0;saved_prep[k]<=0;saved_raw[k]<=0;saved_fw[k]<=0;saved_loads[k]<=0;
   end
  end else begin
   total_cycles<=total_cycles+1;release_window<=rx_frame_last;
   if(rx_valid && rx_ready && !loader_enable)loader_enable<=1;
   if(prep_busy && engine_busy)overlap_formatter_kernel_cycles<=overlap_formatter_kernel_cycles+1;
   if(loader_enable && prep_done)begin
    prepared[load_bank]<=1;loader_enable<=0;
    saved_mode[load_bank]<=loader_mode;saved_na[load_bank]<=nnz_a;saved_nv[load_bank]<=nnz_v;
    saved_g[load_bank]<=groups_a;saved_e[load_bank]<=empty_v_columns;saved_r[load_bank]<=max_a_row;
    saved_post[load_bank]<=load_postcycles;saved_decision[load_bank]<=load_decision_cycles;
    saved_format[load_bank]<=format_cycles;saved_prep[load_bank]<=prep_cycles;
    saved_raw[load_bank]<=raw_reads;saved_fw[load_bank]<=format_writes;saved_loads[load_bank]<=accepted_loads;saved_stats[load_bank]<=stats_ready;
    load_bank<=!load_bank;
   end else if(loader_enable && load_rejected)begin loader_enable<=0;load_bank<=!load_bank;end
   if(!run_enable && prepared[run_bank] && !completed[run_bank])run_enable<=1;
   if(engine_busy && (br_tx_valid[tx_bank] || br_c_valid[tx_bank]) && run_bank!=tx_bank)
    kernel_tx_overlap_cycles<=kernel_tx_overlap_cycles+1;
   if(run_enable && cpu_done && engine_done && !engine_busy)begin
    completed[run_bank]<=1;done_cycles[run_bank]<=engine_cycles;done_mac[run_bank]<=engine_mac;
    done_reads[run_bank]<=engine_reads;done_writes[run_bank]<=engine_writes;
    done_overflow[run_bank]<=overflow_mask;done_error_code[run_bank]<=engine_error_code;
    run_enable<=0;run_bank<=!run_bank;
   end
   if(tx_drained)begin
    prepared[tx_bank]<=0;completed[tx_bank]<=0;tx_bank<=!tx_bank;
    if(!run_enable && run_bank==tx_bank && !prepared[tx_bank])run_bank<=!run_bank; // rejected CRC has no kernel
   end
  end
 end
 av_deploy_soc #(.ROM_FILE(ROM_FILE),.FUSED_ONLY(1),.FIXED_SPMM_ONLY(FIXED_SPMM_ONLY)) core(
  .clk(clk),.resetn(link_resetn),.loader_resetn(loader_resetn),.cpu_launch(run_enable),.load_bank(load_bank),.run_bank(run_bank),.tx_bank(tx_bank),
  .request_id(request_id),.fused_stats(1'b1),.raw_load_valid(raw_load_valid),.raw_load_ready(raw_load_ready),.raw_load_addr(raw_load_addr),.raw_load_data(raw_load_data),
  .start_valid(start_valid),.start_ready(start_ready),.force_valid(force_valid),.force_mode(force_mode),
  .c_read_valid(c_read_valid),.c_read_index(c_read_index),.c_read_ready(c_read_ready),.c_read_data(c_read_data),
  .active_job_id(active_job_id),.counter_overflow_mask(overflow_mask),.cpu_done(cpu_done),.trap(trap),.selected_mode(loader_mode),.prep_busy(prep_busy),.prep_done(prep_done),
  .nnz_a(nnz_a),.nnz_v(nnz_v),.loaded_groups(groups_a),.loaded_empty(empty_v_columns),.loaded_max(max_a_row),
  .format_cycles(format_cycles),.prep_cycles(prep_cycles),.raw_reads(raw_reads),.format_writes(format_writes),
  .load_postcycles(load_postcycles),.load_decision_cycles(load_decision_cycles),.stats_ready(stats_ready),.stats_error(stats_error),.accepted_loads(accepted_loads),
  .engine_busy(engine_busy),.engine_done(engine_done),.engine_error(engine_error),.engine_job_accept(engine_job_accept),
  .engine_cycles(engine_cycles),.engine_mac(engine_mac),.engine_reads(engine_reads),.engine_writes(engine_writes),.engine_error_code(engine_error_code));
 // synthesis translate_off
 always @(posedge clk)if(link_resetn && prep_busy && engine_busy && load_bank==run_bank)$fatal(1,"Overlap bank alias");
 // synthesis translate_on
endmodule
