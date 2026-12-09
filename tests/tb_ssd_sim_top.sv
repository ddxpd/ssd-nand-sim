`timescale 1ns/1ps
module tb_ssd_sim_top;
    parameter INIT_FILE = "configs/customer_cfg.hex";
    parameter integer READ_LATENCY = 2;
    parameter integer WRITE_LATENCY = 5;
    parameter logic [31:0] BASE_ADDR = 32'h4000_0000;
    parameter bit TRACE_ENABLE = 0;
    parameter TRACE_FILE = "ssd_capture.trace";
    parameter TRACE_MODEL_ID = "unversioned";
    logic clk = 0;
    always #5 clk = ~clk;
    logic rst_n = 0, init_start = 0;
    logic init_ready, init_busy, init_done, init_error, device_ready, io_busy;
    logic [2:0] init_error_code;
    logic [31:0] init_error_addr, cfg_channel_count, cfg_timeout_cycles, cfg_feature_mask;
    logic wr_valid = 0, wr_ready, wr_rsp_valid, wr_rsp_ready = 0;
    logic [31:0] wr_addr = 0, wr_data = 0;
    logic [2:0] wr_error;
    logic rd_valid = 0, rd_ready, rd_rsp_valid, rd_rsp_ready = 0;
    logic [31:0] rd_addr = 0, rd_data;
    logic [2:0] rd_error;
    integer expected_channels = 4, expected_timeout = 1000, expected_features = 3;
    integer expected_init_error = 0, unused, ahb_writes = 0, i;
    integer hold_start = 0, writes_before;
    logic [2:0] read_result, write_result;
    logic [31:0] expected_value, last_address;
    logic first_is_write;
    string vcd_file;

    ssd_sim_top #(
        .INIT_FILE(INIT_FILE), .REG_BASE_ADDR(BASE_ADDR),
        .NAND_READ_LATENCY(READ_LATENCY), .NAND_WRITE_LATENCY(WRITE_LATENCY),
        .TRACE_ENABLE(TRACE_ENABLE), .TRACE_FILE(TRACE_FILE), .TRACE_MODEL_ID(TRACE_MODEL_ID)
    ) dut (.*);

    initial if ($value$plusargs("vcd=%s", vcd_file)) begin
        $dumpfile(vcd_file);
        $dumpvars(0, tb_ssd_sim_top);
    end
    initial begin
        #200000;
        $fatal(1, "SSD test watchdog");
    end

    // Observe the internal AHB, but drive the model ONLY through public ports.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) ahb_writes <= 0;
        else begin
            if (dut.u_regs.pending && dut.hready && dut.hwrite && !dut.hresp)
                ahb_writes <= ahb_writes + 1;
            if (dut.hready && dut.htrans[1]) begin
                if (dut.haddr !== BASE_ADDR + 4 * (ahb_writes % 3))
                    $fatal(1, "FW did not configure real registers in order");
            end
            if (!device_ready && (wr_ready || rd_ready))
                $fatal(1, "Data request accepted without initialization");
            if (io_busy && init_ready)
                $fatal(1, "Reconfiguration allowed during IO");
            if (wr_rsp_valid && rd_rsp_valid)
                $fatal(1, "Two responses for one operation");
        end
    end

    task automatic initialize;
        @(negedge clk);
        while (!init_ready) @(negedge clk);
        init_start = 1;
        @(negedge clk);
        if (!hold_start) init_start = 0;
        if (!init_busy || init_done || device_ready)
            $fatal(1, "Initialization handshake failed");
        while (!init_done && !init_error) @(negedge clk);
        if (expected_init_error) begin
            if (!init_error || init_error_code !== 1 || ahb_writes != 0 || device_ready)
                $fatal(1, "Invalid ROM did not stop SSD initialization");
        end else if (!init_done || init_error || !device_ready ||
                     cfg_channel_count !== expected_channels ||
                     cfg_timeout_cycles !== expected_timeout ||
                     cfg_feature_mask !== expected_features || ahb_writes % 3 != 0) begin
            $fatal(1, "Real configuration registers/status mismatch");
        end
    endtask

    task automatic send_write(input logic [31:0] address, data);
        @(negedge clk);
        wr_addr = address; wr_data = data; wr_valid = 1;
        @(posedge clk);
        while (!wr_ready) @(posedge clk);
        @(negedge clk);
        wr_valid = 0; wr_addr = 'hbad0_bad0; wr_data = 'hbad0_bad0;
    endtask

    task automatic receive_write(input logic [2:0] expected_error);
        while (!wr_rsp_valid) @(negedge clk);
        repeat (3) begin
            if (wr_error !== expected_error || !wr_rsp_valid || !io_busy || init_ready)
                $fatal(1, "Write response mismatch: %0d expected %0d", wr_error, expected_error);
            @(negedge clk);
        end
        wr_rsp_ready = 1;
        @(negedge clk);
        wr_rsp_ready = 0;
        if (wr_rsp_valid) $fatal(1, "Duplicate write response");
    endtask

    task automatic do_write(input logic [31:0] address, data,
                             input logic [2:0] expected_error);
        send_write(address, data);
        receive_write(expected_error);
    endtask

    task automatic receive_read(input logic [31:0] expected_data,
                                 input logic [2:0] expected_error);
        while (!rd_rsp_valid) @(negedge clk);
        repeat (3) begin
            if (rd_data !== expected_data || rd_error !== expected_error ||
                !rd_rsp_valid || !io_busy || init_ready)
                $fatal(1, "Read got data=%h error=%0d expected %h/%0d",
                       rd_data, rd_error, expected_data, expected_error);
            @(negedge clk);
        end
        rd_rsp_ready = 1;
        @(negedge clk);
        rd_rsp_ready = 0;
        if (rd_rsp_valid) $fatal(1, "Duplicate read response");
    endtask

    task automatic do_read(input logic [31:0] address, expected_data,
                            input logic [2:0] expected_error);
        @(negedge clk);
        rd_addr = address; rd_valid = 1;
        @(posedge clk);
        while (!rd_ready) @(posedge clk);
        @(negedge clk);
        rd_valid = 0; rd_addr = 'hbad0_bad0;
        receive_read(expected_data, expected_error);
    endtask

    initial begin
        unused = $value$plusargs("channels=%d", expected_channels);
        unused = $value$plusargs("timeout=%d", expected_timeout);
        unused = $value$plusargs("features=%d", expected_features);
        unused = $value$plusargs("init_error=%d", expected_init_error);
        unused = $value$plusargs("hold_start=%d", hold_start);
        repeat (3) @(negedge clk);
        rst_n = 1;
        wr_valid = 1; rd_valid = 1;
        repeat (4) begin
            @(negedge clk);
            if (wr_ready || rd_ready || wr_rsp_valid || rd_rsp_valid)
                $fatal(1, "Pre-initialization IO was accepted");
        end
        wr_valid = 0; rd_valid = 0;
        initialize();
        if (!expected_init_error) begin
            read_result = !expected_features[0] ? 1 :
                          (expected_timeout != 0 && expected_timeout <= READ_LATENCY) ? 4 : 0;
            write_result = !expected_features[1] ? 1 :
                           (expected_timeout != 0 && expected_timeout <= WRITE_LATENCY) ? 4 : 0;
            last_address = expected_channels * 256 * 4 - 4;
            do_read(0, read_result == 0 ? 'hffff_ffff : 0, read_result);
            do_write(0, 'h1234_abcd, write_result);
            expected_value = write_result == 0 ? 'h1234_abcd : 'hffff_ffff;
            do_read(0, read_result == 0 ? expected_value : 0, read_result);
            do_write(last_address, 'hdead_beef, write_result);
            do_read(last_address, read_result == 0 ?
                    (write_result == 0 ? 32'hdead_beef : 32'hffff_ffff) : 0, read_result);
            // An overwrite is intentional in this simplified media model.
            do_write(0, 'hffff_ffff, write_result);
            do_read(0, read_result == 0 ? 'hffff_ffff : 0, read_result);
            do_write(0, 'h1234_abcd, write_result);

            if (expected_features[0]) begin
                do_read(2, 0, 2);
                do_read(last_address + 4, 0, 3);
            end
            if (expected_features[1]) begin
                do_write(2, 0, 2);
                do_write(last_address + 4, 0, 3);
            end

            // Both ports request at once. Hold the loser until its handshake.
            @(negedge clk);
            wr_addr = 4; wr_data = 'h7654_3210; wr_valid = 1;
            rd_addr = 0; rd_valid = 1;
            @(posedge clk);
            if (wr_ready == rd_ready) $fatal(1, "Arbiter did not select exactly one request");
            first_is_write = wr_ready;
            @(negedge clk);
            if (first_is_write) begin
                wr_valid = 0;
                receive_write(write_result);
                @(posedge clk);
                while (!rd_ready) @(posedge clk);
                @(negedge clk); rd_valid = 0;
                receive_read(read_result == 0 ? expected_value : 0, read_result);
            end else begin
                rd_valid = 0;
                receive_read(read_result == 0 ? expected_value : 0, read_result);
                @(posedge clk);
                while (!wr_ready) @(posedge clk);
                @(negedge clk); wr_valid = 0;
                receive_write(write_result);
            end

            // Reinitialization cannot interrupt an accepted operation/response.
            // In hold mode, all preceding IO happened with init_start still high.
            if (ahb_writes != 3) $fatal(1, "Held init_start retriggered during IO");
            init_start = 0;
            repeat (3) @(negedge clk);
            send_write(8, 'haaaa_5555);
            init_start = 1;
            repeat (2) begin
                @(negedge clk);
                if (init_busy || init_ready || ahb_writes != 3)
                    $fatal(1, "Reconfiguration interrupted active IO");
            end
            init_start = 0;
            receive_write(write_result);
            initialize();
            if (ahb_writes != 6) $fatal(1, "Reinitialization missing register writes");
            do_read(0, read_result == 0 ? expected_value : 0, read_result);

            // Initialization wins over simultaneous new read/write requests.
            init_start = 0;
            repeat (3) @(negedge clk);
            while (!init_ready) @(negedge clk);
            writes_before = ahb_writes;
            init_start = 1;
            wr_valid = 1; wr_addr = 0; wr_data = 0;
            rd_valid = 1; rd_addr = 0;
            #1;
            if (wr_ready || rd_ready || device_ready)
                $fatal(1, "IO beat initialization on the same edge");
            @(negedge clk);
            wr_valid = 0; rd_valid = 0; init_start = 0;
            while (!init_done && !init_error) @(negedge clk);
            if (init_error || ahb_writes != writes_before + 3 ||
                wr_rsp_valid || rd_rsp_valid)
                $fatal(1, "Simultaneous initialization/IO produced stale response");

            if (write_result == 0 && read_result == 0) begin
                // Reset while a new write is still in the media latency phase.
                send_write(12, 'hcafe_babe);
                while (!dut.u_nand.busy) @(negedge clk);
                rst_n = 0;
                repeat (3) @(negedge clk);
                rst_n = 1;
                if (init_done || device_ready || wr_rsp_valid || rd_rsp_valid)
                    $fatal(1, "Reset left stale completion/status");
                initialize();
                do_read(0, 'h1234_abcd, 0); // Committed media survives reset.
                do_read(12, 'hffff_ffff, 0); // Interrupted write did not commit.
                for (i = 0; i < 12; i = i + 1) begin
                    do_write(16 + i * 4, 32'h9e37_79b9 * (i + 1), 0);
                    do_read(16 + i * 4, 32'h9e37_79b9 * (i + 1), 0);
                end
            end
            // Confirm timeout/disabled writes never changed media, even when
            // the read interface itself is disabled or has a short timeout.
            if (write_result != 0 && dut.u_nand.storage[0] !== 32'hffff_ffff)
                $fatal(1, "Failed write committed to NAND");
        end
        $display("PASS tb_ssd_sim_top: channels=%0d timeout=%0d features=%0d init_error=%0d",
                 expected_channels, expected_timeout, expected_features, expected_init_error);
        $finish;
    end
endmodule
