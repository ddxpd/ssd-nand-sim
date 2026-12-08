`timescale 1ns/1ps
// Pure host/media READ demo. AHB writes are only the FW configuration phase.
module tb_nand_read20;
    logic clk = 0;
    always #5 clk = ~clk;
    logic rst_n = 0, init_start = 0;
    logic init_ready, init_busy, init_done, init_error, device_ready, io_busy;
    logic [2:0] init_error_code;
    logic [31:0] init_error_addr, cfg_channel_count, cfg_timeout_cycles, cfg_feature_mask;
    wire wr_valid = 1'b0;
    wire [31:0] wr_addr = 32'b0, wr_data = 32'b0;
    wire wr_rsp_ready = 1'b1;
    logic wr_ready, wr_rsp_valid;
    logic [2:0] wr_error;
    logic rd_valid = 0, rd_ready, rd_rsp_valid;
    wire rd_rsp_ready = 1'b1;
    logic [31:0] rd_addr = 0, rd_data;
    logic [2:0] rd_error;
    logic [31:0] expected_words [0:19];
    logic [31:0] expected_data = 0;
    integer read_index = 0;
    integer host_reads = 0, media_reads = 0, responses = 0;
    string vcd_file;

    ssd_sim_top #(
        .INIT_FILE("configs/customer_readonly.hex"),
        .NAND_INIT_FILE("configs/nand_read20.hex")
    ) dut (.*);

    initial begin
        $readmemh("configs/nand_read20.hex", expected_words);
        if ($value$plusargs("vcd=%s", vcd_file)) begin
            $dumpfile(vcd_file);
            $dumpvars(0, tb_nand_read20);
        end
    end
    initial begin
        #20000;
        $fatal(1, "Read-only demo watchdog");
    end

    always @(posedge clk) begin
        if (rst_n) begin
            if (wr_valid || wr_rsp_valid)
                $fatal(1, "Unexpected host write activity");
            if (rd_valid && rd_ready) begin
                if (!init_done || rd_addr !== host_reads * 4)
                    $fatal(1, "Unexpected read address/order");
                host_reads <= host_reads + 1;
            end
            if (dut.nand_cmd_valid && dut.nand_cmd_ready) begin
                if (dut.nand_cmd_write || dut.nand_cmd_word_addr !== media_reads)
                    $fatal(1, "Unexpected media write or address");
                media_reads <= media_reads + 1;
            end
            if (rd_rsp_valid && rd_rsp_ready) begin
                if (responses >= 20)
                    $fatal(1, "Extra read response");
                if (rd_error !== 0 || rd_data !== expected_words[responses])
                    $fatal(1, "HEX mismatch at word %0d: got %h", responses, rd_data);
                $display("READ %02d addr=%08h data=%08h expected=%08h",
                         responses, responses * 4, rd_data, expected_words[responses]);
                responses <= responses + 1;
            end
        end
    end

    initial begin
        repeat (3) @(negedge clk);
        rst_n = 1;
        while (!init_ready) @(negedge clk);
        init_start = 1;
        @(negedge clk); init_start = 0;
        while (!init_done && !init_error) @(negedge clk);
        if (init_error || !device_ready || cfg_feature_mask !== 1)
            $fatal(1, "Read-only initialization failed");
        for (read_index = 0; read_index < 20; read_index = read_index + 1) begin
            @(negedge clk);
            rd_addr = read_index * 4;
            expected_data = expected_words[read_index];
            rd_valid = 1;
            @(posedge clk);
            while (!rd_ready) @(posedge clk);
            @(negedge clk); rd_valid = 0;
            // rsp_ready is always high; count only actual sampled responses.
            while (responses <= read_index) @(negedge clk);
        end
        repeat (5) @(negedge clk);
        if (host_reads != 20 || media_reads != 20 || responses != 20 || io_busy)
            $fatal(1, "Read counts or final idle state incorrect");
        $display("PASS tb_nand_read20: 20 HEX words matched, zero host/media writes");
        $finish;
    end
endmodule
