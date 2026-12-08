`timescale 1ns/1ps
// One outstanding, aligned 32-bit AHB-Lite read/write transaction.
// Internal command and response interfaces both use valid/ready handshakes.
module ahb_lite_master (
    input  logic        clk,
    input  logic        rst_n,

    input  logic        cmd_valid,
    output logic        cmd_ready,
    input  logic        cmd_write,
    input  logic [31:0] cmd_addr,
    input  logic [31:0] cmd_wdata,
    output logic        rsp_valid,
    input  logic        rsp_ready,
    output logic [31:0] rsp_rdata,
    output logic        rsp_error,
    output logic        busy,

    output logic [31:0] HADDR,
    output logic [1:0]  HTRANS,
    output logic        HWRITE,
    output logic [2:0]  HSIZE,
    output logic [2:0]  HBURST,
    output logic [3:0]  HPROT,
    output logic        HMASTLOCK,
    output logic [31:0] HWDATA,
    input  logic [31:0] HRDATA,
    input  logic        HREADY,
    input  logic        HRESP
);
    typedef enum logic [1:0] {IDLE, ADDRESS, DATA, RESPONSE} state_t;
    state_t state;
    logic [31:0] addr_q, wdata_q;
    logic write_q;

    assign cmd_ready = rst_n && (state == IDLE);
    assign rsp_valid = rst_n && (state == RESPONSE);
    assign busy = (state != IDLE);

    assign HADDR     = addr_q;
    assign HWRITE    = write_q;
    assign HWDATA    = wdata_q;
    assign HTRANS    = (rst_n && (state == ADDRESS)) ? 2'b10 : 2'b00;
    assign HSIZE     = 3'b010;  // 32-bit word
    assign HBURST    = 3'b000;  // SINGLE
    assign HPROT     = 4'b0011; // Data, privileged, non-bufferable/non-cacheable
    assign HMASTLOCK = 1'b0;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state     <= IDLE;
            addr_q    <= '0;
            wdata_q   <= '0;
            write_q   <= 1'b0;
            rsp_rdata <= '0;
            rsp_error <= 1'b0;
        end else begin
            case (state)
                IDLE: begin
                    if (cmd_valid && cmd_ready) begin
                        rsp_rdata <= '0;
                        rsp_error <= 1'b0;
                        if (cmd_addr[1:0] != 2'b00) begin
                            // Reject locally: never issue an unaligned bus access.
                            rsp_error <= 1'b1;
                            state     <= RESPONSE;
                        end else begin
                            addr_q  <= cmd_addr;
                            wdata_q <= cmd_wdata;
                            write_q <= cmd_write;
                            state   <= ADDRESS;
                        end
                    end
                end
                ADDRESS: begin
                    // NONSEQ/address/control remain stable until accepted.
                    if (HREADY)
                        state <= DATA;
                end
                DATA: begin
                    // HTRANS is IDLE: no speculative following transfer.
                    // Hold write data across all waits, including ERROR cycle 1.
                    if (HREADY) begin
                        rsp_rdata <= (!write_q && !HRESP) ? HRDATA : 32'b0;
                        rsp_error <= HRESP;
                        state     <= RESPONSE;
                    end
                end
                RESPONSE: begin
                    // Keep response/data/error stable under backpressure.
                    if (rsp_ready)
                        state <= IDLE;
                end
                default: state <= IDLE;
            endcase
        end
    end
endmodule
