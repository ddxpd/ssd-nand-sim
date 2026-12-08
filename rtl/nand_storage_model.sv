`timescale 1ns/1ps
// Simplified word-addressed NAND media for simulation. This models stored data
// and busy latency, not NAND pins, erase/program restrictions, ECC or an FTL.
module nand_storage_model #(
    parameter integer TOTAL_WORDS = 2048,
    parameter integer READ_LATENCY = 2,
    parameter integer WRITE_LATENCY = 5,
    parameter NAND_INIT_FILE = ""
) (
    input logic clk, rst_n,
    input logic cmd_valid,
    output logic cmd_ready,
    input logic cmd_write,
    input logic [31:0] cmd_word_addr, cmd_wdata,
    input logic abort_op,
    output logic rsp_valid,
    input logic rsp_ready,
    output logic [31:0] rsp_rdata,
    output logic rsp_error,
    output logic busy
);
    typedef enum logic [1:0] {IDLE, EXECUTE, RESPONSE} state_t;
    state_t state;
    logic [31:0] storage [0:TOTAL_WORDS-1];
    logic [31:0] address_q, data_q;
    logic write_q;
    integer remaining;
    integer i;
    integer init_file_handle;

    // Power-on contents only: controller reset does NOT erase media.
    initial begin
        if (TOTAL_WORDS < 1 || READ_LATENCY < 1 || WRITE_LATENCY < 1)
            $fatal(1, "Invalid NAND geometry or latency");
        for (i = 0; i < TOTAL_WORDS; i = i + 1)
            storage[i] = 32'hffff_ffff;
        if (NAND_INIT_FILE != "") begin
            init_file_handle = $fopen(NAND_INIT_FILE, "r");
            if (init_file_handle == 0)
                $fatal(1, "NAND_INIT_FILE cannot be opened: %s", NAND_INIT_FILE);
            $fclose(init_file_handle);
            // Simulation preload only; independent of FW/host write enables.
            // A short image intentionally leaves the remaining words erased.
            $readmemh(NAND_INIT_FILE, storage);
        end
    end

    assign cmd_ready = rst_n && state == IDLE && !abort_op;
    assign rsp_valid = rst_n && state == RESPONSE;
    assign busy = state != IDLE;

    // Storage has one clocked write port, with no reset assignment. An abort
    // on the completion edge suppresses the write atomically in this model.
    always @(posedge clk) begin
        if (rst_n && !abort_op && state == EXECUTE && remaining == 1 && write_q)
            storage[address_q] <= data_q;
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= IDLE;
            address_q <= 0;
            data_q <= 0;
            write_q <= 0;
            remaining <= 0;
            rsp_rdata <= 0;
            rsp_error <= 0;
        end else if (abort_op) begin
            state <= IDLE;
            remaining <= 0;
            rsp_rdata <= 0;
            rsp_error <= 0;
        end else begin
            case (state)
                IDLE: if (cmd_valid && cmd_ready) begin
                    rsp_rdata <= 0;
                    rsp_error <= 0;
                    if (cmd_word_addr >= TOTAL_WORDS) begin
                        rsp_error <= 1;
                        state <= RESPONSE;
                    end else begin
                        address_q <= cmd_word_addr;
                        data_q <= cmd_wdata;
                        write_q <= cmd_write;
                        remaining <= cmd_write ? WRITE_LATENCY : READ_LATENCY;
                        state <= EXECUTE;
                    end
                end
                EXECUTE: begin
                    if (remaining == 1) begin
                        if (!write_q)
                            rsp_rdata <= storage[address_q];
                        state <= RESPONSE;
                    end else begin
                        remaining <= remaining - 1;
                    end
                end
                RESPONSE: if (rsp_ready) state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end
endmodule
