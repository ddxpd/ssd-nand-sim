`timescale 1ns/1ps
// Actual AHB-Lite register slave. Writes commit only on successful data phases.
module ssd_config_regs #(
    parameter logic [31:0] BASE_ADDR = 32'h4000_0000,
    parameter integer MAX_CHANNELS = 8,
    parameter integer WORDS_PER_CHANNEL = 256
) (
    input logic clk, rst_n,
    input logic HSEL, HREADY,
    input logic [31:0] HADDR, HWDATA,
    input logic [1:0] HTRANS,
    input logic HWRITE,
    input logic [2:0] HSIZE,
    output logic [31:0] HRDATA,
    output logic HREADYOUT, HRESP,
    input logic initialized, initializing, initialization_error, io_busy,
    output logic [31:0] cfg_channel_count, cfg_timeout_cycles, cfg_feature_mask
);
    logic pending, write_q, bad_q, error_first_seen;
    logic [31:0] addr_q;
    logic access_error;
    wire [31:0] capacity_bytes = cfg_channel_count * WORDS_PER_CHANNEL * 4;
    wire [31:0] status_word = {28'b0, initialization_error,
                              initializing, io_busy, initialized};

    always_comb begin
        HRDATA = '0;
        access_error = bad_q;
        case (addr_q)
            BASE_ADDR: begin
                HRDATA = cfg_channel_count;
                if (write_q && (HWDATA == 0 || HWDATA > MAX_CHANNELS))
                    access_error = 1;
            end
            BASE_ADDR + 32'h04: HRDATA = cfg_timeout_cycles;
            BASE_ADDR + 32'h08: begin
                HRDATA = cfg_feature_mask;
                if (write_q && (HWDATA & 32'hffff_fffc) != 0)
                    access_error = 1;
            end
            BASE_ADDR + 32'h0c: begin
                HRDATA = status_word;
                if (write_q) access_error = 1;
            end
            BASE_ADDR + 32'h10: begin
                HRDATA = capacity_bytes;
                if (write_q) access_error = 1;
            end
            BASE_ADDR + 32'h14: begin
                HRDATA = 32'h5353_4431; // "SSD1"
                if (write_q) access_error = 1;
            end
            default: access_error = 1;
        endcase
    end

    // A rejected access returns ERROR for two cycles: low ready, then high.
    assign HRESP = rst_n && pending && access_error;
    assign HREADYOUT = !rst_n || !pending || !access_error || error_first_seen;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pending <= 0;
            write_q <= 0;
            bad_q <= 0;
            addr_q <= 0;
            error_first_seen <= 0;
            cfg_channel_count <= 0;
            cfg_timeout_cycles <= 0;
            cfg_feature_mask <= 0;
        end else begin
            if (pending && access_error && !error_first_seen)
                error_first_seen <= 1;
            if (HREADY) begin
                if (pending && write_q && !access_error) begin
                    case (addr_q)
                        BASE_ADDR: cfg_channel_count <= HWDATA;
                        BASE_ADDR + 32'h04: cfg_timeout_cycles <= HWDATA;
                        BASE_ADDR + 32'h08: cfg_feature_mask <= HWDATA;
                        default: ;
                    endcase
                end
                // Accept a following address while finishing the current data.
                pending <= HSEL && HTRANS[1];
                error_first_seen <= 0;
                if (HSEL && HTRANS[1]) begin
                    addr_q <= HADDR;
                    write_q <= HWRITE;
                    bad_q <= HSIZE != 3'b010 || HADDR[1:0] != 0 ||
                             (HWRITE && io_busy);
                end
            end
        end
    end
endmodule
