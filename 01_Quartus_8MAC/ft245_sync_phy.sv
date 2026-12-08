// ISOLATED SAMPLED-ACCEPTANCE EXPERIMENT; not physically qualified.
`timescale 1ns/1ps
// EXPERIMENTAL guarded FT245 service; same 60MHz clock and external contract.
// RX inserts RD#-high / OE#-low setup between accepted bytes (<=30 MB/s).
// TX captures one byte before driving WR#, with full setup and hold states.
// tx_ready accepts into the PHY holding register, NOT the physical FT FIFO.
// The register cannot be overwritten until FTDI accepted its byte. Physical
// last-byte acceptance + >=16 SIWU cycles alone toggles tx_drained_toggle.
module ft245_sync_phy #(
 parameter integer MAX_BURST=64, parameter integer SIWU_CYCLES=16
)(
 input wire ft_clk,resetn,inout wire [7:0] ft_data,
 input wire ft_rxf_n,ft_txe_n,
 output wire ft_rd_n,ft_wr_n,ft_oe_n,ft_siwu_n,
 output wire rx_valid,input wire rx_ready,output wire [7:0] rx_data,
 input wire tx_valid,output wire tx_ready,input wire [7:0] tx_data,
 input wire tx_last,output reg tx_drained_toggle
);
 localparam [3:0] IDLE=0,READ_SETUP=1,READ=2,WRITE_FETCH=3,
     WRITE_SETUP=4,WRITE=5,WRITE_HOLD=6,TURN=7,FLUSH=8;
 localparam integer BCW=MAX_BURST>1?$clog2(MAX_BURST):1;
 localparam integer FCW=SIWU_CYCLES>1?$clog2(SIWU_CYCLES):1;
 localparam [BCW-1:0] BURST_LAST=BCW'(MAX_BURST-1);
 (* syn_encoding = "safe, one-hot" *) reg [3:0] state;
 reg prefer_tx;
 reg [BCW-1:0] burst_count;
 reg [FCW-1:0] flush_count;
 reg [7:0] tx_hold_data;
 reg tx_hold_last,tx_limit,pending;
 reg rx_available,tx_space,rx_permission,tx_accepted;
 // The arbitration path gets a full FT clock after these input registers.
 always @(posedge ft_clk or negedge resetn)begin
  if(!resetn)begin rx_available<=0;tx_space<=0;end
  else begin rx_available<=!ft_rxf_n;tx_space<=!ft_txe_n;end
 end
 wire read_mode=resetn&&(state==READ_SETUP||state==READ);
 wire write_mode=resetn&&(state==WRITE_FETCH||state==WRITE_SETUP||state==WRITE||state==WRITE_HOLD);
 wire read_demand=rx_available&&rx_ready;
 wire write_demand=(pending||tx_valid)&&tx_space;
 wire burst_last=burst_count==BURST_LAST;
 assign ft_oe_n=!read_mode;
 assign ft_rd_n=!(resetn&&state==READ&&rx_permission&&rx_ready);
 assign ft_wr_n=!(resetn&&state==WRITE);
 assign ft_siwu_n=!(resetn&&state==FLUSH);
 assign ft_data=write_mode?tx_hold_data:8'bz;
 assign rx_data=ft_data;
 assign rx_valid=resetn&&state==READ&&rx_permission;
 assign tx_ready=resetn&&state==WRITE_FETCH&&!pending;
 wire rx_fire=rx_valid&&rx_ready;
 wire fetch_fire=tx_valid&&tx_ready;
 always @(posedge ft_clk or negedge resetn)begin
  if(!resetn)begin
   state<=IDLE;prefer_tx<=0;burst_count<=0;flush_count<=0;
   tx_hold_data<=0;tx_hold_last<=0;tx_limit<=0;pending<=0;tx_drained_toggle<=0;rx_permission<=0;tx_accepted<=0;
  end else case(state)
   IDLE:begin
    burst_count<=0;
    if(write_demand&&(prefer_tx||!read_demand))state<=pending?WRITE_SETUP:WRITE_FETCH;
    else if(read_demand)state<=READ_SETUP;
   end
   READ_SETUP:begin
    // Fresh sample, not the previous READ edge's arbitration register.
    // RD# is high; an unread RX byte cannot be consumed by this FPGA here.
    rx_permission<=!ft_rxf_n;state<=READ;
   end
   READ:begin
    if(rx_fire&&!burst_last)burst_count<=burst_count+1'b1;
    if(!rx_permission||!rx_ready||(rx_fire&&burst_last&&write_demand))begin state<=TURN;prefer_tx<=1;end
    else if(rx_fire)state<=READ_SETUP;
   end
   WRITE_FETCH:begin
    if(fetch_fire)begin tx_hold_data<=tx_data;tx_hold_last<=tx_last;pending<=1;state<=WRITE_SETUP;end
    else if(read_demand)begin state<=TURN;prefer_tx<=0;end
   end
   WRITE_SETUP:state<=WRITE;
   WRITE:begin
    // WR# is low for this one state. Current TXE# affects only this FF;
    // the other state and accounting registers never depend on raw TXE#.
    tx_accepted<=!ft_txe_n;state<=WRITE_HOLD;
   end
   WRITE_HOLD:begin
    // WR# is high. Keep DATA stable for the full hold state, including a
    // rejected attempt. A failed attempt keeps exactly the same pending byte.
    if(tx_accepted)begin
     if(!burst_last)burst_count<=burst_count+1'b1;
     pending<=0;tx_limit<=burst_last;
     if(tx_hold_last)begin flush_count<=0;state<=FLUSH;end
     else if((burst_last||!tx_space)&&read_demand)begin state<=TURN;prefer_tx<=0;end
     else state<=WRITE_FETCH;
    end else begin state<=TURN;prefer_tx<=0;end
   end
   TURN:state<=IDLE;
   FLUSH:begin
    if(flush_count==FCW'(SIWU_CYCLES-1))begin
     tx_drained_toggle<=~tx_drained_toggle;flush_count<=0;state<=TURN;prefer_tx<=0;
    end else flush_count<=flush_count+1'b1;
   end
   default:state<=IDLE;
  endcase
 end
 initial if(MAX_BURST<1||MAX_BURST>65535)$error("Invalid MAX_BURST");
 initial if(SIWU_CYCLES<16||SIWU_CYCLES>65535)$error("Invalid SIWU_CYCLES");
endmodule
