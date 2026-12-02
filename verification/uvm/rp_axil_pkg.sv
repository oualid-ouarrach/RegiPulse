`include "uvm_macros.svh"

package rp_axil_pkg;
  timeunit 1ns;
  timeprecision 1ps;
  import uvm_pkg::*;

  class rp_axil_item extends uvm_sequence_item;
    `uvm_object_utils(rp_axil_item)

    rand bit          write;
    rand logic [11:0] addr;
    rand logic [31:0] data;
    rand logic [3:0]  strb;
    rand logic [2:0]  prot;
    rand bit          parallel_read;
    rand logic [11:0] read_addr;
    rand logic [2:0]  read_prot;
    rand int unsigned aw_delay, w_delay, ar_delay, b_delay, r_delay;
    longint unsigned  drive_cycle;

    logic [31:0] read_data;
    logic [1:0]  read_response, write_response;
    bit          reset_interrupted;

    constraint protocol_delays {
      aw_delay inside {[0:7]};
      w_delay inside {[0:7]};
      ar_delay inside {[0:7]};
      b_delay inside {[0:7]};
      r_delay inside {[0:7]};
      if (!write) parallel_read == 0;
    }

    function new(string name = "rp_axil_item");
      super.new(name);
    endfunction
  endclass

  class rp_axil_observation extends uvm_sequence_item;
    `uvm_object_utils(rp_axil_observation)

    bit write;
    logic [11:0] addr;
    logic [2:0] prot;
    logic [31:0] data;
    logic [3:0] strb;
    logic [1:0] response;
    longint unsigned aw_cycle, w_cycle, ar_cycle, response_cycle;

    function new(string name = "rp_axil_observation");
      super.new(name);
    endfunction
  endclass

  class rp_axil_config extends uvm_object;
    `uvm_object_utils(rp_axil_config)

    virtual rp_axil_if vif;
    uvm_active_passive_enum is_active = UVM_ACTIVE;
    int unsigned timeout_cycles = 256;
    bit check_drained_at_end = 1;

    function new(string name = "rp_axil_config");
      super.new(name);
    endfunction
  endclass

  class rp_axil_sequencer extends uvm_sequencer #(rp_axil_item);
    `uvm_component_utils(rp_axil_sequencer)

    function new(string name, uvm_component parent);
      super.new(name, parent);
    endfunction
  endclass

  class rp_axil_random_sequence extends uvm_sequence #(rp_axil_item);
    `uvm_object_utils(rp_axil_random_sequence)

    int unsigned count = 16;

    function new(string name = "rp_axil_random_sequence");
      super.new(name);
    endfunction

    task body();
      repeat (count) begin
        rp_axil_item item = rp_axil_item::type_id::create("item");
        start_item(item);
        if (item.randomize() != 1)
          `uvm_fatal("AXIL_RANDOM", "AXI4-Lite item randomization failed")
        finish_item(item);
      end
    endtask
  endclass

  class rp_axil_driver extends uvm_driver #(rp_axil_item);
    `uvm_component_utils(rp_axil_driver)

    rp_axil_config cfg;
    virtual rp_axil_if vif;

    function new(string name, uvm_component parent);
      super.new(name, parent);
    endfunction

    function void build_phase(uvm_phase phase);
      super.build_phase(phase);
      if (!uvm_config_db#(rp_axil_config)::get(this, "", "cfg", cfg))
        `uvm_fatal("AXIL_CFG", "AXI4-Lite driver requires a configuration")
      vif = cfg.vif;
    endfunction

    function void release_channels();
      vif.awvalid = 0;
      vif.wvalid = 0;
      vif.bready = 0;
      vif.arvalid = 0;
      vif.rready = 0;
    endfunction

    task drive(rp_axil_item item);
      bit aw_done = !item.write;
      bit w_done = !item.write;
      bit b_done = !item.write;
      bit ar_done = item.write && !item.parallel_read;
      bit r_done = ar_done;
      int unsigned b_remaining = item.b_delay;
      int unsigned r_remaining = item.r_delay;

      item.read_data = '0;
      item.read_response = '0;
      item.write_response = '0;
      item.reset_interrupted = 0;

      @(negedge vif.clk);
      while (!vif.rst_n)
        @(negedge vif.clk);
      while (vif.rst_n && item.drive_cycle > vif.cycle + 1)
        @(negedge vif.clk);
      if (vif.rst_n && item.drive_cycle != 0 && item.drive_cycle < vif.cycle + 1) begin
        `uvm_error("AXIL_SCHEDULE", $sformatf("Missed requested drive cycle %0d at cycle %0d",
                   item.drive_cycle, vif.cycle + 1))
        return;
      end

      vif.awaddr = item.addr;
      vif.awprot = item.prot;
      vif.wdata = item.data;
      vif.wstrb = item.strb;
      vif.araddr = item.write ? item.read_addr : item.addr;
      vif.arprot = item.write ? item.read_prot : item.prot;

      // Each request channel retries until its own handshake. Read and write
      // response readiness proceed independently from the request channels.
      for (int unsigned age = 0; !(b_done && r_done); age++) begin
        if (!vif.rst_n) begin
          item.reset_interrupted = 1;
          break;
        end
        if (age >= cfg.timeout_cycles) begin
          `uvm_error("AXIL_TIMEOUT", $sformatf("No AXI4-Lite completion at 0x%03h", item.addr))
          break;
        end

        vif.awvalid = !aw_done && age >= item.aw_delay;
        vif.wvalid = !w_done && age >= item.w_delay;
        vif.arvalid = !ar_done && age >= item.ar_delay;
        vif.bready = !b_done && b_remaining == 0;
        vif.rready = !r_done && r_remaining == 0;

        @(posedge vif.clk);
        if (!vif.rst_n) begin
          item.reset_interrupted = 1;
          @(negedge vif.clk);
          break;
        end

        aw_done |= vif.awvalid && vif.awready;
        w_done |= vif.wvalid && vif.wready;
        ar_done |= vif.arvalid && vif.arready;
        if (!b_done && vif.bvalid) begin
          if (vif.bready) begin
            b_done = 1;
            item.write_response = vif.bresp;
          end else
            b_remaining--;
        end
        if (!r_done && vif.rvalid) begin
          if (vif.rready) begin
            r_done = 1;
            item.read_response = vif.rresp;
            item.read_data = vif.rdata;
          end else
            r_remaining--;
        end
        @(negedge vif.clk);
      end
      release_channels();
    endtask

    task run_phase(uvm_phase phase);
      rp_axil_item item;
      release_channels();
      vif.awaddr = '0;
      vif.awprot = '0;
      vif.wdata = '0;
      vif.wstrb = '0;
      vif.araddr = '0;
      vif.arprot = '0;
      forever begin
        seq_item_port.get_next_item(item);
        drive(item);
        seq_item_port.item_done();
      end
    endtask
  endclass

  class rp_axil_monitor extends uvm_monitor;
    `uvm_component_utils(rp_axil_monitor)

    typedef struct packed {
      logic [11:0] addr;
      logic [2:0] prot;
      longint unsigned cycle;
    } address_sample;

    typedef struct packed {
      logic [31:0] data;
      logic [3:0] strb;
      longint unsigned cycle;
    } data_sample;

    rp_axil_config cfg;
    virtual rp_axil_if vif;
    uvm_analysis_port #(rp_axil_observation) observed;
    address_sample accepted_aw[$], accepted_ar[$];
    data_sample accepted_w[$];
    bit aw_stalled, w_stalled, b_stalled, ar_stalled, r_stalled;
    logic [14:0] aw_payload, ar_payload;
    logic [35:0] w_payload;
    logic [1:0] b_payload;
    logic [33:0] r_payload;
    bit [3:0] pressure_seen;
    int unsigned writes_completed, reads_completed;

    function new(string name, uvm_component parent);
      super.new(name, parent);
      observed = new("observed", this);
    endfunction

    function void build_phase(uvm_phase phase);
      super.build_phase(phase);
      if (!uvm_config_db#(rp_axil_config)::get(this, "", "cfg", cfg))
        `uvm_fatal("AXIL_CFG", "AXI4-Lite monitor requires a configuration")
      vif = cfg.vif;
    endfunction

    function void reset_tracking();
      if (accepted_aw.size() != 0 && accepted_w.size() == 0)
        $display("RP_COV reset axi_aw");
      if (accepted_w.size() != 0 && accepted_aw.size() == 0)
        $display("RP_COV reset axi_w");
      if (accepted_ar.size() != 0)
        $display("RP_COV reset axi_ar");
      if (b_stalled)
        $display("RP_COV reset axi_b");
      if (r_stalled)
        $display("RP_COV reset axi_r");
      accepted_aw.delete();
      accepted_w.delete();
      accepted_ar.delete();
      aw_stalled = 0;
      w_stalled = 0;
      b_stalled = 0;
      ar_stalled = 0;
      r_stalled = 0;
    endfunction

    function void check_stability();
      if (aw_stalled && (vif.awvalid !== 1'b1 || {vif.awaddr, vif.awprot} !== aw_payload))
        `uvm_error("AXIL_PROTOCOL", "AWVALID or AW payload changed under backpressure")
      if (w_stalled && (vif.wvalid !== 1'b1 || {vif.wdata, vif.wstrb} !== w_payload))
        `uvm_error("AXIL_PROTOCOL", "WVALID or W payload changed under backpressure")
      if (b_stalled && (vif.bvalid !== 1'b1 || vif.bresp !== b_payload))
        `uvm_error("AXIL_PROTOCOL", "BVALID or BRESP changed under backpressure")
      if (ar_stalled && (vif.arvalid !== 1'b1 || {vif.araddr, vif.arprot} !== ar_payload))
        `uvm_error("AXIL_PROTOCOL", "ARVALID or AR payload changed under backpressure")
      if (r_stalled && (vif.rvalid !== 1'b1 || {vif.rdata, vif.rresp} !== r_payload))
        `uvm_error("AXIL_PROTOCOL", "RVALID or R payload changed under backpressure")
    endfunction

    function void capture_responses(longint unsigned edge_cycle);
      rp_axil_observation item;
      address_sample address;
      data_sample payload;

      // Requests from this edge are queued after response validation. A slave
      // can only answer a request whose required channels have been accepted.
      if (vif.bvalid && !b_stalled) begin
        if (vif.bresp === 2'b01 || $isunknown(vif.bresp))
          `uvm_error("AXIL_PROTOCOL", "AXI4-Lite slave drove an invalid write response")
        if (accepted_aw.size() == 0 || accepted_w.size() == 0) begin
          `uvm_error("AXIL_PROTOCOL", "BVALID has no accepted AW and W pair")
        end else begin
          address = accepted_aw.pop_front();
          payload = accepted_w.pop_front();
          item = rp_axil_observation::type_id::create("write_observed");
          item.write = 1;
          item.addr = address.addr;
          item.prot = address.prot;
          item.data = payload.data;
          item.strb = payload.strb;
          item.response = vif.bresp;
          item.aw_cycle = address.cycle;
          item.w_cycle = payload.cycle;
          item.response_cycle = edge_cycle;
          observed.write(item);
          if (address.cycle < payload.cycle)
            $display("RP_COV axi_order aw_first");
          else if (address.cycle > payload.cycle)
            $display("RP_COV axi_order w_first");
          else
            $display("RP_COV axi_order same");
        end
      end

      if (vif.rvalid && !r_stalled) begin
        if (vif.rresp === 2'b01 || $isunknown(vif.rresp))
          `uvm_error("AXIL_PROTOCOL", "AXI4-Lite slave drove an invalid read response")
        if (accepted_ar.size() == 0) begin
          `uvm_error("AXIL_PROTOCOL", "RVALID has no accepted AR")
        end else begin
          address = accepted_ar.pop_front();
          item = rp_axil_observation::type_id::create("read_observed");
          item.write = 0;
          item.addr = address.addr;
          item.prot = address.prot;
          item.data = vif.rdata;
          item.strb = 0;
          item.response = vif.rresp;
          item.ar_cycle = address.cycle;
          item.response_cycle = edge_cycle;
          observed.write(item);
        end
      end

      if (vif.bvalid && vif.bready) writes_completed++;
      if (vif.rvalid && vif.rready) reads_completed++;
    endfunction

    function void track_channels(longint unsigned edge_cycle);
      address_sample address;
      data_sample payload;
      bit [1:0] pressure;

      if (vif.awvalid && vif.awready) begin
        address = '{vif.awaddr, vif.awprot, edge_cycle};
        accepted_aw.push_back(address);
      end
      if (vif.wvalid && vif.wready) begin
        payload = '{vif.wdata, vif.wstrb, edge_cycle};
        accepted_w.push_back(payload);
      end
      if (vif.arvalid && vif.arready) begin
        address = '{vif.araddr, vif.arprot, edge_cycle};
        accepted_ar.push_back(address);
      end

      aw_stalled = vif.awvalid && !vif.awready;
      w_stalled = vif.wvalid && !vif.wready;
      b_stalled = vif.bvalid && !vif.bready;
      ar_stalled = vif.arvalid && !vif.arready;
      r_stalled = vif.rvalid && !vif.rready;
      aw_payload = {vif.awaddr, vif.awprot};
      w_payload = {vif.wdata, vif.wstrb};
      b_payload = vif.bresp;
      ar_payload = {vif.araddr, vif.arprot};
      r_payload = {vif.rdata, vif.rresp};

      pressure = {r_stalled, b_stalled};
      if ((vif.bvalid || vif.rvalid) && !pressure_seen[pressure]) begin
        pressure_seen[pressure] = 1;
        case (pressure)
          2'b00: $display("RP_COV axi_pressure none");
          2'b01: $display("RP_COV axi_pressure b_only");
          2'b10: $display("RP_COV axi_pressure r_only");
          2'b11: $display("RP_COV axi_pressure both");
        endcase
      end
    endfunction

    task run_phase(uvm_phase phase);
      longint unsigned edge_cycle;
      forever begin
        @(posedge vif.clk);
        if (!vif.rst_n) begin
          reset_tracking();
        end else begin
          edge_cycle = vif.cycle + 1;
          check_stability();
          capture_responses(edge_cycle);
          track_channels(edge_cycle);
        end
      end
    endtask

    function void check_phase(uvm_phase phase);
      super.check_phase(phase);
      if (cfg.check_drained_at_end &&
          (accepted_aw.size() != 0 || accepted_w.size() != 0 || accepted_ar.size() != 0 ||
           aw_stalled || w_stalled || ar_stalled || b_stalled || r_stalled))
        `uvm_error("AXIL_PENDING", "AXI4-Lite simulation ended with unfinished transactions")
    endfunction
  endclass

  class rp_axil_agent extends uvm_agent;
    `uvm_component_utils(rp_axil_agent)

    rp_axil_config cfg;
    rp_axil_sequencer sequencer;
    rp_axil_driver driver;
    rp_axil_monitor monitor;

    function new(string name, uvm_component parent);
      super.new(name, parent);
    endfunction

    function void build_phase(uvm_phase phase);
      super.build_phase(phase);
      if (!uvm_config_db#(rp_axil_config)::get(this, "", "cfg", cfg)) begin
        cfg = rp_axil_config::type_id::create("cfg");
        cfg.is_active = get_is_active();
        if (!uvm_config_db#(virtual rp_axil_if)::get(this, "", "vif", cfg.vif))
          `uvm_fatal("AXIL_CFG", "AXI4-Lite agent requires a virtual interface")
      end
      if (cfg.vif == null || cfg.timeout_cycles == 0)
        `uvm_fatal("AXIL_CFG", "AXI4-Lite agent requires an interface and a nonzero timeout")
      is_active = cfg.is_active;
      uvm_config_db#(rp_axil_config)::set(this, "monitor", "cfg", cfg);
      monitor = rp_axil_monitor::type_id::create("monitor", this);
      if (is_active == UVM_ACTIVE) begin
        uvm_config_db#(rp_axil_config)::set(this, "driver", "cfg", cfg);
        sequencer = rp_axil_sequencer::type_id::create("sequencer", this);
        driver = rp_axil_driver::type_id::create("driver", this);
      end
    endfunction

    function void connect_phase(uvm_phase phase);
      super.connect_phase(phase);
      if (is_active == UVM_ACTIVE)
        driver.seq_item_port.connect(sequencer.seq_item_export);
    endfunction
  endclass
endpackage
