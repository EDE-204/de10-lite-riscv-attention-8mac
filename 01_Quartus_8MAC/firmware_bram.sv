module firmware_bram #(parameter integer WORDS=4096, parameter INIT_FILE="firmware_c1.hex")(
 input logic clk,resetn,valid,input logic[31:0]addr,
 output logic ready,output logic[31:0]rdata);
 logic[31:0] words[0:WORDS-1];
 initial begin if (INIT_FILE != "") $readmemh(INIT_FILE, words); end
 always_ff @(posedge clk)begin
  if(!resetn)begin ready<=0;rdata<=0;end
  else begin
   ready<=0;
   if(valid&&!ready&&addr<WORDS*4&&addr[1:0]==0)begin
    rdata<=words[addr[31:2]];ready<=1;
   end
  end
 end
endmodule
