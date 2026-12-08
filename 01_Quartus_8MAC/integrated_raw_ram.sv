module integrated_raw_ram (
    input logic clk,resetn,
    input logic load_valid, output logic load_ready,
    input logic [10:0] load_addr,input logic [31:0] load_data,
    input logic read_valid,output logic read_ready,
    input logic [10:0] read_addr,output logic [31:0] read_data
);
    (* ramstyle="M9K" *) logic [31:0] words[0:2047];
    // Separate synchronous load and read ports; controller enforces ownership.
    always_ff @(posedge clk) begin
        if(!resetn) begin load_ready<=0;read_ready<=0; end
        else begin
            load_ready<=0;read_ready<=0;
            if(load_valid && !load_ready) begin words[load_addr]<=load_data;load_ready<=1;end
            if(read_valid && !read_ready) begin read_data<=words[read_addr];read_ready<=1;end
        end
    end
endmodule
