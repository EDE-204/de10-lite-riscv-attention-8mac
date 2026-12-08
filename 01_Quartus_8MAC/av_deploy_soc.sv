// PicoRV32 + V2 PCPI + SpGEMM dense C, SystemVerilog.
module av_deploy_soc #(parameter ROM_FILE="firmware_integrated.hex", parameter FIXED_SPMM_ONLY=0, parameter FUSED_ONLY=0) (
    input logic clk, resetn,
    input logic loader_resetn,cpu_launch,load_bank,run_bank,tx_bank,
    input logic [31:0] request_id,
    input logic c_read_valid, input logic [11:0] c_read_index,
    output logic c_read_ready, output logic [31:0] c_read_data,
    output logic [31:0] active_job_id, counter_overflow_mask,
    output logic [10:0] loaded_groups,
    output logic [6:0] loaded_empty,loaded_max,
    input logic raw_load_valid, output logic raw_load_ready,
    input logic [10:0] raw_load_addr,input logic [31:0] raw_load_data,
    input logic fused_stats, input logic start_valid,force_valid, input logic [1:0] force_mode, output logic start_ready,
    output logic prep_busy,prep_done,cpu_done,
    output logic [1:0] selected_mode,
    output logic [12:0] nnz_a,nnz_v,
    output logic [10:0] groups_a,output logic [6:0] empty_v_columns,max_a_row,
    output logic [31:0] scan_cycles,format_cycles,prep_cycles,raw_reads,format_writes,
    output logic [4:0] prep_phase,
    output logic [31:0] selector_decision_cycles,load_postcycles,load_decision_cycles,
    output logic stats_ready,stats_error, output logic [11:0] accepted_loads,
    output logic trap,
    output logic [31:0] cpu_mem_addr, cpu_mem_wdata, cpu_mem_rdata,
    output logic [3:0] cpu_mem_wstrb,
    output logic cpu_mem_valid, cpu_mem_ready,
    output logic pcpi_valid, pcpi_ready, pcpi_wait, run_accept,
    output logic [31:0] pcpi_insn, pcpi_rs1, pcpi_rs2, pcpi_rd,
    output logic engine_busy, engine_done, engine_error, engine_job_accept,
    output logic [31:0] engine_reads,engine_writes,
    output logic [31:0] engine_cycles, engine_mac, engine_nnz, engine_error_code,
    output logic [31:0] engine_mem_tx, engine_value_reads, engine_merge,
                       engine_cache_hits, active_engine_cfg,
    output logic [767:0] job_config,
    output logic [23:0] configured_mask
);
    logic cpu_resetn,raw_read_valid,raw_read_ready,load_ready_internal,prepare_start_ready,load_enable;
    logic [1:0] load_mode;
    logic [12:0] load_na,load_nv;
    logic [10:0] load_groups;
    logic [6:0] load_empty,load_max;
    logic load_stats_busy,load_in_range;
    logic [10:0] raw_read_addr;
    logic [31:0] raw_read_data,prep_addr,prep_data,shared_addr,shared_data;
    logic prep_valid,prep_ready,shared_valid,shared_ready;
    logic [3:0] prep_wstrb,shared_wstrb;
    logic [31:0] shared_rdata;
    logic cpu_mem_instr, pcpi_wr, rom_ready, ram_ready;
    logic [31:0] rom_rdata, ram_rdata, acc_rdata, acc_addr, acc_wdata;
    logic acc_valid, acc_write, acc_ready, acc_job_ready, launch_pending;
    logic [3:0] acc_wstrb;
    logic [31:0] mode, job_id, mem_reads, mem_writes, overflow;
    logic [31:0] ap_reads, ai_reads, av_reads, bp_reads, bi_reads, bv_reads;
    assign cpu_resetn=resetn && cpu_launch;
    // All policies close raw loading after exactly2048 accepted ordered words.
    // Statistics use external acceptance, never the earlier synchronous RAM write.
    assign load_enable=prepare_start_ready && !start_valid && accepted_loads<12'd2048 && !stats_error;
    assign raw_load_ready=load_ready_internal && load_enable;
    assign start_ready=prepare_start_ready && accepted_loads==12'd2048 && !stats_error && !raw_load_valid &&
                       (!fused_stats || stats_ready);
    three_mode_load_stats load_statistics(.clk(clk),.resetn(loader_resetn),
        .frame_begin(raw_load_valid && raw_load_ready && accepted_loads==0),
        .load_accepted(raw_load_valid && raw_load_ready),.load_addr(raw_load_addr),.load_data(raw_load_data),
        .frame_ready(stats_ready),.frame_error(stats_error),.busy(load_stats_busy),.accepted_words(accepted_loads),
        .postload_cycles(load_postcycles),.decision_cycles(load_decision_cycles),.result_in_range(load_in_range),
        .result_mode(load_mode),.result_NNZ_A(load_na),.result_NNZ_V(load_nv),.result_A_groups(load_groups),
        .result_empty_V_columns(load_empty),.result_A_row_max(load_max));
    integrated_raw_ram raw_ram(.clk(clk),.resetn(loader_resetn),
        .load_valid(raw_load_valid && load_enable),.load_ready(load_ready_internal),
        .load_addr(raw_load_addr),.load_data(raw_load_data),.read_valid(raw_read_valid),
        .read_ready(raw_read_ready),.read_addr(raw_read_addr),.read_data(raw_read_data));
    av_deploy_prepare #(.FIXED_SPMM_ONLY(FIXED_SPMM_ONLY),.FUSED_ONLY(FUSED_ONLY),.OPT_A_WORD_CACHE(1),.OPT_V_TILE(1),.OPT_SELECTIVE_CLEAR(1)) prepare(
        .request_id(request_id),.clk(clk),.resetn(loader_resetn),.start_valid(start_valid && start_ready),.force_valid(force_valid),.force_mode(force_mode),.start_ready(prepare_start_ready),
        .fused_valid(fused_stats),.fused_mode(load_mode),.fused_groups(load_groups),.fused_empty(load_empty),.fused_max(load_max),
        .selector_decision_cycles(selector_decision_cycles),
        .raw_valid(raw_read_valid),.raw_ready(raw_read_ready),.raw_addr(raw_read_addr),.raw_data(raw_read_data),
        .mem_valid(prep_valid),.mem_ready(prep_ready),.mem_addr(prep_addr),.mem_data(prep_data),.mem_wstrb(prep_wstrb),
        .busy(prep_busy),.done(prep_done),.mode(selected_mode),.nnz_a(nnz_a),.nnz_v(nnz_v),
        .groups_a(groups_a),.empty_v_columns(empty_v_columns),.max_a_row(max_a_row),
        .scan_cycles(scan_cycles),.format_cycles(format_cycles),.prep_cycles(prep_cycles),
        .raw_reads(raw_reads),.format_writes(format_writes),.phase(prep_phase));
    // Independent preparation and execution ports address different banks.
    assign shared_valid=acc_valid;assign shared_addr=acc_addr;
    assign shared_data=acc_wdata;assign shared_wstrb=acc_wstrb;
    assign acc_ready=shared_ready;assign acc_rdata=shared_rdata;
    always_ff @(posedge clk) begin
        if(!cpu_resetn)cpu_done<=0;
        else if(cpu_mem_valid && cpu_mem_ready && cpu_mem_wstrb==4'hf &&
                cpu_mem_addr==32'h1000e20c && cpu_mem_wdata==1)cpu_done<=1;
    end
    assign engine_reads=mem_reads;
    assign engine_writes=mem_writes;
    logic [671:0] stats;
    logic in_rom; assign in_rom = cpu_mem_addr<32'h00004000;
    logic in_ram; assign in_ram = cpu_mem_addr>=32'h10000000 && cpu_mem_addr<32'h1001330c;
    assign cpu_mem_ready=rom_ready || (!cpu_done && ram_ready);
    assign cpu_mem_rdata=rom_ready ? rom_rdata : ram_rdata;
    assign engine_job_accept=launch_pending && acc_job_ready;
    assign stats={mem_writes,bv_reads,bi_reads,bp_reads,av_reads,ai_reads,ap_reads,
                  overflow,32'd2,engine_cache_hits,engine_merge,mem_writes,mem_reads,
                  job_id,mode,active_engine_cfg,engine_error_code,engine_nnz,
                  engine_mac,engine_cycles,{29'b0,engine_error,engine_done,engine_busy}};

    picorv32 #(.ENABLE_PCPI(1),.ENABLE_MUL(0),.ENABLE_FAST_MUL(0),.ENABLE_DIV(0),
        .ENABLE_IRQ(0),.COMPRESSED_ISA(0),.PROGADDR_RESET(32'h00000000),
        .STACKADDR(32'h10013300),.LATCHED_MEM_RDATA(0)) cpu (
        .clk(clk),.resetn(cpu_resetn),.trap(stage2_cpu_trap),
        .mem_valid(cpu_mem_valid),.mem_instr(cpu_mem_instr),.mem_ready(cpu_mem_ready),
        .mem_addr(cpu_mem_addr),.mem_wdata(cpu_mem_wdata),
        .mem_wstrb(cpu_mem_wstrb),.mem_rdata(cpu_mem_rdata),
        .pcpi_valid(pcpi_valid),.pcpi_insn(pcpi_insn),.pcpi_rs1(pcpi_rs1),.pcpi_rs2(pcpi_rs2),
        .pcpi_wr(pcpi_wr),.pcpi_rd(pcpi_rd),.pcpi_wait(pcpi_wait),.pcpi_ready(pcpi_ready),
        .irq(32'b0),.mem_la_read(),.mem_la_write(),.mem_la_addr(),
        .mem_la_wdata(),.mem_la_wstrb(),.eoi(),.trace_valid(),.trace_data()
    );
    firmware_bram #(.INIT_FILE(ROM_FILE)) rom (
        .clk(clk),.resetn(cpu_resetn),.valid(cpu_mem_valid && in_rom && cpu_mem_wstrb==0),
        .addr(cpu_mem_addr),.ready(rom_ready),.rdata(rom_rdata)
    );
    // Host readback owns port A only after firmware finished every C read.
    // Ownership is phase based: formatter -> CPU/engine -> Host. No preemption.
    logic host_ram_owner;
    assign host_ram_owner=1'b0;
    logic host_ready_internal;logic [31:0] host_data_internal;
    assign c_read_ready=resetn && host_ready_internal;
    assign c_read_data=host_data_internal;
    assign active_job_id=job_id;
    assign loaded_groups=load_groups;
    assign loaded_empty=load_empty;
    assign loaded_max=load_max;
    assign counter_overflow_mask=overflow;
    logic stage2_memory_fault,stage2_cpu_trap;
    assign trap=stage2_cpu_trap || stage2_memory_fault;
    banked_job_ram ram (
        .access_fault(stage2_memory_fault),
        .load_bank(load_bank),.run_bank(run_bank),.run_enable(cpu_launch),.tx_bank(tx_bank),.cpu_result_select(1'b0),
        .host_valid(c_read_valid),.host_index(c_read_index),.host_ready(host_ready_internal),.host_data(host_data_internal),
        .prep_valid(prep_valid),.prep_ready(prep_ready),.prep_addr(prep_addr),.prep_data(prep_data),.prep_wstrb(prep_wstrb),
        .clk(clk),.resetn(resetn),
        .cpu_valid(host_ram_owner?c_read_valid:(cpu_launch && !cpu_done && cpu_mem_valid && in_ram)),
        .cpu_ready(ram_ready),
        .cpu_addr(host_ram_owner?(32'h1000a208+{18'b0,c_read_index,2'b00}):cpu_mem_addr),
        .cpu_wdata(host_ram_owner?32'b0:cpu_mem_wdata),
        .cpu_wstrb(host_ram_owner?4'b0:cpu_mem_wstrb),.cpu_rdata(ram_rdata),.acc_valid(shared_valid),
        .acc_ready(shared_ready),.acc_addr(shared_addr),.acc_wdata(shared_data),
        .acc_wstrb(shared_wstrb),.acc_rdata(shared_rdata)
    );
    spgemm_pcpi_adapter adapter (
        .clk(clk),.resetn(cpu_resetn),.pcpi_valid(pcpi_valid),.pcpi_insn(pcpi_insn),
        .pcpi_rs1(pcpi_rs1),.pcpi_rs2(pcpi_rs2),.pcpi_wait(pcpi_wait),
        .pcpi_ready(pcpi_ready),.pcpi_wr(pcpi_wr),.pcpi_rd(pcpi_rd),
        .engine_busy(engine_busy),.engine_stats(stats),.job_ready(acc_job_ready),
        .run_accept(run_accept),.job_valid(launch_pending),
        .job_config(job_config),.configured_mask(configured_mask)
    );
    spgemm_accel_top #(.LANES(8)) engine (
        .clk(clk),.rst(!cpu_resetn),.job_valid(launch_pending),.job_ready(acc_job_ready),
        .job_config(job_config),.busy(engine_busy),.done(engine_done),.error(engine_error),
        .error_code(engine_error_code),.kernel_cycles(engine_cycles),.executed_MAC(engine_mac),
        .nnz_c(engine_nnz),.memory_transactions(engine_mem_tx),.value_word_reads(engine_value_reads),
        .merge_comparisons(engine_merge),.cache_hits(engine_cache_hits),
        .active_engine_cfg(active_engine_cfg),.active_mode(mode),.active_job_id(job_id),
        .memory_reads(mem_reads),.memory_writes(mem_writes),.c_words_written(),
        .a_ptr_reads(ap_reads),.a_idx_reads(ai_reads),.a_val_reads(av_reads),
        .b_ptr_reads(bp_reads),.b_idx_reads(bi_reads),.b_val_reads(bv_reads),
        .counter_overflow_mask(overflow),.mem_valid(acc_valid),.mem_write(acc_write),
        .mem_addr(acc_addr),.mem_wdata(acc_wdata),.mem_wstrb(acc_wstrb),
        .mem_ready(acc_ready),.mem_error(stage2_memory_fault),.mem_rdata(acc_rdata)
    );
endmodule
