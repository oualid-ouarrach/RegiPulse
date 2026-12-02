// SPDX-License-Identifier: Apache-2.0
module fifo_formal #(
  parameter int DEPTH = 3,
  parameter int WIDTH = 32
) (
  input logic clk, rst_n, flush, push, pop,
  input logic [WIDTH-1:0] push_data
);
  localparam int LEVEL_WIDTH = $clog2(DEPTH + 1);
  localparam int PTR_WIDTH = DEPTH == 1 ? 1 : $clog2(DEPTH);

  logic [WIDTH-1:0] head;
  logic empty, full;
  logic [LEVEL_WIDTH-1:0] level;
  rp_fifo #(.DEPTH(DEPTH), .WIDTH(WIDTH)) dut (
    .clk_i(clk), .rst_ni(rst_n), .clear_i(flush), .push_i(push), .pop_i(pop),
    .push_data_i(push_data), .pop_data_o(head), .empty_o(empty), .full_o(full),
    .level_o(level)
  );

  // The reference shifts on pop and appends at its logical tail. Only
  // occupied words are compared, since reset does not scrub backing storage.
  logic [DEPTH*WIDTH-1:0] contents;
  logic [LEVEL_WIDTH-1:0] count;
  wire remove = pop && count != 0;
  wire append = push && (count < DEPTH || remove);
  wire [LEVEL_WIDTH-1:0] tail = count - LEVEL_WIDTH'(remove);
  wire [DEPTH*WIDTH-1:0] shifted = remove ? contents >> WIDTH : contents;
  wire [PTR_WIDTH:0] pointer_sum = {1'b0, dut.read_ptr_q} + (PTR_WIDTH+1)'(level);
  wire [PTR_WIDTH-1:0] wrapped_tail = PTR_WIDTH'(
      pointer_sum >= DEPTH ? pointer_sum - DEPTH : pointer_sum);
  logic past_valid = 0;

  always @(posedge clk) begin
    past_valid <= 1;
    if (!past_valid) initial_reset: assume(!rst_n);
    if (!rst_n || flush) count <= 0;
    else count <= tail + LEVEL_WIDTH'(append);

    if (past_valid) begin
      occupancy_bound: assert(level <= DEPTH);
      pointers_bound: assert(dut.read_ptr_q < DEPTH && dut.write_ptr_q < DEPTH);
      tail_position: assert(dut.write_ptr_q == wrapped_tail);
      occupancy: assert(level == count && empty == (count == 0) && full == (count == DEPTH));
      acceptance: assert(dut.push_accepted == append && dut.pop_accepted == remove);
      empty_output: assert(!empty || head == 0);
      oldest_word: assert(empty || head == contents[WIDTH-1:0]);
      if (!$past(rst_n) || $past(flush))
        discarded_contents: assert(level == 0 && dut.read_ptr_q == 0 && dut.write_ptr_q == 0);
      if ($past(rst_n && !flush && append && remove))
        simultaneous_count: assert(level == $past(level));
      if ($past(rst_n && !flush && remove && dut.read_ptr_q == DEPTH-1))
        read_wrap: assert(dut.read_ptr_q == 0);
      if ($past(rst_n && !flush && append && dut.write_ptr_q == DEPTH-1))
        write_wrap: assert(dut.write_ptr_q == 0);

      empty_push_pop: cover(rst_n && !flush && empty && push && pop && append && !remove);
      full_push_pop: cover(rst_n && !flush && full && push && pop && append && remove);
      full_reject: cover(rst_n && !flush && full && push && !pop && !append);
      empty_reject: cover(rst_n && !flush && empty && !push && pop && !remove);
      wrapped_pop: cover($past(rst_n && !flush && remove && dut.read_ptr_q == DEPTH-1) &&
                         dut.read_ptr_q == 0);
      wrapped_push: cover($past(rst_n && !flush && append && dut.write_ptr_q == DEPTH-1) &&
                          dut.write_ptr_q == 0);
      flush_at_nonzero: cover(rst_n && flush && !empty);
      reset_at_nonzero: cover(!rst_n && !empty);
    end
  end

  for (genvar entry = 0; entry < DEPTH; entry++) begin : logical_word
    wire [PTR_WIDTH:0] slot_sum = {1'b0, dut.read_ptr_q} + (PTR_WIDTH+1)'(entry);
    wire [PTR_WIDTH-1:0] slot = PTR_WIDTH'(slot_sum >= DEPTH ? slot_sum - DEPTH : slot_sum);
    always @(posedge clk) begin
      if (rst_n && !flush) begin
        if (append && tail == entry) contents[entry*WIDTH +: WIDTH] <= push_data;
        else contents[entry*WIDTH +: WIDTH] <= shifted[entry*WIDTH +: WIDTH];
      end
      // Relating every live entry makes word-order verification inductive.
      if (past_valid && entry < count)
        ordered_data: assert(dut.storage_q[slot] == contents[entry*WIDTH +: WIDTH]);
    end
  end
endmodule
