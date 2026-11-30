module sd_reader #(
    // Defaults for a 50 MHz input clock.
    parameter integer INIT_HALF_PERIOD = 63,
    parameter integer DATA_HALF_PERIOD = 5,
    parameter integer POWERUP_CYCLES = 50_000,
    parameter integer INIT_ATTEMPTS = 4096,
    parameter integer TOKEN_TIMEOUT_BYTES = 65_536,
    parameter integer WRITE_TIMEOUT_BYTES = 500_000
)(
    input  wire clock,
    input  wire reset,       // Synchronous, active high. Assert at startup.
    input  wire read_start,  // Pulse for one clock when ready and !busy.
    input  wire [31:0] sector, // Logical sector number, not byte address.
    input  wire sd_miso,
    output wire sd_mosi,
    output reg  sd_clk,
    output reg  sd_cs,
    output reg  ready,
    output wire busy,
    output reg  [7:0] data,
    output reg  [8:0] data_index,
    output reg  data_valid,  // Write data to a buffer at data_index.
    output reg  done,        // Read complete. Commit the buffer if !error.
    output reg  error,      // Held until the next accepted operation or reset.
    input  wire write_start,
    input  wire [7:0] write_data,
    output wire [8:0] write_index
);

    localparam [4:0] POWERUP = 5'd0, DUMMY = 5'd1, SELECT = 5'd2,
                     COMMAND = 5'd3, RESPONSE = 5'd4, EXTRA = 5'd5,
                     GAP = 5'd6, IDLE = 5'd7, TOKEN = 5'd8,
                     PAYLOAD = 5'd9, CRC = 5'd10, FAILED = 5'd11,
                     WRITE_TOKEN = 5'd12, WRITE_DATA = 5'd13,
                     WRITE_CRC = 5'd14, WRITE_RESPONSE = 5'd15,
                     WRITE_BUSY = 5'd16, WRITE_STATUS = 5'd17;
    localparam [5:0] CMD0 = 6'd0, CMD8 = 6'd8, CMD16 = 6'd16,
                     CMD17 = 6'd17, ACMD41 = 6'd41, CMD55 = 6'd55,
                     CMD58 = 6'd58, CMD24 = 6'd24, CMD13 = 6'd13;

    reg [4:0] state, after_gap;
    reg [5:0] command_number;
    reg [47:0] command_shift;
    reg [31:0] command_argument;
    reg [7:0] command_crc;
    reg [31:0] read_address;
    reg [31:0] count, init_attempt;
    reg [31:0] extra_response;
    reg [15:0] data_crc;
    reg [7:0] crc_high;
    reg v2_card, block_addressing, transfer_failed;

    reg [31:0] divider;
    reg [2:0] bit_index;
    reg [7:0] tx_shift, rx_shift;
    reg byte_active, byte_done;

    wire clock_byte = state == DUMMY || state == COMMAND || state == RESPONSE ||
                      state == EXTRA || state == GAP || state == TOKEN ||
                      state == PAYLOAD || state == CRC || state == WRITE_TOKEN ||
                      state == WRITE_DATA || state == WRITE_CRC ||
                      state == WRITE_RESPONSE || state == WRITE_BUSY ||
                      state == WRITE_STATUS;
    reg [7:0] transmit_byte, written_byte;
    wire [31:0] half_period = ready ? DATA_HALF_PERIOD : INIT_HALF_PERIOD;
    assign sd_mosi = byte_active ? tx_shift[7] : 1'b1;
    assign busy = (state != IDLE && state != FAILED);
    // Antecede o proximo byte em um ciclo para a RAM sincrona.
    assign write_index = state == WRITE_DATA ? count[8:0] + {8'd0, byte_done} : 9'd0;

    function [15:0] crc16_byte;
        input [15:0] crc;
        input [7:0] value;
        integer i;
        reg [15:0] next_crc;
        begin
            next_crc = crc ^ {value, 8'd0};
            for (i = 0; i < 8; i = i + 1)
                next_crc = (next_crc << 1) ^ (next_crc[15] ? 16'h1021 : 16'd0);
            crc16_byte = next_crc;
        end
    endfunction

    always @* begin
        command_argument = 32'd0;
        command_crc = 8'h01;
        case (command_number)
            CMD0: command_crc = 8'h95;
            CMD8: begin
                command_argument = 32'h000001AA;
                command_crc = 8'h87;
            end
            CMD16: command_argument = 32'd512;
            CMD17, CMD24: command_argument = read_address;
            ACMD41: command_argument = v2_card ? 32'h40000000 : 32'd0;
            default: begin
            end
        endcase
    end

    always @* begin
        case (state)
            COMMAND: transmit_byte = command_shift[47:40];
            WRITE_TOKEN: transmit_byte = count == 0 ? 8'hFF : 8'hFE;
            WRITE_DATA: transmit_byte = write_data;
            WRITE_CRC: transmit_byte = count == 0 ? data_crc[15:8] : data_crc[7:0];
            default: transmit_byte = 8'hFF;
        endcase
    end

    // Transfer one byte in SPI mode 0, MSB first.
    always @(posedge clock) begin
        if (reset) begin
            sd_clk <= 1'b0;
            divider <= 32'd0;
            bit_index <= 3'd0;
            tx_shift <= 8'hFF;
            written_byte <= 8'hFF;
            rx_shift <= 8'd0;
            byte_active <= 1'b0;
            byte_done <= 1'b0;
        end else begin
            byte_done <= 1'b0;
            if (!byte_active) begin
                if (clock_byte && !byte_done) begin
                    tx_shift <= transmit_byte;
                    written_byte <= transmit_byte;
                    bit_index <= 3'd0;
                    byte_active <= 1'b1;
                end
            end else if (divider == half_period - 1) begin
                divider <= 32'd0;
                sd_clk <= ~sd_clk;
                if (!sd_clk) begin
                    rx_shift <= {rx_shift[6:0], sd_miso};
                end else if (bit_index == 3'd7) begin
                    byte_active <= 1'b0;
                    byte_done <= 1'b1;
                end else begin
                    bit_index <= bit_index + 3'd1;
                    tx_shift <= {tx_shift[6:0], 1'b1};
                end
            end else begin
                divider <= divider + 32'd1;
            end
        end
    end

    always @(posedge clock) begin
        if (reset) begin
            state <= POWERUP;
            after_gap <= FAILED;
            sd_cs <= 1'b1;
            ready <= 1'b0;
            data <= 8'd0;
            data_index <= 9'd0;
            data_valid <= 1'b0;
            done <= 1'b0;
            error <= 1'b0;
            command_number <= CMD0;
            command_shift <= 48'd0;
            read_address <= 32'd0;
            count <= 32'd0;
            init_attempt <= 32'd0;
            extra_response <= 32'd0;
            v2_card <= 1'b0;
            block_addressing <= 1'b0;
            transfer_failed <= 1'b0;
            data_crc <= 16'd0;
            crc_high <= 8'd0;
        end else begin
            data_valid <= 1'b0;
            done <= 1'b0;

            // All command boundaries include eight clocks with CS high.
            case (state)
                POWERUP: begin
                    if (count == POWERUP_CYCLES - 1) begin
                        count <= 32'd0;
                        state <= DUMMY;
                    end else begin
                        count <= count + 32'd1;
                    end
                end

                DUMMY: if (byte_done) begin
                    if (count == 32'd9)
                        state <= SELECT;
                    else
                        count <= count + 32'd1;
                end

                SELECT: begin
                    sd_cs <= 1'b0;
                    command_shift <= {2'b01, command_number, command_argument, command_crc};
                    count <= 32'd0;
                    state <= COMMAND;
                end

                COMMAND: if (byte_done) begin
                    command_shift <= {command_shift[39:0], 8'hFF};
                    if (count == 32'd5) begin
                        count <= 32'd0;
                        state <= RESPONSE;
                    end else begin
                        count <= count + 32'd1;
                    end
                end

                RESPONSE: if (byte_done) begin
                    if (!rx_shift[7]) begin
                        // Comandos com resposta adicional ou dados mantem CS baixo.
                        sd_cs <= 1'b1;
                        after_gap <= FAILED;
                        state <= GAP;
                        count <= 32'd0;
                        case (command_number)
                            CMD0: if (rx_shift == 8'h01) begin
                                command_number <= CMD8;
                                after_gap <= SELECT;
                            end
                            CMD8: begin
                                if (rx_shift == 8'h01) begin
                                    sd_cs <= 1'b0;
                                    state <= EXTRA;
                                end else if (rx_shift == 8'h05) begin
                                    command_number <= CMD55;
                                    after_gap <= SELECT;
                                end
                            end
                            CMD55: if (rx_shift == 8'h01) begin
                                command_number <= ACMD41;
                                after_gap <= SELECT;
                            end
                            ACMD41: begin
                                if (rx_shift == 8'h00) begin
                                    command_number <= CMD58;
                                    after_gap <= SELECT;
                                end else if (rx_shift == 8'h01 &&
                                             init_attempt < INIT_ATTEMPTS - 1) begin
                                    init_attempt <= init_attempt + 32'd1;
                                    command_number <= CMD55;
                                    after_gap <= SELECT;
                                end
                            end
                            CMD58: if (rx_shift == 8'h00) begin
                                sd_cs <= 1'b0;
                                state <= EXTRA;
                            end
                            CMD16: if (rx_shift == 8'h00)
                                after_gap <= IDLE;
                            CMD17: begin
                                if (rx_shift == 8'h00) begin
                                    sd_cs <= 1'b0;
                                    state <= TOKEN;
                                end else begin
                                    transfer_failed <= 1'b1;
                                    after_gap <= IDLE;
                                end
                            end
                            CMD24, CMD13: begin
                                if (rx_shift == 8'h00) begin
                                    sd_cs <= 1'b0;
                                    state <= command_number == CMD24 ? WRITE_TOKEN : WRITE_STATUS;
                                end else begin
                                    transfer_failed <= 1'b1;
                                    after_gap <= IDLE;
                                end
                            end
                            default: begin
                            end
                        endcase
                    end else if (count == 32'd7) begin
                        sd_cs <= 1'b1;
                        transfer_failed <= ready;
                        after_gap <= ready ? IDLE : FAILED;
                        state <= GAP;
                    end else begin
                        count <= count + 32'd1;
                    end
                end

                EXTRA: if (byte_done) begin
                    extra_response <= {extra_response[23:0], rx_shift};
                    if (count == 32'd3) begin
                        sd_cs <= 1'b1;
                        state <= GAP;
                        after_gap <= FAILED;
                        if (command_number == CMD8) begin
                            if ({extra_response[3:0], rx_shift} == 12'h1AA) begin
                                v2_card <= 1'b1;
                                command_number <= CMD55;
                                after_gap <= SELECT;
                            end
                        end else if (extra_response[23]) begin
                            block_addressing <= v2_card && extra_response[22];
                            command_number <= CMD16;
                            after_gap <= (v2_card && extra_response[22]) ? IDLE : SELECT;
                        end
                    end else begin
                        count <= count + 32'd1;
                    end
                end

                GAP: if (byte_done) begin
                    state <= after_gap;
                    if (after_gap == IDLE) begin
                        ready <= 1'b1;
                        done <= ready;
                        error <= transfer_failed;
                    end else if (after_gap == FAILED) begin
                        error <= 1'b1;
                    end
                end

                IDLE: if (read_start || write_start) begin
                    error <= 1'b0;
                    transfer_failed <= 1'b0;
                    if (!block_addressing && sector[31:23] != 9'd0) begin
                        done <= 1'b1;
                        error <= 1'b1;
                    end else begin
                        read_address <= block_addressing ? sector : {sector[22:0], 9'd0};
                        command_number <= read_start ? CMD17 : CMD24;
                        state <= SELECT;
                    end
                end

                TOKEN: if (byte_done) begin
                    if (rx_shift == 8'hFE) begin
                        count <= 32'd0;
                        data_crc <= 16'd0;
                        state <= PAYLOAD;
                    end else if (rx_shift != 8'hFF || count == TOKEN_TIMEOUT_BYTES - 1) begin
                        sd_cs <= 1'b1;
                        transfer_failed <= 1'b1;
                        after_gap <= IDLE;
                        state <= GAP;
                    end else begin
                        count <= count + 32'd1;
                    end
                end

                PAYLOAD: if (byte_done) begin
                    data <= rx_shift;
                    data_index <= count[8:0];
                    data_valid <= 1'b1;
                    data_crc <= crc16_byte(data_crc, rx_shift);
                    if (count == 32'd511) begin
                        count <= 32'd0;
                        state <= CRC;
                    end else begin
                        count <= count + 32'd1;
                    end
                end

                CRC: if (byte_done) begin
                    if (count == 32'd0) begin
                        crc_high <= rx_shift;
                        count <= 32'd1;
                    end else begin
                        transfer_failed <= ({crc_high, rx_shift} != data_crc);
                        sd_cs <= 1'b1;
                        after_gap <= IDLE;
                        state <= GAP;
                    end
                end

                // CMD24 envia token, setor e CRC, depois aguarda o cartao.
                WRITE_TOKEN: if (byte_done) begin
                    if (count == 0)
                        count <= 32'd1;
                    else begin
                        count <= 32'd0;
                        data_crc <= 16'd0;
                        state <= WRITE_DATA;
                    end
                end
                WRITE_DATA: if (byte_done) begin
                    data_crc <= crc16_byte(data_crc, written_byte);
                    if (count == 32'd511) begin
                        count <= 32'd0;
                        state <= WRITE_CRC;
                    end else
                        count <= count + 32'd1;
                end
                WRITE_CRC: if (byte_done) begin
                    if (count == 0)
                        count <= 32'd1;
                    else begin
                        count <= 32'd0;
                        state <= WRITE_RESPONSE;
                    end
                end
                WRITE_RESPONSE: if (byte_done) begin
                    if (rx_shift != 8'hFF || count == 32'd7) begin
                        transfer_failed <= rx_shift[4:0] != 5'b00101;
                        count <= 32'd0;
                        state <= WRITE_BUSY;
                    end else
                        count <= count + 32'd1;
                end
                WRITE_BUSY: if (byte_done) begin
                    if (rx_shift == 8'hFF || count == WRITE_TIMEOUT_BYTES - 1) begin
                        sd_cs <= 1'b1;
                        state <= GAP;
                        // CMD13 verifica erros de gravacao apos o fim do busy.
                        if (rx_shift == 8'hFF && !transfer_failed) begin
                            command_number <= CMD13;
                            after_gap <= SELECT;
                        end else begin
                            transfer_failed <= 1'b1;
                            after_gap <= IDLE;
                        end
                    end else
                        count <= count + 32'd1;
                end
                WRITE_STATUS: if (byte_done) begin
                    transfer_failed <= rx_shift != 8'd0;
                    sd_cs <= 1'b1;
                    after_gap <= IDLE;
                    state <= GAP;
                end

                FAILED: begin
                    // A reset starts a new initialization attempt.
                end

                default: state <= FAILED;
            endcase
        end
    end
endmodule
