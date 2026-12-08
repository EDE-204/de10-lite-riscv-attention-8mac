// Experimental serialized input preparation, no MAC. Zero-filled ABI slots.
// A and V arrive row-major in raw RAM. Selected V is always traversed column-major.
module av_deploy_prepare #(parameter FIXED_SPMM_ONLY=0, parameter FUSED_ONLY=0, parameter OPT_A_WORD_CACHE=0, parameter OPT_V_TILE=0, parameter OPT_SELECTIVE_CLEAR=0)(
    input logic [31:0] request_id,
    input logic clk,resetn,start_valid,force_valid, input logic [1:0] force_mode, output logic start_ready,
    output logic raw_valid, input logic raw_ready, output logic [10:0] raw_addr,input logic [31:0] raw_data,
    output logic mem_valid,input logic mem_ready,output logic [31:0] mem_addr,mem_data,
    output logic [3:0] mem_wstrb,
    input logic fused_valid, input logic [1:0] fused_mode,
    input logic [10:0] fused_groups, input logic [6:0] fused_empty,fused_max,
    output logic [31:0] selector_decision_cycles,
    output logic busy,done, output logic [1:0] mode,
    output logic [12:0] nnz_a,nnz_v,
    output logic [10:0] groups_a,output logic [6:0] empty_v_columns,max_a_row,
    output logic [31:0] scan_cycles,format_cycles,prep_cycles,raw_reads,format_writes,
    output logic [4:0] phase
);
    localparam [31:0] BASE=32'h10000000,AP=BASE,AI=32'h10000104,AV=32'h10004104,
        BP=32'h10005104,BI=32'h10005208,BV=32'h10009208,DESC=32'h1000e400,CTRL=32'h1000e208;
    localparam [4:0] IDLE=0,SCAN_START=1,SCAN_READ=2,SCAN_SEND=3,SCAN_WAIT=4,
        CLEAR=5,READ_BYTE=6,PROCESS_BYTE=7,WRITE_INDEX=8,WRITE_VALUE=9,WRITE_PTR=10,
        WRITE_DESC=11,CLEAR_DONE=12,HANDOFF=13,FINISHED=14,TILE_READ=15;
    logic [4:0] state;
    logic operand_v;
    logic a_cache_valid,v_tile_valid;
    logic [9:0] a_cache_index;
    logic [31:0] a_cached_word;
    logic [3:0] v_tile_group;
    logic [5:0] v_fill_row;
    (* ramstyle="M9K" *) logic [31:0] v_tile [0:63];
    wire a_word_hit=OPT_A_WORD_CACHE && !operand_v && a_cache_valid && a_cache_index==source_byte[11:2];
    wire v_tile_hit=OPT_V_TILE && operand_v && v_tile_valid && v_tile_group==element_index[11:8];
    logic [13:0] clear_index;
    logic [11:0] element_index;
    logic [10:0] scan_index;
    logic [4:0] desc_index;
    logic [31:0] word_buffer;
    logic [7:0] element_value;
    logic [12:0] sparse_count;
    logic [11:0] source_byte;
    logic sparse_operand;
    logic [31:0] ptr_base,idx_base,val_base,byte_destination;
    logic scan_start,scan_start_ready,scan_word_valid,scan_word_ready,scan_result_valid,scan_result_ready;
    logic [1:0] scan_mode;
    logic [12:0] scan_na,scan_nv;
    logic [10:0] scan_groups;
    logic [6:0] scan_empty,scan_max;
    logic [31:0] scan_internal_cycles;
    logic scan_busy;
    assign phase=state==TILE_READ ? READ_BYTE : state;
    assign start_ready=resetn && state==IDLE;
    assign done=resetn && state==FINISHED;
    assign busy=resetn && state!=IDLE && state!=FINISHED;
    assign source_byte=operand_v ? {element_index[5:0],element_index[11:6]} : element_index;
    assign sparse_operand=operand_v ? mode==2 : mode!=0;
    assign sparse_count=operand_v ? nnz_v:nnz_a;
    assign ptr_base=operand_v?BP:AP;
    assign idx_base=operand_v?BI:AI;
    assign val_base=operand_v?BV:AV;
    assign byte_destination=val_base+(sparse_operand?{19'b0,sparse_count}:{20'b0,element_index});
    assign scan_start=state==SCAN_START;
    assign scan_word_valid=state==SCAN_SEND;
    assign scan_result_ready=state==SCAN_WAIT;
    generate if(!FIXED_SPMM_ONLY && !FUSED_ONLY) begin: auto_selector
        costaware_mode_selector_scan scanner(.clk(clk),.resetn(resetn),.start_valid(scan_start),.start_ready(scan_start_ready),
            .word_valid(scan_word_valid),.word_ready(scan_word_ready),.word_data(word_buffer),
            .result_valid(scan_result_valid),.result_ready(scan_result_ready),.result_mode(scan_mode),
            .result_NNZ_A(scan_na),.result_NNZ_V(scan_nv),.result_A_groups(scan_groups),
            .result_empty_V_columns(scan_empty),.result_A_row_max(scan_max),.result_cycles(scan_internal_cycles),.busy(scan_busy),.decision_cycles(selector_decision_cycles));
    end else begin: fixed_only
        assign scan_start_ready=0;assign scan_word_ready=0;assign scan_result_valid=0;
        assign scan_mode=1;assign scan_na=0;assign scan_nv=0;assign scan_groups=0;
        assign scan_empty=0;assign scan_max=0;assign scan_internal_cycles=0;assign scan_busy=0;assign selector_decision_cycles=0;
    end endgenerate

    function automatic [31:0] descriptor(input logic [4:0] ix);
        case(ix)
            0,1,2:descriptor=64;
            3:descriptor=mode==0?0:AP; 4:descriptor=mode==0?0:AI; 5:descriptor=AV;
            6:descriptor=mode==2?BP:0; 7:descriptor=mode==2?BI:0; 8:descriptor=BV;
            9,10:descriptor=0;11:descriptor=32'h1000a208;
            12:descriptor=mode==0?0:{19'b0,nnz_a};13:descriptor=mode==2?{19'b0,nnz_v}:0;
            14:descriptor=4096;15:descriptor=4;16:descriptor=2;17:descriptor={30'b0,mode};
            18:descriptor=mode==0?64:0;19:descriptor=mode==2?0:64;20:descriptor=256;
            21:descriptor=request_id;
            default:descriptor=0;
        endcase
    endfunction
    always_comb begin
        raw_valid=0;raw_addr=0;mem_valid=0;mem_addr=0;mem_data=0;mem_wstrb=0;
        case(state)
            SCAN_READ:begin raw_valid=1;raw_addr=scan_index;end
            READ_BYTE:begin
                raw_valid=!(a_word_hit || (OPT_V_TILE && operand_v));
                raw_addr={operand_v,source_byte[11:2]};
            end
            TILE_READ:begin raw_valid=1;raw_addr={1'b1,v_fill_row,v_tile_group};end
            CLEAR:begin mem_valid=1;mem_addr=OPT_SELECTIVE_CLEAR ? (clear_index==0 ? AP : BP) : BASE+{16'b0,clear_index,2'b00};mem_wstrb=15;end
            WRITE_INDEX:begin mem_valid=1;mem_addr=idx_base+{17'b0,sparse_count,2'b00};mem_data={26'b0,element_index[5:0]};mem_wstrb=15;end
            WRITE_VALUE:begin mem_valid=1;mem_addr={byte_destination[31:2],2'b00};
                mem_data={24'b0,element_value} << (8*byte_destination[1:0]);
                // Initialize each packed sparse word on its first byte, including
                // unused final padding, without touching inactive NNZ tails.
                mem_wstrb=(OPT_SELECTIVE_CLEAR && sparse_operand && byte_destination[1:0]==0) ? 4'hf : (4'b0001 << byte_destination[1:0]);end
            WRITE_PTR:begin mem_valid=1;mem_addr=ptr_base+4*({26'b0,element_index[11:6]}+1);mem_data={19'b0,sparse_count};mem_wstrb=15;end
            WRITE_DESC:begin mem_valid=1;mem_addr=DESC+{25'b0,desc_index,2'b00};mem_data=descriptor(desc_index);mem_wstrb=15;end
            CLEAR_DONE:begin mem_valid=1;mem_addr=CTRL+4;mem_wstrb=15;end
            default:begin end
        endcase
    end
    always_ff @(posedge clk) begin
        if(!resetn) begin
            a_cache_valid<=0;v_tile_valid<=0;a_cache_index<=0;a_cached_word<=0;v_tile_group<=0;v_fill_row<=0;
            state<=IDLE;mode<=1;operand_v<=0;clear_index<=0;element_index<=0;scan_index<=0;desc_index<=0;
            word_buffer<=0;element_value<=0;nnz_a<=0;nnz_v<=0;groups_a<=0;empty_v_columns<=0;max_a_row<=0;
            scan_cycles<=0;format_cycles<=0;prep_cycles<=0;raw_reads<=0;format_writes<=0;
        end else begin
            if(busy) prep_cycles<=prep_cycles+1;
            if(state>=SCAN_START && state<=SCAN_WAIT) scan_cycles<=scan_cycles+1;
            if((state>=CLEAR && state<=CLEAR_DONE) || state==TILE_READ) format_cycles<=format_cycles+1;
            if(raw_valid && raw_ready) raw_reads<=raw_reads+1;
            if(mem_valid && mem_ready) format_writes<=format_writes+1;
            case(state)
                IDLE:if(start_valid && start_ready) begin
                    // Fixed policy is sampled only at this accepted start. Later
                    // force port changes must never alter the selected format.
                    if(force_valid || FIXED_SPMM_ONLY) begin
                        mode<=FIXED_SPMM_ONLY?2'd1:force_mode;state<=CLEAR;
                    end else if(fused_valid || FUSED_ONLY) begin
                        mode<=fused_mode;groups_a<=fused_groups;empty_v_columns<=fused_empty;max_a_row<=fused_max;state<=CLEAR;
                    end else state<=SCAN_START;
                end
                SCAN_START:if(scan_start_ready) state<=SCAN_READ;
                SCAN_READ:if(raw_ready) begin word_buffer<=raw_data;state<=SCAN_SEND;end
                SCAN_SEND:if(scan_word_ready) begin
                    if(scan_index==11'd2047) state<=SCAN_WAIT;
                    else begin scan_index<=scan_index+1;state<=SCAN_READ;end
                end
                SCAN_WAIT:if(scan_result_valid) begin mode<=scan_mode;groups_a<=scan_groups;empty_v_columns<=scan_empty;max_a_row<=scan_max;state<=CLEAR;end
                CLEAR:if(mem_ready) begin
                    if((OPT_SELECTIVE_CLEAR && clear_index==1) || (!OPT_SELECTIVE_CLEAR && clear_index==14'd10369)) state<=READ_BYTE;
                    else clear_index<=clear_index+1;
                end
                READ_BYTE:begin
                    if(a_word_hit)begin
                        element_value<=a_cached_word[8*source_byte[1:0]+:8];state<=PROCESS_BYTE;
                    end else if(OPT_V_TILE && operand_v)begin
                        if(v_tile_hit)begin
                            element_value<=v_tile[element_index[5:0]][8*element_index[7:6]+:8];state<=PROCESS_BYTE;
                        end else begin
                            v_tile_group<=element_index[11:8];v_fill_row<=0;v_tile_valid<=0;state<=TILE_READ;
                        end
                    end else if(raw_ready)begin
                        element_value<=raw_data[8*source_byte[1:0]+:8];state<=PROCESS_BYTE;
                        if(OPT_A_WORD_CACHE && !operand_v)begin
                            a_cache_index<=source_byte[11:2];a_cached_word<=raw_data;a_cache_valid<=1;
                        end
                    end
                end
                TILE_READ:if(raw_ready)begin
                    v_tile[v_fill_row]<=raw_data;
                    if(v_fill_row==63)begin v_tile_valid<=1;state<=READ_BYTE;end
                    else v_fill_row<=v_fill_row+1;
                end
                PROCESS_BYTE:begin
                    if(!sparse_operand) state<=WRITE_VALUE;
                    else if(element_value!=0) state<=WRITE_INDEX;
                    else begin
        if(element_index[5:0]==6'd63 && sparse_operand) state<=WRITE_PTR;
        else if(element_index==12'd4095) begin
            if(!operand_v) begin operand_v<=1;element_index<=0;state<=READ_BYTE;end
            else begin desc_index<=0;state<=WRITE_DESC;end
        end else begin element_index<=element_index+1;state<=READ_BYTE;end
                end
                end
                WRITE_INDEX:if(mem_ready) state<=WRITE_VALUE;
                WRITE_VALUE:if(mem_ready) begin
                    if(element_value!=0) begin if(operand_v)nnz_v<=nnz_v+1;else nnz_a<=nnz_a+1;end
                    begin
        if(element_index[5:0]==6'd63 && sparse_operand) state<=WRITE_PTR;
        else if(element_index==12'd4095) begin
            if(!operand_v) begin operand_v<=1;element_index<=0;state<=READ_BYTE;end
            else begin desc_index<=0;state<=WRITE_DESC;end
        end else begin element_index<=element_index+1;state<=READ_BYTE;end
                end
                end
                WRITE_PTR:if(mem_ready) begin
                    if(element_index==12'd4095) begin
                        if(!operand_v) begin operand_v<=1;element_index<=0;state<=READ_BYTE;end
                        else begin desc_index<=0;state<=WRITE_DESC;end
                    end else begin element_index<=element_index+1;state<=READ_BYTE;end
                end
                WRITE_DESC:if(mem_ready) begin
                    if(desc_index==23)state<=CLEAR_DONE;else desc_index<=desc_index+1;
                end
                CLEAR_DONE:if(mem_ready)state<=HANDOFF;
                HANDOFF:state<=FINISHED;
                default:begin end
            endcase
        end
    end
endmodule
