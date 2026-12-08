`timescale 1ns/1ps
module tb_fw_ahb_init;
    string vcd_file;
    initial begin
        if ($value$plusargs("vcd=%s", vcd_file)) begin
            $dumpfile(vcd_file);
            $dumpvars(0, tb_fw_ahb_init);
        end
    end

    parameter INIT_FILE = "configs/customer_cfg.hex";
    parameter logic [31:0] CHANNEL_COUNT_ADDR = 32'h4000_0000;
    parameter logic [31:0] TIMEOUT_ADDR = 32'h4000_0004;
    parameter logic [31:0] FEATURE_MASK_ADDR = 32'h4000_0008;
    logic clk = 0;
    always #5 clk = ~clk;
    logic rst_n = 0, init_start = 0;
    logic init_ready, init_busy, init_done, init_error;
    logic [2:0] error_code;
    logic [31:0] error_addr;
    logic [31:0] HADDR, HWDATA, HRDATA;
    logic [1:0] HTRANS;
    logic HWRITE, HMASTLOCK, HREADY, HRESP;
    logic [2:0] HSIZE, HBURST;
    logic [3:0] HPROT;
    integer wait_cycles = 0;
    logic block_bus = 0, inject_error = 0;
    logic [31:0] error_address;
    integer expected_error = 0, error_index = -1, hold_start = 0;
    integer expected_channels = 4, expected_timeout = 1000, expected_features = 3;
    integer before_count, unused;

    fw_ahb_init #(
        .INIT_FILE(INIT_FILE), .CHANNEL_COUNT_ADDR(CHANNEL_COUNT_ADDR),
        .TIMEOUT_ADDR(TIMEOUT_ADDR), .FEATURE_MASK_ADDR(FEATURE_MASK_ADDR)
    ) dut (.*);
    ahb_test_slave slave (
        .clk(clk), .rst_n(rst_n), .HADDR(HADDR), .HWDATA(HWDATA),
        .HTRANS(HTRANS), .HWRITE(HWRITE), .HSIZE(HSIZE), .HBURST(HBURST),
        .HPROT(HPROT), .HMASTLOCK(HMASTLOCK), .HSEL(1'b1),
        .wait_cycles(wait_cycles), .block_bus(block_bus),
        .inject_error(inject_error), .error_address(error_address),
        .HRDATA(HRDATA), .HREADY(HREADY), .HRESP(HRESP)
    );

    function automatic logic [31:0] address_for(input integer index);
        case (index)
            0: address_for = CHANNEL_COUNT_ADDR;
            1: address_for = TIMEOUT_ADDR;
            default: address_for = FEATURE_MASK_ADDR;
        endcase
    endfunction

    // Check externally observable order, completion and status relationships.
    always @(posedge clk) begin
        if (rst_n) begin
            if (HREADY && HTRANS[1]) begin
                if (!HWRITE || HADDR !== address_for(slave.accepted_count % 3))
                    $fatal(1, "Wrong FW write order/address %h", HADDR);
                if (!init_busy || init_done || init_error)
                    $fatal(1, "Incorrect status during a write");
            end
            if (init_done && (init_busy || init_error || slave.completed_count % 3 != 0 ||
                             slave.completed_count == 0 || slave.pending))
                $fatal(1, "init_done preceded successful completion");
            if (init_error && (init_busy || init_done))
                $fatal(1, "Conflicting completion flags");
        end
    end

    task automatic start_run;
        @(negedge clk);
        while (!init_ready) @(negedge clk);
        init_start = 1;
        @(negedge clk);
        if (!init_busy || init_ready || init_done || init_error || error_code != 0)
            $fatal(1, "Start did not clear previous status");
        if (!hold_start)
            init_start = 0;
        while (!init_done && !init_error) @(negedge clk);
    endtask

    initial begin
        #100000;
        $fatal(1, "FW test watchdog");
    end

    initial begin
        unused = $value$plusargs("wait=%d", wait_cycles);
        unused = $value$plusargs("expect_error=%d", expected_error);
        unused = $value$plusargs("error_index=%d", error_index);
        unused = $value$plusargs("hold_start=%d", hold_start);
        unused = $value$plusargs("channels=%d", expected_channels);
        unused = $value$plusargs("timeout=%d", expected_timeout);
        unused = $value$plusargs("features=%d", expected_features);
        inject_error = error_index >= 0;
        error_address = address_for(error_index);
        repeat (3) @(negedge clk);
        rst_n = 1;

        start_run();
        if (expected_error != 0) begin
            if (!init_error || error_code !== expected_error[2:0])
                $fatal(1, "Expected error %0d, got %0d", expected_error, error_code);
            if (expected_error == 3) begin
                if (error_addr !== error_address || slave.write_count != error_index ||
                    slave.accepted_count != error_index + 1)
                    $fatal(1, "Incorrect partial writes/error address");
            end else if (slave.accepted_count != 0) begin
                $fatal(1, "Invalid configuration reached bus");
            end
            before_count = slave.accepted_count;
            repeat (20) @(negedge clk);
            if (slave.accepted_count != before_count || !init_error)
                $fatal(1, "Did not stop and retain failure status");

            // A bus error may have partially configured the target. Reset both
            // sides before retry here, then repeat the complete FW sequence.
            if (expected_error == 3) begin
                rst_n = 0;
                init_start = 0;
                inject_error = 0;
                repeat (3) @(negedge clk);
                rst_n = 1;
                start_run();
                if (!init_done || slave.write_count != 3)
                    $fatal(1, "Recovery after bus error failed");
            end
        end else begin
            if (!init_done || slave.write_count != 3 || slave.accepted_count != 3 ||
                slave.regs[CHANNEL_COUNT_ADDR[5:2]] !== expected_channels ||
                slave.regs[TIMEOUT_ADDR[5:2]] !== expected_timeout ||
                slave.regs[FEATURE_MASK_ADDR[5:2]] !== expected_features)
                $fatal(1, "Configuration register contents/count mismatch");
            repeat (20) @(negedge clk);
            if (slave.accepted_count != 3 || !init_done)
                $fatal(1, "Spurious restart or non-sticky completion");
            init_start = 0;
            repeat (3) @(negedge clk);
            start_run();
            if (!init_done || slave.write_count != 6 || slave.accepted_count != 6)
                $fatal(1, "Explicit reinitialization failed");
        end
        $display("PASS tb_fw_ahb_init: wait=%0d expected_error=%0d error_index=%0d hold_start=%0d",
                 wait_cycles, expected_error, error_index, hold_start);
        $finish;
    end
endmodule
