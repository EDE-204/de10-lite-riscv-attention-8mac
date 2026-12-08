module token_fifo(input logic clk,rst,clear,
 input logic in_valid, output logic in_ready, input logic [40:0] in_data,
 output logic out_valid, input logic out_ready, output logic [40:0] out_data);
 logic [40:0] data[0:1]; logic rd,wr; logic [1:0] count;
 assign in_ready=(count<2); assign out_valid=(count!=0); assign out_data=data[rd];
 always_ff @(posedge clk) begin
  if(rst||clear) begin rd<=0;wr<=0;count<=0;end
  else begin
   if(in_valid&&in_ready) begin data[wr]<=in_data;wr<=~wr;end
   if(out_valid&&out_ready) rd<=~rd;
   case({in_valid&&in_ready,out_valid&&out_ready})
    2'b10:count<=count+1'b1;2'b01:count<=count-1'b1;default:;
   endcase
  end
 end
endmodule
