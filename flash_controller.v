module flash_controller (
    input  wire CLOCK_50,
    input  wire program_start,
    input  wire backup_start,
    input  wire done,
    input  wire [31:0] spi_receive,
    input  wire payload_valid,
    input  wire [7:0] payload_data,
    output wire read_payload,
    output wire backup_valid,
    output wire busy,
    output reg  spi_enable = 1'b0,
    output reg  [39:0] spi_transmit = 40'd0,
    output reg  [11:0] spi_last_bit_index = 12'd0,
    output reg  image_page = 1'b0,
    output reg  jedec_ok = 1'b0,
    output reg  erase_ok = 1'b0,
    output reg  program_ok = 1'b0,
    output reg  verify_ok = 1'b0,
    output reg  backup_ok = 1'b0,
    output reg  failed = 1'b0
);
    localparam [1:0] IDLE = 2'd0, WAIT_DONE = 2'd1, REARM = 2'd2;
    localparam [3:0] READ_JEDEC = 4'd0, ERASE_ENABLE = 4'd1,
                     CHIP_ERASE = 4'd2, ERASE_STATUS = 4'd3,
                     ENTER_ADDRESS_MODE = 4'd4, ADDRESS_STATUS = 4'd5,
                     PROGRAM_ENABLE = 4'd6, PAGE_PROGRAM = 4'd7,
                     PROGRAM_STATUS = 4'd8, PROGRAM_LATCH_STATUS = 4'd9,
                     PAGE_READ = 4'd10, ERASE_LATCH_STATUS = 4'd11, BACKUP_STATUS = 4'd12;

    // Consultas a cada 10 ms. Aguarda ate cerca de 10 min pelo chip inteiro
    // e 1 s por pagina. Permite uma nova tentativa apos erro de verificacao.
    localparam [15:0] LAST_ERASE_POLL = 16'd59999, LAST_PROGRAM_POLL = 16'd99;
    reg [1:0] state = IDLE;
    reg [3:0] operation = READ_JEDEC;
    reg backup = 1'b0;
    reg retried = 1'b0;
    reg erase_busy_seen = 1'b0;
    reg [1:0] flash_status = 2'b00; // {WEL, BUSY}
    reg address_mode_ok = 1'b0;
    reg verify_mismatch = 1'b0;
    reg [15:0] source_crc = 16'd0, flash_crc = 16'd0;
    reg [15:0] poll_count = 16'd0;

    assign busy = state != IDLE;
    assign read_payload = operation == PAGE_READ;
    assign backup_valid = backup && read_payload && payload_valid;

    function [15:0] crc16_byte;
        input [15:0] crc;
        input [7:0] value;
        integer bit_index;
        reg [15:0] next_crc;
        begin
            next_crc = crc ^ {value, 8'd0};
            for (bit_index = 0; bit_index < 8; bit_index = bit_index + 1)
                next_crc = (next_crc << 1) ^ (next_crc[15] ? 16'h1021 : 16'd0);
            crc16_byte = next_crc;
        end
    endfunction

    task start_transfer;
        input [3:0] next_operation;
        input [39:0] transmit;
        input [11:0] last_bit;
        begin
            operation <= next_operation;
            spi_transmit <= transmit;
            spi_last_bit_index <= last_bit;
            spi_enable <= 1'b1;
            state <= WAIT_DONE;
        end
    endtask

    task start_erase;
        begin
            erase_ok <= 1'b0;
            program_ok <= 1'b0;
            erase_busy_seen <= 1'b0;
            image_page <= 1'b0;
            verify_mismatch <= 1'b0;
            source_crc <= 16'd0;
            flash_crc <= 16'd0;
            start_transfer(ERASE_ENABLE, 40'h0600000000, 12'd7);
        end
    endtask

    task stop_with_error;
        begin
            failed <= 1'b1;
            state <= IDLE;
        end
    endtask

    always @(posedge CLOCK_50) begin
        // Confere tanto o CRC-16/XMODEM quanto cada byte da releitura.
        if (payload_valid && read_payload && !backup) begin
            source_crc <= crc16_byte(source_crc, payload_data);
            flash_crc <= crc16_byte(flash_crc, spi_receive[7:0]);
            if (spi_receive[7:0] != payload_data)
                verify_mismatch <= 1'b1;
        end

        case (state)
            IDLE: if (program_start || backup_start) begin
                backup <= backup_start;
                failed <= 1'b0;
                retried <= 1'b0;
                jedec_ok <= 1'b0;
                erase_ok <= 1'b0;
                program_ok <= 1'b0;
                verify_ok <= 1'b0;
                backup_ok <= 1'b0;
                image_page <= 1'b0;
                start_transfer(READ_JEDEC, 40'h9F00000000, 12'd31);
            end

            WAIT_DONE: if (done) begin
                case (operation)
                    READ_JEDEC: jedec_ok <= spi_receive[23:0] == 24'hEF4019;
                    ADDRESS_STATUS: address_mode_ok <= spi_receive[0];
                    ERASE_LATCH_STATUS, ERASE_STATUS, PROGRAM_LATCH_STATUS, PROGRAM_STATUS, BACKUP_STATUS: begin
                        flash_status <= spi_receive[1:0];
                        if (operation == ERASE_STATUS && spi_receive[0])
                            erase_busy_seen <= 1'b1;
                    end
                    default: begin end
                endcase
                spi_enable <= 1'b0;
                state <= REARM;
            end

            REARM: if (!done) begin
                case (operation)
                    READ_JEDEC: begin
                        if (!jedec_ok)
                            stop_with_error;
                        else if (backup)
                            start_transfer(BACKUP_STATUS, 40'h0500000000, 12'd15);
                        else
                            start_erase;
                    end
                    ERASE_ENABLE: start_transfer(ERASE_LATCH_STATUS, 40'h0500000000, 12'd15);
                    ERASE_LATCH_STATUS: begin
                        if (flash_status == 2'b10)
                            start_transfer(CHIP_ERASE, 40'hC700000000, 12'd7);
                        else
                            stop_with_error;
                    end
                    CHIP_ERASE: begin
                        poll_count <= 16'd0;
                        start_transfer(ERASE_STATUS, 40'h0500000000, 12'd15);
                    end
                    ERASE_STATUS: begin
                        if (flash_status[0] && poll_count != LAST_ERASE_POLL) begin
                            poll_count <= poll_count + 16'd1;
                            start_transfer(ERASE_STATUS, 40'h0500000000, 12'd15);
                        end else if (erase_busy_seen && flash_status == 2'b00) begin
                            erase_ok <= 1'b1;
                            start_transfer(ENTER_ADDRESS_MODE, 40'hB700000000, 12'd7);
                        end else
                            stop_with_error;
                    end
                    BACKUP_STATUS: begin
                        if (flash_status[0])
                            stop_with_error;
                        else
                            start_transfer(ENTER_ADDRESS_MODE, 40'hB700000000, 12'd7);
                    end
                    ENTER_ADDRESS_MODE: start_transfer(ADDRESS_STATUS, 40'h1500000000, 12'd15);
                    ADDRESS_STATUS: begin
                        if (!address_mode_ok)
                            stop_with_error;
                        else if (backup)
                            start_transfer(PAGE_READ, 40'h0300000000, 12'd2087);
                        else
                            start_transfer(PROGRAM_ENABLE, 40'h0600000000, 12'd7);
                    end
                    PROGRAM_ENABLE: start_transfer(PROGRAM_LATCH_STATUS, 40'h0500000000, 12'd15);
                    PROGRAM_LATCH_STATUS: begin
                        if (flash_status == 2'b10)
                            start_transfer(PAGE_PROGRAM,
                                {8'h02, 23'd0, image_page, 8'd0}, 12'd2087);
                        else
                            stop_with_error;
                    end
                    PAGE_PROGRAM: begin
                        poll_count <= 16'd0;
                        start_transfer(PROGRAM_STATUS, 40'h0500000000, 12'd15);
                    end
                    PROGRAM_STATUS: begin
                        if (flash_status[0] && poll_count != LAST_PROGRAM_POLL) begin
                            poll_count <= poll_count + 16'd1;
                            start_transfer(PROGRAM_STATUS, 40'h0500000000, 12'd15);
                        end else if (flash_status != 2'b00)
                            stop_with_error;
                        else if (!image_page) begin
                            image_page <= 1'b1;
                            start_transfer(PROGRAM_ENABLE, 40'h0600000000, 12'd7);
                        end else begin
                            program_ok <= 1'b1;
                            image_page <= 1'b0;
                            start_transfer(PAGE_READ, 40'h0300000000, 12'd2087);
                        end
                    end
                    PAGE_READ: begin
                        if (!image_page) begin
                            image_page <= 1'b1;
                            start_transfer(PAGE_READ, 40'h0300000100, 12'd2087);
                        end else if (backup) begin
                            backup_ok <= 1'b1;
                            state <= IDLE;
                        end else if (!verify_mismatch && source_crc == flash_crc) begin
                            verify_ok <= 1'b1;
                            state <= IDLE;
                        end else if (!retried) begin
                            retried <= 1'b1;
                            start_erase;
                        end else
                            stop_with_error;
                    end
                    default: stop_with_error;
                endcase
            end

            default: state <= IDLE;
        endcase
    end
endmodule
