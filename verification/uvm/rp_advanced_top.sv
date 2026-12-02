module rp_advanced_top;
  timeunit 1ns;
  timeprecision 1ps;
  import uvm_pkg::*;
  import rp_scenarios_pkg::*;

  localparam int FIFO_DEPTH = 3;
  logic clk = 0;
  logic apb_sclk, apb_mosi, axil_sclk, axil_mosi;
  logic [3:0] apb_cs_n, axil_cs_n;
  bit use_axi;
  bit inject_miso, fault_active, fault_finished;
  bit completed;
  logic dut_miso;
  string bus_name = "apb";

  rp_control_if control (clk);
  rp_apb_if apb (clk, control.rst_n);
  rp_axil_if axil (clk, control.rst_n);
  rp_spi_if spi (clk, control.rst_n);

  assign control.spi_cs_n = use_axi ? axil_cs_n : apb_cs_n;
  assign control.spi_sclk = use_axi ? axil_sclk : apb_sclk;
  assign spi.cs_n = {12'hfff, control.spi_cs_n};
  assign spi.sclk = control.spi_sclk;
  assign spi.mosi = use_axi ? axil_mosi : apb_mosi;
  // Test-only stimulus path. Invert the slave's first frame and pass
  // subsequent frames through so that recovery is exercised in the same run.
  assign dut_miso = spi.miso ^ (inject_miso && !fault_finished && control.spi_cs_n != '1);

  regipulse_apb #(.FIFO_DEPTH(FIFO_DEPTH)) apb_dut (
    .clk_i(clk), .rst_ni(control.rst_n), .psel_i(apb.sel), .penable_i(apb.enable),
    .pwrite_i(apb.write), .paddr_i(apb.addr), .pwdata_i(apb.wdata), .pstrb_i(apb.strb),
    .prdata_o(apb.rdata), .pready_o(apb.ready), .pslverr_o(apb.error), .irq_o(apb.irq),
    .sclk_o(apb_sclk), .mosi_o(apb_mosi), .cs_no(apb_cs_n), .miso_i(dut_miso)
  );

  regipulse_axil #(.FIFO_DEPTH(FIFO_DEPTH)) axil_dut (
    .clk_i(clk), .rst_ni(control.rst_n),
    .awvalid_i(axil.awvalid), .awready_o(axil.awready), .awaddr_i(axil.awaddr), .awprot_i(axil.awprot),
    .wvalid_i(axil.wvalid), .wready_o(axil.wready), .wdata_i(axil.wdata), .wstrb_i(axil.wstrb),
    .bvalid_o(axil.bvalid), .bready_i(axil.bready), .bresp_o(axil.bresp),
    .arvalid_i(axil.arvalid), .arready_o(axil.arready), .araddr_i(axil.araddr), .arprot_i(axil.arprot),
    .rvalid_o(axil.rvalid), .rready_i(axil.rready), .rdata_o(axil.rdata), .rresp_o(axil.rresp),
    .irq_o(axil.irq), .sclk_o(axil_sclk), .mosi_o(axil_mosi), .cs_no(axil_cs_n), .miso_i(dut_miso)
  );

  always #5ns clk = ~clk;
  initial begin
    repeat (3) @(negedge clk);
    #1ps;
    control.rst_n = 1;
  end

  always @(negedge clk) begin
    if (inject_miso && !fault_finished) begin
      if (!fault_active && control.spi_cs_n != '1) begin
        fault_active = 1;
        $display("RP_INJECT MISO_FIRST_FRAME");
      end
      if (fault_active && control.spi_cs_n == '1) begin
        fault_finished = 1;
        $display("RP_RECOVERY MISO_NORMAL");
      end
    end
  end

  initial begin
    uvm_report_server server;
    rp_advanced_test test;
    int errors, fatals, bus_count, spi_count;
    void'($value$plusargs("RP_BUS=%s", bus_name));
    if (!(bus_name inside {"apb", "axil"}))
      $fatal(1, "RP_BUS must select apb or axil");
    use_axi = bus_name == "axil";
    inject_miso = $test$plusargs("RP_FORCE_MISO");
    uvm_config_db#(virtual rp_control_if)::set(null, "uvm_test_top*", "control", control);
    uvm_config_db#(virtual rp_apb_if)::set(null, "uvm_test_top*", "apb_vif", apb);
    uvm_config_db#(virtual rp_axil_if)::set(null, "uvm_test_top*", "axil_vif", axil);
    uvm_config_db#(virtual rp_spi_if)::set(null, "uvm_test_top*", "spi_vif", spi);
    uvm_root::get().set_finish_on_completion(0);
    run_test("rp_advanced_test");

    if (!$cast(test, uvm_root::get().get_child("uvm_test_top")) || test == null) begin
      $fatal(1, "Advanced UVM test did not run");
    end else begin
      server = uvm_report_server::get_server();
      errors = server.get_severity_count(UVM_ERROR);
      fatals = server.get_severity_count(UVM_FATAL);
      bus_count = use_axi ? test.env.scoreboard.axil_count : test.env.scoreboard.apb_count;
      spi_count = test.env.scoreboard.spi_count;
      $display("RP_RESULT %s %0d %0d %0d %0d %0d", bus_name, test.env.seed, errors, fatals,
               bus_count, spi_count);
      completed = errors == 0 && fatals == 0 && bus_count != 0 && spi_count != 0;
      if (!completed) $fatal(1, "Advanced RegiPulse verification failed");
      $finish;
    end
  end

  final begin
    if (!completed) $fatal(1, "Advanced verification stopped before successful completion");
  end

  initial begin
    #100ms;
    $fatal(1, "Advanced RegiPulse verification hit the simulation watchdog");
  end
endmodule
