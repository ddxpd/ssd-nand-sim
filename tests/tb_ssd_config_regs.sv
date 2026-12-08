`timescale 1ns/1ps
module tb_ssd_config_regs;
    logic clk = 0;
    always #5 clk = ~clk;
    logic rst_n = 0, HSEL = 0, HWRITE = 0;
    logic [31:0] HADDR = 0, HWDATA = 0, HRDATA;
    logic [1:0] HTRANS = 0;
    logic [2:0] HSIZE = 2;
    wire HREADY, HRESP;
    logic initialized = 0, initializing = 0, initialization_error = 0, io_busy = 0;
    logic [31:0] cfg_channel_count, cfg_timeout_cycles, cfg_feature_mask;
    string vcd_file;
    initial if ($value$plusargs("vcd=%s", vcd_file)) begin
        $dumpfile(vcd_file);
        $dumpvars(0, tb_ssd_config_regs);
    end

    ssd_config_regs dut (
        .clk(clk), .rst_n(rst_n), .HSEL(HSEL), .HREADY(HREADY),
        .HADDR(HADDR), .HWDATA(HWDATA), .HTRANS(HTRANS), .HWRITE(HWRITE),
        .HSIZE(HSIZE), .HRDATA(HRDATA), .HREADYOUT(HREADY), .HRESP(HRESP),
        .initialized(initialized), .initializing(initializing),
        .initialization_error(initialization_error), .io_busy(io_busy),
        .cfg_channel_count(cfg_channel_count), .cfg_timeout_cycles(cfg_timeout_cycles),
        .cfg_feature_mask(cfg_feature_mask)
    );

    task automatic access_reg(input logic wr, input logic [31:0] addr, data,
                              input logic [2:0] size, input logic error_expected,
                              input logic [31:0] expected_read);
        integer stalls;
        logic [95:0] old_values;
        begin
            old_values = {cfg_channel_count, cfg_timeout_cycles, cfg_feature_mask};
            @(negedge clk);
            HSEL = 1;
            HTRANS = 2;
            HWRITE = wr;
            HADDR = addr;
            HSIZE = size;
            @(posedge clk);
            if (!HREADY) $fatal(1, "Unexpected address wait");
            @(negedge clk);
            if ({cfg_channel_count, cfg_timeout_cycles, cfg_feature_mask} !== old_values)
                $fatal(1, "Register written in address phase");
            HTRANS = 0;
            HWDATA = data;
            stalls = 0;
            @(posedge clk);
            while (!HREADY) begin
                if (!HRESP) $fatal(1, "Unexpected wait instead of ERROR first cycle");
                stalls = stalls + 1;
                @(posedge clk);
            end
            if (HRESP !== error_expected || stalls != (error_expected ? 1 : 0))
                $fatal(1, "Wrong AHB response at %h", addr);
            if (!wr && !error_expected && HRDATA !== expected_read)
                $fatal(1, "Register read %h got %h expected %h", addr, HRDATA, expected_read);
            @(negedge clk);
            HSEL = 0;
            if (error_expected &&
                {cfg_channel_count, cfg_timeout_cycles, cfg_feature_mask} !== old_values)
                $fatal(1, "Rejected write altered registers");
        end
    endtask

    initial begin
        #10000;
        $fatal(1, "Register test watchdog");
    end
    initial begin
        repeat (3) @(negedge clk);
        rst_n = 1;
        access_reg(0, 'h40000000, 0, 2, 0, 0);
        access_reg(1, 'h40000000, 4, 2, 0, 0);
        access_reg(1, 'h40000004, 1000, 2, 0, 0);
        access_reg(1, 'h40000008, 3, 2, 0, 0);
        access_reg(0, 'h40000000, 0, 2, 0, 4);
        access_reg(0, 'h40000004, 0, 2, 0, 1000);
        access_reg(0, 'h40000008, 0, 2, 0, 3);
        access_reg(0, 'h40000010, 0, 2, 0, 4096);
        access_reg(0, 'h40000014, 0, 2, 0, 'h53534431);
        initialized = 1;
        access_reg(0, 'h4000000c, 0, 2, 0, 1);
        access_reg(1, 'h40000000, 0, 2, 1, 0);
        access_reg(1, 'h40000000, 9, 2, 1, 0);
        access_reg(1, 'h40000008, 4, 2, 1, 0);
        access_reg(1, 'h40000010, 0, 2, 1, 0);
        access_reg(1, 'h4000000c, 0, 2, 1, 0);
        access_reg(0, 'h40000018, 0, 2, 1, 0);
        access_reg(1, 'h40000002, 2, 2, 1, 0);
        access_reg(1, 'h40000000, 2, 1, 1, 0);
        io_busy = 1;
        access_reg(1, 'h40000004, 99, 2, 1, 0);
        access_reg(0, 'h4000000c, 0, 2, 0, 3);
        io_busy = 0;

        // Back-to-back AHB transfers: current write data and next address differ.
        @(negedge clk);
        HSEL = 1; HTRANS = 2; HWRITE = 1; HSIZE = 2; HADDR = 'h40000000;
        @(negedge clk);
        HADDR = 'h40000004; HWDATA = 2;
        @(negedge clk);
        HTRANS = 0; HWDATA = 77;
        @(negedge clk);
        HSEL = 0;
        if (cfg_channel_count !== 2 || cfg_timeout_cycles !== 77)
            $fatal(1, "Pipelined address/data association failed");
        access_reg(0, 'h40000010, 0, 2, 0, 2048);
        $display("PASS tb_ssd_config_regs: real registers, reads, pipeline, validation and two-cycle ERROR");
        $finish;
    end
endmodule
