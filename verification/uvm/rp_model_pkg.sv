`include "uvm_macros.svh"

package rp_model_pkg;
  timeunit 1ns;
  timeprecision 1ps;
  import uvm_pkg::*;
  import rp_spi_pkg::*;

  typedef enum int {
    RP_OK, RP_ALIGNMENT, RP_DECODE, RP_DIRECTION, RP_COMMAND,
    RP_TX_OVERFLOW, RP_TX_UNDERFLOW, RP_RX_UNDERFLOW
  } rp_reg_result;
  typedef enum int {RP_EMPTY, RP_INTERIOR, RP_FULL} rp_queue_level;
  typedef enum int {
    RP_QUEUE_NONE, RP_PUSH, RP_POP, RP_BOTH, RP_REJECTED_PUSH,
    RP_REJECTED_POP, RP_PUSH_AND_REJECTED_POP, RP_FLUSH
  } rp_queue_action;

  typedef struct packed {
    bit valid;
    bit write;
    logic [11:0] addr;
    logic [31:0] data;
    logic [3:0] strb;
  } rp_reg_request;

  typedef struct packed {
    logic [31:0] data;
    rp_reg_result result;
  } rp_reg_response;

  typedef struct packed {
    rp_reg_response response;
    rp_queue_level tx_level;
    rp_queue_level rx_level;
    rp_queue_action tx_action;
    rp_queue_action rx_action;
    bit [7:0] events;
    bit [7:0] event_enable;
    bit [7:0] clear_mask;
    bit w1c;
  } rp_reg_effects;

  // Contract model. Software queues abstract away storage, pointers, and wrap.
  // A frame is a scheduled transaction with a duration derived from the SPI
  // specification. The pin monitor separately times and decodes every edge.
  class rp_register_model;
    localparam int DONE = 0, TX_OVERFLOW = 1, TX_UNDERFLOW = 2, RX_OVERFLOW = 3,
                   RX_UNDERFLOW = 4, ACCESS = 5, COMMAND = 6, ABORTED = 7;

    int unsigned depth, num_cs;
    bit [31:0] ctrl, divider_reg;
    bit [7:0] pending, enable;
    bit [31:0] tx_queue[$], rx_queue[$], slave_responses[$];
    rp_spi_item active_frame;
    int unsigned random_state;

    function new(int unsigned depth, int unsigned num_cs, int unsigned seed);
      this.depth = depth;
      this.num_cs = num_cs;
      random_state = (seed == 0) ? 32'hc8472b13 : seed;
      initialize_state();
    endfunction

    function void initialize_state();
      ctrl = 32'h38;
      divider_reg = 1;
      pending = 0;
      enable = 0;
      tx_queue.delete();
      rx_queue.delete();
      slave_responses.delete();
      active_frame = null;
    endfunction

    function bit irq();
      return |(pending & enable);
    endfunction

    function rp_queue_level level(int unsigned occupancy);
      if (occupancy == 0)
        return RP_EMPTY;
      if (occupancy == depth)
        return RP_FULL;
      return RP_INTERIOR;
    endfunction

    static function bit [31:0] low_mask(int unsigned width);
      return (width == 0) ? 32'b0 : (32'hffff_ffff >> (32 - width));
    endfunction

    function void stage_response(bit [31:0] data);
      slave_responses.push_back(data);
    endfunction

    function bit [31:0] next_response();
      if (slave_responses.size() != 0)
        return slave_responses.pop_front();
      random_state ^= random_state << 13;
      random_state ^= random_state >> 17;
      random_state ^= random_state << 5;
      return random_state;
    endfunction

    function rp_spi_item start_frame(longint unsigned cycle);
      rp_spi_item frame;
      frame = rp_spi_item::type_id::create("expected_start");
      frame.start_cycle = cycle;
      frame.cpol = ctrl[0];
      frame.cpha = ctrl[1];
      frame.lsb_first = ctrl[2];
      frame.frame_bits = 1 + int'(ctrl[7:3]);
      frame.cs = int'(ctrl[11:8]);
      frame.divider = divider_reg;
      frame.mosi = tx_queue.pop_front() & low_mask(frame.frame_bits);
      frame.miso = next_response() & low_mask(frame.frame_bits);
      frame.edges = 2 * frame.frame_bits;
      frame.samples = frame.frame_bits;
      frame.end_cycle = cycle + (longint'(frame.edges) + 1) * (longint'(frame.divider) + 1);
      frame.outcome = RP_SPI_COMPLETE;
      return frame;
    endfunction

    function rp_spi_item canceled_frame(rp_spi_outcome outcome, longint unsigned cycle);
      rp_spi_item frame;
      longint unsigned elapsed_slots;
      frame = rp_spi_item::type_id::create("expected_cancellation");
      frame.start_cycle = active_frame.start_cycle;
      frame.end_cycle = cycle;
      frame.cpol = active_frame.cpol;
      frame.cpha = active_frame.cpha;
      frame.lsb_first = active_frame.lsb_first;
      frame.frame_bits = active_frame.frame_bits;
      frame.cs = active_frame.cs;
      frame.divider = active_frame.divider;
      frame.mosi = active_frame.mosi;
      frame.miso = active_frame.miso;
      frame.outcome = outcome;
      // Canceling suppresses a clock transition due on the cancellation edge.
      elapsed_slots = (cycle - frame.start_cycle - 1) / (longint'(frame.divider) + 1);
      frame.edges = (elapsed_slots < longint'(active_frame.edges))
                  ? int'(elapsed_slots) : active_frame.edges;
      frame.samples = frame.cpha ? frame.edges / 2 : (frame.edges + 1) / 2;
      active_frame = null;
      return frame;
    endfunction

    function rp_spi_item reset(longint unsigned cycle);
      rp_spi_item interrupted = null;
      if (active_frame != null) begin
        if (cycle <= active_frame.end_cycle)
          interrupted = canceled_frame(RP_SPI_RESET, cycle);
      end
      initialize_state();
      return interrupted;
    endfunction

    static function rp_reg_result invalid_offset(logic [11:0] addr);
      if (addr[1:0] != 0)
        return RP_ALIGNMENT;
      if (addr <= 12'h024)
        return RP_DIRECTION;
      return RP_DECODE;
    endfunction

    function rp_reg_effects step(rp_reg_request request, longint unsigned cycle,
                                 output rp_spi_item started, output rp_spi_item retired);
      rp_reg_effects effects = '0;
      bit [31:0] lane_mask, written, merged, discarded;
      bit busy, release_cs, completion;
      started = null;
      retired = null;

      busy = active_frame != null;
      release_cs = 0;
      completion = 0;
      if (busy) begin
        release_cs = cycle == active_frame.end_cycle;
        completion = cycle == active_frame.end_cycle + 1;
      end
      if (!request.valid && !completion && !release_cs)
        return effects;

      effects.tx_level = level(tx_queue.size());
      effects.rx_level = level(rx_queue.size());
      if (request.valid && request.write) begin
        for (int lane = 0; lane < 4; lane++)
          lane_mask[8*lane +: 8] = request.strb[lane] ? 8'hff : 8'h00;
        written = request.data & lane_mask;
        case (request.addr)
          12'h000: begin
            merged = (ctrl & ~lane_mask) | written;
            if (lane_mask != 0) begin
              if (busy || (merged >> 12) != 0 || int'(merged[11:8]) >= num_cs)
                effects.response.result = RP_COMMAND;
              else
                ctrl = merged;
            end
          end
          12'h004: begin
            merged = (divider_reg & ~lane_mask) | written;
            if (lane_mask != 0) begin
              if (busy || (merged >> 16) != 0)
                effects.response.result = RP_COMMAND;
              else
                divider_reg = merged;
            end
          end
          12'h008: begin
            case (written)
              0: ;
              1: begin
                if (busy)
                  effects.response.result = RP_COMMAND;
                else if (tx_queue.size() == 0) begin
                  effects.response.result = RP_TX_UNDERFLOW;
                  effects.tx_action = RP_REJECTED_POP;
                end else begin
                  started = start_frame(cycle);
                  active_frame = started;
                  effects.tx_action = RP_POP;
                end
              end
              2, 4: begin
                if (busy)
                  effects.response.result = RP_COMMAND;
                else if (written == 2) begin
                  tx_queue.delete();
                  effects.tx_action = RP_FLUSH;
                end else begin
                  rx_queue.delete();
                  effects.rx_action = RP_FLUSH;
                end
              end
              8: begin
                if (!busy || completion)
                  effects.response.result = RP_COMMAND;
                else begin
                  retired = canceled_frame(RP_SPI_ABORT, cycle);
                  effects.events[ABORTED] = 1;
                end
              end
              default: effects.response.result = RP_COMMAND;
            endcase
          end
          12'h010: begin
            if (lane_mask != 0) begin
              if (tx_queue.size() == depth) begin
                effects.response.result = RP_TX_OVERFLOW;
                effects.tx_action = RP_REJECTED_PUSH;
              end else begin
                tx_queue.push_back(written);
                effects.tx_action = RP_PUSH;
              end
            end
          end
          12'h01c: begin
            effects.clear_mask = written[7:0];
            effects.w1c = 1;
          end
          12'h020: if (request.strb[0]) enable = written[7:0];
          default: effects.response.result = invalid_offset(request.addr);
        endcase
      end else if (request.valid) begin
        case (request.addr)
          12'h000: effects.response.data = ctrl;
          12'h004: effects.response.data = divider_reg;
          12'h00c: effects.response.data = {27'b0, effects.rx_level == RP_FULL,
              effects.rx_level == RP_EMPTY, effects.tx_level == RP_FULL,
              effects.tx_level == RP_EMPTY, busy};
          12'h014: begin
            if (rx_queue.size() == 0) begin
              effects.response.result = RP_RX_UNDERFLOW;
              effects.rx_action = RP_REJECTED_POP;
            end else begin
              effects.response.data = rx_queue.pop_front();
              effects.rx_action = RP_POP;
            end
          end
          12'h018: effects.response.data = {16'b0, 8'(rx_queue.size()), 8'(tx_queue.size())};
          12'h01c: effects.response.data = 32'(pending);
          12'h020: effects.response.data = 32'(enable);
          12'h024: effects.response.data = 32'h5250_4701;
          default: effects.response.result = invalid_offset(request.addr);
        endcase
      end

      if (release_cs && retired == null)
        retired = active_frame;
      if (completion) begin
        effects.events[DONE] = 1;
        if (rx_queue.size() == depth) begin
          effects.events[RX_OVERFLOW] = 1;
          effects.rx_action = RP_REJECTED_PUSH;
        end else begin
          rx_queue.push_back(active_frame.miso);
          case (effects.rx_action)
            RP_POP: effects.rx_action = RP_BOTH;
            RP_REJECTED_POP: effects.rx_action = RP_PUSH_AND_REJECTED_POP;
            default: effects.rx_action = RP_PUSH;
          endcase
        end
        active_frame = null;
      end

      case (effects.response.result)
        RP_ALIGNMENT, RP_DECODE, RP_DIRECTION: effects.events[ACCESS] = 1;
        RP_COMMAND: effects.events[COMMAND] = 1;
        RP_TX_OVERFLOW: effects.events[TX_OVERFLOW] = 1;
        RP_TX_UNDERFLOW: effects.events[TX_UNDERFLOW] = 1;
        RP_RX_UNDERFLOW: effects.events[RX_UNDERFLOW] = 1;
        default: ;
      endcase
      effects.event_enable = enable;
      pending = (pending & ~effects.clear_mask) | effects.events;
      return effects;
    endfunction
  endclass

  `uvm_analysis_imp_decl(_spi_observed)

  class rp_scoreboard extends uvm_scoreboard;
    `uvm_component_utils(rp_scoreboard)

    virtual rp_apb_if apb_vif;
    virtual rp_axil_if axil_vif;
    int unsigned fifo_depth = 3;
    int unsigned num_cs = 4;
    int unsigned apb_count, axil_count, spi_count, spi_abort_count, spi_reset_count;
    uvm_analysis_port #(rp_spi_item) spi_plan, spi_abort;
    uvm_analysis_imp_spi_observed #(rp_spi_item, rp_scoreboard) spi_observed;

    local rp_register_model model;
    local rp_spi_item expected_wire[$];
    local longint unsigned cycle;
    local bit use_axil, in_reset, apb_setup;
    local bit inject_mismatch, injected, count_reset;

    // Independent AXI schedule based only on accepted external requests.
    // For each direction the response has its own lifetime under backpressure.
    local rp_reg_request pending_write, pending_read;
    local bit have_aw, have_w, have_ar, favor_read;
    local rp_reg_request expected_b, expected_r;
    local rp_reg_response b_response, r_response;
    local bit b_contest, r_contest;

    function new(string name, uvm_component parent);
      super.new(name, parent);
      spi_plan = new("spi_plan", this);
      spi_abort = new("spi_abort", this);
      spi_observed = new("spi_observed", this);
    endfunction

    function void build_phase(uvm_phase phase);
      int unsigned seed = 1;
      bit have_apb;
      bit have_axil;
      super.build_phase(phase);
      have_apb = apb_vif != null;
      have_axil = axil_vif != null;
      if (!have_apb && !have_axil) begin
        have_apb = uvm_config_db #(virtual rp_apb_if)::get(this, "", "apb_vif", apb_vif);
        have_axil = uvm_config_db #(virtual rp_axil_if)::get(this, "", "axil_vif", axil_vif);
      end
      if (have_apb == have_axil)
        `uvm_fatal("SCOREBOARD_CONFIG", "Configure exactly one bus interface")
      use_axil = have_axil;
      void'($value$plusargs("RP_SEED=%d", seed));
      inject_mismatch = $test$plusargs("RP_FORCE_MISMATCH");
      model = new(fifo_depth, num_cs, seed);
    endfunction

    function void stage_spi_response(bit [31:0] response);
      model.stage_response(response);
    endfunction

    local function string result_name(rp_reg_result result);
      case (result)
        RP_OK: return "ok";
        RP_ALIGNMENT: return "alignment";
        RP_DECODE: return "decode";
        RP_DIRECTION: return "direction";
        RP_COMMAND: return "command";
        RP_TX_OVERFLOW: return "tx_overflow";
        RP_TX_UNDERFLOW: return "tx_underflow";
        RP_RX_UNDERFLOW: return "rx_underflow";
        default: return "invalid_result";
      endcase
    endfunction

    local function string level_name(rp_queue_level queue_level);
      case (queue_level)
        RP_EMPTY: return "empty";
        RP_INTERIOR: return "interior";
        RP_FULL: return "full";
        default: return "invalid_level";
      endcase
    endfunction

    local function string action_name(rp_queue_action action);
      case (action)
        RP_PUSH: return "push";
        RP_POP: return "pop";
        RP_BOTH: return "both";
        RP_REJECTED_PUSH: return "rejected_push";
        RP_REJECTED_POP: return "rejected_pop";
        RP_PUSH_AND_REJECTED_POP: return "push_and_rejected_pop";
        RP_FLUSH: return "flush";
        default: return "invalid_action";
      endcase
    endfunction

    local function void cover_effects(rp_reg_effects effects);
      if (effects.tx_action != RP_QUEUE_NONE)
        $display("RP_COV fifo tx %s %s", level_name(effects.tx_level), action_name(effects.tx_action));
      if (effects.rx_action != RP_QUEUE_NONE)
        $display("RP_COV fifo rx %s %s", level_name(effects.rx_level), action_name(effects.rx_action));
      if (effects.events != 0) begin
        for (int source = 0; source < 8; source++)
          if (effects.events[source])
            $display("RP_COV irq %0d %0d", source, effects.event_enable[source]);
      end
      if (effects.w1c) begin
        if (effects.clear_mask == 0)
          $display("RP_COV w1c zero");
        else begin
          $display("RP_COV w1c one");
          if ((effects.clear_mask & effects.events) != 0)
            $display("RP_COV w1c coincident");
        end
      end
    endfunction

    local function void cover_response(rp_reg_request request, rp_reg_response response);
      $display("RP_COV bus %0d %03h %01h %0d %s", request.write, request.addr,
               request.strb, response.result != RP_OK, result_name(response.result));
    endfunction

    local function rp_reg_response fault_response(rp_reg_request request, rp_reg_response response);
      if (inject_mismatch && !injected && request.valid && !request.write && response.result == RP_OK) begin
        injected = 1;
        response.data ^= 32'h1;
        $display("RP_INJECT SCOREBOARD_MISMATCH");
      end
      return response;
    endfunction

    function void write_spi_observed(rp_spi_item actual);
      rp_spi_item expected;
      bit [31:0] sampled_mask;
      case (actual.outcome)
        RP_SPI_COMPLETE: spi_count++;
        RP_SPI_ABORT: spi_abort_count++;
        RP_SPI_RESET: spi_reset_count++;
        default: `uvm_error("SCOREBOARD_SPI", "Unknown SPI outcome")
      endcase
      if (expected_wire.size() == 0) begin
        `uvm_error("SCOREBOARD_SPI", $sformatf("Unexpected SPI retirement at cycle %0d", actual.end_cycle))
        return;
      end
      expected = expected_wire.pop_front();
      if (actual.start_cycle != expected.start_cycle || actual.end_cycle != expected.end_cycle ||
          actual.outcome != expected.outcome || actual.cs != expected.cs ||
          actual.cpol != expected.cpol || actual.cpha != expected.cpha ||
          actual.lsb_first != expected.lsb_first || actual.frame_bits != expected.frame_bits ||
          actual.divider != expected.divider || actual.edges != expected.edges ||
          actual.samples != expected.samples)
        `uvm_error("SCOREBOARD_SPI", $sformatf(
            "Frame contract mismatch cycle %0d..%0d (expected %0d..%0d), CS %0d/%0d, outcome %0d/%0d, edges %0d/%0d, samples %0d/%0d",
            actual.start_cycle, actual.end_cycle, expected.start_cycle, expected.end_cycle,
            actual.cs, expected.cs, actual.outcome, expected.outcome,
            actual.edges, expected.edges, actual.samples, expected.samples))
      sampled_mask = rp_register_model::low_mask(expected.samples);
      if (!expected.lsb_first)
        sampled_mask <<= expected.frame_bits - expected.samples;
      if (((actual.mosi ^ expected.mosi) & sampled_mask) !== 32'b0 ||
          ((actual.miso ^ expected.miso) & sampled_mask) !== 32'b0)
        `uvm_error("SCOREBOARD_SPI", $sformatf(
            "SDO/SDI mismatch mask %08h, MOSI %08h/%08h, MISO %08h/%08h at cycle %0d",
            sampled_mask, actual.mosi, expected.mosi, actual.miso, expected.miso, actual.end_cycle))
    endfunction

    local function bit bus_pending();
      if (use_axil)
        return have_aw || have_w || have_ar || expected_b.valid || expected_r.valid;
      return apb_setup;
    endfunction

    local function void response_check(rp_reg_request request, rp_reg_response expected,
                                       logic observed_error, logic [31:0] observed_data,
                                       bit accepted);
      if (observed_error !== (expected.result != RP_OK) ||
          (!request.write && observed_data !== expected.data)) begin
        `uvm_error("SCOREBOARD_BUS", $sformatf(
            "%s %s addr=%03h cycle=%0d actual data=%08h error=%b expected data=%08h result=%s",
            use_axil ? "AXI" : "APB", request.write ? "write" : "read", request.addr, cycle,
            observed_data, observed_error, expected.data, result_name(expected.result)))
      end else if (accepted)
        cover_response(request, expected);
    endfunction

    local function void observe_axil_responses();
      logic [1:0] expected_code;
      if (axil_vif.bvalid !== expected_b.valid || axil_vif.rvalid !== expected_r.valid)
        `uvm_error("SCOREBOARD_AXI", $sformatf(
            "Response validity at cycle %0d: BVALID %b/%b, RVALID %b/%b", cycle,
            axil_vif.bvalid, expected_b.valid, axil_vif.rvalid, expected_r.valid))
      if (axil_vif.awready !== (!have_aw && !expected_b.valid) ||
          axil_vif.wready !== (!have_w && !expected_b.valid) ||
          axil_vif.arready !== (!have_ar && !expected_r.valid))
        `uvm_error("SCOREBOARD_AXI", $sformatf("Request readiness inconsistent with outstanding state at cycle %0d", cycle))

      if (expected_b.valid && axil_vif.bvalid) begin
        expected_code = b_response.result == RP_OK ? 2'b00 : 2'b10;
        if (axil_vif.bresp !== expected_code)
          `uvm_error("SCOREBOARD_AXI", $sformatf("BRESP %b/%b at cycle %0d", axil_vif.bresp, expected_code, cycle))
        response_check(expected_b, b_response, axil_vif.bresp[1], '0, axil_vif.bready);
        if (b_contest && axil_vif.bresp === expected_code)
          $display("RP_COV axi_grant write");
        b_contest = 0;
        if (axil_vif.bready) begin
          expected_b.valid = 0;
          axil_count++;
        end
      end
      if (expected_r.valid && axil_vif.rvalid) begin
        expected_code = r_response.result == RP_OK ? 2'b00 : 2'b10;
        if (axil_vif.rresp !== expected_code)
          `uvm_error("SCOREBOARD_AXI", $sformatf("RRESP %b/%b at cycle %0d", axil_vif.rresp, expected_code, cycle))
        response_check(expected_r, r_response, axil_vif.rresp[1], axil_vif.rdata, axil_vif.rready);
        if (r_contest && axil_vif.rresp === expected_code && axil_vif.rdata === r_response.data)
          $display("RP_COV axi_grant read");
        r_contest = 0;
        if (axil_vif.rready) begin
          expected_r.valid = 0;
          axil_count++;
        end
      end
    endfunction

    local function rp_reg_request sample_axil(output bit contested);
      rp_reg_request request = '0;
      bit write_ready;
      observe_axil_responses();
      write_ready = have_aw && have_w;
      contested = write_ready && have_ar;
      if (write_ready && (!have_ar || !favor_read)) begin
        request = pending_write;
        request.valid = 1;
        request.write = 1;
        have_aw = 0;
        have_w = 0;
        favor_read = 1;
      end else if (have_ar) begin
        request = pending_read;
        request.valid = 1;
        have_ar = 0;
        favor_read = 0;
      end

      if (axil_vif.awvalid && axil_vif.awready) begin
        pending_write.addr = axil_vif.awaddr;
        have_aw = 1;
      end
      if (axil_vif.wvalid && axil_vif.wready) begin
        pending_write.data = axil_vif.wdata;
        pending_write.strb = axil_vif.wstrb;
        have_w = 1;
      end
      if (axil_vif.arvalid && axil_vif.arready) begin
        pending_read.addr = axil_vif.araddr;
        have_ar = 1;
      end
      return request;
    endfunction

    local function void reset_cycle();
      rp_spi_item interrupted;
      bit inflight_bus, inflight_spi;
      if (!in_reset) begin
        inflight_bus = bus_pending();
        inflight_spi = model.active_frame != null;
        if (count_reset)
          $display("RP_COV reset %s", inflight_bus ?
              (inflight_spi ? "spi_bus" : "bus") : (inflight_spi ? "spi" : "idle"));
        interrupted = model.reset(cycle);
        if (interrupted != null)
          expected_wire.push_back(interrupted);
      end else if ((use_axil ? axil_vif.irq : apb_vif.irq) !== 1'b0)
        `uvm_error("SCOREBOARD_IRQ", "IRQ did not clear during reset")

      if (use_axil &&
          {axil_vif.bvalid, axil_vif.rvalid, axil_vif.awready, axil_vif.wready, axil_vif.arready}
          !== 5'b0)
        `uvm_error("SCOREBOARD_AXI", "AXI handshake outputs active during reset")
      expected_b = '0;
      expected_r = '0;
      pending_write = '0;
      pending_read = '0;
      have_aw = 0;
      have_w = 0;
      have_ar = 0;
      favor_read = 0;
      b_contest = 0;
      r_contest = 0;
      apb_setup = 0;
      in_reset = 1;
      count_reset = 1;
    endfunction

    task run_phase(uvm_phase phase);
      forever begin
        rp_reg_request request;
        rp_reg_effects effects;
        rp_reg_response response;
        rp_spi_item started, retired;
        bit contested;
        if (use_axil)
          @(posedge axil_vif.clk);
        else
          @(posedge apb_vif.clk);
        cycle++;
        if (!(use_axil ? axil_vif.rst_n : apb_vif.rst_n)) begin
          reset_cycle();
          continue;
        end
        in_reset = 0;
        if ((use_axil ? axil_vif.irq : apb_vif.irq) !== model.irq())
          `uvm_error("SCOREBOARD_IRQ", $sformatf(
              "IRQ mismatch at cycle %0d with pending=%02h enable=%02h", cycle, model.pending, model.enable))

        if (use_axil)
          request = sample_axil(contested);
        else begin
          request = '0;
          request.valid = apb_vif.sel && apb_vif.enable;
          request.write = apb_vif.write;
          request.addr = apb_vif.addr;
          request.data = apb_vif.wdata;
          request.strb = request.write ? apb_vif.strb : 4'b0;
          apb_setup = apb_vif.sel && !apb_vif.enable;
          if (apb_vif.ready !== 1'b1)
            `uvm_error("SCOREBOARD_APB", $sformatf("PREADY low at cycle %0d", cycle))
          if (!request.valid && apb_vif.error !== 1'b0)
            `uvm_error("SCOREBOARD_APB", $sformatf("PSLVERR outside access at cycle %0d", cycle))
        end

        effects = model.step(request, cycle, started, retired);
        cover_effects(effects);
        if (started != null)
          spi_plan.write(started);
        if (retired != null) begin
          expected_wire.push_back(retired);
          if (retired.outcome == RP_SPI_ABORT)
            spi_abort.write(retired);
        end

        if (request.valid) begin
          response = fault_response(request, effects.response);
          if (use_axil) begin
            if (request.write) begin
              expected_b = request;
              b_response = response;
              b_contest = contested;
            end else begin
              expected_r = request;
              r_response = response;
              r_contest = contested;
            end
          end else begin
            response_check(request, response, apb_vif.error, apb_vif.rdata, apb_vif.ready);
            if (apb_vif.ready)
              apb_count++;
          end
        end
      end
    endtask

    function void check_phase(uvm_phase phase);
      super.check_phase(phase);
      if (bus_pending())
        `uvm_error("SCOREBOARD_PENDING", "Test ended with outstanding bus activity")
      if (model.active_frame != null || expected_wire.size() != 0)
        `uvm_error("SCOREBOARD_PENDING", "Test ended with a missing SPI result")
      if (model.slave_responses.size() != 0)
        `uvm_error("SCOREBOARD_PENDING", "Test ended with unused staged slave data")
      if (inject_mismatch && !injected)
        `uvm_error("SCOREBOARD_INJECT", "No successful read reached the mismatch injection")
    endfunction
  endclass
endpackage
