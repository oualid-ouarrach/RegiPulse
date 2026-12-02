// SPDX-License-Identifier: Apache-2.0
module irq_formal (
  input logic clk, rst_n, enable_write,
  input logic [7:0] events, clear, enable_data
);
  logic [7:0] pending, enabled;
  logic irq;
  rp_irq #(.WIDTH(8)) dut (
    .clk_i(clk), .rst_ni(rst_n), .events_i(events), .clear_i(clear),
    .enable_write_i(enable_write), .enable_data_i(enable_data),
    .status_o(pending), .enable_o(enabled), .irq_o(irq)
  );
  logic past_valid = 0;
  always @(posedge clk) begin
    past_valid <= 1;
    if (!past_valid) initial_reset: assume(!rst_n);
    if (past_valid) begin
      irq_mask: assert(irq == |(pending & enabled));
      if (!$past(rst_n)) begin
        reset_defaults: assert(pending == 0 && enabled == 0 && !irq);
      end else begin
        hardware_event_priority: assert((pending & $past(events)) == $past(events));
        effective_w1c: assert((pending & $past(clear & ~events)) == 0);
        selective_retention: assert((pending & ~$past(events | clear)) ==
                                    ($past(pending) & ~$past(events | clear)));
        enable_write_rule: assert(enabled == ($past(enable_write) ? $past(enable_data) : $past(enabled)));
        masked_pending: cover((pending & ~enabled & $past(events)) != 0 && !irq);
        pending_unmasked: cover(!$past(irq) && irq && pending == $past(pending) && $past(enable_write));
        simultaneous_w1c: cover((pending & $past(events & clear)) != 0);
        cleared_pending: cover(($past(pending & clear & ~events) & ~pending) != 0);
      end
      reset_with_pending: cover(!rst_n && pending != 0);
    end
  end
endmodule
