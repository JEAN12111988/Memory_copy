module flash_controller #(
    parameter [31:0] IMAGE_BYTES = 32'h01800000,
    parameter integer POLL_CYCLES = 50000
)(
    input  wire CLOCK_50,
    input  wire program_start,
    input  wire clear_program,
    input  wire backup_start,
    input  wire source_failed,
    input  wire sector_ready,
    output reg  sector_next = 1'b0,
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
    localparam [2:0] IDLE = 3'd0, WAIT_DONE = 3'd1, REARM = 3'd2,
                     WAIT_SECTOR = 3'd3, POLL_DELAY = 3'd4, ADVANCE = 3'd5;
    localparam [3:0] JEDEC = 4'd0, INITIAL_STATUS = 4'd1, ADDRESS_MODE = 4'd2,
                     ADDRESS_STATUS = 4'd3, WRITE_ENABLE = 4'd4, WRITE_LATCH = 4'd5,
                     ERASE_BLOCK = 4'd6, PROGRAM_PAGE = 4'd7, WRITE_STATUS = 4'd8,
                     READ_PAGE = 4'd9;
    reg [2:0] state = IDLE;
    reg [3:0] operation = JEDEC;
    reg [31:0] address = 32'd0;
    reg [31:0] delay_count;
    reg [11:0] poll_count;
    reg [8:0] read_count;
    reg backup, mismatch, erase_busy_seen;
    reg [23:0] response;

    assign busy = state != IDLE;
    assign read_payload = operation == READ_PAGE;
    assign backup_valid = backup && read_payload && payload_valid;

    task transfer;
        input [3:0] next_operation;
        input [39:0] frame;
        input [11:0] last_bit;
        begin
            operation <= next_operation;
            spi_transmit <= frame;
            spi_last_bit_index <= last_bit;
            spi_enable <= 1'b1;
            state <= WAIT_DONE;
        end
    endtask

    task stop_with_error;
        begin
            failed <= 1'b1;
            state <= IDLE;
        end
    endtask

    task read_page;
        input [31:0] page_address;
        begin
            read_count <= 9'd0;
            mismatch <= 1'b0;
            transfer(READ_PAGE, {8'h03, page_address}, 12'd2087);
        end
    endtask

    always @(posedge CLOCK_50) begin
        sector_next <= 1'b0;
        if (read_payload && payload_valid) begin
            read_count <= read_count + 9'd1;
            if (spi_receive[7:0] != payload_data)
                mismatch <= 1'b1;
        end

        case (state)
            IDLE: if (clear_program || program_start || backup_start) begin
                backup <= backup_start;
                failed <= 1'b0;
                jedec_ok <= 1'b0;
                erase_ok <= 1'b0;
                program_ok <= 1'b0;
                verify_ok <= 1'b0;
                backup_ok <= 1'b0;
                image_page <= 1'b0;
                address <= 32'd0;
                if (!clear_program)
                    transfer(JEDEC, 40'h9F00000000, 12'd31);
            end

            WAIT_DONE: if (done) begin
                response <= spi_receive[23:0];
                spi_enable <= 1'b0;
                state <= REARM;
            end

            REARM: if (!done) case (operation)
                JEDEC: if (response == 24'hEF4019) begin
                    jedec_ok <= 1'b1;
                    transfer(INITIAL_STATUS, 40'h0500000000, 12'd15);
                end else
                    stop_with_error;
                INITIAL_STATUS: if (!response[0])
                    transfer(ADDRESS_MODE, 40'hB700000000, 12'd7);
                else
                    stop_with_error;
                ADDRESS_MODE: transfer(ADDRESS_STATUS, 40'h1500000000, 12'd15);
                ADDRESS_STATUS: if (!response[0])
                    stop_with_error;
                else if (backup)
                    read_page(32'd0);
                else
                    transfer(WRITE_ENABLE, 40'h0600000000, 12'd7);

                WRITE_ENABLE: transfer(WRITE_LATCH, 40'h0500000000, 12'd15);
                WRITE_LATCH: if (response[1:0] != 2'b10)
                    stop_with_error;
                else if (erase_ok)
                    transfer(PROGRAM_PAGE, {8'h02, address}, 12'd2087);
                else
                    transfer(ERASE_BLOCK, {8'hD8, address}, 12'd39);
                ERASE_BLOCK, PROGRAM_PAGE: begin
                    poll_count <= 12'd0;
                    erase_busy_seen <= 1'b0;
                    transfer(WRITE_STATUS, 40'h0500000000, 12'd15);
                end
                WRITE_STATUS: if (response[0]) begin
                    if (poll_count == (erase_ok ? 12'd10 : 12'd2200))
                        stop_with_error;
                    else begin
                        erase_busy_seen <= 1'b1;
                        poll_count <= poll_count + 12'd1;
                        delay_count <= 32'd0;
                        state <= POLL_DELAY;
                    end
                end else if (response[1] || (!erase_ok && !erase_busy_seen))
                    stop_with_error;
                else if (!erase_ok) begin
                    if (address == IMAGE_BYTES - 32'd65536) begin
                        erase_ok <= 1'b1;
                        address <= 32'd0;
                        state <= WAIT_SECTOR;
                    end else begin
                        address <= address + 32'd65536;
                        transfer(WRITE_ENABLE, 40'h0600000000, 12'd7);
                    end
                end else if (!image_page) begin
                    image_page <= 1'b1;
                    address <= address + 32'd256;
                    transfer(WRITE_ENABLE, 40'h0600000000, 12'd7);
                end else begin
                    image_page <= 1'b0;
                    address <= address - 32'd256;
                    read_page(address - 32'd256);
                end

                READ_PAGE: if (read_count != 9'd256 || (!backup && mismatch))
                    stop_with_error;
                else if (!image_page) begin
                    image_page <= 1'b1;
                    address <= address + 32'd256;
                    read_page(address + 32'd256);
                end else if (backup) begin
                    backup_ok <= 1'b1;
                    state <= IDLE;
                end else begin
                    sector_next <= 1'b1;
                    if (address == IMAGE_BYTES - 32'd256) begin
                        program_ok <= 1'b1;
                        verify_ok <= 1'b1;
                        state <= IDLE;
                    end else begin
                        image_page <= 1'b0;
                        address <= address + 32'd256;
                        state <= ADVANCE;
                    end
                end
                default: stop_with_error;
            endcase

            // Give the loader one clock to release the acknowledged buffer.
            ADVANCE: state <= WAIT_SECTOR;
            WAIT_SECTOR: if (source_failed)
                stop_with_error;
            else if (sector_ready)
                transfer(WRITE_ENABLE, 40'h0600000000, 12'd7);
            POLL_DELAY: if (delay_count == POLL_CYCLES - 1)
                transfer(WRITE_STATUS, 40'h0500000000, 12'd15);
            else
                delay_count <= delay_count + 32'd1;
            default: state <= IDLE;
        endcase
    end
endmodule
