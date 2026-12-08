`timescale 1ns/1ps
module tb_ahb_lite_master;
    string vcd_file;
    initial begin
        if ($value$plusargs("vcd=%s", vcd_file)) begin
            $dumpfile(vcd_file);
            $dumpvars(0, tb_ahb_lite_master);
        end
    end

    logic clk = 0;
    always #5 clk = ~clk;
    logic rst_n = 0;
    logic cmd_valid = 0, cmd_ready, cmd_write = 0;
    logic [31:0] cmd_addr = 0, cmd_wdata = 0;
    logic rsp_valid, rsp_ready = 0, rsp_error, busy;
    logic [31:0] rsp_rdata;
    logic [31:0] HADDR, HWDATA, HRDATA;
    logic [1:0] HTRANS;
    logic HWRITE, HMASTLOCK, HREADY, HRESP;
    logic [2:0] HSIZE, HBURST;
    logic [3:0] HPROT;
    integer wait_cycles = 0;
    logic block_bus = 0, inject_error = 0;
    logic [31:0] error_address = 32'h4000_0004;
    integer before_count, i;
    logic [31:0] value;

    ahb_lite_master dut (.*);
    ahb_test_slave slave (
        .clk(clk), .rst_n(rst_n), .HADDR(HADDR), .HWDATA(HWDATA),
        .HTRANS(HTRANS), .HWRITE(HWRITE), .HSIZE(HSIZE), .HBURST(HBURST),
        .HPROT(HPROT), .HMASTLOCK(HMASTLOCK), .HSEL(1'b1),
        .wait_cycles(wait_cycles), .block_bus(block_bus),
        .inject_error(inject_error), .error_address(error_address),
        .HRDATA(HRDATA), .HREADY(HREADY), .HRESP(HRESP)
    );

    task automatic reset_bus;
        @(negedge clk);
        rst_n = 0;
        cmd_valid = 0;
        rsp_ready = 0;
        #1;
        if (HTRANS !== 0 || rsp_valid !== 0 || cmd_ready !== 0)
            $fatal(1, "Reset did not idle master");
        repeat (3) @(negedge clk);
        rst_n = 1;
        @(negedge clk);
    endtask

    task automatic send_cmd(input logic wr, input logic [31:0] addr, data);
        @(negedge clk);
        while (!cmd_ready) @(negedge clk);
        cmd_write = wr;
        cmd_addr = addr;
        cmd_wdata = data;
        cmd_valid = 1;
        @(posedge clk);
        @(negedge clk);
        cmd_valid = 0;
        // Deliberately change unaccepted command inputs: master must latch them.
        cmd_addr = 32'hdead_beef;
        cmd_wdata = 32'hbad0_bad0;
        cmd_write = !wr;
    endtask

    task automatic receive_rsp(input logic expected_error,
                               input logic [31:0] expected_data);
        while (!rsp_valid) @(negedge clk);
        if (rsp_error !== expected_error || rsp_rdata !== expected_data)
            $fatal(1, "Bad response: error=%b data=%h", rsp_error, rsp_rdata);
        // Apply response backpressure and verify no new bus transaction begins.
        repeat (3) begin
            @(negedge clk);
            if (!rsp_valid || rsp_error !== expected_error ||
                rsp_rdata !== expected_data || cmd_ready || HTRANS !== 0)
                $fatal(1, "Response changed under backpressure");
        end
        rsp_ready = 1;
        @(negedge clk);
        rsp_ready = 0;
        if (rsp_valid || !cmd_ready || busy)
            $fatal(1, "Response was not consumed exactly once");
    endtask

    initial begin
        #100000;
        $fatal(1, "Master test watchdog");
    end

    initial begin
        reset_bus();
        send_cmd(1, 32'h4000_0000, 32'h1234_abcd);
        receive_rsp(0, 0);
        if (slave.regs[0] !== 32'h1234_abcd || slave.write_count != 1)
            $fatal(1, "Zero-wait write failed");
        send_cmd(0, 32'h4000_0000, 0);
        receive_rsp(0, 32'h1234_abcd);

        // Stall address acceptance separately from data-phase waits.
        block_bus = 1;
        wait_cycles = 5;
        before_count = slave.accepted_count;
        send_cmd(1, 32'h4000_0004, 32'h7654_3210);
        repeat (4) begin
            @(negedge clk);
            if (rsp_valid || HTRANS !== 2'b10 || slave.accepted_count != before_count)
                $fatal(1, "Advanced during address wait");
        end
        block_bus = 0;
        receive_rsp(0, 0);
        if (slave.regs[1] !== 32'h7654_3210)
            $fatal(1, "Waited write failed");
        send_cmd(0, 32'h4000_0004, 0);
        receive_rsp(0, 32'h7654_3210);

        inject_error = 1;
        before_count = slave.write_count;
        send_cmd(1, 32'h4000_0004, 32'hffff_ffff);
        while (!(HRESP && !HREADY)) @(negedge clk);
        if (rsp_valid)
            $fatal(1, "Completed at first ERROR cycle");
        receive_rsp(1, 0);
        if (slave.write_count != before_count || slave.regs[1] !== 32'h7654_3210)
            $fatal(1, "Failed write changed slave");
        send_cmd(0, 32'h4000_0004, 0);
        receive_rsp(1, 0);
        inject_error = 0;

        before_count = slave.accepted_count;
        send_cmd(1, 32'h4000_0002, 1);
        receive_rsp(1, 0);
        if (slave.accepted_count != before_count)
            $fatal(1, "Unaligned access reached bus");

        // Multiple data patterns and varying read/write wait lengths.
        for (i = 0; i < 24; i = i + 1) begin
            value = 32'h9e37_79b9 * (i + 1);
            wait_cycles = i % 7;
            send_cmd(1, 32'h4000_0000 + 4 * (i % 16), value);
            receive_rsp(0, 0);
            wait_cycles = (i + 3) % 7;
            send_cmd(0, 32'h4000_0000 + 4 * (i % 16), 0);
            receive_rsp(0, value);
        end

        // Reset an address that has not yet been accepted.
        block_bus = 1;
        send_cmd(1, 32'h4000_0000, 99);
        reset_bus();
        block_bus = 0;
        if (slave.accepted_count != 0 || rsp_valid)
            $fatal(1, "Stale request after reset");

        // Reset a data phase with long wait states; reset slave simultaneously.
        wait_cycles = 20;
        send_cmd(1, 32'h4000_0000, 99);
        while (!slave.pending) @(negedge clk);
        reset_bus();
        repeat (25) @(negedge clk);
        if (rsp_valid || slave.write_count != 0)
            $fatal(1, "Stale completion after reset");
        wait_cycles = 0;
        send_cmd(1, 32'h4000_0000, 42);
        receive_rsp(0, 0);
        send_cmd(0, 32'h4000_0000, 0);
        receive_rsp(0, 42);
        $display("PASS tb_ahb_lite_master: read/write, waits, errors, alignment, backpressure, reset");
        $finish;
    end
endmodule
