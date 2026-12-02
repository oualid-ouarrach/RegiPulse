`include "uvm_macros.svh"

package rp_env_pkg;
  timeunit 1ns;
  timeprecision 1ps;
  import uvm_pkg::*;
  import rp_apb_pkg::*;
  import rp_axil_pkg::*;
  import rp_spi_pkg::*;
  import rp_model_pkg::*;

  class rp_environment extends uvm_env;
    `uvm_component_utils(rp_environment)
    bit use_axi;
    int unsigned seed = 101;
    virtual rp_control_if control;
    rp_apb_agent apb;
    rp_axil_agent axil;
    rp_spi_agent spi;
    rp_scoreboard scoreboard;

    function new(string name, uvm_component parent);
      super.new(name, parent);
    endfunction

    function void build_phase(uvm_phase phase);
      string bus_name = "apb";
      super.build_phase(phase);
      void'($value$plusargs("RP_BUS=%s", bus_name));
      void'($value$plusargs("RP_SEED=%d", seed));
      use_axi = bus_name == "axil";
      if (!uvm_config_db#(virtual rp_control_if)::get(this, "", "control", control))
        `uvm_fatal("RP_CFG", "Reset and clock control interface is missing")
      scoreboard = rp_scoreboard::type_id::create("scoreboard", this);
      spi = rp_spi_agent::type_id::create("spi", this);
      if (use_axi) begin
        rp_axil_config cfg = rp_axil_config::type_id::create("cfg");
        if (!uvm_config_db#(virtual rp_axil_if)::get(this, "", "axil_vif", cfg.vif))
          `uvm_fatal("RP_CFG", "AXI4-Lite interface is missing")
        scoreboard.axil_vif = cfg.vif;
        uvm_config_db#(rp_axil_config)::set(this, "axil", "cfg", cfg);
        axil = rp_axil_agent::type_id::create("axil", this);
      end else begin
        rp_apb_config cfg = rp_apb_config::type_id::create("cfg");
        if (!uvm_config_db#(virtual rp_apb_if)::get(this, "", "apb_vif", cfg.vif))
          `uvm_fatal("RP_CFG", "APB4 interface is missing")
        scoreboard.apb_vif = cfg.vif;
        uvm_config_db#(rp_apb_config)::set(this, "apb", "cfg", cfg);
        apb = rp_apb_agent::type_id::create("apb", this);
      end
    endfunction

    function void connect_phase(uvm_phase phase);
      super.connect_phase(phase);
      scoreboard.spi_plan.connect(spi.plan);
      scoreboard.spi_abort.connect(spi.abort_notice);
      spi.observed.connect(scoreboard.spi_observed);
    endfunction
  endclass
endpackage
