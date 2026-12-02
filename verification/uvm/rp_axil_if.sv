interface rp_axil_if (input logic clk, input logic rst_n);
  timeunit 1ns;
  timeprecision 1ps;

  logic        awvalid, awready;
  logic [11:0] awaddr;
  logic [2:0]  awprot;
  logic        wvalid, wready;
  logic [31:0] wdata;
  logic [3:0]  wstrb;
  logic        bvalid, bready;
  logic [1:0]  bresp;
  logic        arvalid, arready;
  logic [11:0] araddr;
  logic [2:0]  arprot;
  logic        rvalid, rready;
  logic [31:0] rdata;
  logic [1:0]  rresp;
  logic        irq;

  // The ordinal of the last rising edge is available at the falling edge.
  longint unsigned cycle = 0;
  always @(posedge clk)
    cycle <= cycle + 1;
endinterface
