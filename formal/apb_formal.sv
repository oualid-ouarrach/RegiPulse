// SPDX-License-Identifier: Apache-2.0
module apb_formal (
  input logic clk, rst_n, psel, penable, pwrite,
  input logic [11:0] paddr,
  input logic [31:0] pwdata, register_rdata,
  input logic [3:0] pstrb,
  input logic register_error
);
  logic req_valid, req_write, pready, pslverr;
  logic [11:0] req_addr;
  logic [31:0] req_wdata, prdata;
  logic [3:0] req_wstrb;
  rp_apb_bridge dut (
    .rst_ni(rst_n), .psel_i(psel), .penable_i(penable), .pwrite_i(pwrite),
    .paddr_i(paddr), .pwdata_i(pwdata), .pstrb_i(pstrb),
    .prdata_o(prdata), .pready_o(pready), .pslverr_o(pslverr),
    .req_valid_o(req_valid), .req_write_o(req_write), .req_addr_o(req_addr),
    .req_wdata_o(req_wdata), .req_wstrb_o(req_wstrb),
    .rsp_rdata_i(register_rdata), .rsp_err_i(register_error)
  );

  wire access = rst_n && psel && penable;
  logic past_valid = 0;
  logic previous_access, consecutive_setup;
  always @(posedge clk) begin
    past_valid <= 1;
    previous_access <= access;
    consecutive_setup <= previous_access && rst_n && psel && !penable;
    if (!past_valid) initial_reset: assume(!rst_n);
    if (access) begin
      valid_setup: assume(past_valid && $past(rst_n && psel && !penable));
      stable_setup_payload: assume($stable({pwrite, paddr, pwdata, pstrb}));
    end
    if (rst_n && psel && !pwrite) read_strobes: assume(pstrb == 0);

    no_wait: assert(pready);
    side_effect_commit: assert(req_valid == access);
    setup_has_no_side_effect: assert(!(rst_n && psel && !penable) || !req_valid);
    error_response: assert(pslverr == (access && register_error));
    read_response: assert(prdata == (access && !pwrite ? register_rdata : 32'b0));
    if (access) begin
      request_payload: assert(req_write == pwrite && req_addr == paddr && req_wdata == pwdata);
      strobe_forwarding: assert(req_wstrb == (pwrite ? pstrb : 4'b0));
    end

    setup_error_suppressed: cover(rst_n && psel && !penable && register_error && !pslverr);
    completed_read: cover(access && !pwrite && !pslverr);
    rejected_read: cover(access && !pwrite && pslverr);
    partial_write: cover(access && pwrite && pstrb == 4'h5);
    back_to_back: cover(past_valid && consecutive_setup && access);
    reset_during_setup: cover(past_valid && !rst_n && $past(rst_n && psel && !penable));
  end
endmodule
