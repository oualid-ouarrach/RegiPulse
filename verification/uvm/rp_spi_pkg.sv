`include "uvm_macros.svh"

package rp_spi_pkg;
  timeunit 1ns;
  timeprecision 1ps;
  import uvm_pkg::*;

  typedef enum {RP_SPI_COMPLETE, RP_SPI_ABORT, RP_SPI_RESET} rp_spi_outcome;

  class rp_spi_item extends uvm_sequence_item;
    `uvm_object_utils(rp_spi_item)

    bit cpol;
    bit cpha;
    bit lsb_first;
    int unsigned frame_bits = 8;
    int unsigned divider = 1;
    int unsigned cs = 0;
    logic [31:0] mosi = '0;
    logic [31:0] miso = '0;
    longint unsigned start_cycle = 0;
    longint unsigned end_cycle = 0;
    int unsigned edges = 0;
    int unsigned samples = 0;
    rp_spi_outcome outcome = RP_SPI_COMPLETE;

    function new(string name = "rp_spi_item");
      super.new(name);
    endfunction

    function int unsigned bit_position(int unsigned serial_position);
      return lsb_first ? serial_position : frame_bits - 1 - serial_position;
    endfunction
  endclass

  localparam logic [15:0] RP_SPI_NO_SELECT = 16'hffff;

  // A slave reacts to the wire clock and chip select. Plans specify the
  // slave's data and the negotiated format without giving it the edge schedule.
  class rp_spi_slave extends uvm_component;
    `uvm_component_utils(rp_spi_slave)

    virtual rp_spi_if vif;
    rp_spi_item plans[$];

    function new(string name, uvm_component parent);
      super.new(name, parent);
    endfunction

    task run_phase(uvm_phase phase);
      rp_spi_item reply;
      logic previous_sclk;
      bit selected;
      int unsigned samples;

      vif.miso = 1'b0;
      forever begin
        @(posedge vif.clk);
        #1ps;  // Respond to pin changes after the master updates its outputs.
        if (!vif.rst_n || vif.cs_n === RP_SPI_NO_SELECT) begin
          reply = null;
          selected = 0;
          vif.miso = 1'b0;
          if (!vif.rst_n)
            plans.delete();
        end else if (!selected) begin
          selected = 1;
          previous_sclk = vif.sclk;
          samples = 0;
          if (plans.size() != 0) begin
            reply = plans.pop_front();
            if (!reply.cpha && reply.frame_bits inside {[1:32]})
              vif.miso = reply.miso[reply.bit_position(0)];
          end
        end else if (reply != null && vif.sclk !== previous_sclk) begin
          if ((vif.sclk != reply.cpol) != reply.cpha)
            samples++;
          else if (samples < reply.frame_bits && reply.frame_bits <= 32)
            vif.miso = reply.miso[reply.bit_position(samples)];
          previous_sclk = vif.sclk;
        end
      end
    endtask
  endclass

  class rp_spi_monitor extends uvm_monitor;
    `uvm_component_utils(rp_spi_monitor)

    virtual rp_spi_if vif;
    uvm_analysis_port #(rp_spi_item) observed;
    rp_spi_item plans[$];
    longint unsigned abort_cycle = 0;
    local rp_spi_item frame;
    local logic [15:0] selected_lanes;
    local logic previous_sclk;
    local longint unsigned cycle = 0;
    local bit configured;

    function new(string name, uvm_component parent);
      super.new(name, parent);
      observed = new("observed", this);
    endfunction

    local function void begin_frame();
      rp_spi_item plan;

      frame = rp_spi_item::type_id::create("observed_frame");
      frame.start_cycle = cycle;
      frame.cpol = vif.sclk;
      frame.cs = 16;
      selected_lanes = vif.cs_n;
      previous_sclk = vif.sclk;
      for (int unsigned lane = 0; lane < 16; lane++) begin
        if (vif.cs_n[lane] === 1'b0) begin
          frame.cs = lane;
          break;
        end
      end
      if (!$onehot(~selected_lanes) || $isunknown({selected_lanes, vif.sclk}))
        `uvm_error("SPI_CS", $sformatf("Invalid chip select or clock at cycle %0d: CS=%h SCLK=%b",
                                     cycle, selected_lanes, vif.sclk))
      configured = plans.size() != 0;
      if (!configured) begin
        `uvm_error("SPI_UNEXPECTED", $sformatf("Unplanned chip select at cycle %0d", cycle))
        return;
      end

      plan = plans.pop_front();
      frame.cpha = plan.cpha;
      frame.lsb_first = plan.lsb_first;
      frame.frame_bits = plan.frame_bits;
      frame.divider = plan.divider;
      configured = plan.frame_bits inside {[1:32]} && plan.divider <= 65535;
      if (!configured)
        `uvm_error("SPI_CFG", "Frame plan width or divider is invalid")
      if (plan.start_cycle != 0 && plan.start_cycle != cycle)
        `uvm_error("SPI_START", $sformatf("CS asserted at cycle %0d, expected %0d",
                                        cycle, plan.start_cycle))
      if (frame.cs != plan.cs || vif.sclk !== plan.cpol)
        `uvm_error("SPI_SELECT", $sformatf("Observed CS%0d and idle SCLK=%b, expected CS%0d and CPOL=%b",
                                         frame.cs, vif.sclk, plan.cs, plan.cpol))
    endfunction

    local function longint unsigned next_transition_cycle();
      return frame.start_cycle + (longint'(frame.edges) + 1) * (longint'(frame.divider) + 1);
    endfunction

    local function void observe_edge();
      int unsigned position;
      bit leading;

      previous_sclk = vif.sclk;
      if (!configured) begin
        frame.edges++;
        return;
      end
      if (frame.edges >= 2 * frame.frame_bits)
        `uvm_error("SPI_EDGE_COUNT", $sformatf("Extra SCLK edge at cycle %0d", cycle))
      if (cycle != next_transition_cycle())
        `uvm_error("SPI_CLOCK", $sformatf("SCLK edge at cycle %0d, expected %0d",
                                        cycle, next_transition_cycle()))
      leading = vif.sclk != frame.cpol;
      if ($isunknown(vif.sclk) || leading != (frame.edges % 2 == 0))
        `uvm_error("SPI_CLOCK", $sformatf("Wrong SCLK phase at cycle %0d", cycle))
      frame.edges++;
      if (leading != frame.cpha && frame.samples < frame.frame_bits) begin
        position = frame.bit_position(frame.samples);
        frame.mosi[position] = vif.sampled_mosi;
        frame.miso[position] = vif.sampled_miso;
        frame.samples++;
        if (vif.sampled_mosi !== vif.mosi)
          `uvm_error("SPI_MOSI", $sformatf("MOSI changed on sample edge at cycle %0d", cycle))
      end
    endfunction

    local function void end_frame(rp_spi_outcome outcome);
      string stage;

      frame.end_cycle = cycle;
      frame.outcome = outcome;
      if (configured) begin
        if (frame.edges == 0)
          stage = "setup";
        else if (frame.edges == 2 * frame.frame_bits)
          stage = "hold";
        else
          stage = "shifting";
        case (outcome)
          RP_SPI_COMPLETE:
            $display("RP_COV spi %0d %0d %0d %0d %0d", {frame.cpol, frame.cpha},
                     frame.lsb_first, frame.frame_bits, frame.divider, frame.cs);
          RP_SPI_ABORT: $display("RP_COV abort %s", stage);
          RP_SPI_RESET: $display("RP_COV reset spi_%s", stage);
        endcase
      end
      observed.write(frame);
      frame = null;
      abort_cycle = 0;
    endfunction

    task run_phase(uvm_phase phase);
      longint unsigned expected_end;

      forever begin
        @(posedge vif.clk);
        cycle++;
        #1ps;  // Observe stable CS and SCLK following the peripheral edge.
        if (!vif.rst_n) begin
          if ({vif.cs_n, vif.sclk, vif.mosi} !== {RP_SPI_NO_SELECT, 2'b00})
            `uvm_error("SPI_RESET", "Reset did not restore inactive CS, low SCLK and low MOSI")
          if (frame != null)
            end_frame(RP_SPI_RESET);
          plans.delete();
          abort_cycle = 0;
        end else if (frame == null) begin
          if (vif.cs_n !== RP_SPI_NO_SELECT)
            begin_frame();
          else if (plans.size() != 0 && plans[0].start_cycle == cycle)
            `uvm_error("SPI_START", $sformatf("Missing CS assertion at cycle %0d", cycle))
        end else if (vif.cs_n === RP_SPI_NO_SELECT) begin
          if (vif.sclk !== frame.cpol)
            `uvm_error("SPI_RELEASE", $sformatf("SCLK not idle at CS release cycle %0d", cycle))
          expected_end = frame.start_cycle +
                         (2 * longint'(frame.frame_bits) + 1) *
                         (longint'(frame.divider) + 1);
          // A command at the normal release cycle may leave an identical
          // pin waveform. The scoreboard also checks the RX/IRQ effects.
          if (abort_cycle == cycle ||
              (configured && (cycle < expected_end || frame.edges < 2 * frame.frame_bits))) begin
            end_frame(RP_SPI_ABORT);
          end else begin
            if (configured && (cycle != expected_end || frame.edges != 2 * frame.frame_bits ||
                               frame.samples != frame.frame_bits))
              `uvm_error("SPI_RELEASE",
                         $sformatf("CS released at cycle %0d (expected %0d), edges=%0d samples=%0d",
                                   cycle, expected_end, frame.edges, frame.samples))
            end_frame(RP_SPI_COMPLETE);
          end
        end else begin
          if (vif.cs_n !== selected_lanes)
            `uvm_error("SPI_CS", $sformatf("Chip select changed mid-frame at cycle %0d", cycle))
          if (abort_cycle == cycle)
            `uvm_error("SPI_ABORT", $sformatf("Abort did not release CS at cycle %0d", cycle))
          if (vif.sclk !== previous_sclk)
            observe_edge();
          else if (configured) begin
            if (cycle == next_transition_cycle())
              `uvm_error("SPI_CLOCK", $sformatf("Missing %s at cycle %0d",
                          frame.edges >= 2 * frame.frame_bits ? "CS release" : "SCLK edge", cycle))
            if (vif.sampled_mosi !== vif.mosi)
              `uvm_error("SPI_MOSI", $sformatf("MOSI changed without an SCLK edge at cycle %0d", cycle))
          end
        end
      end
    endtask

    function void check_phase(uvm_phase phase);
      super.check_phase(phase);
      if (frame != null || plans.size() != 0)
        `uvm_error("SPI_PENDING", "Test ended with an active or missing SPI frame")
    endfunction
  endclass

  `uvm_analysis_imp_decl(_rp_spi_abort)

  class rp_spi_agent extends uvm_agent;
    `uvm_component_utils(rp_spi_agent)

    uvm_analysis_imp #(rp_spi_item, rp_spi_agent) plan;
    uvm_analysis_imp_rp_spi_abort #(rp_spi_item, rp_spi_agent) abort_notice;
    uvm_analysis_port #(rp_spi_item) observed;
    rp_spi_monitor monitor;
    rp_spi_slave slave;

    function new(string name, uvm_component parent);
      super.new(name, parent);
      plan = new("plan", this);
      abort_notice = new("abort_notice", this);
      observed = new("observed", this);
    endfunction

    function void build_phase(uvm_phase phase);
      virtual rp_spi_if vif;

      super.build_phase(phase);
      if (!uvm_config_db#(virtual rp_spi_if)::get(this, "", "spi_vif", vif))
        `uvm_fatal("SPI_CFG", "SPI agent requires a virtual interface named spi_vif")
      monitor = rp_spi_monitor::type_id::create("monitor", this);
      monitor.vif = vif;
      if (get_is_active() == UVM_ACTIVE) begin
        slave = rp_spi_slave::type_id::create("slave", this);
        slave.vif = vif;
      end
    endfunction

    function void connect_phase(uvm_phase phase);
      super.connect_phase(phase);
      monitor.observed.connect(observed);
    endfunction

    function void write(rp_spi_item item);
      monitor.plans.push_back(item);
      if (slave != null)
        slave.plans.push_back(item);
    endfunction

    function void write_rp_spi_abort(rp_spi_item item);
      monitor.abort_cycle = item.end_cycle;
    endfunction
  endclass
endpackage
