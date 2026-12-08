module mac_lane(input logic clk,rst,clear,flush,
 input logic pair_valid,output logic pair_ready,
 input logic signed [7:0] a,b,
 output logic signed [31:0] acc,output logic pending,output logic commit);
 logic signed [15:0] product;
 logic signed [32:0] wide_sum;
 assign pair_ready=!clear&&!flush;
 assign commit=pending&&!clear&&!flush;
 assign wide_sum=$signed({acc[31],acc})+$signed({{17{product[15]}},product});
 always_ff @(posedge clk) begin
  if(rst||clear||flush) begin acc<=0;pending<=0;product<=0;end
  else begin
   pending<=pair_valid&&pair_ready;
   if(pair_valid&&pair_ready) product<=$signed(a)*$signed(b);
   if(pending) begin
    if(wide_sum>33'sd2147483647) acc<=32'sh7fffffff;
    else if(wide_sum < -33'sd2147483648) acc<=32'sh80000000;
    else acc<=wide_sum[31:0];
   end
  end
 end
endmodule
