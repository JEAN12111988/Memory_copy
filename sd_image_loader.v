module sd_image_loader #(
    parameter [31:0] IMAGE_BYTES = 32'h01800000
)(
    input  wire clock,
    input  wire reset,
    input  wire scan_start,
    input  wire save_start,
    input  wire copy_start,
    input  wire flash_erased,
    input  wire flash_failed,
    input  wire sector_next,
    output reg  copy_valid,
    output wire sector_ready,
    input  wire sd_ready,
    input  wire sd_busy,
    input  wire [7:0] sd_data,
    input  wire [8:0] sd_index,
    input  wire sd_valid,
    input  wire sd_done,
    input  wire sd_error,
    input  wire sd_writable,
    output reg  read_start,
    output reg  write_start,
    output reg  [31:0] sector,
    input  wire [8:0] sd_write_index,
    output reg  [7:0] sd_write_data,
    input  wire [8:0] image_addr,
    input  wire backup_valid,
    input  wire [7:0] backup_data,
    output reg  [7:0] image_data,
    output reg  image_ok,
    output reg  image_missing,
    output reg  save_ok,
    output reg  failed,
    output wire busy
);
    // Procura arquivos na raiz FAT16/FAT32 e compartilha a RAM entre os fluxos.
    localparam [3:0] BOOT = 4'd0, VOLUME = 4'd1, DIRECTORY = 4'd2,
                     FILE_DATA = 4'd3, FAT_LINK = 4'd4, FIND_FREE = 4'd5,
                     FAT_CHECK = 4'd6, SAVE_DATA = 4'd7, FAT_EDIT = 4'd8,
                     DIR_EDIT = 4'd9, END_MARKER = 4'd10, FSINFO = 4'd11,
                     COPY_DATA = 4'd12, COPY_LINK = 4'd13;
    localparam [3:0] FINISHED = 4'd0, REQUEST = 4'd1, RECEIVE = 4'd2,
                     WRITE_REQUEST = 4'd3, WRITE_WAIT = 4'd4,
                     BPB_PRODUCTS = 4'd5, BPB_ROOT = 4'd6, BPB_DATA = 4'd7,
                     BPB_CLUSTERS = 4'd8, BPB_VALIDATE = 4'd9,
                     COPY_ERASE_WAIT = 4'd10, COPY_HOLD = 4'd11;
    localparam [87:0] IMAGE_NAME = "IMAGE   BIN";

    reg [3:0] state;
    reg [3:0] source;
    reg creating, confirming, copying, validating;
    reg [31:0] copy_cluster, sectors_remaining;
    reg [6:0] cluster_sector;
    reg [1:0] lfn_stage;
    reg lfn_last, lfn_match;
    reg [7:0] lfn_checksum, fragment_checksum, short_checksum;

    // FAT stores the final LFN fragment first, followed by fragment 1
    // and the short entry. Match UTF-16 ASCII characters case-insensitively.
    function [7:0] lfn_byte;
        input [4:0] offset;
        input last_fragment;
        begin
            case (offset)
                5'd1: lfn_byte = last_fragment ? "I" : "F";
                5'd3: lfn_byte = last_fragment ? "N" : "L";
                5'd5: lfn_byte = last_fragment ? 8'd0 : "A";
                5'd2, 5'd4, 5'd6, 5'd12, 5'd26, 5'd27: lfn_byte = 8'd0;
                5'd11: lfn_byte = 8'h0F;
                default: if (last_fragment)
                    lfn_byte = 8'hFF;
                else case (offset)
                    5'd7: lfn_byte = "S";
                    5'd9: lfn_byte = "H";
                    5'd14, 5'd24: lfn_byte = "G";
                    5'd16: lfn_byte = "1";
                    5'd18: lfn_byte = "U";
                    5'd20: lfn_byte = "I";
                    5'd22: lfn_byte = "M";
                    5'd28: lfn_byte = ".";
                    5'd30: lfn_byte = "B";
                    default: lfn_byte = 8'd0;
                endcase
            endcase
        end
    endfunction

    wire [7:0] upper_data = sd_data >= "a" && sd_data <= "z"
        ? sd_data - 8'd32 : sd_data;
    wire [7:0] lfn_expected = lfn_byte(sd_index[4:0], lfn_last);
    wire lfn_byte_ok = upper_data == lfn_expected;
    reg [31:0] volume_start, partition_start, partition_size;
    reg [7:0] partition_type, sectors_per_cluster, fat_count, fat_flags;
    reg [15:0] signature, bytes_per_sector, reserved_sectors, root_entries, fat_size16;
    reg [15:0] total16, fsinfo_offset, backup_boot_offset, fat_version;
    reg [31:0] total32, fat_size32, root_cluster, directory_cluster;
    reg [31:0] data_start, directory_sectors, last_cluster;
    reg [31:0] lookup_fat, fat_sector_offset;
    reg [31:0] file_cluster, file_size, image_cluster, next_cluster;
    reg [87:0] entry_name;
    reg [7:0] attributes;
    reg fat32, found_file, invalid_file, end_of_directory;
    reg [12:0] clusters_left;

    reg slot_found, slot_was_end, find_successor, has_successor;
    reg [31:0] slot_sector, successor_sector;
    reg [8:0] slot_offset;
    reg free_found;
    reg [31:0] allocation, allocated_sector;
    reg [8:0] allocation_offset;
    reg [7:0] fat_copy;
    reg [31:0] fsinfo_head, fsinfo_body, fsinfo_tail;
    reg fsinfo_backup;

    wire [31:0] fat_size = fat_size16 != 0 ? {16'd0, fat_size16} : fat_size32;
    wire [31:0] volume_size = total16 != 0 ? {16'd0, total16} : total32;
    wire [31:0] root_sectors = ({16'd0, root_entries} + 32'd15) >> 4;
    reg [39:0] fat_span, root_offset, data_offset;
    reg [31:0] fat_base, active_fat_offset, first_root, root_cluster_delta, cluster_count;
    reg valid_boot, valid_data_offset;
    wire [32:0] volume_end = {1'b0, volume_start} + {1'b0, volume_size};
    wire [31:0] entry_cluster = fat32 ? (file_cluster & 32'h0FFFFFFF)
                                      : {16'd0, file_cluster[15:0]};
    wire [8:0] fat_offset = {directory_cluster[6:0], 2'b00};
    wire [31:0] linked_cluster = next_cluster & 32'h0FFFFFFF;
    wire [31:0] copy_link = fat32 ? linked_cluster : {16'd0, next_cluster[15:0]};
    wire [8:0] copy_offset = fat32 ? {copy_cluster[6:0], 2'b00}
                                    : {copy_cluster[7:0], 1'b0};
    wire copy_eoc = copy_link >= (fat32 ? 32'h0FFFFFF8 : 32'h0000FFF8);
    assign sector_ready = state == COPY_HOLD;
    wire mirror_fats = !fat32 || !fat_flags[7];
    wire [7:0] last_fat_copy = mirror_fats ? fat_count - 8'd1 : 8'd0;
    wire [31:0] allocation_fat_sector = lookup_fat + (fat32 ? allocation >> 7 : allocation >> 8);
    wire [31:0] scanned_cluster = fat32 ? ((fat_sector_offset << 7) | {25'd0, sd_index[8:2]})
                                        : ((fat_sector_offset << 8) | {24'd0, sd_index[8:1]});
    wire [31:0] backup_fsinfo_offset = {16'd0, backup_boot_offset} + {16'd0, fsinfo_offset};
    wire valid_fsinfo = fsinfo_offset != 0 && fsinfo_offset < reserved_sectors;
    wire valid_backup_fsinfo = backup_boot_offset != 0 && backup_fsinfo_offset < reserved_sectors;
    wire [8:0] entry_offset = {sd_index[8:5], 5'd0};
    reg [2:0] cluster_shift;
    reg valid_cluster_size;

    reg [7:0] image_ram [0:511];
    reg [7:0] sector_ram [0:511];
    reg [7:0] sector_byte, compared_byte;
    reg compare_pending, compare_mismatch;
    wire reading_confirmation = state == RECEIVE && source == FILE_DATA && confirming;
    wire writing_image = (state == WRITE_REQUEST || state == WRITE_WAIT) && source == SAVE_DATA;
    wire [8:0] ram_read_addr = reading_confirmation ? sd_index :
                               (writing_image ? sd_write_index : image_addr);
    assign busy = state != FINISHED;

    always @* begin
        valid_cluster_size = 1'b1;
        case (sectors_per_cluster)
            8'd1: cluster_shift = 3'd0;
            8'd2: cluster_shift = 3'd1;
            8'd4: cluster_shift = 3'd2;
            8'd8: cluster_shift = 3'd3;
            8'd16: cluster_shift = 3'd4;
            8'd32: cluster_shift = 3'd5;
            8'd64: cluster_shift = 3'd6;
            8'd128: cluster_shift = 3'd7;
            default: begin
                valid_cluster_size = 1'b0;
                cluster_shift = 3'd0;
            end
        endcase
    end

    always @(posedge clock) begin
        if (backup_valid)
            image_ram[image_addr] <= backup_data;
        else if (state == RECEIVE && source == FILE_DATA && sd_valid && !confirming)
            image_ram[sd_index] <= sd_data;
        else if (state == RECEIVE && source == COPY_DATA && sd_valid && !validating)
            image_ram[sd_index] <= sd_data;
        image_data <= image_ram[ram_read_addr];

        // Preserva os demais bytes nos setores de metadados alterados.
        if (state == RECEIVE && sd_valid &&
            (source == FAT_EDIT || source == DIR_EDIT || source == END_MARKER || source == FSINFO))
            sector_ram[sd_index] <= sd_data;
        sector_byte <= sector_ram[sd_write_index];
    end

    always @* begin
        sd_write_data = sector_byte;
        case (source)
            SAVE_DATA: sd_write_data = image_data;
            FAT_EDIT: begin
                if (sd_write_index == allocation_offset || sd_write_index == allocation_offset + 9'd1)
                    sd_write_data = 8'hFF;
                if (fat32 && sd_write_index == allocation_offset + 9'd2)
                    sd_write_data = 8'hFF;
                if (fat32 && sd_write_index == allocation_offset + 9'd3)
                    sd_write_data = {sector_byte[7:4], 4'hF};
            end
            DIR_EDIT: begin
                if (sd_write_index[8:5] == slot_offset[8:5]) begin
                    case (sd_write_index[4:0])
                        5'd0: sd_write_data = "I";
                        5'd1: sd_write_data = "M";
                        5'd2: sd_write_data = "A";
                        5'd3: sd_write_data = "G";
                        5'd4: sd_write_data = "E";
                        5'd5, 5'd6, 5'd7: sd_write_data = " ";
                        5'd8: sd_write_data = "B";
                        5'd9: sd_write_data = "I";
                        5'd10: sd_write_data = "N";
                        5'd11: sd_write_data = 8'h20;
                        5'd16, 5'd18, 5'd24: sd_write_data = 8'h21; // 01/01/1980.
                        5'd20: sd_write_data = allocation[23:16];
                        5'd21: sd_write_data = allocation[31:24];
                        5'd26: sd_write_data = allocation[7:0];
                        5'd27: sd_write_data = allocation[15:8];
                        5'd29: sd_write_data = 8'd2;
                        default: sd_write_data = 8'd0;
                    endcase
                end else if (slot_was_end && slot_offset != 9'd480 &&
                             sd_write_index == slot_offset + 9'd32)
                    sd_write_data = 8'd0;
            end
            END_MARKER: if (sd_write_index == 9'd0) sd_write_data = 8'd0;
            FSINFO: if (sd_write_index >= 9'd488 && sd_write_index <= 9'd495)
                sd_write_data = 8'hFF; // As dicas de espaco livre serao recalculadas pelo sistema.
            default: begin end
        endcase
    end

    task read_sector;
        input [3:0] next_source;
        input [31:0] next_sector;
        begin
            source <= next_source;
            sector <= next_sector;
            state <= REQUEST;
            failed <= 1'b0;
        end
    endtask

    task begin_copy_pass;
        begin
            sectors_remaining <= IMAGE_BYTES >> 9;
            copy_cluster <= image_cluster;
            cluster_sector <= 7'd0;
            read_sector(COPY_DATA, data_start + ((image_cluster - 32'd2) << cluster_shift));
        end
    endtask

    task advance_copy;
        begin
            if (sectors_remaining == 32'd1 ||
                {1'b0, cluster_sector} == sectors_per_cluster - 8'd1)
                read_sector(COPY_LINK, lookup_fat + (fat32 ? copy_cluster >> 7 : copy_cluster >> 8));
            else begin
                sectors_remaining <= sectors_remaining - 32'd1;
                cluster_sector <= cluster_sector + 7'd1;
                read_sector(COPY_DATA, sector + 32'd1);
            end
        end
    endtask

    task start_search;
        begin
            volume_start <= 32'd0;
            lfn_stage <= 2'd0;
            clusters_left <= 13'd4096;
            slot_found <= 1'b0;
            find_successor <= 1'b0;
            has_successor <= 1'b0;
            compare_mismatch <= 1'b0;
            image_ok <= 1'b0;
            image_missing <= 1'b0;
            read_sector(BOOT, 32'd0);
        end
    endtask

    task image_not_found;
        begin
            if (creating && slot_found && sd_writable) begin
                fat_sector_offset <= 32'd0;
                read_sector(FIND_FREE, lookup_fat);
            end else if (!creating && !confirming && !copying) begin
                image_missing <= 1'b1;
                failed <= 1'b0;
            end
        end
    endtask

    task prepare_fat_write;
        begin
            fat_copy <= 8'd0;
            read_sector(FAT_EDIT, allocation_fat_sector);
        end
    endtask

    task prepare_fsinfo;
        begin
            fsinfo_backup <= 1'b0;
            if (fat32 && valid_fsinfo)
                read_sector(FSINFO, volume_start + fsinfo_offset);
            else
                prepare_fat_write;
        end
    endtask

    task advance_fsinfo;
        begin
            if (!fsinfo_backup && valid_backup_fsinfo) begin
                fsinfo_backup <= 1'b1;
                read_sector(FSINFO, volume_start + backup_fsinfo_offset);
            end else
                prepare_fat_write;
        end
    endtask

    always @(posedge clock) begin
        if (reset) begin
            state <= FINISHED;
            source <= BOOT;
            sector <= 32'd0;
            read_start <= 1'b0;
            write_start <= 1'b0;
            image_ok <= 1'b0;
            image_missing <= 1'b0;
            save_ok <= 1'b0;
            failed <= 1'b0;
            creating <= 1'b0;
            copying <= 1'b0;
            validating <= 1'b0;
            copy_valid <= 1'b0;
            confirming <= 1'b0;
            compare_pending <= 1'b0;
            compare_mismatch <= 1'b0;
        end else begin
            read_start <= 1'b0;
            write_start <= 1'b0;
            copy_valid <= 1'b0;
            compare_pending <= reading_confirmation && sd_valid;
            if (reading_confirmation && sd_valid)
                compared_byte <= sd_data;
            if (compare_pending && image_data != compared_byte)
                compare_mismatch <= 1'b1;

            case (state)
                FINISHED: if (scan_start || save_start || copy_start) begin
                    copying <= copy_start;
                    validating <= copy_start;
                    // Rele o diretorio antes de gravar, inclusive apos uma troca de cartao.
                    creating <= save_start;
                    confirming <= 1'b0;
                    save_ok <= 1'b0;
                    start_search;
                end

                REQUEST: begin
                    if (sd_ready && !sd_busy) begin
                        read_start <= 1'b1;
                        found_file <= 1'b0;
                        invalid_file <= 1'b0;
                        end_of_directory <= 1'b0;
                        free_found <= 1'b0;
                        state <= RECEIVE;
                    end else if (!sd_busy && sd_error) begin
                        state <= FINISHED;
                        failed <= 1'b1;
                    end
                end

                RECEIVE: begin
                    if (sd_valid) begin
                        case (source)
                            BOOT, VOLUME: case (sd_index)
                                9'd11: bytes_per_sector[7:0] <= sd_data;
                                9'd12: bytes_per_sector[15:8] <= sd_data;
                                9'd13: sectors_per_cluster <= sd_data;
                                9'd14: reserved_sectors[7:0] <= sd_data;
                                9'd15: reserved_sectors[15:8] <= sd_data;
                                9'd16: fat_count <= sd_data;
                                9'd17: root_entries[7:0] <= sd_data;
                                9'd18: root_entries[15:8] <= sd_data;
                                9'd19: total16[7:0] <= sd_data;
                                9'd20: total16[15:8] <= sd_data;
                                9'd22: fat_size16[7:0] <= sd_data;
                                9'd23: fat_size16[15:8] <= sd_data;
                                9'd32, 9'd33, 9'd34, 9'd35:
                                    total32 <= {sd_data, total32[31:8]};
                                9'd36, 9'd37, 9'd38, 9'd39:
                                    fat_size32 <= {sd_data, fat_size32[31:8]};
                                9'd40: fat_flags <= sd_data;
                                9'd42: fat_version[7:0] <= sd_data;
                                9'd43: fat_version[15:8] <= sd_data;
                                9'd44, 9'd45, 9'd46, 9'd47:
                                    root_cluster <= {sd_data, root_cluster[31:8]};
                                9'd48: fsinfo_offset[7:0] <= sd_data;
                                9'd49: fsinfo_offset[15:8] <= sd_data;
                                9'd50: backup_boot_offset[7:0] <= sd_data;
                                9'd51: backup_boot_offset[15:8] <= sd_data;
                                9'd450: if (source == BOOT) partition_type <= sd_data;
                                9'd454, 9'd455, 9'd456, 9'd457:
                                    if (source == BOOT) partition_start <= {sd_data, partition_start[31:8]};
                                9'd458, 9'd459, 9'd460, 9'd461:
                                    if (source == BOOT) partition_size <= {sd_data, partition_size[31:8]};
                                9'd510: signature[7:0] <= sd_data;
                                9'd511: signature[15:8] <= sd_data;
                                default: begin end
                            endcase

                            DIRECTORY: begin
                                if (copying) begin
                                    case (sd_index[4:0])
                                        5'd0: begin
                                            short_checksum <= sd_data;
                                            lfn_last <= sd_data == 8'h42;
                                            lfn_match <= sd_data == 8'h42 ||
                                                (sd_data == 8'h01 && lfn_stage == 2'd1);
                                        end
                                        5'd1, 5'd2, 5'd3, 5'd4, 5'd5, 5'd6, 5'd7, 5'd8, 5'd9, 5'd10: begin
                                            short_checksum <= {short_checksum[0], short_checksum[7:1]} + sd_data;
                                            lfn_match <= lfn_match && lfn_byte_ok;
                                        end
                                        5'd13: begin
                                            if (lfn_last)
                                                fragment_checksum <= sd_data;
                                            else
                                                lfn_match <= lfn_match && sd_data == lfn_checksum;
                                        end
                                        5'd31: begin
                                            lfn_stage <= lfn_match && lfn_byte_ok
                                                ? (lfn_last ? 2'd1 : 2'd2) : 2'd0;
                                            if (lfn_last && lfn_match && lfn_byte_ok)
                                                lfn_checksum <= fragment_checksum;
                                        end
                                        default: lfn_match <= lfn_match && lfn_byte_ok;
                                    endcase
                                end
                                case (sd_index[4:0])
                                    5'd0: begin
                                        entry_name <= {80'd0, sd_data};
                                        if (!end_of_directory && !slot_found &&
                                            (sd_data == 8'hE5 || sd_data == 8'd0)) begin
                                            slot_found <= 1'b1;
                                            slot_was_end <= sd_data == 8'd0;
                                            slot_sector <= sector;
                                            slot_offset <= entry_offset;
                                        end
                                        if (sd_data == 8'd0)
                                            end_of_directory <= 1'b1;
                                    end
                                    5'd1, 5'd2, 5'd3, 5'd4, 5'd5, 5'd6, 5'd7, 5'd8, 5'd9, 5'd10:
                                        entry_name <= {entry_name[79:0], sd_data};
                                    5'd11: attributes <= sd_data;
                                    5'd20: file_cluster[23:16] <= sd_data;
                                    5'd21: file_cluster[31:24] <= sd_data;
                                    5'd26: file_cluster[7:0] <= sd_data;
                                    5'd27: file_cluster[15:8] <= sd_data;
                                    5'd28, 5'd29, 5'd30: file_size <= {sd_data, file_size[31:8]};
                                    5'd31: if (!end_of_directory &&
                                        (copying ? (lfn_stage == 2'd2 && lfn_checksum == short_checksum &&
                                                    entry_name[87:80] != 8'hE5) : entry_name == IMAGE_NAME)) begin
                                        if (!found_file && (attributes & 8'h18) == 0 &&
                                            {sd_data, file_size[31:8]} == (copying ? IMAGE_BYTES : 32'd512) &&
                                            entry_cluster >= 32'd2 && entry_cluster <= last_cluster) begin
                                            found_file <= 1'b1;
                                            image_cluster <= entry_cluster;
                                        end else
                                            invalid_file <= 1'b1;
                                    end
                                    default: begin end
                                endcase
                            end

                            COPY_LINK: begin
                                if (fat32 && sd_index[8:2] == copy_offset[8:2])
                                    next_cluster <= {sd_data, next_cluster[31:8]};
                                if (!fat32 && sd_index[8:1] == copy_offset[8:1])
                                    next_cluster[15:0] <= {sd_data, next_cluster[15:8]};
                            end

                            FAT_LINK: if (sd_index[8:2] == fat_offset[8:2])
                                next_cluster <= {sd_data, next_cluster[31:8]};

                            FIND_FREE: begin
                                if (!fat32)
                                    next_cluster[15:0] <= {sd_data, next_cluster[15:8]};
                                else
                                    next_cluster <= {sd_data, next_cluster[31:8]};
                                if (!free_found && scanned_cluster >= 32'd2 &&
                                    scanned_cluster <= last_cluster &&
                                    (!fat32 || scanned_cluster != root_cluster) &&
                                    (fat32 ? (sd_index[1:0] == 2'd3 &&
                                              {sd_data[3:0], next_cluster[31:8]} == 28'd0) :
                                             (sd_index[0] && {sd_data, next_cluster[15:8]} == 16'd0))) begin
                                    free_found <= 1'b1;
                                    allocation <= scanned_cluster;
                                    allocation_offset <= fat32 ? {sd_index[8:2], 2'd0} :
                                                                                {sd_index[8:1], 1'b0};
                                end
                            end

                            FAT_CHECK, FAT_EDIT: begin
                                if (fat32 && sd_index[8:2] == allocation_offset[8:2])
                                    next_cluster <= {sd_data, next_cluster[31:8]};
                                if (!fat32 && sd_index[8:1] == allocation_offset[8:1])
                                    next_cluster[15:0] <= {sd_data, next_cluster[15:8]};
                            end
                            DIR_EDIT: if (sd_index == slot_offset) attributes <= sd_data;
                            END_MARKER: if (sd_index == 9'd0) attributes <= sd_data;
                            FSINFO: begin
                                case (sd_index[8:2])
                                    7'd0: fsinfo_head <= {sd_data, fsinfo_head[31:8]};
                                    7'd121: fsinfo_body <= {sd_data, fsinfo_body[31:8]};
                                    7'd127: fsinfo_tail <= {sd_data, fsinfo_tail[31:8]};
                                    default: begin end
                                endcase
                            end
                            default: begin end
                        endcase
                    end

                    if (sd_done) begin
                        state <= FINISHED;
                        failed <= 1'b1;
                        if (!sd_error) case (source)
                            BOOT, VOLUME: begin
                                state <= BPB_PRODUCTS;
                                failed <= 1'b0;
                            end

                            DIRECTORY: begin
                                if (found_file && !invalid_file && copying)
                                    begin_copy_pass;
                                else if (found_file && !invalid_file && !creating)
                                    read_sector(FILE_DATA, data_start + ((image_cluster - 32'd2) << cluster_shift));
                                else if (!found_file && !invalid_file) begin
                                    if (end_of_directory) begin
                                        if (creating && slot_was_end && slot_offset == 9'd480) begin
                                            if (directory_sectors > 1) begin
                                                has_successor <= 1'b1;
                                                successor_sector <= sector + 32'd1;
                                                image_not_found;
                                            end else if (fat32) begin
                                                find_successor <= 1'b1;
                                                read_sector(FAT_LINK, lookup_fat + (directory_cluster >> 7));
                                            end else
                                                image_not_found;
                                        end else
                                            image_not_found;
                                    end else if (directory_sectors > 1) begin
                                        directory_sectors <= directory_sectors - 32'd1;
                                        read_sector(DIRECTORY, sector + 32'd1);
                                    end else if (fat32 && clusters_left != 0) begin
                                        clusters_left <= clusters_left - 13'd1;
                                        read_sector(FAT_LINK, lookup_fat + (directory_cluster >> 7));
                                    end else if (!fat32)
                                        image_not_found;
                                end
                            end

                            FAT_LINK: begin
                                if (linked_cluster >= 32'h0FFFFFF8)
                                    image_not_found;
                                else if (linked_cluster >= 32'd2 && linked_cluster <= last_cluster &&
                                         linked_cluster != directory_cluster) begin
                                    if (find_successor) begin
                                        has_successor <= 1'b1;
                                        successor_sector <= data_start + ((linked_cluster - 32'd2) << cluster_shift);
                                        image_not_found;
                                    end else begin
                                        directory_cluster <= linked_cluster;
                                        directory_sectors <= {24'd0, sectors_per_cluster};
                                        read_sector(DIRECTORY, data_start + ((linked_cluster - 32'd2) << cluster_shift));
                                    end
                                end
                            end

                            COPY_DATA: if (validating)
                                advance_copy;
                            else begin
                                state <= COPY_HOLD;
                                failed <= 1'b0;
                            end

                            COPY_LINK: if (sectors_remaining == 32'd1) begin
                                if (copy_eoc) begin
                                    failed <= 1'b0;
                                    copy_valid <= 1'b1;
                                    state <= COPY_ERASE_WAIT;
                                end
                            end else if (copy_link >= 32'd2 && copy_link <= last_cluster &&
                                         copy_link != copy_cluster) begin
                                sectors_remaining <= sectors_remaining - 32'd1;
                                copy_cluster <= copy_link;
                                cluster_sector <= 7'd0;
                                read_sector(COPY_DATA, data_start + ((copy_link - 32'd2) << cluster_shift));
                            end

                            FILE_DATA: if (!confirming || (!compare_mismatch &&
                                          (!compare_pending || image_data == compared_byte))) begin
                                image_ok <= 1'b1;
                                save_ok <= confirming;
                                failed <= 1'b0;
                            end

                            // Valida as copias da FAT antes de publicar o arquivo.
                            FIND_FREE: begin
                                if (free_found) begin
                                    allocated_sector <= data_start + ((allocation - 32'd2) << cluster_shift);
                                    fat_copy <= 8'd0;
                                    read_sector(FAT_CHECK, allocation_fat_sector);
                                end else if (fat_sector_offset < (fat32 ? last_cluster >> 7 : last_cluster >> 8)) begin
                                    fat_sector_offset <= fat_sector_offset + 32'd1;
                                    read_sector(FIND_FREE, sector + 32'd1);
                                end
                            end
                            FAT_CHECK: if (fat32 ? linked_cluster == 0 : next_cluster[15:0] == 0) begin
                                if (fat_copy == last_fat_copy) begin
                                    sector <= allocated_sector;
                                    source <= SAVE_DATA;
                                    state <= WRITE_REQUEST;
                                    failed <= 1'b0;
                                end else begin
                                    fat_copy <= fat_copy + 8'd1;
                                    read_sector(FAT_CHECK, sector + fat_size);
                                end
                            end
                            FAT_EDIT, DIR_EDIT, END_MARKER, FSINFO: begin
                                if (source == END_MARKER && attributes == 8'd0)
                                    prepare_fsinfo;
                                else if (source == FSINFO &&
                                    (fsinfo_head != 32'h41615252 || fsinfo_body != 32'h61417272 ||
                                     fsinfo_tail != 32'hAA550000))
                                    advance_fsinfo;
                                else if ((source != FAT_EDIT || (fat32 ? linked_cluster == 0 : next_cluster[15:0] == 0)) &&
                                         (source != DIR_EDIT || attributes == (slot_was_end ? 8'd0 : 8'hE5))) begin
                                    state <= WRITE_REQUEST;
                                    failed <= 1'b0;
                                end
                            end
                            default: begin end
                        endcase
                    end
                end

                COPY_ERASE_WAIT: if (flash_failed && !copy_valid) begin
                    failed <= 1'b1;
                    state <= FINISHED;
                end else if (flash_erased && !copy_valid) begin
                    validating <= 1'b0;
                    begin_copy_pass;
                end

                COPY_HOLD: if (flash_failed) begin
                    failed <= 1'b1;
                    state <= FINISHED;
                end else if (sector_next) begin
                    if (sectors_remaining == 32'd1)
                        state <= FINISHED;
                    else
                        advance_copy;
                end

                // Calcula a geometria em etapas entre transacoes SPI.
                BPB_PRODUCTS: begin
                    fat_span <= fat_count * {8'd0, fat_size};
                    fat_base <= volume_start + reserved_sectors;
                    active_fat_offset <= fat_size16 == 0 && fat_flags[7]
                        ? fat_flags[3:0] * fat_size : 32'd0;
                    root_cluster_delta <= (root_cluster - 32'd2) << cluster_shift;
                    valid_boot <= signature == 16'hAA55 && bytes_per_sector == 16'd512 &&
                        valid_cluster_size && reserved_sectors != 0 && fat_count != 0 &&
                        fat_size != 0 && volume_end <= 33'h100000000 &&
                        (source == BOOT || volume_size <= partition_size);
                    state <= BPB_ROOT;
                end
                BPB_ROOT: begin
                    root_offset <= fat_span + {24'd0, reserved_sectors};
                    lookup_fat <= fat_base + active_fat_offset;
                    state <= BPB_DATA;
                end
                BPB_DATA: begin
                    data_offset <= root_offset + {8'd0, root_sectors};
                    first_root <= volume_start + root_offset[31:0];
                    state <= BPB_CLUSTERS;
                end
                BPB_CLUSTERS: begin
                    valid_data_offset <= data_offset < {8'd0, volume_size};
                    cluster_count <= (volume_size - data_offset[31:0]) >> cluster_shift;
                    data_start <= volume_start + data_offset[31:0];
                    state <= BPB_VALIDATE;
                end
                BPB_VALIDATE: begin
                    if (valid_boot && valid_data_offset &&
                        (fat_size16 != 0 ?
                            (root_entries != 0 && root_entries[3:0] == 0 &&
                             cluster_count >= 32'd4085 && cluster_count < 32'd65525 &&
                             cluster_count + 32'd1 < (fat_size << 8)) :
                            (root_entries == 0 && fat_version == 0 &&
                             cluster_count >= 32'd65525 && cluster_count <= 32'h0FFFFFEE &&
                             {7'd0, cluster_count} + 39'd1 < ({7'd0, fat_size} << 7) &&
                             root_cluster >= 32'd2 && root_cluster <= cluster_count + 32'd1 &&
                             (!fat_flags[7] || {4'd0, fat_flags[3:0]} < fat_count)))) begin
                        fat32 <= fat_size16 == 0;
                        last_cluster <= fat_size16 != 0 && cluster_count >= 32'h0000FFEF
                            ? 32'h0000FFEF : cluster_count + 32'd1;
                        directory_cluster <= root_cluster;
                        directory_sectors <= fat_size16 != 0
                            ? root_sectors : {24'd0, sectors_per_cluster};
                        read_sector(DIRECTORY, fat_size16 != 0 ? first_root : data_start + root_cluster_delta);
                    end else if (source == BOOT && signature == 16'hAA55 &&
                                 partition_start != 0 && partition_size != 0 &&
                                 (partition_type == 8'h04 || partition_type == 8'h06 ||
                                  partition_type == 8'h0E || partition_type == 8'h0B ||
                                  partition_type == 8'h0C)) begin
                        volume_start <= partition_start;
                        read_sector(VOLUME, partition_start);
                    end else begin
                        failed <= 1'b1;
                        state <= FINISHED;
                    end
                end

                WRITE_REQUEST: if (sd_ready && !sd_busy) begin
                    if (sd_writable) begin
                        write_start <= 1'b1;
                        state <= WRITE_WAIT;
                    end else begin
                        state <= FINISHED;
                        failed <= 1'b1;
                    end
                end

                WRITE_WAIT: if (sd_done) begin
                    state <= FINISHED;
                    failed <= 1'b1;
                    if (!sd_error) case (source)
                        SAVE_DATA: begin
                            if (has_successor)
                                read_sector(END_MARKER, successor_sector);
                            else
                                prepare_fsinfo;
                        end
                        END_MARKER: prepare_fsinfo;
                        FSINFO: advance_fsinfo;
                        FAT_EDIT: begin
                            if (fat_copy == last_fat_copy)
                                read_sector(DIR_EDIT, slot_sector);
                            else begin
                                fat_copy <= fat_copy + 8'd1;
                                read_sector(FAT_EDIT, sector + fat_size);
                            end
                        end
                        DIR_EDIT: begin
                            // Reabre pela raiz e compara o arquivo com a copia da flash na RAM.
                            creating <= 1'b0;
                            confirming <= 1'b1;
                            start_search;
                        end
                        default: begin end
                    endcase
                end

                default: state <= FINISHED;
            endcase
        end
    end
endmodule
