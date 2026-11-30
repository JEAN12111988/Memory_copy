`timescale 1ns/1ps
module sd_image_loader_tb;
    parameter FAT32 = 1;
    parameter IMAGE_READ_ERROR = 0;
    // 1: fragmentado, 2: erro inicial, 3: EOC prematuro, 4: ciclo,
    // 5: checksum do nome, 6: tamanho, 7: erro na segunda passagem,
    // 8: dois setores por cluster.
    parameter COPY_TEST = 0;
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
    localparam integer COPY_FIRST = DATA + (COPY_TEST == 8 ? 2 : 1);
    localparam integer COPY_SECOND = COPY_TEST == 8 ? COPY_FIRST + 1 : DATA + 8;
    localparam integer ENTRY_BYTES = FAT32 ? 4 : 2;
    localparam integer FIRST_SLOT = BACKUP_TEST == 6 ? 480 : 32;
    localparam [87:0] FILENAME = "IMAGE   BIN";

    reg clock = 1'b0;
    reg reset = 1'b1;
    reg scan_start = 1'b0, save_start = 1'b0;
    reg copy_start = 1'b0, flash_erased = 1'b0, sector_next = 1'b0;
    wire copy_valid, sector_ready;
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

    sd_image_loader #(.IMAGE_BYTES(32'd1024)) dut (
        .clock(clock), .reset(reset), .scan_start(scan_start), .save_start(save_start),
        .copy_start(copy_start), .flash_erased(flash_erased), .flash_failed(1'b0),
        .sector_next(sector_next), .copy_valid(copy_valid), .sector_ready(sector_ready),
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
                {contents[461], contents[460], contents[459], contents[458]} = COPY_TEST == 8 ? 32'd140000 : 32'd70000;
                contents[510] = 8'h55;
                contents[511] = 8'hAA;
                send_sector(32'd0);
            end
            clear_sector;
            contents[12] = 8'd2;
            contents[13] = COPY_TEST == 8 ? 8'd2 : 8'd1;
            contents[14] = FAT32 ? 8'd32 : 8'd1;
            contents[16] = 8'd2;
            if (FAT32) begin
                {contents[35], contents[34], contents[33], contents[32]} = COPY_TEST == 8 ? 32'd140000 : 32'd70000;
                {contents[39], contents[38], contents[37], contents[36]} = FAT_SECTORS;
                contents[40] = BACKUP_TEST == 7 ? 8'h81 : 8'd0;
                contents[44] = 8'd2;
                if (BACKUP_TEST == 1) begin
                    contents[48] = 8'd1;
                    contents[50] = 8'd6;
                end
            end else begin
                contents[17] = 8'd32;
                {contents[20], contents[19]} = COPY_TEST == 8 ? 16'd12000 : 16'd6000;
                contents[22] = FAT_SECTORS;
            end
            contents[510] = 8'h55;
            contents[511] = 8'hAA;
            send_sector(VOLUME);
        end
    endtask

    task make_copy_directory;
        integer i, slot, offset;
        reg [7:0] checksum;
        reg [87:0] alias_name;
        reg [119:0] long_name;
        begin
            clear_sector;
            alias_name = "BLONGN~1BIN";
            long_name = "flashG1uImg.bin";
            checksum = 8'd0;
            for (i = 0; i < 11; i = i + 1) begin
                contents[64+i] = alias_name[87-i*8 -: 8];
                checksum = {checksum[0], checksum[7:1]} + contents[64+i];
            end
            for (slot = 0; slot < 2; slot = slot + 1) begin
                contents[slot*32] = slot == 0 ? 8'h42 : 8'h01;
                contents[slot*32+11] = 8'h0F;
                contents[slot*32+13] = checksum ^ (COPY_TEST == 5 ? 8'h01 : 8'h00);
                for (i = 0; i < 13; i = i + 1) begin
                    if (i < 5)
                        offset = slot*32 + 1 + 2*i;
                    else if (i < 11)
                        offset = slot*32 + 14 + 2*(i-5);
                    else
                        offset = slot*32 + 28 + 2*(i-11);
                    if (slot == 1)
                        contents[offset] = long_name[119-i*8 -: 8];
                    else if (i < 2)
                        contents[offset] = long_name[15-i*8 -: 8];
                    else if (i > 2) begin
                        contents[offset] = 8'hFF;
                        contents[offset+1] = 8'hFF;
                    end
                end
            end
            contents[64+11] = 8'h20;
            contents[64+26] = 8'd3;
            contents[64+29] = COPY_TEST == 6 ? 8'd2 : 8'd4;
        end
    endtask

    task copy_fat;
        input [31:0] first_link;
        input [31:0] last_link;
        integer i;
        begin
            clear_sector;
            for (i = 0; i < ENTRY_BYTES; i = i + 1) begin
                contents[3*ENTRY_BYTES+i] = first_link[8*i +: 8];
                contents[10*ENTRY_BYTES+i] = last_link[8*i +: 8];
            end
            send_sector(ACTIVE_FAT);
        end
    endtask

    task check_copy_buffer;
        input [7:0] mask;
        integer i;
        begin
            if (!sector_ready)
                $fatal(1, "Source sector was not offered to the flash");
            for (i = 0; i < 512; i = i + 1) begin
                image_addr = i[8:0];
                @(negedge clock);
                if (image_data !== (pattern(i[8:0]) ^ mask) || read_start)
                    $fatal(1, "Source buffer changed before acknowledgement at byte %0d", i);
            end
            sector_next = 1'b1;
            @(negedge clock);
            sector_next = 1'b0;
        end
    endtask

    task run_copy;
        integer i;
        reg [31:0] eoc;
        begin
            eoc = FAT32 ? 32'h0FFFFFFF : 32'hFFFF;
            copy_start = 1'b1;
            @(negedge clock);
            copy_start = 1'b0;
            boot_volume;
            make_copy_directory;
            send_sector(ROOT);
            if (COPY_TEST <= 4 || COPY_TEST >= 7) begin
                clear_sector;
                sd_error = COPY_TEST == 2;
                send_sector(COPY_FIRST);
                sd_error = 1'b0;
                if (COPY_TEST != 2) begin
                    if (COPY_TEST != 8)
                        copy_fat(COPY_TEST == 3 ? eoc : 32'd10, eoc);
                    if (COPY_TEST != 3) begin
                        send_sector(COPY_SECOND);
                        copy_fat(COPY_TEST == 8 ? eoc : 32'd10, COPY_TEST == 4 ? 32'd3 : eoc);
                    end
                end
            end
            if (COPY_TEST != 1 && COPY_TEST < 7) begin
                if (busy || !failed || copy_valid)
                    $fatal(1, "Invalid image passed validation");
            end else begin
                if (!copy_valid || !busy || sector_ready || failed)
                    $fatal(1, "Preflight did not validate the fragmented image");
                repeat (4) @(negedge clock);
                if (read_start || sector_ready)
                    $fatal(1, "Read pass started before erase completion");
                flash_erased = 1'b1;
                for (i = 0; i < 512; i = i + 1)
                    contents[i] = pattern(i[8:0]);
                sd_error = COPY_TEST == 7;
                send_sector(COPY_FIRST);
                sd_error = 1'b0;
                if (COPY_TEST == 7) begin
                    if (busy || !failed || sector_ready)
                        $fatal(1, "SD read error exposed a source sector");
                end else begin
                    check_copy_buffer(8'h00);
                    if (COPY_TEST != 8)
                        copy_fat(32'd10, eoc);
                    for (i = 0; i < 512; i = i + 1)
                        contents[i] = pattern(i[8:0]) ^ 8'hA5;
                    send_sector(COPY_SECOND);
                    check_copy_buffer(8'hA5);
                    if (busy || failed)
                        $fatal(1, "Copy source did not finish after the final ack");
                end
            end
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
        if (COPY_TEST != 0) begin
            @(negedge clock);
            run_copy;
            $display("PASS: FAT32=%0d copy=%0d", FAT32, COPY_TEST);
            $finish;
        end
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
