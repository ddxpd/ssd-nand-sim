`timescale 1ps/1ps
// Passive simulation recorder. No DPI, shell calls or customer hierarchy access.
// Keep enabled from time zero: a late start cannot reconstruct earlier writes.
module ssd_trace_monitor #(
    parameter TRACE_FILE = "ssd_capture.trace",
    parameter MODEL_ID = "unversioned",
    parameter integer MAX_CHANNELS = 8,
    parameter integer WORDS_PER_CHANNEL = 256,
    parameter integer READ_LATENCY = 2,
    parameter integer WRITE_LATENCY = 5,
    parameter logic [31:0] BASE_ADDR = 32'h40000000,
    parameter integer PRELOADED = 0
) (
    input wire clk,
    input wire [102:0] stimulus,
    input wire [178:0] observed,
    input wire [31:0] config_words [0:3],
    input wire [31:0] nand_words [0:MAX_CHANNELS*WORDS_PER_CHANNEL-1]
);
    integer fd = 0;
    integer i;
    integer cycles = 0;
    bit recording = 0;
    initial begin
        fd = $fopen(TRACE_FILE, "w");
        if (!fd) $fatal(1, "Cannot create TRACE_FILE: %s", TRACE_FILE);
        $fwrite(fd, "SSD_TRACE 1\nMODEL %s\n", MODEL_ID);
        $fwrite(fd, "PARAM %0d %0d %0d %0d %08h %0d\n",
                MAX_CHANNELS, WORDS_PER_CHANNEL, READ_LATENCY, WRITE_LATENCY,
                BASE_ADDR, PRELOADED);
        // Capture the actual loaded arrays after all time-zero initial blocks.
        #0;
        for (i = 0; i < 4; i = i + 1)
            $fwrite(fd, "CFG %0d %08h\n", i, config_words[i]);
        for (i = 0; i < MAX_CHANNELS*WORDS_PER_CHANNEL; i = i + 1)
            $fwrite(fd, "NAND %0d %08h\n", i, nand_words[i]);
        recording = 1;
        $fwrite(fd, "E %0d %b\n", $time, stimulus);
        $fflush(fd);
    end
    // Record clock and asynchronous reset edges as well as all host inputs.
    // The exporter groups equal timestamps and retains the last input value.
    // Immediate writes avoid pending strobes when final closes the file.
    always @(stimulus) begin
        if (recording) $fwrite(fd, "E %0d %b\n", $time, stimulus);
    end
    // Pre-NBA values describe exactly what the DUT/host sample at the edge.
    always @(posedge clk) begin
        if (recording) begin
            cycles = cycles + 1;
            $fwrite(fd, "O %0d %0d %b\n", $time, cycles, observed);
        end
    end
    final begin
        if (fd) begin
            $fwrite(fd, "END %0d %0d\n", $time, cycles);
            $fflush(fd);
            $fclose(fd);
        end
    end
endmodule
