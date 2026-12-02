// SPDX-License-Identifier: Apache-2.0
module spi_formal #(
  parameter bit CHECK_PROGRESS = 0
) (
  input logic clk, rst_n, start, abort_transfer,
  input logic cpol, cpha, lsb_first,
  input logic [4:0] bits_minus_one,
  input logic [3:0] cs_index,
  input logic [15:0] divider,
  input logic [31:0] tx_data,
  input logic miso
);
  localparam int NUM_CS = 4;
  localparam logic [1:0] IDLE = 0, SHIFT = 1, HOLD_CS = 2;
  logic busy, done, sclk, mosi;
  logic [31:0] rx_data;
  logic [NUM_CS-1:0] cs_n;
  logic past_valid = 0;
  logic outstanding = 0;
  wire accepted = rst_n && !abort_transfer && !busy && start && cs_index < NUM_CS;

  rp_spi_engine #(.NUM_CS(NUM_CS)) dut (
    .clk_i(clk), .rst_ni(rst_n), .start_i(start), .abort_i(abort_transfer),
    .cpol_i(cpol), .cpha_i(cpha), .lsb_first_i(lsb_first),
    .bits_minus_one_i(bits_minus_one), .cs_index_i(cs_index), .divider_i(divider),
    .tx_data_i(tx_data), .busy_o(busy), .done_o(done), .rx_data_o(rx_data),
    .sclk_o(sclk), .mosi_o(mosi), .cs_no(cs_n), .miso_i(miso)
  );

  always @(posedge clk) begin
    past_valid <= 1;
    if (!past_valid)
      initial_reset: assume(!rst_n);

    if (!rst_n || abort_transfer)
      outstanding <= 0;
    else if (accepted)
      outstanding <= 1;
    else if (done)
      outstanding <= 0;

    if (past_valid) begin
      valid_state: assert(dut.state_q inside {IDLE, SHIFT, HOLD_CS});
      chip_select_exclusive: assert(busy ? $onehot(~cs_n) : cs_n == '1);
      busy_state: assert(busy == (dut.state_q != IDLE));
      idle_clock: assert(busy || sclk == cpol);
      hold_clock: assert(dut.state_q != HOLD_CS || sclk == dut.cpol_q);
      start_history: assert(outstanding == (busy || done));
      completion_has_start: assert(!done || (outstanding && $past(busy) &&
                                              $past(rst_n && !abort_transfer) && !busy));

      if (!$past(rst_n)) begin
        reset_idle: assert(!busy && !done && cs_n == '1 && !mosi && rx_data == 0 &&
                           dut.state_q == IDLE && dut.sclk_q == 0);
      end else if ($past(abort_transfer)) begin
        abort_idle: assert(!busy && !done && cs_n == '1 && !mosi && dut.state_q == IDLE &&
                           dut.sclk_q == $past(cpol));
        abort_preserves_result: assert(rx_data == $past(rx_data));
      end else begin
        case ($past(dut.state_q))
          IDLE: begin
            if ($past(accepted)) begin
              valid_start: assert(dut.state_q == SHIFT && busy && !done);
              selected_lane: assert(cs_n == ~(NUM_CS'(1) << $past(cs_index)));
              latched_period: assert(dut.divider_q == $past(divider) &&
                                     dut.half_count_q == $past(divider));
              start_idle_level: assert(sclk == $past(cpol));
            end else begin
              idle_stays_idle: assert(dut.state_q == IDLE && !done);
            end
          end
          SHIFT: begin
            hold_only_after_final_trailing: assert(
                dut.state_q == (($past(dut.half_count_q) == 0 &&
                                 !$past(dut.leading_edge_q) &&
                                 $past(dut.remaining_q) == 0) ? HOLD_CS : SHIFT));
            no_done_during_shift: assert(!done);
            if ($past(dut.half_count_q) == 0) begin
              shift_on_half_period: assert(sclk != $past(sclk) &&
                                                dut.half_count_q == $past(dut.divider_q));
            end
          end
          HOLD_CS: begin
            if ($past(dut.half_count_q) == 0) begin
              finish_after_hold: assert(dut.state_q == IDLE && done);
            end else begin
              wait_in_hold: assert(dut.state_q == HOLD_CS && !done);
            end
          end
        endcase
        if ($past(busy) && busy) begin
          hold_selection: assert(cs_n == $past(cs_n));
          hold_format: assert(dut.divider_q == $past(dut.divider_q) &&
                              dut.cpol_q == $past(dut.cpol_q));
          if ($past(dut.half_count_q) != 0)
            hold_between_edges: assert(dut.half_count_q == $past(dut.half_count_q) - 16'd1 &&
                                       sclk == $past(sclk));
        end
      end

      completed_transfer: cover(done);
      shifting_abort: cover(rst_n && abort_transfer && dut.state_q == SHIFT &&
                            !dut.leading_edge_q);
      hold_abort: cover(rst_n && abort_transfer && dut.state_q == HOLD_CS);
      active_reset: cover(!rst_n && busy);
      rejected_chip_select: cover($past(rst_n && !abort_transfer && !busy && start &&
                                        cs_index >= NUM_CS) && !busy && !done);
    end
  end

  if (CHECK_PROGRESS) begin : progress
    logic tracking = 0;
    logic largest_frame = 0;
    logic [5:0] remaining_cycles = 0;

    always @(posedge clk) begin
      if (tracking) begin
        if (remaining_cycles == 0)
          completion_at_deadline: assert(done && !busy);
        else
          no_early_completion: assert(busy && !done);
        largest_frame_completes: cover(remaining_cycles == 0 && largest_frame && done);
      end

      if (!rst_n || abort_transfer) begin
        tracking <= 0;
      end else if (accepted) begin
        // Bound accepted starts to 1–4 bits and divider 0–3 for BMC.
        // All runtime inputs remain unconstrained while the frame is active.
        progress_format: assume(bits_minus_one <= 3 && divider <= 3);
        largest_frame <= bits_minus_one == 3 && divider == 3;
        tracking <= 1;
        // One additional half period follows the final trailing edge.
        remaining_cycles <= (2 * 6'(bits_minus_one) + 6'd3) * (6'(divider) + 6'd1);
      end else if (tracking) begin
        if (remaining_cycles == 0)
          tracking <= 0;
        else
          remaining_cycles <= remaining_cycles - 1;
      end
    end
  end
endmodule
