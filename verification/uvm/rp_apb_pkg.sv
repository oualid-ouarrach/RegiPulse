`include "uvm_macros.svh"

package rp_apb_pkg;
  timeunit 1ns;
  timeprecision 1ps;
  import uvm_pkg::*;

  class rp_apb_item extends uvm_sequence_item;
    `uvm_object_utils(rp_apb_item)

    rand bit write;
    rand bit [11:0] addr;
    rand bit [31:0] data;
    rand bit [3:0] strb;
    longint unsigned drive_cycle;
    longint unsigned commit_cycle;
    logic [31:0] read_data;
    logic error;
    bit reset_interrupted;

    constraint read_strobes { if (!write) strb == 0; }

    function new(string name = "rp_apb_item");
      super.new(name);
    endfunction
  endclass

  class rp_apb_config extends uvm_object;
    `uvm_object_utils(rp_apb_config)
    virtual rp_apb_if vif;
    uvm_active_passive_enum is_active = UVM_ACTIVE;
    int unsigned timeout_cycles = 256;

    function new(string name = "rp_apb_config");
      super.new(name);
    endfunction
  endclass

  class rp_apb_sequencer extends uvm_sequencer #(rp_apb_item);
    `uvm_component_utils(rp_apb_sequencer)
    function new(string name, uvm_component parent);
      super.new(name, parent);
    endfunction
  endclass

  class rp_apb_random_sequence extends uvm_sequence #(rp_apb_item);
    `uvm_object_utils(rp_apb_random_sequence)
    int unsigned count = 16;

    function new(string name = "rp_apb_random_sequence");
      super.new(name);
    endfunction

    task body();
      repeat (count) begin
        rp_apb_item item = rp_apb_item::type_id::create("access");
        start_item(item);
        if (item.randomize() with { addr dist { [0:39] := 8, [40:4095] := 1 }; } == 0)
          `uvm_fatal("APB_RANDOM", "Could not randomize an APB4 access")
        finish_item(item);
      end
    endtask
  endclass

  class rp_apb_driver extends uvm_driver #(rp_apb_item);
    `uvm_component_utils(rp_apb_driver)
    rp_apb_config cfg;
    virtual rp_apb_if vif;
    time last_finish;
    bit has_finished;

    function new(string name, uvm_component parent);
      super.new(name, parent);
    endfunction

    function void build_phase(uvm_phase phase);
      super.build_phase(phase);
      if (!uvm_config_db#(rp_apb_config)::get(this, "", "cfg", cfg))
        `uvm_fatal("APB_CFG", "APB driver requires a configuration")
      vif = cfg.vif;
    endfunction

    task idle();
      vif.sel = 0;
      vif.enable = 0;
      vif.write = 0;
      vif.addr = 0;
      vif.wdata = 0;
      vif.strb = 0;
    endtask

    // Requests are driven on falling edges. A queued next transfer can
    // replace the just-completed access with a setup on the same edge.
    task drive(rp_apb_item item);
      if (!vif.rst_n) wait (vif.rst_n);
      if (!has_finished || $time != last_finish || vif.clk)
        @(negedge vif.clk);
      while (item.drive_cycle != 0 && vif.cycle + 1 < item.drive_cycle && vif.rst_n)
        @(negedge vif.clk);
      if (!vif.rst_n) begin
        item.reset_interrupted = 1;
        return;
      end
      if (item.drive_cycle != 0 && vif.cycle + 1 != item.drive_cycle)
        `uvm_fatal("APB_SCHEDULE", "Requested setup cycle has already passed")

      vif.sel = 1;
      vif.enable = 0;
      vif.write = item.write;
      vif.addr = item.addr;
      vif.wdata = item.data;
      vif.strb = item.write ? item.strb : 4'b0;
      @(posedge vif.clk);
      item.reset_interrupted = !vif.rst_n;
      @(negedge vif.clk);
      if (item.reset_interrupted) return;
      vif.enable = 1;
      for (int unsigned elapsed = 0; elapsed < cfg.timeout_cycles; elapsed++) begin
        @(posedge vif.clk);
        if (!vif.rst_n) item.reset_interrupted = 1;
        if (vif.rst_n && vif.ready) begin
          item.commit_cycle = vif.cycle + 1;
          item.read_data = vif.rdata;
          item.error = vif.error;
        end
        if (item.reset_interrupted || item.commit_cycle != 0) begin
          @(negedge vif.clk);
          return;
        end
      end
      `uvm_fatal("APB_TIMEOUT", $sformatf("No response at address %03h", item.addr))
    endtask

    task run_phase(uvm_phase phase);
      rp_apb_item item;
      idle();
      forever begin
        seq_item_port.get_next_item(item);
        item.reset_interrupted = 0;
        item.commit_cycle = 0;
        item.read_data = 0;
        item.error = 0;
        drive(item);
        idle();
        last_finish = $time;
        has_finished = 1;
        seq_item_port.item_done();
      end
    endtask
  endclass

  class rp_apb_monitor extends uvm_monitor;
    `uvm_component_utils(rp_apb_monitor)
    virtual rp_apb_if vif;
    uvm_analysis_port #(rp_apb_item) observed;
    bit awaiting_access;
    bit consecutive;
    longint unsigned last_commit;
    logic [48:0] setup_payload;

    function new(string name, uvm_component parent);
      super.new(name, parent);
      observed = new("observed", this);
    endfunction

    function void build_phase(uvm_phase phase);
      rp_apb_config cfg;
      super.build_phase(phase);
      if (!uvm_config_db#(rp_apb_config)::get(this, "", "cfg", cfg))
        `uvm_fatal("APB_CFG", "APB monitor requires a configuration")
      vif = cfg.vif;
    endfunction

    task run_phase(uvm_phase phase);
      forever begin
        rp_apb_item item;
        @(posedge vif.clk);
        if (!vif.rst_n) begin
          awaiting_access = 0;
          last_commit = 0;
          continue;
        end
        if (awaiting_access && !(vif.sel && vif.enable))
          `uvm_error("APB_PROTOCOL", "A setup or stalled access did not advance to access")
        if (vif.sel && !vif.enable) begin
          awaiting_access = 1;
          setup_payload = {vif.write, vif.addr, vif.wdata, vif.strb};
          consecutive = last_commit != 0 && last_commit == vif.cycle;
          if (!vif.write && vif.strb != 0)
            `uvm_error("APB_PROTOCOL", "Read setup has nonzero PSTRB")
        end
        if (vif.sel && vif.enable) begin
          if (!awaiting_access || setup_payload !== {vif.write, vif.addr, vif.wdata, vif.strb})
            `uvm_error("APB_PROTOCOL", "Access has no matching stable setup")
          if (vif.ready) begin
            item = rp_apb_item::type_id::create("observed_item");
            item.write = vif.write;
            item.addr = vif.addr;
            item.data = vif.write ? vif.wdata : vif.rdata;
            item.read_data = vif.rdata;
            item.strb = vif.strb;
            item.error = vif.error;
            item.commit_cycle = vif.cycle + 1;
            last_commit = item.commit_cycle;
            if ($test$plusargs("RP_BUS"))
              $display("RP_COV apb_access %s", consecutive ? "consecutive" : "separated");
            observed.write(item);
            awaiting_access = 0;
          end
        end
      end
    endtask
  endclass

  class rp_apb_agent extends uvm_agent;
    `uvm_component_utils(rp_apb_agent)
    rp_apb_sequencer sequencer;
    rp_apb_driver driver;
    rp_apb_monitor monitor;
    rp_apb_config cfg;

    function new(string name, uvm_component parent);
      super.new(name, parent);
    endfunction

    function void build_phase(uvm_phase phase);
      super.build_phase(phase);
      if (!uvm_config_db#(rp_apb_config)::get(this, "", "cfg", cfg)) begin
        cfg = rp_apb_config::type_id::create("cfg");
        cfg.is_active = get_is_active();
        if (!uvm_config_db#(virtual rp_apb_if)::get(this, "", "vif", cfg.vif))
          `uvm_fatal("APB_CFG", "APB agent requires a virtual interface")
      end
      if (cfg.vif == null || cfg.timeout_cycles == 0)
        `uvm_fatal("APB_CFG", "APB requires an interface and a positive timeout")
      uvm_config_db#(rp_apb_config)::set(this, "*", "cfg", cfg);
      monitor = rp_apb_monitor::type_id::create("monitor", this);
      if (cfg.is_active == UVM_ACTIVE) begin
        sequencer = rp_apb_sequencer::type_id::create("sequencer", this);
        driver = rp_apb_driver::type_id::create("driver", this);
      end
    endfunction

    function void connect_phase(uvm_phase phase);
      super.connect_phase(phase);
      if (driver != null)
        driver.seq_item_port.connect(sequencer.seq_item_export);
    endfunction
  endclass
endpackage
