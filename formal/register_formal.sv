// SPDX-License-Identifier: Apache-2.0
module register_formal (
  input logic clk, rst_n, valid, write, miso,
  input logic [11:0] addr,
  input logic [31:0] wdata,
  input logic [3:0] strobe
);
  localparam int FIFO_DEPTH = 3;
  localparam int NUM_CS = 4;
  localparam logic [11:0] CTRL = 'h00, DIV = 'h04, CMD = 'h08, STATUS = 'h0c,
    TX = 'h10, RX = 'h14, LEVEL = 'h18, IRQ_STATUS = 'h1c, IRQ_ENABLE = 'h20, ID = 'h24;

  logic [31:0] rdata;
  logic error, irq, sclk, mosi;
  logic [NUM_CS-1:0] cs_n;
  regipulse_core #(.FIFO_DEPTH(FIFO_DEPTH), .NUM_CS(NUM_CS)) dut (
    .clk_i(clk), .rst_ni(rst_n), .req_valid_i(valid), .req_write_i(write), .req_addr_i(addr),
    .req_wdata_i(wdata), .req_wstrb_i(strobe), .rsp_rdata_o(rdata), .rsp_err_o(error),
    .irq_o(irq), .sclk_o(sclk), .mosi_o(mosi), .cs_no(cs_n), .miso_i(miso)
  );

  function automatic logic [31:0] apply_bytes(input logic [31:0] old_data, new_data,
                                               input logic [3:0] lanes);
    for (int byte_index = 0; byte_index < 4; byte_index++)
      apply_bytes[8*byte_index +: 8] = lanes[byte_index] ?
          new_data[8*byte_index +: 8] : old_data[8*byte_index +: 8];
  endfunction

  wire access = rst_n && valid;
  wire bus_read = access && !write;
  wire bus_write = access && write;
  wire read_supported = addr inside {CTRL, DIV, STATUS, RX, LEVEL, IRQ_STATUS, IRQ_ENABLE, ID};
  wire write_supported = addr inside {CTRL, DIV, CMD, TX, IRQ_STATUS, IRQ_ENABLE};
  wire access_error = (bus_read && !read_supported) || (bus_write && !write_supported);
  wire [31:0] strobed_word = apply_bytes(0, wdata, strobe);
  wire [31:0] requested_ctrl = apply_bytes(32'(dut.ctrl_q), wdata, strobe);
  wire [31:0] requested_div = apply_bytes(32'(dut.divider_q), wdata, strobe);
  wire ctrl_write = bus_write && addr == CTRL && strobe != 0;
  wire div_write = bus_write && addr == DIV && strobe != 0;
  wire chip_supported = requested_ctrl[11:8] < NUM_CS;
  wire ctrl_allowed = !dut.busy && requested_ctrl[31:12] == 0 && chip_supported;
  wire div_allowed = !dut.busy && requested_div[31:16] == 0;
  wire command = bus_write && addr == CMD;
  wire start = command && strobed_word == 1;
  wire flush_tx = command && strobed_word == 2;
  wire flush_rx = command && strobed_word == 4;
  wire abort = command && strobed_word == 8;
  wire command_error = command && (
      !(strobed_word inside {32'd0, 32'd1, 32'd2, 32'd4, 32'd8}) ||
      ((start || flush_tx || flush_rx) && dut.busy) || (abort && !dut.spi_busy));
  wire tx_push_request = bus_write && addr == TX && strobe != 0;
  wire rx_pop_request = bus_read && addr == RX;
  wire tx_overflow = tx_push_request && dut.tx_full;
  wire tx_underflow = start && !dut.busy && dut.tx_empty;
  wire rx_underflow = rx_pop_request && dut.rx_empty;
  wire configuration_error = (ctrl_write && !ctrl_allowed) || (div_write && !div_allowed);
  wire expect_error = access_error || command_error || configuration_error ||
                     tx_overflow || tx_underflow || rx_underflow;
  wire [7:0] expected_clear = bus_write && addr == IRQ_STATUS && strobe[0] ? wdata[7:0] : 8'b0;
  wire enable_write = bus_write && addr == IRQ_ENABLE && strobe[0];
  wire expected_pop = rx_pop_request && !dut.rx_empty;
  wire expected_rx_push = dut.spi_done && (!dut.rx_full || expected_pop);
  wire [7:0] expected_events = {
    abort && dut.spi_busy, configuration_error || command_error, access_error,
    rx_underflow, dut.spi_done && dut.rx_full && !expected_pop,
    tx_underflow, tx_overflow, dut.spi_done
  };

  logic past_valid = 0;
  always @(posedge clk) begin
    past_valid <= 1;
    if (!past_valid) initial_reset: assume(!rst_n);
    if (past_valid) begin
      permission_response: assert(error == expect_error);
      rejected_read_zero: assert(!(bus_read && expect_error) || rdata == 0);
      irq_event_mapping: assert(dut.events == expected_events);
      irq_output: assert(irq == |(dut.irq_status & dut.irq_enable));
      irq_byte_lane: assert(dut.irq_clear == expected_clear && dut.irq_enable_we == enable_write);
      rx_read_pop_once: assert(dut.rx_pop == expected_pop);
      start_pop_enable: assert(dut.start == (start && !dut.busy && !dut.tx_empty));
      tx_strobed_push: assert(dut.tx_push == (tx_push_request && !dut.tx_full) &&
                              (!dut.tx_push || dut.tx_fifo.push_data_i == strobed_word));
      separate_flush_commands: assert(dut.tx_clear == (flush_tx && !dut.busy) &&
                                     dut.rx_clear == (flush_rx && !dut.busy));
      abort_only_active: assert(dut.abort_frame == (abort && dut.spi_busy));
      receive_completion_handling: assert(dut.rx_push == expected_rx_push);
      if (error || !access) begin
        protected_controls: assert(!dut.ctrl_we && !dut.divider_we && !dut.tx_push &&
                                   !dut.rx_pop && !dut.tx_clear && !dut.rx_clear &&
                                   !dut.start && !dut.abort_frame && !dut.irq_enable_we &&
                                   dut.irq_clear == 0);
      end
      if (bus_read && !expect_error) begin
        case (addr)
          CTRL: ctrl_read: assert(rdata == 32'(dut.ctrl_q));
          DIV: div_read: assert(rdata == 32'(dut.divider_q));
          STATUS: status_read: assert(rdata == {27'b0, dut.rx_full, dut.rx_empty,
                                                dut.tx_full, dut.tx_empty, dut.busy});
          RX: destructive_read_data: assert(rdata == dut.rx_head);
          LEVEL: level_read: assert(rdata == {16'b0, 8'(dut.rx_level), 8'(dut.tx_level)});
          IRQ_STATUS: irq_status_read: assert(rdata == 32'(dut.irq_status));
          IRQ_ENABLE: irq_enable_read: assert(rdata == 32'(dut.irq_enable));
          ID: read_only_id: assert(rdata == 32'h5250_4701);
          default: legal_read_map: assert(0);
        endcase
      end

      if (!$past(rst_n)) begin
        reset_registers: assert(dut.ctrl_q == 12'h038 && dut.divider_q == 1 &&
                                dut.irq_status == 0 && dut.irq_enable == 0 && !irq &&
                                dut.tx_empty && dut.rx_empty && !dut.busy &&
                                (&cs_n) && !sclk && !mosi);
      end else begin
        ctrl_byte_strobes: assert(dut.ctrl_q == ($past(ctrl_write && ctrl_allowed) ?
                                  12'($past(requested_ctrl)) : $past(dut.ctrl_q)));
        divider_byte_strobes: assert(dut.divider_q == ($past(div_write && div_allowed) ?
                                     16'($past(requested_div)) : $past(dut.divider_q)));
        irq_enable_byte_strobes: assert(dut.irq_enable == ($past(enable_write) ?
                                        $past(wdata[7:0]) : $past(dut.irq_enable)));
        hardware_events_win_w1c: assert(dut.irq_status ==
            (($past(dut.irq_status) & ~$past(expected_clear)) | $past(expected_events)));
        if ($past(dut.rx_clear)) begin
          discarded_rx: assert(dut.rx_level == 0);
        end else begin
          receive_occupancy: assert(int'(dut.rx_level) == int'($past(dut.rx_level)) +
              int'($past(expected_rx_push)) - int'($past(expected_pop)));
        end
      end

      invalid_read: cover(bus_read && access_error);
      read_only_write: cover(bus_write && addr == ID && error);
      rejected_reserved_bits: cover(ctrl_write && requested_ctrl[31:12] != 0 && error);
      partial_ctrl_write: cover(ctrl_write && ctrl_allowed && strobe == 1 &&
                               requested_ctrl[11:0] != dut.ctrl_q);
      zero_strobe_busy: cover(bus_write && addr == CTRL && dut.busy && strobe == 0 && !error);
      abort_active_frame: cover(abort && !error);
      receive_read: cover(expected_pop);
      receive_read_concurrent: cover(expected_pop && expected_rx_push);
      event_set_vs_clear: cover((expected_events & expected_clear) != 0);
      reset_during_frame: cover(!rst_n && dut.spi_busy);
    end
  end
endmodule
