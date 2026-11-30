`timescale 1ns/1ps
module sd_reader_tb;
    parameter BLOCK_ADDRESSING = 1;
    reg clock = 1'b0;
    reg reset = 1'b1;
    reg read_start = 1'b0;
    reg write_start = 1'b0;
    reg [31:0] sector = 32'd7;
    reg sd_miso = 1'b1;
    wire sd_mosi, sd_clk, sd_cs, ready, busy, data_valid, done, error;
    wire [7:0] data;
    wire [8:0] data_index;
    wire [8:0] write_index;
    reg [7:0] write_data;

    integer startup_clocks = 0;
    integer received = 0;
    integer i;
    reg [15:0] crc;

    sd_reader #(
        .INIT_HALF_PERIOD(2), .DATA_HALF_PERIOD(2), .POWERUP_CYCLES(2)
    ) dut (
        .clock(clock), .reset(reset), .read_start(read_start), .sector(sector),
        .sd_miso(sd_miso), .sd_mosi(sd_mosi), .sd_clk(sd_clk), .sd_cs(sd_cs),
        .ready(ready), .busy(busy), .data(data), .data_index(data_index),
        .data_valid(data_valid), .done(done), .error(error),
        .write_start(write_start), .write_data(write_data), .write_index(write_index)
    );

    always #10 clock = ~clock;
    always @(posedge clock)
        write_data <= write_index[7:0] ^ {write_index[8], 7'h53};
    always @(posedge sd_clk)
        if (sd_cs)
            startup_clocks = startup_clocks + 1;

    always @(negedge clock)
        if (data_valid) begin
            if (received >= 512 || data_index !== received[8:0] ||
                data !== received[7:0])
                $fatal(1, "Unexpected payload at byte %0d", received);
            received = received + 1;
        end

    task expect_command;
        input [47:0] expected;
        reg [47:0] frame;
        integer bit_number;
        begin
            @(negedge sd_cs);
            frame = 48'd0;
            for (bit_number = 0; bit_number < 48; bit_number = bit_number + 1) begin
                @(posedge sd_clk);
                frame = {frame[46:0], sd_mosi};
                @(negedge sd_clk);
            end
            if (frame !== expected)
                $fatal(1, "Expected %h, got %h", expected, frame);
        end
    endtask

    task expect_byte;
        input [7:0] expected;
        reg [7:0] actual;
        integer bit_number;
        begin
            actual = 8'd0;
            for (bit_number = 0; bit_number < 8; bit_number = bit_number + 1) begin
                @(posedge sd_clk);
                if (sd_cs)
                    $fatal(1, "CS released while sending data");
                actual = {actual[6:0], sd_mosi};
                @(negedge sd_clk);
            end
            if (actual !== expected)
                $fatal(1, "Expected write byte %h, got %h", expected, actual);
        end
    endtask

    task receive_sector;
        input [7:0] token;
        input [7:0] status;
        reg [7:0] expected_data;
        begin
            @(negedge clock);
            write_start = 1'b1;
            @(negedge clock);
            write_start = 1'b0;
            expect_command(BLOCK_ADDRESSING ? 48'h580000000701 : 48'h5800000E0001);
            send_byte(8'h00);
            expect_byte(8'hFF);
            expect_byte(8'hFE);
            crc = 16'd0;
            for (i = 0; i < 512; i = i + 1) begin
                expected_data = i[7:0] ^ {i[8], 7'h53};
                expect_byte(expected_data);
                crc = crc_byte(crc, expected_data);
            end
            expect_byte(crc[15:8]);
            expect_byte(crc[7:0]);
            send_byte(token);
            send_byte(8'h00);
            send_byte(8'h00);
            send_byte(8'hFF);
            if (token == 8'h05) begin
                expect_command(48'h4D0000000001);
                send_byte(8'h00);
                send_byte(status);
            end
            @(posedge done);
            #1;
            if (error !== (token != 8'h05 || status != 0) || busy || !sd_cs)
                $fatal(1, "Unexpected write result");
        end
    endtask

    task send_byte;
        input [7:0] value;
        integer bit_number;
        begin
            for (bit_number = 7; bit_number >= 0; bit_number = bit_number - 1) begin
                sd_miso = value[bit_number];
                @(negedge sd_clk);
                if (sd_cs)
                    $fatal(1, "CS released during card response");
            end
            sd_miso = 1'b1;
        end
    endtask

    function [15:0] crc_byte;
        input [15:0] seed;
        input [7:0] value;
        integer bit_number;
        reg [15:0] result;
        reg feedback;
        begin
            result = seed;
            for (bit_number = 7; bit_number >= 0; bit_number = bit_number - 1) begin
                feedback = result[15] ^ value[bit_number];
                result = {result[14:0], 1'b0};
                if (feedback)
                    result = result ^ 16'h1021;
            end
            crc_byte = result;
        end
    endfunction

    task request_sector;
        begin
            @(negedge clock);
            received = 0;
            read_start = 1'b1;
            @(negedge clock);
            read_start = 1'b0;
        end
    endtask

    task send_sector;
        input corrupt_crc;
        begin
            expect_command(BLOCK_ADDRESSING ? 48'h510000000701 : 48'h5100000E0001);
            send_byte(8'hFF);
            send_byte(8'h00);
            send_byte(8'hFF);
            send_byte(8'hFE);
            crc = 16'd0;
            for (i = 0; i < 512; i = i + 1) begin
                send_byte(i[7:0]);
                crc = crc_byte(crc, i[7:0]);
            end
            send_byte(crc[15:8]);
            send_byte(crc[7:0] ^ {7'd0, corrupt_crc});
            @(posedge done);
            #1;
            if (received != 512 || error !== corrupt_crc || busy || !sd_cs)
                $fatal(1, "Unexpected sector result");
        end
    endtask

    initial begin
        repeat (3) @(negedge clock);
        reset = 1'b0;
        expect_command(48'h400000000095);
        if (startup_clocks < 74)
            $fatal(1, "Insufficient startup clocks");
        send_byte(8'h01);
        expect_command(48'h48000001AA87);
        send_byte(8'h01);
        send_byte(8'h00);
        send_byte(8'h00);
        send_byte(8'h01);
        send_byte(8'hAA);
        expect_command(48'h770000000001);
        send_byte(8'h01);
        expect_command(48'h694000000001);
        send_byte(8'h01);
        expect_command(48'h770000000001);
        send_byte(8'h01);
        expect_command(48'h694000000001);
        send_byte(8'h00);
        expect_command(48'h7A0000000001);
        send_byte(8'h00);
        send_byte(BLOCK_ADDRESSING ? 8'hC0 : 8'h80);
        send_byte(8'hFF);
        send_byte(8'h80);
        send_byte(8'h00);
        if (!BLOCK_ADDRESSING) begin
            expect_command(48'h500000020001);
            send_byte(8'h00);
        end
        @(posedge ready);
        request_sector;
        send_sector(1'b1);
        request_sector;
        send_sector(1'b0);
        receive_sector(8'h0B, 8'd0);
        receive_sector(8'h05, 8'h20);
        receive_sector(8'h05, 8'd0);
        $display("PASS: SD initialization, sector read/write, CRC and rejection (CCS=%0d)",
                 BLOCK_ADDRESSING);
        $finish;
    end

    initial begin
        #6000000;
        $fatal(1, "Timeout");
    end
endmodule
