`timescale 1ns/1ps
module top_tb;
    parameter integer CORRUPT_BYTE = -1;

    parameter integer PROGRAM_FAULT = 0;
    parameter integer BACKUP_TEST = 0;
    localparam integer BLINK_HALF_CYCLES = 16;
    reg CLOCK_50 = 1'b0;
    reg [2:0] switches = 3'b000;
    reg write_protect_n = 1'b1;
    reg MISO = 1'b0;
    wire MOSI, CS, CLK;
    wire [7:0] leds;
    reg [23:0] response;
    reg [7:0] flash_data [0:511];
    reg [2087:0] frame;
    integer flash_read_addr = -1;
    integer read_byte, expected_edges, edges, index, poll;
    reg corrupt_readback = 1'b0;

    top #(.BLINK_HALF_CYCLES(BLINK_HALF_CYCLES)) dut (
        .CLOCK_50(CLOCK_50), .SW0(switches[0]), .SW1(switches[1]), .SW2(switches[2]),
        .MISO(MISO), .MOSI(MOSI), .CS(CS), .CLK(CLK), .SD_DAT0(1'b1), .SD_WP_N(write_protect_n),
        .LEDG_0(leds[0]), .LEDG_1(leds[1]), .LEDG_2(leds[2]), .LEDG_3(leds[3]),
        .LEDG_4(leds[4]), .LEDG_5(leds[5]), .LEDG_6(leds[6]), .LEDG_7(leds[7])
    );

    defparam dut.u_spi.STARTUP_CYCLES = 10;
    defparam dut.u_spi.HALF_PERIOD = 2;
    defparam dut.u_flash_controller.POLL_CYCLES = 8;
    defparam dut.u_sd_reader.POWERUP_CYCLES = 2;
    defparam dut.u_sd_reader.INIT_HALF_PERIOD = 2;
    always #10 CLOCK_50 = ~CLOCK_50;

    function [7:0] pattern;
        input [8:0] address;
        begin
            pattern = address[7:0] ^ {address[8], 7'h53};
        end
    endfunction

    always @(negedge CS) begin
        edges = 0;
        frame = 2088'd0;
    end
    always @(posedge CLK) begin
        if (CS !== 1'b0)
            $fatal(1, "CLK toggled while the flash was deselected");
        frame = {frame[2086:0], MOSI};
        edges = edges + 1;
    end
    always @(negedge CLK) begin
        if (!CS && flash_read_addr >= 0 && edges >= 40 && edges < 2088) begin
            read_byte = flash_read_addr + (edges - 40) / 8;
            MISO = flash_data[read_byte][7 - (edges - 40) % 8];
            if (corrupt_readback && read_byte == CORRUPT_BYTE && edges % 8 == 7)
                MISO = ~MISO;
        end else if (!CS && edges >= 8 && edges < expected_edges)
            MISO = response[expected_edges - 1 - edges];
    end

    task expect_transfer;
        input integer length;
        input [31:0] expected_mosi;
        input [23:0] value;
        begin
            expected_edges = length;
            response = value;
            @(negedge CS);
            @(posedge CS);
            if (edges != length || (length <= 32 && frame[31:0] !== expected_mosi))
                $fatal(1, "Unexpected SPI frame, length=%0d tail=%h expected length=%0d tail=%h",
                       edges, frame[31:0], length, expected_mosi);
            repeat (5) @(negedge CLOCK_50);
        end
    endtask

    task expect_page;
        input [31:0] address;
        begin
            expect_transfer(2088, 32'd0, 24'd0);
            if (frame[2087:2048] !== {8'h02, address})
                $fatal(1, "Wrong Page Program header");
            for (index = 0; index < 256; index = index + 1) begin
                flash_data[address[8:0] + index] = frame[2047-index*8 -: 8];
                if (flash_data[address[8:0] + index] !== pattern(address + index))
                    $fatal(1, "Wrong flash data at byte %0d", address + index);
            end
        end
    endtask

    task expect_readback;
        input [31:0] address;
        begin
            flash_read_addr = address[8:0];
            expected_edges = 2088;
            @(negedge CS);
            @(posedge CS);
            if (edges != 2088 || frame[2087:2048] !== {8'h03, address} || leds[4])
                $fatal(1, "Wrong Read Data frame or premature success");
            flash_read_addr = -1;
        end
    endtask

    task expect_idle_bus;
        begin
            repeat (40) begin
                @(negedge CLOCK_50);
                if (CS !== 1'b1 || CLK !== 1'b0)
                    $fatal(1, "Unexpected flash transfer");
            end
        end
    endtask

    task check_blink;
        input integer led_index;
        begin
            wait (!leds[led_index]);
            while (!leds[led_index]) @(negedge CLOCK_50);
            repeat (BLINK_HALF_CYCLES - 1) begin
                @(negedge CLOCK_50);
                if (!leds[led_index])
                    $fatal(1, "LED %0d blink pulse ended early", led_index);
            end
            @(negedge CLOCK_50);
            if (leds[led_index])
                $fatal(1, "LED %0d did not blink", led_index);
        end
    endtask

    task stop_test;
        begin
            $display("PASS: flash fault=%0d corrupt byte=%0d backup=%0d",
                     PROGRAM_FAULT, CORRUPT_BYTE, BACKUP_TEST);
            $finish;
        end
    endtask

    task expect_program_error;
        begin
            check_blink(4);
            expect_idle_bus;
            stop_test;
        end
    endtask

    task program_sector;
        input [31:0] address;
        begin
            expect_transfer(8, 32'h06, 24'd0);
            expect_transfer(16, 32'h0500, PROGRAM_FAULT == 2 ? 24'd0 : 24'd2);
            if (PROGRAM_FAULT == 2)
                expect_program_error;
            expect_page(address);
            if (PROGRAM_FAULT == 3) begin
                for (poll = 0; poll < 11; poll = poll + 1)
                    expect_transfer(16, 32'h0500, 24'd3);
                expect_program_error;
            end
            expect_transfer(16, 32'h0500, PROGRAM_FAULT == 4 ? 24'd2 : 24'd0);
            if (PROGRAM_FAULT == 4)
                expect_program_error;
            expect_transfer(8, 32'h06, 24'd0);
            expect_transfer(16, 32'h0500, 24'd2);
            expect_page(address + 32'd256);
            expect_transfer(16, 32'h0500, 24'd0);
            if (leds[4:3] !== 2'b00)
                $fatal(1, "Premature success before verification");
            expect_readback(address);
            if (CORRUPT_BYTE >= 0 && CORRUPT_BYTE < 256)
                expect_program_error;
            expect_readback(address + 32'd256);
            if (CORRUPT_BYTE >= 256)
                expect_program_error;
        end
    endtask

    task run_program;
        integer block;
        begin
            switches = 3'b010;
            wait (dut.copy_start);
            force dut.loader_busy = 1'b1;
            force dut.loader_failed = 1'b0;
            force dut.sector_ready = 1'b0;
            expect_idle_bus;
            for (index = 0; index < 512; index = index + 1)
                dut.u_sd_image_loader.image_ram[index] = pattern(index[8:0]);
            force dut.copy_valid = 1'b1;
            @(negedge CLOCK_50);
            force dut.copy_valid = 1'b0;
            expect_transfer(32, 32'h9F000000, PROGRAM_FAULT == 5 ? 24'hFFFFFF : 24'hEF4019);
            if (PROGRAM_FAULT == 5)
                expect_program_error;
            expect_transfer(16, 32'h0500, 24'd0);
            expect_transfer(8, 32'hB7, 24'd0);
            expect_transfer(16, 32'h1500, PROGRAM_FAULT == 1 ? 24'd0 : 24'd1);
            if (PROGRAM_FAULT == 1)
                expect_program_error;
            for (block = 0; block < 384; block = block + 1) begin
                expect_transfer(8, 32'h06, 24'd0);
                expect_transfer(16, 32'h0500, PROGRAM_FAULT == 6 ? 24'd0 : 24'd2);
                if (PROGRAM_FAULT == 6)
                    expect_program_error;
                expect_transfer(40, 32'd0, 24'd0);
                if (frame[39:0] !== {8'hD8, (block * 32'd65536)})
                    $fatal(1, "Wrong erase range at block %0d", block);
                if (PROGRAM_FAULT == 7) begin
                    expect_transfer(16, 32'h0500, 24'd0);
                    expect_program_error;
                end
                expect_transfer(16, 32'h0500, 24'd3);
                if (leds[2])
                    $fatal(1, "Erase success while flash is busy");
                expect_transfer(16, 32'h0500, 24'd0);
            end
            if (!leds[2])
                $fatal(1, "Erase completion missing");
            if (PROGRAM_FAULT == 8) begin
                force dut.loader_failed = 1'b1;
                expect_program_error;
            end

            // Exercise the real SPI frames and natural increment across 16 MiB.
            // Skip intervening sectors to keep runtime small.
            dut.u_flash_controller.address = 32'h00FFFE00;
            corrupt_readback = CORRUPT_BYTE >= 0;
            force dut.sector_ready = 1'b1;
            program_sector(32'h00FFFE00);
            program_sector(32'h01000000);
            force dut.sector_ready = 1'b0;
            wait (dut.sector_next);
            @(negedge CLOCK_50);
            dut.u_flash_controller.address = 32'h017FFE00;
            force dut.sector_ready = 1'b1;
            program_sector(32'h017FFE00);
            repeat (5) @(negedge CLOCK_50);
            repeat (4 * BLINK_HALF_CYCLES) begin
                @(negedge CLOCK_50);
                if (leds !== 8'h1E)
                    $fatal(1, "Successful verification did not light LEDG_3 and LEDG_4");
            end
            expect_idle_bus;
        end
    endtask

    task run_backup;
        begin
            force dut.u_sd_image_loader.image_missing = 1'b1;
            write_protect_n = BACKUP_TEST != 3;
            repeat (5) @(negedge CLOCK_50);
            for (index = 0; index < 512; index = index + 1)
                flash_data[index] = pattern(index[8:0]);

            switches = 3'b100;
            if (BACKUP_TEST == 3) begin
                check_blink(7);
                expect_idle_bus;
                stop_test;
            end
            expect_transfer(32, 32'h9F000000, 24'hEF4019);
            if (leds !== 8'h20)
                $fatal(1, "Wrong backup LED after JEDEC");
            expect_transfer(16, 32'h0500, BACKUP_TEST == 4 ? 24'd1 : 24'd0);
            if (BACKUP_TEST == 4) begin
                check_blink(7);
                expect_idle_bus;
                stop_test;
            end
            expect_transfer(8, 32'hB7, 24'd0);
            expect_transfer(16, 32'h1500, 24'd1);
            expect_readback(32'h00000000);
            expect_readback(32'h00000100);
            @(posedge dut.save_start);
            #1;
            if (leds !== 8'h60)
                $fatal(1, "Save did not start after the flash read");
            for (index = 0; index < 512; index = index + 1)
                if (dut.u_sd_image_loader.image_ram[index] !== flash_data[index])
                    $fatal(1, "Backup RAM mismatch at byte %0d", index);
            // Simula o resultado da gravacao do cartao testada separadamente.
            if (BACKUP_TEST == 1) begin
                force dut.u_sd_image_loader.save_ok = 1'b1;
                force dut.u_sd_image_loader.image_ok = 1'b1;
            end else
                force dut.u_sd_image_loader.save_ok = 1'b0;
            @(negedge CLOCK_50);
            force dut.loader_busy = 1'b0;
            repeat (3) @(negedge CLOCK_50);
            if (BACKUP_TEST == 1) begin
                if (leds !== 8'hE1)
                    $fatal(1, "Backup did not light LEDG_7 and LEDG_0");
            end else
                check_blink(7);
            expect_idle_bus;
        end
    endtask

    initial begin
        repeat (140) @(negedge CLOCK_50);
        switches = 3'b010;
        wait (dut.copy_start);
        wait (dut.loader_busy);
        wait (!dut.loader_busy);
        check_blink(4);
        expect_idle_bus;
        switches = 3'b000;
        repeat (5) @(negedge CLOCK_50);
        switches = 3'b001;
        wait (dut.scan_start);
        expect_idle_bus;
        wait (dut.u_sd_flash_workflow.phase == 3'd0);
        if (dut.image_missing || dut.image_ok || !dut.scan_failed)
            $fatal(1, "An unreadable card was treated as an empty volume");
        switches = 3'b100;
        expect_idle_bus;
        switches = 3'b000;
        repeat (5) @(negedge CLOCK_50);

        // Os testes seguintes injetam a conclusao da busca do cartao.
        force dut.scan_failed = 1'b0;
        if (BACKUP_TEST == 0)
            run_program;
        else
            run_backup;
        stop_test;
    end

    initial begin
        #30000000;
        $fatal(1, "Flash simulation timeout at phase %0d, operation %0d",
               dut.u_sd_flash_workflow.phase, dut.u_flash_controller.operation);
    end
endmodule
