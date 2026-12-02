`include "uvm_macros.svh"

package rp_scenarios_pkg;
  timeunit 1ns;
  timeprecision 1ps;
  import uvm_pkg::*;
  import rp_apb_pkg::*;
  import rp_axil_pkg::*;
  import rp_env_pkg::*;

  class rp_apb_transfer extends uvm_sequence #(rp_apb_item);
    rp_apb_item request;

    function new(string name = "rp_apb_transfer");
      super.new(name);
    endfunction

    task body();
      start_item(request);
      finish_item(request);
    endtask
  endclass

  class rp_axil_transfer extends uvm_sequence #(rp_axil_item);
    rp_axil_item request;

    function new(string name = "rp_axil_transfer");
      super.new(name);
    endfunction

    task body();
      start_item(request);
      finish_item(request);
    endtask
  endclass

  class rp_frame_stimulus;
    rand int unsigned mode, width, divider, chip;
    rand bit lsb_first;
    rand logic [31:0] tx_data, rx_data;
    rand logic [3:0] tx_strobe;
    int unsigned min_width = 1, max_width = 32, min_divider = 0;

    constraint supported {
      mode inside {[0:3]};
      width inside {[min_width:max_width]};
      divider inside {[min_divider:31]};
      chip inside {[0:3]};
      tx_strobe != 0;
    }
  endclass

  class rp_register_stimulus;
    rand bit write;
    rand bit parallel_read;
    rand logic [11:0] addr;
    rand logic [11:0] read_addr;
    rand logic [31:0] data;
    rand logic [3:0] strobe;
    rand logic [2:0] prot, read_prot;
    rand int unsigned aw_delay, w_delay, ar_delay, b_delay, r_delay;

    constraint addresses_and_delays {
      addr inside {12'h000, 12'h004, 12'h008, 12'h00c, 12'h010, 12'h014,
                   12'h018, 12'h01c, 12'h020, 12'h024, 12'h028, 12'h025, 12'h124};
      read_addr inside {12'h000, 12'h004, 12'h00c, 12'h014, 12'h018, 12'h01c,
                        12'h020, 12'h024, 12'h025, 12'h124};
      aw_delay inside {[0:5]};
      w_delay inside {[0:5]};
      ar_delay inside {[0:5]};
      b_delay inside {[0:12]};
      r_delay inside {[0:12]};
    }
  endclass

  class rp_milestone_sequence extends uvm_sequence #(uvm_sequence_item);
    rp_environment env;

    localparam logic [11:0] CTRL = 12'h000, DIV = 12'h004, CMD = 12'h008,
      STATUS = 12'h00c, TXDATA = 12'h010, RXDATA = 12'h014, LEVEL = 12'h018,
      IRQ_STATUS = 12'h01c, IRQ_ENABLE = 12'h020, ID = 12'h024;
    localparam logic [31:0] START = 1, FLUSH_TX = 2, FLUSH_RX = 4, ABORT = 8;
    localparam logic [31:0] DONE = 'h01, TX_OVERFLOW = 'h02, TX_UNDERFLOW = 'h04,
      RX_OVERFLOW = 'h08, RX_UNDERFLOW = 'h10, ACCESS = 'h20, CMD_ERROR = 'h40,
      ABORTED = 'h80;

    function new(string name = "rp_milestone_sequence");
      super.new(name);
    endfunction

    task access_reg(bit write, logic [11:0] addr, logic [31:0] data,
                    logic [3:0] strobe, output logic [31:0] result,
                    output bit error, output bit interrupted,
                    input longint unsigned drive_cycle = 0,
                    input rp_register_stimulus bus_timing = null);
      rp_apb_transfer apb_access;
      rp_axil_transfer axi_access;
      if (env.use_axi) begin
        axi_access = new();
        axi_access.request = rp_axil_item::type_id::create("axi_request");
        axi_access.request.write = write;
        axi_access.request.addr = addr;
        axi_access.request.data = data;
        axi_access.request.strb = strobe;
        axi_access.request.drive_cycle = drive_cycle;
        if (bus_timing != null) begin
          axi_access.request.aw_delay = bus_timing.aw_delay;
          axi_access.request.w_delay = bus_timing.w_delay;
          axi_access.request.ar_delay = bus_timing.ar_delay;
          axi_access.request.b_delay = bus_timing.b_delay;
          axi_access.request.r_delay = bus_timing.r_delay;
          axi_access.request.prot = bus_timing.prot;
          axi_access.request.parallel_read = write && bus_timing.parallel_read;
          axi_access.request.read_addr = bus_timing.read_addr;
          axi_access.request.read_prot = bus_timing.read_prot;
        end
        axi_access.start(env.axil.sequencer);
        result = axi_access.request.read_data;
        error = (write ? axi_access.request.write_response : axi_access.request.read_response) != 0;
        interrupted = axi_access.request.reset_interrupted;
      end else begin
        apb_access = new();
        apb_access.request = rp_apb_item::type_id::create("apb_request");
        apb_access.request.write = write;
        apb_access.request.addr = addr;
        apb_access.request.data = data;
        apb_access.request.strb = strobe;
        apb_access.request.drive_cycle = drive_cycle;
        apb_access.start(env.apb.sequencer);
        result = apb_access.request.read_data;
        error = apb_access.request.error;
        interrupted = apb_access.request.reset_interrupted;
      end
    endtask

    task wr(logic [11:0] addr, logic [31:0] data, logic [3:0] strobe = '1,
            bit expected_error = 0, longint unsigned drive_cycle = 0,
            rp_register_stimulus bus_timing = null);
      logic [31:0] result;
      bit error, interrupted;
      access_reg(1, addr, data, strobe, result, error, interrupted, drive_cycle, bus_timing);
      if (interrupted || error != expected_error)
        `uvm_error("DIRECTED_WRITE",
                   $sformatf("addr=%03h data=%08h strobe=%h expected_error=%b observed_error=%b reset=%b",
                             addr, data, strobe, expected_error, error, interrupted))
    endtask

    task rd(logic [11:0] addr, logic [31:0] expected, bit expected_error = 0,
            longint unsigned drive_cycle = 0, rp_register_stimulus bus_timing = null);
      logic [31:0] result;
      bit error, interrupted;
      access_reg(0, addr, '0, '0, result, error, interrupted, drive_cycle, bus_timing);
      if (interrupted || error != expected_error || result !== expected)
        `uvm_error("DIRECTED_READ",
                   $sformatf("addr=%03h expected=%08h/%b received=%08h/%b reset=%b",
                             addr, expected, expected_error, result, error, interrupted))
    endtask

    task expect_irq(bit expected);
      logic irq;
      irq = env.use_axi ? env.axil.monitor.vif.irq : env.apb.monitor.vif.irq;
      if (irq !== expected)
        `uvm_error("DIRECTED_IRQ", $sformatf("expected IRQ=%b observed=%b", expected, irq))
    endtask

    task reset_dut();
      @(negedge env.control.clk);
      #1ps;
      env.control.rst_n = 0;
      repeat (3) @(negedge env.control.clk);
      #1ps;
      env.control.rst_n = 1;
    endtask

    task reset_registers();
      rd(CTRL, 'h38);
      rd(DIV, 'h01);
      rd(STATUS, 'h0a);
      rd(LEVEL, 'h00);
      rd(IRQ_STATUS, 'h00);
      rd(IRQ_ENABLE, 'h00);
      rd(ID, 'h5250_4701);
      expect_irq(0);
    endtask

    task register_boundaries();
      logic [11:0] writable[] = '{CTRL, DIV, CMD, TXDATA, IRQ_STATUS, IRQ_ENABLE};
      foreach (writable[index]) begin
        wr(writable[index], '0);
        wr(writable[index], '0, 4'h5);
        wr(writable[index], '1, 4'h0);
      end
      wr(CMD, FLUSH_TX);
      wr(CMD, FLUSH_RX);
      wr(CTRL, 'hffff_013a, 4'h3);
      rd(CTRL, 'h13a);
      wr(DIV, 'h0000_12a5);
      wr(DIV, 'hdead_0006, 4'h1);
      wr(DIV, '1, 4'h0);
      rd(DIV, 'h1206);
      wr(CMD, 'h0000_0100, 4'h1);
      for (int strobe = 0; strobe < 16; strobe++)
        wr(IRQ_ENABLE, '0, 4'(strobe));
      wr(IRQ_ENABLE, 'hff, 4'h2);
      rd(IRQ_ENABLE, '0);
      wr(IRQ_ENABLE, 'hff, 4'h1);
      rd(IRQ_ENABLE, 'hff);
      wr(IRQ_ENABLE, '0);

      rd(12'h025, '0, 1);
      wr(12'h025, '0, '1, 1);
      rd(12'h124, '0, 1);
      wr(12'h028, '0, '1, 1);
      // Each upper address bit must inhibit aliases of valid offsets.
      for (int index = 6; index < 12; index++) begin
        rd(ID | (12'h001 << index), '0, 1);
        wr(IRQ_ENABLE | (12'h001 << index), '1, '1, 1);
      end
      rd(IRQ_ENABLE, '0);
      rd(TXDATA, '0, 1);
      rd(CMD, '0, 1);
      wr(ID, '0, '1, 1);
      wr(STATUS, '0, '1, 1);
      wr(RXDATA, '0, '1, 1);
      wr(LEVEL, '0, '1, 1);
      wr(CTRL, 'h438, '1, 1);
      wr(CTRL, 'h1038, '1, 1);
      wr(DIV, 'h0001_0001, '1, 1);
      wr(CMD, START | FLUSH_TX, '1, 1);
      wr(CMD, 'h100, '1, 1);
      wr(CMD, ABORT, '1, 1);
      rd(CTRL, 'h13a);
      rd(DIV, 'h1206);
      rd(ID, 'h5250_4701);
      rd(IRQ_STATUS, ACCESS | CMD_ERROR);
      wr(IRQ_STATUS, '0);
      wr(IRQ_STATUS, ACCESS | CMD_ERROR, 4'h2);
      rd(IRQ_STATUS, ACCESS | CMD_ERROR);
      wr(IRQ_STATUS, ACCESS, 4'h1);
      rd(IRQ_STATUS, CMD_ERROR);
      wr(IRQ_STATUS, CMD_ERROR, 4'h1);
      rd(IRQ_STATUS, '0);
    endtask

    task configure_spi(int unsigned mode, bit lsb, int unsigned width,
                       int unsigned divider, int unsigned chip);
      wr(CTRL, (chip << 8) | ((width - 1) << 3) | (32'(lsb) << 2) |
                  ((mode & 1) << 1) | (mode >> 1));
      wr(DIV, 32'(divider));
    endtask

    task start_frame(logic [31:0] rx_word);
      env.scoreboard.stage_spi_response(rx_word);
      wr(CMD, START);
    endtask

    task wait_for_frame();
      wait (env.control.spi_cs_n == '1);
      // RX and DONE commit on the rising edge after chip-select release.
      repeat (2) @(posedge env.control.clk);
    endtask

    task exercise_frame(int unsigned mode, bit lsb, int unsigned width,
                        int unsigned divider, int unsigned chip, logic [31:0] tx,
                        logic [31:0] rx, logic [3:0] strobe = '1);
      configure_spi(mode, lsb, width, divider, chip);
      wr(IRQ_STATUS, DONE);
      wr(TXDATA, tx, strobe);
      start_frame(rx);
      wait_for_frame();
      rd(IRQ_STATUS, DONE);
      rd(RXDATA, rx & (32'hffff_ffff >> (32 - width)));
    endtask

    task random_frames();
      rp_frame_stimulus frame = new();
      int unsigned widths[] = '{1, 4, 8, 19, 32};
      wr(IRQ_STATUS, '1);
      frame.srandom(env.seed);
      for (int unsigned width = 1; width <= 32; width++) begin
        frame.min_width = width;
        frame.max_width = width;
        if (frame.randomize() == 0) `uvm_fatal("RANDOMIZE", "SPI frame constraints could not be solved")
        exercise_frame(frame.mode, frame.lsb_first, frame.width, frame.divider,
                       frame.chip, frame.tx_data, frame.rx_data, frame.tx_strobe);
      end
      // Deterministic cross of each mode/order pair with each width class.
      for (int mode = 0; mode < 4; mode++) begin
        for (int order = 0; order < 2; order++) begin
          foreach (widths[index])
            exercise_frame(mode, 1'(order), widths[index], index % 2 == 0 ? 0 : 2,
                           (mode + order + index) % 4, $urandom(), $urandom());
        end
      end
      // Each of the first four regression seeds covers one maximum-divider mode.
      if (env.seed inside {[101:104]})
        exercise_frame(env.seed % 4, 1'(env.seed), 1, 32'hffff, env.seed % 4,
                       $urandom(), $urandom());
    endtask

    task fifo_irq_pass(bit enabled);
      logic [31:0] data;
      wr(IRQ_STATUS, '1);
      wr(IRQ_ENABLE, enabled ? 32'hff : 32'h0);
      wr(CMD, FLUSH_TX);
      wr(CMD, FLUSH_RX);
      wr(CMD, START, '1, 1);
      rd(RXDATA, '0, 1);
      rd(12'h028, '0, 1);
      wr(CMD, START | FLUSH_TX, '1, 1);
      rd(IRQ_STATUS, TX_UNDERFLOW | RX_UNDERFLOW | ACCESS | CMD_ERROR);
      expect_irq(enabled);
      if (!enabled) begin
        wr(IRQ_ENABLE, RX_UNDERFLOW);
        expect_irq(1);
        wr(IRQ_ENABLE, '0);
        expect_irq(0);
      end
      wr(IRQ_STATUS, '1);
      configure_spi(0, 0, 8, 2, 0);
      for (int index = 0; index < 3; index++)
        wr(TXDATA, 'h11 + 32'(index));
      rd(LEVEL, 3);
      wr(TXDATA, 'h44, '1, 1);
      rd(IRQ_STATUS, TX_OVERFLOW);
      for (int index = 0; index < 4; index++) begin
        data = 'h21 + 32'(index);
        start_frame(data);
        if (index == 0) wr(TXDATA, 'h14); // Reuse the first physical TX slot.
        wait_for_frame();
      end
      rd(LEVEL, 'h300);
      rd(IRQ_STATUS, TX_OVERFLOW | DONE | RX_OVERFLOW);
      expect_irq(enabled);
      for (int index = 0; index < 3; index++)
        rd(RXDATA, 'h21 + 32'(index));
      rd(LEVEL, '0);
      wr(IRQ_STATUS, '1);
      expect_irq(0);

      configure_spi(0, 0, 8, 15, 0);
      wr(TXDATA, 'h51);
      wr(TXDATA, 'h52);
      start_frame('h61);
      rd(STATUS, 'h09);
      wr(CMD, START, '1, 1);
      wr(CMD, FLUSH_TX, '1, 1);
      wr(CMD, FLUSH_RX, '1, 1);
      wr(CTRL, '0, '1, 1);
      wr(DIV, '0, '1, 1);
      wr(CMD, ABORT);
      rd(IRQ_STATUS, ABORTED | CMD_ERROR);
      expect_irq(enabled);
      rd(LEVEL, 1);
      wr(CMD, FLUSH_TX);
      wr(IRQ_STATUS, '1);
      configure_spi(0, 0, 8, 0, 0);
      wr(TXDATA, 'h15);
      start_frame('h25);
      wait_for_frame();
      wr(CMD, FLUSH_RX);
      for (int index = 0; index < 3; index++)
        wr(TXDATA, 'h31 + 32'(index));
      wr(CMD, FLUSH_TX);
      for (int index = 0; index < 3; index++) begin
        wr(TXDATA, 'h41 + 32'(index));
        start_frame('h51 + 32'(index));
        wait_for_frame();
      end
      wr(CMD, FLUSH_RX);
      rd(LEVEL, '0);
      wr(IRQ_STATUS, '1);
    endtask

    task start_for_coincidence(logic [31:0] rx, output longint unsigned drive_cycle);
      longint unsigned start_cycle;
      // Eight cycles per half-period. Bus requests launched at CS release
      // commit on the next edge, when the register bank accepts the RX word.
      configure_spi(0, 0, 1, 7, 0);
      wr(TXDATA, 1);
      fork
        begin
          @(negedge env.control.spi_cs_n[0]);
          #1ps;
          start_cycle = env.control.cycle;
        end
        start_frame(rx);
      join
      drive_cycle = start_cycle + 24;
    endtask

    task concurrent_completion();
      longint unsigned drive_cycle;
      wr(IRQ_ENABLE, DONE | RX_OVERFLOW);
      wr(IRQ_STATUS, '1);
      start_for_coincidence(1, drive_cycle);
      rd(RXDATA, '0, 1, drive_cycle);
      rd(IRQ_STATUS, DONE | RX_UNDERFLOW);
      rd(LEVEL, 'h100);
      wr(IRQ_STATUS, '1);
      start_for_coincidence(0, drive_cycle);
      rd(RXDATA, 1, 0, drive_cycle);
      rd(LEVEL, 'h100);
      rd(RXDATA, '0);

      configure_spi(0, 0, 8, 1, 0);
      for (int index = 0; index < 3; index++) begin
        wr(TXDATA, 'h71 + 32'(index));
        start_frame('h81 + 32'(index));
        wait_for_frame();
      end
      wr(IRQ_STATUS, '1);
      start_for_coincidence(1, drive_cycle);
      rd(RXDATA, 'h81, 0, drive_cycle);
      rd(LEVEL, 'h300);
      rd(IRQ_STATUS, DONE);

      wr(IRQ_STATUS, '1);
      start_for_coincidence(0, drive_cycle);
      wr(IRQ_STATUS, DONE | RX_OVERFLOW, '1, 0, drive_cycle);
      rd(IRQ_STATUS, DONE | RX_OVERFLOW);
      expect_irq(1);
      wr(IRQ_STATUS, DONE | RX_OVERFLOW);
      expect_irq(0);
      rd(RXDATA, 'h82);
      rd(RXDATA, 'h83);
      rd(RXDATA, 'h01);
    endtask

    task wait_spi_phase(int stage);
      if (stage >= 1) @(posedge env.control.spi_sclk);
      if (stage >= 2) @(negedge env.control.spi_sclk);
    endtask

    task spi_recovery();
      for (int stage = 0; stage < 3; stage++) begin
        configure_spi(0, 0, 1, 23, 0);
        wr(TXDATA, 1);
        wr(IRQ_STATUS, '1);
        start_frame(1);
        wait_spi_phase(stage);
        wr(CMD, ABORT);
        rd(IRQ_STATUS, ABORTED);
        rd(LEVEL, 0);
        wr(IRQ_STATUS, '1);
        exercise_frame(3, 1, 8, 1, 2, 'ha6, 'hb7);

        configure_spi(0, 0, 1, 23, 0);
        wr(TXDATA, 1);
        wr(TXDATA, 0);
        wr(IRQ_ENABLE, '1);
        start_frame(1);
        wait_spi_phase(stage);
        reset_dut();
        reset_registers();
        exercise_frame(2, 0, 8, 1, 1, 'h97, 'h25);
      end
    endtask

    task axil_pair(logic [31:0] data, logic [31:0] expected_read,
                   bit reset_while_stalled = 0);
      rp_axil_transfer pair_access = new();
      pair_access.request = rp_axil_item::type_id::create("overlapping_request");
      pair_access.request.write = 1;
      pair_access.request.addr = DIV;
      pair_access.request.data = data;
      pair_access.request.strb = 4'hf;
      pair_access.request.parallel_read = 1;
      pair_access.request.read_addr = DIV;
      pair_access.request.b_delay = 8;
      pair_access.request.r_delay = 10;
      if (reset_while_stalled) begin
        fork
          pair_access.start(env.axil.sequencer);
          begin
            wait (env.axil.monitor.vif.bvalid && env.axil.monitor.vif.rvalid);
            @(posedge env.control.clk);
            #1ps;
            reset_dut();
          end
        join
        if (!pair_access.request.reset_interrupted)
          `uvm_error("AXI_RESET", "Reset did not interrupt the stalled B and R responses")
      end else begin
        pair_access.start(env.axil.sequencer);
        if (pair_access.request.reset_interrupted || pair_access.request.write_response != 0 ||
            pair_access.request.read_response != 0 || pair_access.request.read_data !== expected_read)
          `uvm_error("AXI_ARBITRATION", $sformatf("expected DIV read %h, observed %h",
                                              expected_read, pair_access.request.read_data))
      end
    endtask

    task axil_fragment_reset(int channel);
      rp_axil_transfer pending_access = new();
      pending_access.request = rp_axil_item::type_id::create("pending_request");
      pending_access.request.write = channel != 2;
      pending_access.request.addr = TXDATA;
      pending_access.request.data = 'hcafe_beef;
      pending_access.request.strb = 4'hf;
      pending_access.request.aw_delay = channel == 1 ? 16 : 0;
      pending_access.request.w_delay = channel == 0 ? 16 : 0;
      fork
        pending_access.start(env.axil.sequencer);
        begin
          case (channel)
            0: wait (env.axil.monitor.vif.awvalid && env.axil.monitor.vif.awready);
            1: wait (env.axil.monitor.vif.wvalid && env.axil.monitor.vif.wready);
            2: wait (env.axil.monitor.vif.arvalid && env.axil.monitor.vif.arready);
          endcase
          @(posedge env.control.clk);
          #1ps;
          reset_dut();
        end
      join
      if (!pending_access.request.reset_interrupted)
        `uvm_error("AXI_RESET", $sformatf("Reset did not interrupt address/data fragment %0d", channel))
      reset_registers();
    endtask

    task apb_overlap_reset();
      logic [31:0] data;
      bit error, interrupted;
      fork
        access_reg(1, TXDATA, 'hdead_beef, '1, data, error, interrupted);
        begin
          wait (env.apb.monitor.vif.sel && !env.apb.monitor.vif.enable);
          reset_dut();
        end
      join
      if (!interrupted) `uvm_error("APB_RESET", "Reset did not interrupt the APB setup/access pair")
      reset_registers();
    endtask

    task bus_recovery();
      rp_register_stimulus timing = new();
      if (env.use_axi) begin
        timing.w_delay = 4;
        timing.b_delay = 5;
        wr(DIV, 'h04, '1, 0, 0, timing);
        timing.w_delay = 0;
        timing.aw_delay = 4;
        wr(DIV, 'h05, '1, 0, 0, timing);
        timing.r_delay = 7;
        rd(DIV, 'h05, 0, 0, timing);
        axil_pair('h06, 'h06); // Last grant was a read, so the write wins.
        wr(DIV, 'h07);
        axil_pair('h08, 'h07); // Last grant was a write, so the read wins.
        rd(DIV, 'h08);
        axil_pair('h09, '0, 1);
        reset_registers();
        for (int channel = 0; channel < 3; channel++)
          axil_fragment_reset(channel);
      end else begin
        apb_overlap_reset();
      end
      configure_spi(0, 0, 32, 23, 0);
      wr(TXDATA, 'h81a2);
      start_frame('ha17c);
      if (env.use_axi) axil_pair('h08, '0, 1);
      else apb_overlap_reset();
      reset_registers();
      exercise_frame(1, 1, 7, 0, 3, 'h5d, 'h22);
    endtask

    task random_register_traffic();
      rp_register_stimulus request = new();
      logic [31:0] data;
      bit error, interrupted;
      request.srandom(env.seed ^ 32'h47a9_53c1);
      repeat (160) begin
        if (request.randomize() == 0) `uvm_fatal("RANDOMIZE", "Bus request constraints could not be solved")
        // In this phase command writes exercise rejection or a strobed no-op.
        // Accepted START is exercised by the SPI sequences with an armed slave.
        if (request.write && request.addr == CMD) request.data[7] = 1;
        access_reg(request.write, request.addr, request.data, request.write ? request.strobe : '0,
                   data, error, interrupted, 0, request);
        if (interrupted) `uvm_error("RANDOM_BUS", "Unexpected reset during randomized register traffic")
      end
      wr(CMD, FLUSH_TX);
      wr(CMD, FLUSH_RX);
      wr(IRQ_STATUS, '1);
      rd(LEVEL, 0);
    endtask

    task random_active_spi();
      rp_frame_stimulus frame = new();
      logic [31:0] queued_rx;
      bit drained_rx;
      frame.srandom(env.seed ^ 32'h91cf_7ab3);
      frame.min_width = 4;
      frame.min_divider = 15;
      repeat (8) begin
        wr(IRQ_STATUS, '1);
        configure_spi(0, 0, 8, 1, 0);
        wr(TXDATA, $urandom());
        queued_rx = 32'(8'($urandom()));
        start_frame(queued_rx);
        wait_for_frame();
        wr(IRQ_STATUS, DONE);

        if (frame.randomize() == 0) `uvm_fatal("RANDOMIZE", "Active SPI frame constraints could not be solved")
        configure_spi(frame.mode, frame.lsb_first, frame.width, frame.divider, frame.chip);
        wr(TXDATA, frame.tx_data, frame.tx_strobe);
        start_frame(frame.rx_data);
        wr(TXDATA, $urandom(), frame.tx_strobe);
        drained_rx = 1'($urandom());
        if (drained_rx) rd(RXDATA, queued_rx);
        rd(LEVEL, drained_rx ? 32'h001 : 32'h101);
        case ($urandom_range(2))
          0: begin
            wait_for_frame();
            rd(IRQ_STATUS, DONE);
            if (!drained_rx) rd(RXDATA, queued_rx);
            rd(RXDATA, frame.rx_data & (32'hffff_ffff >> (32 - frame.width)));
            wr(CMD, FLUSH_TX);
          end
          1: begin
            wr(CMD, ABORT);
            rd(IRQ_STATUS, ABORTED);
            if (!drained_rx) rd(RXDATA, queued_rx);
            rd(LEVEL, 1);
            wr(CMD, FLUSH_TX);
          end
          2: begin
            reset_dut();
            reset_registers();
          end
        endcase
      end
    endtask

    task body();
      wait (env.control.rst_n);
      `uvm_info("SCENARIO", "Checking register permissions, strobes and reset values", UVM_LOW)
      reset_registers();
      register_boundaries();
      reset_dut();
      reset_registers();
      `uvm_info("SCENARIO", "Checking FIFO boundaries, interrupts and concurrent completion", UVM_LOW)
      fifo_irq_pass(0);
      fifo_irq_pass(1);
      concurrent_completion();
      `uvm_info("SCENARIO", "Checking SPI cancellation and bus reset recovery", UVM_LOW)
      spi_recovery();
      bus_recovery();
      `uvm_info("SCENARIO", "Running seeded SPI and register sequences", UVM_LOW)
      random_frames();
      random_active_spi();
      random_register_traffic();
    endtask
  endclass

  class rp_advanced_test extends uvm_test;
    `uvm_component_utils(rp_advanced_test)
    rp_environment env;

    function new(string name, uvm_component parent);
      super.new(name, parent);
    endfunction

    function void build_phase(uvm_phase phase);
      super.build_phase(phase);
      env = rp_environment::type_id::create("env", this);
    endfunction

    task run_phase(uvm_phase phase);
      rp_milestone_sequence sequence_to_run = new();
      phase.raise_objection(this);
      sequence_to_run.env = env;
      sequence_to_run.start(null);
      phase.drop_objection(this);
    endtask
  endclass
endpackage
