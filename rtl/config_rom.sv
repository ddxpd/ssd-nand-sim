`timescale 1ns/1ps
// Configuration ROM: four 32-bit words, synchronous read.
// Instantiated inside fw_ahb_init; the HEX file remains external.
module config_rom #(
    parameter INIT_FILE = "configs/customer_cfg.hex"
) (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        cfg_req,
    input  logic [1:0]  cfg_addr,
    output logic        cfg_rvalid,
    output logic [31:0] cfg_rdata
);
    logic [31:0] mem [0:3];

    initial begin
        $readmemh(INIT_FILE, mem);
    end

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            cfg_rvalid <= 1'b0;
            cfg_rdata  <= '0;
        end else begin
            cfg_rvalid <= cfg_req;
            if (cfg_req)
                cfg_rdata <= mem[cfg_addr];
        end
    end
endmodule
