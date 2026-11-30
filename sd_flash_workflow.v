module sd_flash_workflow (
    input  wire CLOCK_50,
    input  wire [2:0] switches,
    input  wire sd_wp_n,
    output wire power_reset,
    output wire sd_reader_reset,
    output reg wp_sync = 1'b0,
    input  wire loader_busy,
    input  wire loader_failed,
    input  wire image_ok,
    input  wire image_missing,
    input  wire flash_busy,
    input  wire backup_ok,
    input  wire save_ok,
    output reg scan_start = 1'b0,
    output reg save_start = 1'b0,
    output reg copy_start = 1'b0,
    output reg backup_start = 1'b0,
    output reg program_display = 1'b0,
    output reg backup_display = 1'b0,
    output reg scan_failed = 1'b0,
    output reg backup_failed = 1'b0,
    output reg backup_saved = 1'b0
);
    localparam [2:0] IDLE = 3'd0, SCAN_CARD = 3'd1, PROGRAM_FLASH = 3'd2, READ_FLASH = 3'd3, SAVE_CARD = 3'd4;
    reg [2:0] phase = IDLE;

    reg [2:0] sw_meta = 3'b000, sw_sync = 3'b000, sw_previous = 3'b000;
    reg wp_meta = 1'b0;
    reg [7:0] reset_count = 8'd0;
    wire [2:0] request = sw_sync & ~sw_previous;
    reg sd_activated = 1'b0;

    assign power_reset = !reset_count[7];
    // SW0 tambem reinicializa o cartao para permitir uma nova leitura apos falha.
    assign sd_reader_reset = power_reset | !sd_activated | scan_start | copy_start;

    always @(posedge CLOCK_50) begin
        if (power_reset)
            reset_count <= reset_count + 8'd1;
        sw_meta <= switches;
        sw_sync <= sw_meta;
        sw_previous <= power_reset ? 3'b000 : sw_sync;
        wp_meta <= sd_wp_n;
        wp_sync <= wp_meta;
    end

    // Uma operacao por vez. Cada pedido e um pulso na subida da chave.
    always @(posedge CLOCK_50) begin
        scan_start <= 1'b0;
        copy_start <= 1'b0;
        backup_start <= 1'b0;
        save_start <= 1'b0;
        if (!power_reset) case (phase)
            IDLE: case (request)
                3'b001: begin
                    scan_failed <= 1'b0;
                    backup_failed <= 1'b0;
                    backup_saved <= 1'b0;
                    program_display <= 1'b0;
                    backup_display <= 1'b0;
                    sd_activated <= 1'b1;
                    scan_start <= 1'b1;
                    phase <= SCAN_CARD;
                end
                3'b010: begin
                    sd_activated <= 1'b1;
                    backup_failed <= 1'b0;
                    backup_saved <= 1'b0;
                    backup_display <= 1'b0;
                    program_display <= 1'b1;
                    copy_start <= 1'b1;
                    phase <= PROGRAM_FLASH;
                end
                3'b100: if (image_missing) begin
                    backup_saved <= 1'b0;
                    backup_failed <= !wp_sync;
                    if (wp_sync) begin
                        program_display <= 1'b0;
                        backup_display <= 1'b1;
                        backup_start <= 1'b1;
                        phase <= READ_FLASH;
                    end
                end
                default: begin end
            endcase
            SCAN_CARD: if (!scan_start && !loader_busy) begin
                scan_failed <= loader_failed;
                phase <= IDLE;
            end
            PROGRAM_FLASH: if (!copy_start && !loader_busy && !flash_busy)
                phase <= IDLE;
            READ_FLASH: if (!backup_start && !flash_busy) begin
                if (backup_ok) begin
                    save_start <= 1'b1;
                    phase <= SAVE_CARD;
                end else begin
                    backup_failed <= 1'b1;
                    phase <= IDLE;
                end
            end
            SAVE_CARD: if (!save_start && !loader_busy) begin
                backup_saved <= save_ok;
                backup_failed <= !save_ok;
                phase <= IDLE;
            end
            default: phase <= IDLE;
        endcase
    end
endmodule
