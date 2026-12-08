// ABI V2 Custom-1: CFG/RUN/STAT. SystemVerilog.
module spgemm_pcpi_adapter (
    input logic clk, resetn,
    input logic pcpi_valid,
    input logic [31:0] pcpi_insn, pcpi_rs1, pcpi_rs2,
    output logic pcpi_wait, pcpi_ready, pcpi_wr,
    output logic [31:0] pcpi_rd,
    input logic engine_busy,
    input logic [671:0] engine_stats,
    input logic job_ready,
    output logic run_accept,
    output logic job_valid,
    output logic [767:0] job_config,
    output logic [23:0] configured_mask
);
    logic [31:0] cfg [0:23];
    logic served;
    logic [31:0] validation;
    logic effective_busy; assign effective_busy = engine_busy || job_valid;
    logic base_decode; assign base_decode = resetn && pcpi_valid &&
        pcpi_insn[6:0]==7'h2b && pcpi_insn[31:25]==7'd1;
    logic cfg_insn; assign cfg_insn = base_decode && pcpi_insn[14:12]==0;
    logic run_insn; assign run_insn = base_decode && pcpi_insn[14:12]==1 &&
        pcpi_insn[19:15]==0 && pcpi_insn[24:20]==0;
    logic stat_insn; assign stat_insn = base_decode && pcpi_insn[14:12]==2 && pcpi_insn[24:20]==0;
    // Valid dimensions are 1..64, and the C row stride is at most 256 bytes.
    // Full-width bounds below reject high-bit aliases before a narrowed
    // product can affect the result; keep that validation priority intact.
    logic [13:0] mk; assign mk = cfg[0][6:0] * cfg[1][6:0];
    logic [13:0] kn; assign kn = cfg[1][6:0] * cfg[2][6:0];
    logic [13:0] mn; assign mn = cfg[0][6:0] * cfg[2][6:0];
    logic [15:0] c_span; assign c_span = cfg[0][6:0] * cfg[20][8:0];

    logic dense_mode; assign dense_mode = cfg[17]==0;
    logic sparse_b_mode; assign sparse_b_mode = cfg[17]==2;
    // Validate all 32 mode bits and only apply shape limits to active NNZ fields.
    always_comb begin
        validation=0;
        if (configured_mask!=24'hffffff) validation=3;
        else if (cfg[16]!=2) validation=4;
        else if (cfg[17]>2) validation=5;
        else if (cfg[15]!=4) validation=6;
        else if (cfg[0]<1 || cfg[0]>64 || cfg[1]<1 || cfg[1]>64 ||
                 cfg[2]<1 || cfg[2]>64 ||
                 (!dense_mode && {32'b0,cfg[12]}>mk) ||
                 (sparse_b_mode && {32'b0,cfg[13]}>kn)) validation=7;
        else if ((!dense_mode && cfg[18]!=0) ||
                 (dense_mode && (cfg[12]!=0 || cfg[18][1:0]!=0 ||
                  cfg[18]<((cfg[1]+3)&32'hfffffffc) || cfg[18]>64)) ||
                 (sparse_b_mode && cfg[19]!=0) ||
                 (!sparse_b_mode && (cfg[13]!=0 || cfg[19][1:0]!=0 ||
                  cfg[19]<((cfg[1]+3)&32'hfffffffc) || cfg[19]>64)) || cfg[20][1:0]!=0 ||
                 {32'b0,cfg[20]}<({32'b0,cfg[2]}<<2) || cfg[20]>256)
            validation=8;
        else if ((!dense_mode && (cfg[3]!=32'h10000000 || cfg[4]!=32'h10000104)) ||
                 (dense_mode && (cfg[3]!=0 || cfg[4]!=0)) ||
                 (sparse_b_mode && (cfg[6]!=32'h10005104 || cfg[7]!=32'h10005208)) ||
                 (!sparse_b_mode && (cfg[6]!=0 || cfg[7]!=0)) ||
                 cfg[5]!=32'h10004104 || cfg[8]!=32'h10009208 ||
                 cfg[11]!=32'h1000a208 || c_span>16384) validation=9;
        else if ({32'b0,cfg[14]}!=mn) validation=10;
        else if (cfg[9]!=0 || cfg[10]!=0 || cfg[22]!=0 || cfg[23]!=0)
            validation=11;
    end

    always_comb begin
        pcpi_rd=0;
        if (cfg_insn) begin
            if (effective_busy) pcpi_rd=1;
            else if (pcpi_rs1>=24) pcpi_rd=2;
        end else if (run_insn) begin
            if (effective_busy) pcpi_rd=1;
            else pcpi_rd=validation;
        end else if (stat_insn) begin
            if (pcpi_rs1==12) pcpi_rd=2;
            else if (pcpi_rs1==21) pcpi_rd={8'b0,configured_mask};
            else if (pcpi_rs1>21) pcpi_rd=32'hffffffff;
            else if (job_valid) begin
                // Hide the previous job's terminal state/counters during launch.
                case (pcpi_rs1)
                    0: pcpi_rd=1;
                    5: pcpi_rd=job_config[32*15 +: 32];
                    6: pcpi_rd=job_config[32*17 +: 32];
                    7: pcpi_rd=job_config[32*21 +: 32];
                    default: pcpi_rd=0;
                endcase
            end else pcpi_rd=engine_stats[32*pcpi_rs1 +: 32];
        end
    end
    assign pcpi_wait=1'b0;
    assign pcpi_ready=(cfg_insn || run_insn || stat_insn) && !served;
    assign pcpi_wr=pcpi_ready;
    assign run_accept=pcpi_ready && run_insn && pcpi_rd==0;
    integer k;
    always_ff @(posedge clk) begin
        if (!resetn) begin
            served<=0; configured_mask<=0; job_valid<=0; job_config<=0;
            for (k=0;k<24;k=k+1) cfg[k]<=0;
        end else begin
            if (!pcpi_valid) served<=0;
            else if (pcpi_ready) served<=1;
            if (job_valid && job_ready) job_valid<=0;
            if (pcpi_ready && cfg_insn && pcpi_rd==0) begin
                cfg[pcpi_rs1[4:0]]<=pcpi_rs2;
                configured_mask[pcpi_rs1[4:0]]<=1;
            end
            if (run_accept) begin
                for (k=0;k<24;k=k+1) job_config[32*k +: 32]<=cfg[k];
                configured_mask<=0;
                job_valid<=1;
            end
        end
    end
endmodule
