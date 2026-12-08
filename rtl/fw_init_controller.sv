`timescale 1ns/1ps
// Hardware expression of the FW sequence: load/check ROM, then issue writes.
// Addresses below are EXAMPLES, not an assumed register map of the target RTL.
module fw_init_controller #(
    parameter logic [31:0] CHANNEL_COUNT_ADDR = 32'h4000_0000,
    parameter logic [31:0] TIMEOUT_ADDR       = 32'h4000_0004,
    parameter logic [31:0] FEATURE_MASK_ADDR  = 32'h4000_0008,
    parameter logic [31:0] MAX_CHANNELS       = 32'd8,
    parameter logic [31:0] SUPPORTED_FEATURE_MASK = 32'h0000_0003
) (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        init_start,
    output logic        init_ready,
    output logic        init_busy,
    output logic        init_done,
    output logic        init_error,
    output logic [2:0]  error_code,
    output logic [31:0] error_addr,

    output logic        cfg_req,
    output logic [1:0]  cfg_addr,
    input  logic        cfg_rvalid,
    input  logic [31:0] cfg_rdata,

    output logic        cmd_valid,
    input  logic        cmd_ready,
    output logic        cmd_write,
    output logic [31:0] cmd_addr,
    output logic [31:0] cmd_wdata,
    input  logic        rsp_valid,
    output logic        rsp_ready,
    input  logic        rsp_error
);
    localparam logic [2:0] ERR_NONE     = 3'd0;
    localparam logic [2:0] ERR_CONFIG   = 3'd1;
    localparam logic [2:0] ERR_ADDRESS  = 3'd2;
    localparam logic [2:0] ERR_AHB      = 3'd3;

    typedef enum logic [2:0] {
        IDLE, ROM_REQUEST, ROM_WAIT, CHECK_CONFIG,
        SEND_WRITE, WAIT_WRITE, WAIT_RELEASE
    } state_t;
    state_t state;
    logic [31:0] config_words [0:3];
    logic [1:0] rom_index, write_index;
    logic config_known;
    integer i;

    // Simulation diagnostics for missing/short/unknown HEX content. Actual
    // hardware stores binary bits; file checks do not create hardware loaders.
    assign config_known = 1'b1
        // synthesis translate_off
        && ((^{config_words[0], config_words[1],
               config_words[2], config_words[3]}) !== 1'bx)
        // synthesis translate_on
        ;

    assign init_ready = rst_n && (state == IDLE);
    assign cfg_req   = rst_n && (state == ROM_REQUEST);
    assign cfg_addr  = rom_index;
    assign cmd_valid = rst_n && (state == SEND_WRITE);
    assign cmd_write = 1'b1;
    assign rsp_ready = rst_n && (state == WAIT_WRITE);

    always_comb begin
        case (write_index)
            2'd0: begin
                cmd_addr  = CHANNEL_COUNT_ADDR;
                cmd_wdata = config_words[1];
            end
            2'd1: begin
                cmd_addr  = TIMEOUT_ADDR;
                cmd_wdata = config_words[2];
            end
            default: begin
                cmd_addr  = FEATURE_MASK_ADDR;
                cmd_wdata = config_words[3];
            end
        endcase
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state      <= IDLE;
            rom_index  <= '0;
            write_index <= '0;
            init_busy  <= 1'b0;
            init_done  <= 1'b0;
            init_error <= 1'b0;
            error_code <= ERR_NONE;
            error_addr <= '0;
            for (i = 0; i < 4; i = i + 1)
                config_words[i] <= '0;
        end else begin
            case (state)
                IDLE: begin
                    if (init_start && init_ready) begin
                        init_busy   <= 1'b1;
                        init_done   <= 1'b0;
                        init_error  <= 1'b0;
                        error_code  <= ERR_NONE;
                        error_addr  <= '0;
                        rom_index   <= '0;
                        write_index <= '0;
                        state       <= ROM_REQUEST;
                    end
                end
                ROM_REQUEST: state <= ROM_WAIT;
                ROM_WAIT: begin
                    if (cfg_rvalid) begin
                        config_words[rom_index] <= cfg_rdata;
                        if (rom_index == 2'd3)
                            state <= CHECK_CONFIG;
                        else begin
                            rom_index <= rom_index + 1'b1;
                            state     <= ROM_REQUEST;
                        end
                    end
                end
                CHECK_CONFIG: begin
                    // Validate the entire configuration before any bus writes.
                    if (!config_known || config_words[0] != 32'd1 ||
                        config_words[1] == 0 || config_words[1] > MAX_CHANNELS ||
                        (config_words[3] & ~SUPPORTED_FEATURE_MASK) != 0) begin
                        init_busy  <= 1'b0;
                        init_error <= 1'b1;
                        error_code <= ERR_CONFIG;
                        state      <= WAIT_RELEASE;
                    end else if (CHANNEL_COUNT_ADDR[1:0] != 0 ||
                                 TIMEOUT_ADDR[1:0] != 0 ||
                                 FEATURE_MASK_ADDR[1:0] != 0) begin
                        init_busy  <= 1'b0;
                        init_error <= 1'b1;
                        error_code <= ERR_ADDRESS;
                        if (CHANNEL_COUNT_ADDR[1:0] != 0)
                            error_addr <= CHANNEL_COUNT_ADDR;
                        else if (TIMEOUT_ADDR[1:0] != 0)
                            error_addr <= TIMEOUT_ADDR;
                        else
                            error_addr <= FEATURE_MASK_ADDR;
                        state <= WAIT_RELEASE;
                    end else begin
                        state <= SEND_WRITE;
                    end
                end
                SEND_WRITE: begin
                    if (cmd_valid && cmd_ready)
                        state <= WAIT_WRITE;
                end
                WAIT_WRITE: begin
                    if (rsp_valid && rsp_ready) begin
                        if (rsp_error) begin
                            init_busy  <= 1'b0;
                            init_error <= 1'b1;
                            error_code <= ERR_AHB;
                            error_addr <= cmd_addr;
                            state      <= WAIT_RELEASE;
                        end else if (write_index == 2'd2) begin
                            init_busy <= 1'b0;
                            init_done <= 1'b1;
                            state     <= WAIT_RELEASE;
                        end else begin
                            write_index <= write_index + 1'b1;
                            state       <= SEND_WRITE;
                        end
                    end
                end
                WAIT_RELEASE: begin
                    // A held start must not retrigger. New requests while busy
                    // are not queued; issue the next start after returning idle.
                    if (!init_start)
                        state <= IDLE;
                end
                default: begin
                    init_busy  <= 1'b0;
                    init_done  <= 1'b0;
                    init_error <= 1'b1;
                    error_code <= ERR_CONFIG;
                    state      <= WAIT_RELEASE;
                end
            endcase
        end
    end
endmodule
