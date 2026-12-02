// SPDX-License-Identifier: Apache-2.0
module axi_formal #(
  parameter bit CHECK_PROGRESS = 0
) (
  input logic clk, rst_n,
  input logic awvalid, wvalid, bready, arvalid, rready,
  input logic [11:0] awaddr, araddr,
  input logic [2:0] awprot, arprot,
  input logic [31:0] wdata, register_rdata,
  input logic [3:0] wstrb,
  input logic register_error
);
  logic awready, wready, bvalid, arready, rvalid;
  logic [1:0] bresp, rresp;
  logic [31:0] rdata;
  logic req_valid, req_write;
  logic [11:0] req_addr;
  logic [31:0] req_wdata;
  logic [3:0] req_wstrb;

  rp_axil_bridge dut (
    .clk_i(clk), .rst_ni(rst_n),
    .awvalid_i(awvalid), .awready_o(awready), .awaddr_i(awaddr), .awprot_i(awprot),
    .wvalid_i(wvalid), .wready_o(wready), .wdata_i(wdata), .wstrb_i(wstrb),
    .bvalid_o(bvalid), .bready_i(bready), .bresp_o(bresp),
    .arvalid_i(arvalid), .arready_o(arready), .araddr_i(araddr), .arprot_i(arprot),
    .rvalid_o(rvalid), .rready_i(rready), .rdata_o(rdata), .rresp_o(rresp),
    .req_valid_o(req_valid), .req_write_o(req_write), .req_addr_o(req_addr),
    .req_wdata_o(req_wdata), .req_wstrb_o(req_wstrb),
    .rsp_rdata_i(register_rdata), .rsp_err_i(register_error)
  );

  wire accept_aw = awvalid && awready;
  wire accept_w = wvalid && wready;
  wire accept_ar = arvalid && arready;
  wire accept_b = bvalid && bready;
  wire accept_r = rvalid && rready;

  // External handshake obligations. No DUT state is used to decide which
  // buffered transaction the bridge should dispatch or return to the master.
  logic saw_clock = 0;
  logic have_aw, have_w, have_ar, last_write;
  logic owe_b, owe_r, write_error, read_error;
  logic [11:0] saved_awaddr, saved_araddr;
  logic [31:0] saved_wdata, expected_rdata;
  logic [3:0] saved_wstrb;
  wire write_eligible = have_aw && have_w;
  wire read_eligible = have_ar;
  wire issue_write = write_eligible && (!read_eligible || !last_write);
  wire issue_read = read_eligible && (!write_eligible || last_write);

  always @(posedge clk) begin
    saw_clock <= 1;
    if (!saw_clock) initial_reset: assume(!rst_n);

    if (saw_clock && rst_n && $past(rst_n)) begin
      if ($past(awvalid && !awready))
        master_aw_hold: assume(awvalid && $stable({awaddr, awprot}));
      if ($past(wvalid && !wready))
        master_w_hold: assume(wvalid && $stable({wdata, wstrb}));
      if ($past(arvalid && !arready))
        master_ar_hold: assume(arvalid && $stable({araddr, arprot}));
      if ($past(bvalid && !bready))
        slave_b_hold: assert(bvalid && $stable(bresp));
      if ($past(rvalid && !rready))
        slave_r_hold: assert(rvalid && $stable({rresp, rdata}));
    end

    if (!rst_n) begin
      reset_blocks_operations: assert(!{awready, wready, arready, bvalid, rvalid, req_valid});
      have_aw <= 0;
      have_w <= 0;
      have_ar <= 0;
      last_write <= 0;
      owe_b <= 0;
      owe_r <= 0;
    end else begin
      aw_slot: assert(awready == (!have_aw && !owe_b));
      w_slot: assert(wready == (!have_w && !owe_b));
      ar_slot: assert(arready == (!have_ar && !owe_r));
      grant_iff_eligible: assert(req_valid == (issue_write || issue_read));
      arbitration: assert(req_write == issue_write);
      write_response_ownership: assert(bvalid == owe_b);
      read_response_ownership: assert(rvalid == owe_r);
      if (bvalid) write_result: assert(bresp == {write_error, 1'b0});
      if (rvalid) read_result: assert(rresp == {read_error, 1'b0} && rdata == expected_rdata);

      if (accept_aw) begin
        have_aw <= 1;
        saved_awaddr <= awaddr;
      end
      if (accept_w) begin
        have_w <= 1;
        saved_wdata <= wdata;
        saved_wstrb <= wstrb;
      end
      if (accept_ar) begin
        have_ar <= 1;
        saved_araddr <= araddr;
      end
      if (accept_b) owe_b <= 0;
      if (accept_r) owe_r <= 0;

      if (issue_write) begin
        write_payload: assert(req_addr == saved_awaddr && req_wdata == saved_wdata &&
                              req_wstrb == saved_wstrb);
        have_aw <= 0;
        have_w <= 0;
        last_write <= 1;
        owe_b <= 1;
        write_error <= register_error;
      end
      if (issue_read) begin
        read_payload: assert(req_addr == saved_araddr && req_wstrb == 0);
        have_ar <= 0;
        last_write <= 0;
        owe_r <= 1;
        read_error <= register_error;
        expected_rdata <= register_rdata;
      end
    end

    address_first: cover(rst_n && have_aw && !have_w && accept_w);
    data_first: cover(rst_n && have_w && !have_aw && accept_aw);
    simultaneous_write_channels: cover(rst_n && accept_aw && accept_w);
    competing_write_wins: cover(rst_n && write_eligible && read_eligible && req_valid && req_write);
    competing_read_wins: cover(rst_n && write_eligible && read_eligible && req_valid && !req_write);
    read_while_b_stalled: cover(rst_n && bvalid && !bready && req_valid && !req_write);
    write_while_r_stalled: cover(rst_n && rvalid && !rready && req_valid && req_write);
    both_responses_stalled: cover(rst_n && bvalid && !bready && rvalid && !rready);
    write_error_returned: cover(rst_n && accept_b && bresp == 2'b10);
    read_error_returned: cover(rst_n && accept_r && rresp == 2'b10);
    reset_with_aw: cover(saw_clock && !rst_n && have_aw && !have_w);
    reset_with_w: cover(saw_clock && !rst_n && have_w && !have_aw);
    reset_with_ar: cover(saw_clock && !rst_n && have_ar);
    reset_with_responses: cover(saw_clock && !rst_n && owe_b && owe_r);
    recovery_request: cover(saw_clock &&
                            $past(saw_clock && !rst_n && (have_aw || have_w || have_ar || owe_b || owe_r)) &&
                            rst_n && accept_aw && accept_w && accept_ar);
  end

  if (CHECK_PROGRESS) begin : progress
    // A complementary write channel arrives within three clocks of the
    // first. A continuously valid response may stall for three clocks. A
    // complete request dispatches within two clocks and becomes visible one
    // clock later. Reset cancels all progress obligations.
    localparam int MAX_READ_CYCLES = 6;
    localparam int MAX_WRITE_CYCLES = 9;
    logic [1:0] partial_wait, b_wait, r_wait;
    logic write_live, read_live;
    logic [3:0] write_age, read_age;

    always @(posedge clk) begin
      if (!rst_n) begin
        partial_wait <= 0;
        b_wait <= 0;
        r_wait <= 0;
        write_live <= 0;
        read_live <= 0;
        write_age <= 0;
        read_age <= 0;
      end else begin
        if (have_aw != have_w && partial_wait == 2) begin
          if (have_aw) fair_w: assume(wvalid);
          else fair_aw: assume(awvalid);
        end
        if (bvalid && b_wait == 3) fair_bready: assume(bready);
        if (rvalid && r_wait == 3) fair_rready: assume(rready);
        partial_wait <= (have_aw != have_w) && !(accept_aw || accept_w) ? partial_wait + 1'b1 : 0;
        b_wait <= bvalid && !bready ? b_wait + 1'b1 : 0;
        r_wait <= rvalid && !rready ? r_wait + 1'b1 : 0;

        if (write_live)
          write_deadline: assert(write_age < 4'(MAX_WRITE_CYCLES-1) || accept_b);
        if (read_live)
          read_deadline: assert(read_age < 4'(MAX_READ_CYCLES-1) || accept_r);

        latest_write_response: cover(write_live && write_age == 4'(MAX_WRITE_CYCLES-1) && accept_b);
        latest_read_response: cover(read_live && read_age == 4'(MAX_READ_CYCLES-1) && accept_r);

        write_live <= (write_live || accept_aw || accept_w) && !accept_b;
        read_live <= (read_live || accept_ar) && !accept_r;
        write_age <= write_live && !accept_b ? write_age + 1'b1 : 0;
        read_age <= read_live && !accept_r ? read_age + 1'b1 : 0;
      end
    end
  end
endmodule
