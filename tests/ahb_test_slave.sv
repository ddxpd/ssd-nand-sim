`timescale 1ns/1ps
// Test-only slave/scoreboard. Registers change in the DATA phase, never when
// the address is accepted. Supports waits, two-cycle ERROR and idle bus stalls.
module ahb_test_slave (
    input logic clk, rst_n,
    input logic [31:0] HADDR, HWDATA,
    input logic [1:0] HTRANS,
    input logic HWRITE,
    input logic [2:0] HSIZE, HBURST,
    input logic [3:0] HPROT,
    input logic HMASTLOCK,
    input logic HSEL,
    input integer wait_cycles,
    input logic block_bus, inject_error,
    input logic [31:0] error_address,
    output logic [31:0] HRDATA,
    output logic HREADY, HRESP
);
    logic [31:0] regs [0:15];
    logic [31:0] addr_q;
    logic write_q, pending, error_q, error_first_seen;
    integer waits_left;
    integer accepted_count, completed_count, write_count, read_count;
    logic prev_address_wait, prev_data_wait;
    logic [31:0] held_addr, held_data;
    logic held_write;
    wire [31:0] selected_rdata = regs[addr_q[5:2]];
    integer i;

    always_comb begin
        HREADY = 1'b1;
        HRESP = 1'b0;
        HRDATA = '0;
        if (!rst_n) begin
            HREADY = 1'b1;
        end else if (pending) begin
            if (waits_left != 0)
                HREADY = 1'b0;
            else if (error_q) begin
                HRESP = 1'b1;
                HREADY = error_first_seen;
            end else begin
                HRDATA = selected_rdata;
            end
        end else if (block_bus) begin
            HREADY = 1'b0;
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pending <= 0;
            addr_q <= 0;
            write_q <= 0;
            error_q <= 0;
            error_first_seen <= 0;
            waits_left <= 0;
            accepted_count <= 0;
            completed_count <= 0;
            write_count <= 0;
            read_count <= 0;
            prev_address_wait <= 0;
            prev_data_wait <= 0;
            held_addr <= 0;
            held_data <= 0;
            held_write <= 0;
            for (i = 0; i < 16; i = i + 1)
                regs[i] <= 0;
        end else begin
            if (prev_address_wait &&
                (HADDR !== held_addr || HWRITE !== held_write || HTRANS !== 2'b10))
                $fatal(1, "Address/control changed before HREADY");
            if (prev_data_wait && HWDATA !== held_data)
                $fatal(1, "Write data changed during a wait");
            if (HTRANS[1] && (HSIZE !== 3'b010 || HBURST !== 0 ||
                HADDR[1:0] !== 0 || HPROT !== 4'b0011 || HMASTLOCK !== 0))
                $fatal(1, "Unexpected control attributes");
            prev_address_wait <= !HREADY && HTRANS == 2'b10;
            prev_data_wait <= pending && write_q && !HREADY;
            held_addr <= HADDR;
            held_write <= HWRITE;
            held_data <= HWDATA;

            if (pending) begin
                if (waits_left > 0)
                    waits_left <= waits_left - 1;
                else if (error_q && !error_first_seen)
                    error_first_seen <= 1;
                else if (HREADY) begin
                    pending <= 0;
                    completed_count <= completed_count + 1;
                    if (!HRESP) begin
                        if (write_q) begin
                            regs[addr_q[5:2]] <= HWDATA;
                            write_count <= write_count + 1;
                        end else begin
                            read_count <= read_count + 1;
                        end
                    end
                end
            end

            if (HREADY && HSEL && HTRANS[1]) begin
                if (HTRANS !== 2'b10)
                    $fatal(1, "Expected NONSEQ for a single transfer");
                if (HADDR[31:6] !== (32'h4000_0000 >> 6))
                    $fatal(1, "Unexpected test-slave address %h", HADDR);
                pending <= 1;
                addr_q <= HADDR;
                write_q <= HWRITE;
                waits_left <= wait_cycles;
                error_q <= inject_error && HADDR == error_address;
                error_first_seen <= 0;
                accepted_count <= accepted_count + 1;
            end
        end
    end
endmodule
