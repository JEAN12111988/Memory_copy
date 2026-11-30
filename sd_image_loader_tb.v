`timescale 1ns/1ps
module sd_image_loader_tb;
    parameter FAT32 = 1;
    parameter IMAGE_READ_ERROR = 0;
    // 1: sucesso, 2: nome ja existe, 3: erro de escrita, 4: releitura divergente,
    // 5: FATs divergentes, 6: marcador no fim do setor, 7: FAT32 ativa.
    parameter BACKUP_TEST = 0;
    localparam integer VOLUME = FAT32 ? 100 : 0;
    localparam integer FAT_SECTORS = FAT32 ? 600 : 32;
    localparam integer FAT_START = VOLUME + (FAT32 ? 32 : 1);
    localparam integer ACTIVE_FAT = FAT_START + (FAT32 && BACKUP_TEST == 7 ? FAT_SECTORS : 0);
    localparam integer ROOT = FAT_START + 2 * FAT_SECTORS;
    localparam integer DATA = ROOT + (FAT32 ? 0 : 2);
    localparam integer FREE_CLUSTER = FAT32 ? 3 : 2;
    localparam integer FREE_SECTOR = DATA + FREE_CLUSTER - 2;
    localparam integer ENTRY_BYTES = FAT32 ? 4 : 2;
    localparam integer FIRST_SLOT = BACKUP_TEST == 6 ? 480 : 32;
    localparam [87:0] FILENAME = "IMAGE   BIN";

    reg clock = 1'b0;
    reg reset = 1'b1;
    reg scan_start = 1'b0, save_start = 1'b0;
    reg sd_busy = 1'b0, sd_error = 1'b0;
    reg [7:0] sd_data = 8'd0;
    reg [8:0] sd_index = 9'd0, sd_write_index = 9'd0;
    reg sd_valid = 1'b0, sd_done = 1'b0;
    reg [8:0] image_addr = 9'd0;
    reg backup_valid = 1'b0;
    reg [7:0] backup_data;
    wire [7:0] image_data, sd_write_data;
    wire read_start, write_start, image_ok, image_missing, save_ok, failed, busy;
    wire [31:0] sector;
    reg [7:0] contents [0:511];
    reg [7:0] written [0:511];
    integer index;

    sd_image_loader dut (
        .clock(clock), .reset(reset), .scan_start(scan_start), .save_start(save_start),
        .sd_ready(1'b1), .sd_busy(sd_busy), .sd_data(sd_data), .sd_index(sd_index),
        .sd_valid(sd_valid), .sd_done(sd_done), .sd_error(sd_error), .sd_writable(1'b1),
        .read_start(read_start), .write_start(write_start), .sector(sector),
        .sd_write_index(sd_write_index), .sd_write_data(sd_write_data), .image_addr(image_addr),
        .backup_valid(backup_valid), .backup_data(backup_data), .image_data(image_data),
        .image_ok(image_ok), .image_missing(image_missing), .save_ok(save_ok), .failed(failed), .busy(busy)
    );
    always #10 clock = ~clock;

    function [7:0] pattern;
        input [8:0] address;
        begin
            pattern = address[7:0] ^ {address[8], 7'h53};
        end
    endfunction

    task clear_sector;
        integer i;
        begin
            for (i = 0; i < 512; i = i + 1)
                contents[i] = 8'd0;
        end
    endtask

    task send_sector;
        input [31:0] expected_sector;
        integer i;
        begin
            wait (read_start);
            if (sector !== expected_sector)
                $fatal(1, "Expected read at sector %0d, got %0d", expected_sector, sector);
            @(negedge clock);
            sd_busy = 1'b1;
            for (i = 0; i < 512; i = i + 1) begin
                sd_index = i[8:0];
                sd_data = contents[i];
                sd_valid = 1'b1;
                @(negedge clock);
            end
            sd_valid = 1'b0;
            sd_done = 1'b1;
            sd_busy = 1'b0;
            @(negedge clock);
            sd_done = 1'b0;
        end
    endtask

    task receive_write;
        input [31:0] expected_sector;
        integer i;
        begin
            wait (write_start);
            if (sector !== expected_sector)
                $fatal(1, "Expected write at sector %0d, got %0d", expected_sector, sector);
            @(negedge clock);
            sd_busy = 1'b1;
            for (i = 0; i < 512; i = i + 1) begin
                sd_write_index = i[8:0];
                @(negedge clock);
                written[i] = sd_write_data;
            end
            sd_done = 1'b1;
            sd_busy = 1'b0;
            @(negedge clock);
            sd_done = 1'b0;
        end
    endtask

    task boot_volume;
        begin
            if (FAT32) begin
                clear_sector;
                contents[450] = 8'h0C;
                contents[454] = VOLUME;
                {contents[461], contents[460], contents[459], contents[458]} = 32'd70000;
                contents[510] = 8'h55;
                contents[511] = 8'hAA;
                send_sector(32'd0);
            end
            clear_sector;
            contents[12] = 8'd2;
            contents[13] = 8'd1;
            contents[14] = FAT32 ? 8'd32 : 8'd1;
            contents[16] = 8'd2;
            if (FAT32) begin
                {contents[35], contents[34], contents[33], contents[32]} = 32'd70000;
                {contents[39], contents[38], contents[37], contents[36]} = FAT_SECTORS;
                contents[40] = BACKUP_TEST == 7 ? 8'h81 : 8'd0;
                contents[44] = 8'd2;
                if (BACKUP_TEST == 1) begin
                    contents[48] = 8'd1;
                    contents[50] = 8'd6;
                end
            end else begin
                contents[17] = 8'd32;
                {contents[20], contents[19]} = 16'd6000;
                contents[22] = FAT_SECTORS;
            end
            contents[510] = 8'h55;
            contents[511] = 8'hAA;
            send_sector(VOLUME);
        end
    endtask

    task make_image_entry;
        input integer offset;
        input [7:0] cluster;
        input [7:0] size_hi;
        integer i;
        begin
            for (i = 0; i < 11; i = i + 1)
                contents[offset+i] = FILENAME[87-i*8 -: 8];
            contents[offset+11] = 8'h20;
            contents[offset+26] = cluster;
            contents[offset+29] = size_hi;
        end
    endtask

    task empty_root;
        integer i;
        begin
            clear_sector;
            for (i = 0; i < FIRST_SLOT; i = i + 32) begin
                contents[i] = "A";
                contents[i+1] = i[7:0];
            end
        end
    endtask

    task fat_entries;
        input [31:0] address;
        input occupied;
        begin
            clear_sector;
            contents[0] = 8'hF8;
            contents[ENTRY_BYTES] = 8'hFF;
            contents[FREE_CLUSTER*ENTRY_BYTES] = occupied ? 8'hFF : 8'd0;
            if (FAT32) begin
                {contents[11], contents[10], contents[9], contents[8]} =
                    BACKUP_TEST == 6 ? 32'd5 : 32'h0FFFFFFF;
                contents[15] = 8'hA0; // Bits reservados devem ser preservados.
            end
            contents[200] = 8'h9D;
            send_sector(address);
        end
    endtask

    task expect_fat_write;
        input [31:0] address;
        integer i;
        begin
            fat_entries(address, 1'b0);
            receive_write(address);
            for (i = 0; i < 512; i = i + 1) begin
                if (i >= FREE_CLUSTER*ENTRY_BYTES && i < (FREE_CLUSTER+1)*ENTRY_BYTES) begin
                    if (written[i] !== (FAT32 && i == 15 ? 8'hAF : 8'hFF))
                        $fatal(1, "Wrong FAT end of chain at index %0d", i);
                end else if (written[i] !== contents[i])
                    $fatal(1, "FAT write changed unrelated byte %0d", i);
            end
        end
    endtask

    task expect_fsinfo_write;
        input [31:0] address;
        integer i;
        begin
            clear_sector;
            {contents[3], contents[2], contents[1], contents[0]} = 32'h41615252;
            {contents[487], contents[486], contents[485], contents[484]} = 32'h61417272;
            {contents[511], contents[510], contents[509], contents[508]} = 32'hAA550000;
            send_sector(address);
            receive_write(address);
            for (i = 0; i < 512; i = i + 1)
                if (written[i] !== (i >= 488 && i <= 495 ? 8'hFF : contents[i]))
                    $fatal(1, "Wrong FSInfo byte %0d", i);
        end
    endtask

    task check_loaded_image;
        begin
            for (index = 0; index < 512; index = index + 1) begin
                image_addr = index[8:0];
                @(negedge clock);
                if (image_data !== pattern(index[8:0]))
                    $fatal(1, "Wrong byte on RAM output at address %0d", index);
            end
        end
    endtask

    task check_read;
        begin
            // Exercita o segundo setor do diretorio fixo ou um link da raiz FAT32.
            clear_sector;
            for (index = 0; index < 512; index = index + 32)
                contents[index] = 8'hE5;
            send_sector(ROOT);
            if (FAT32) begin
                clear_sector;
                contents[8] = 8'd5;
                send_sector(ACTIVE_FAT);
            end
            clear_sector;
            make_image_entry(0, 8'd9, 8'd2);
            send_sector(FAT32 ? DATA + 3 : ROOT + 1);
            for (index = 0; index < 512; index = index + 1)
                contents[index] = pattern(index[8:0]);
            sd_error = IMAGE_READ_ERROR != 0;
            send_sector(DATA + 7);
            if (image_ok !== (IMAGE_READ_ERROR == 0) || image_missing || failed !== (IMAGE_READ_ERROR != 0))
                $fatal(1, "Unexpected image readiness");
            if (image_ok)
                check_loaded_image;
        end
    endtask

    task check_backup;
        begin
            empty_root;
            send_sector(ROOT);
            if (!image_missing || image_ok || failed)
                $fatal(1, "Missing image not detected");
            for (index = 0; index < 512; index = index + 1) begin
                image_addr = index[8:0];
                backup_data = pattern(index[8:0]);
                backup_valid = 1'b1;
                @(negedge clock);
            end
            backup_valid = 1'b0;
            save_start = 1'b1;
            @(negedge clock);
            save_start = 1'b0;
            boot_volume;
            empty_root;
            if (BACKUP_TEST == 2)
                make_image_entry(FIRST_SLOT, 8'd9, 8'd1);
            send_sector(ROOT);
            if (BACKUP_TEST != 2) begin
                if (FAT32 && BACKUP_TEST == 6)
                    fat_entries(ACTIVE_FAT, 1'b0);
                fat_entries(ACTIVE_FAT, 1'b0);
                fat_entries(ACTIVE_FAT, 1'b0);
                if (BACKUP_TEST != 7 || !FAT32)
                    fat_entries(ACTIVE_FAT + FAT_SECTORS, BACKUP_TEST == 5);
                if (BACKUP_TEST != 5) begin
                    sd_error = BACKUP_TEST == 3;
                    receive_write(FREE_SECTOR);
                    for (index = 0; index < 512; index = index + 1)
                        if (written[index] !== pattern(index[8:0]))
                            $fatal(1, "Wrong payload byte %0d", index);
                    if (BACKUP_TEST != 3) begin
                        if (BACKUP_TEST == 6) begin
                            clear_sector;
                            contents[0] = "X";
                            contents[1] = "Y";
                            send_sector(FAT32 ? DATA + 3 : ROOT + 1);
                            receive_write(FAT32 ? DATA + 3 : ROOT + 1);
                            if (written[0] !== 8'd0 || written[1] !== "Y")
                                $fatal(1, "Next directory end marker not preserved");
                        end
                        if (FAT32 && BACKUP_TEST == 1) begin
                            expect_fsinfo_write(VOLUME + 1);
                            expect_fsinfo_write(VOLUME + 7);
                        end
                        expect_fat_write(ACTIVE_FAT);
                        if (BACKUP_TEST != 7 || !FAT32)
                            expect_fat_write(ACTIVE_FAT + FAT_SECTORS);
                        empty_root;
                        send_sector(ROOT);
                        receive_write(ROOT);
                        make_image_entry(FIRST_SLOT, FREE_CLUSTER, 8'd2);
                        contents[FIRST_SLOT+16] = 8'h21;
                        contents[FIRST_SLOT+18] = 8'h21;
                        contents[FIRST_SLOT+24] = 8'h21;
                        for (index = 0; index < 512; index = index + 1)
                            if (written[index] !== contents[index])
                                $fatal(1, "Wrong directory byte %0d", index);
                        boot_volume;
                        for (index = 0; index < 512; index = index + 1)
                            contents[index] = written[index];
                        send_sector(ROOT);
                        for (index = 0; index < 512; index = index + 1)
                            contents[index] = pattern(index[8:0]);
                        if (BACKUP_TEST == 4)
                            contents[511] = ~contents[511];
                        send_sector(FREE_SECTOR);
                    end
                end
            end
            if (BACKUP_TEST == 1 || BACKUP_TEST == 6 || BACKUP_TEST == 7) begin
                if (!save_ok || !image_ok || failed || image_missing || busy)
                    $fatal(1, "Backup did not finish successfully");
                check_loaded_image;
            end else if (save_ok || image_ok || !failed || image_missing || busy)
                $fatal(1, "Backup failure not reported");
        end
    endtask

    initial begin
        repeat (2) @(negedge clock);
        reset = 1'b0;
        repeat (5) @(negedge clock);
        if (busy || read_start || image_ok)
            $fatal(1, "Scan started without a request");
        scan_start = 1'b1;
        @(negedge clock);
        scan_start = 1'b0;
        boot_volume;
        if (BACKUP_TEST == 0)
            check_read;
        else
            check_backup;
        $display("PASS: FAT32=%0d read error=%0d backup case=%0d", FAT32, IMAGE_READ_ERROR, BACKUP_TEST);
        $finish;
    end

    initial begin
        #1000000;
        $fatal(1, "Timeout in FAT case %0d, state %0d source %0d sector %0d", BACKUP_TEST,
               dut.state, dut.source, sector);
    end
endmodule
