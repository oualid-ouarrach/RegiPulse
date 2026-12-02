interface rp_control_if (input logic clk);
  timeunit 1ns;
  timeprecision 1ps;
  logic rst_n = 0;
  logic [3:0] spi_cs_n;
  logic spi_sclk;
  longint unsigned cycle = 0;

  always @(posedge clk) cycle <= cycle + 1;
endinterface
