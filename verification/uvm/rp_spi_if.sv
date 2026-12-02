interface rp_spi_if (input logic clk, input logic rst_n);
  timeunit 1ns;
  timeprecision 1ps;

  // Disconnect unused slave lanes by tying them inactive in the testbench.
  logic [15:0] cs_n;
  logic sclk;
  logic mosi;
  logic miso;
  logic sampled_mosi;
  logic sampled_miso;

  // The master consumes MISO on the peripheral edge that generates SCLK.
  // Retain the wire values at that edge, before either endpoint updates them.
  always @(posedge clk) begin
    sampled_mosi <= mosi;
    sampled_miso <= miso;
  end
endinterface
