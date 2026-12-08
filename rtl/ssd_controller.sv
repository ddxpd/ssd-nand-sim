`timescale 1ns/1ps
// One operation at a time; independent read/write host ports with round-robin
// arbitration. Configuration arrives from the actual AHB register bank.
module ssd_controller #(
    parameter integer WORDS_PER_CHANNEL = 256
) (
    input logic clk, rst_n, request_enable,
    input logic [31:0] cfg_channel_count, cfg_timeout_cycles, cfg_feature_mask,

    input logic wr_valid,
    output logic wr_ready,
    input logic [31:0] wr_addr, wr_data,
    output logic wr_rsp_valid,
    input logic wr_rsp_ready,
    output logic [2:0] wr_error,
    input logic rd_valid,
    output logic rd_ready,
    input logic [31:0] rd_addr,
    output logic rd_rsp_valid,
    input logic rd_rsp_ready,
    output logic [31:0] rd_data,
    output logic [2:0] rd_error,
    output logic io_busy,

    output logic nand_cmd_valid,
    input logic nand_cmd_ready,
    output logic nand_cmd_write,
    output logic [31:0] nand_cmd_word_addr, nand_cmd_wdata,
    output logic nand_abort,
    input logic nand_rsp_valid,
    output logic nand_rsp_ready,
    input logic [31:0] nand_rsp_rdata,
    input logic nand_rsp_error
);
    localparam logic [2:0] OK = 0, DISABLED = 1, ALIGNMENT = 2,
                          RANGE = 3, TIMEOUT = 4, MEDIA = 5;
    typedef enum logic [1:0] {IDLE, ISSUE, WAIT_MEDIA, RESPONSE} state_t;
    state_t state;
    logic prefer_read, write_q;
    logic [31:0] address_q, wdata_q, rdata_q, elapsed;
    logic [2:0] error_q;
    wire choose_read = rd_valid && (!wr_valid || prefer_read);
    wire [31:0] selected_addr = choose_read ? rd_addr : wr_addr;
    wire [31:0] capacity_words = cfg_channel_count * WORDS_PER_CHANNEL;
    wire selected_enabled = choose_read ? cfg_feature_mask[0] : cfg_feature_mask[1];

    assign io_busy = state != IDLE;
    assign wr_ready = rst_n && request_enable && state == IDLE && !choose_read;
    assign rd_ready = rst_n && request_enable && state == IDLE &&
                      (choose_read || !wr_valid);
    assign wr_rsp_valid = rst_n && state == RESPONSE && write_q;
    assign rd_rsp_valid = rst_n && state == RESPONSE && !write_q;
    assign wr_error = error_q;
    assign rd_error = error_q;
    assign rd_data = rdata_q;

    assign nand_cmd_valid = rst_n && state == ISSUE;
    assign nand_cmd_write = write_q;
    assign nand_cmd_word_addr = address_q >> 2;
    assign nand_cmd_wdata = wdata_q;
    assign nand_rsp_ready = rst_n && state == WAIT_MEDIA;
    // Local media protocol explicitly permits abort; this is NOT an AHB abort.
    assign nand_abort = rst_n && state == WAIT_MEDIA && !nand_rsp_valid &&
                        cfg_timeout_cycles != 0 && elapsed >= cfg_timeout_cycles - 1;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= IDLE;
            prefer_read <= 0;
            write_q <= 0;
            address_q <= 0;
            wdata_q <= 0;
            rdata_q <= 0;
            error_q <= OK;
            elapsed <= 0;
        end else begin
            case (state)
                IDLE: if ((wr_valid && wr_ready) || (rd_valid && rd_ready)) begin
                    write_q <= !choose_read;
                    prefer_read <= !choose_read;
                    address_q <= selected_addr;
                    wdata_q <= wr_data;
                    rdata_q <= 0;
                    error_q <= OK;
                    if (!selected_enabled) begin
                        error_q <= DISABLED;
                        state <= RESPONSE;
                    end else if (selected_addr[1:0] != 0) begin
                        error_q <= ALIGNMENT;
                        state <= RESPONSE;
                    end else if ((selected_addr >> 2) >= capacity_words) begin
                        error_q <= RANGE;
                        state <= RESPONSE;
                    end else begin
                        state <= ISSUE;
                    end
                end
                ISSUE: if (nand_cmd_valid && nand_cmd_ready) begin
                    elapsed <= 0;
                    state <= WAIT_MEDIA;
                end
                WAIT_MEDIA: begin
                    if (nand_rsp_valid) begin
                        error_q <= nand_rsp_error ? MEDIA : OK;
                        rdata_q <= nand_rsp_error ? 32'b0 : nand_rsp_rdata;
                        state <= RESPONSE;
                    end else if (nand_abort) begin
                        error_q <= TIMEOUT;
                        state <= RESPONSE;
                    end else if (elapsed != 32'hffff_ffff) begin
                        elapsed <= elapsed + 1'b1;
                    end
                end
                RESPONSE: if ((write_q && wr_rsp_ready) || (!write_q && rd_rsp_ready))
                    state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end
endmodule
