// Define o oscilador de 50 MHz no TimeQuest usando o proprio RTL.
(* altera_attribute = "-name SDC_STATEMENT \"create_clock -name CLOCK_50 -period 20.000 [get_ports {CLOCK_50}]\"" *)
module top #(
    parameter integer BLINK_HALF_CYCLES = 12_500_000,
    parameter [31:0] IMAGE_BYTES = 32'h01800000
)(
    input  wire CLOCK_50,
    input  wire SW0,    // Busca IMAGE.BIN no cartao.
    input  wire SW1,    // Copia o cartao para a flash externa.
    input  wire SW2,    // Copia a flash externa para um cartao sem IMAGE.BIN.
    input  wire MISO,
    output wire MOSI,
    output wire CS,
    output wire CLK,
    output wire LEDG_0, // Indica que a flash externa contem uma IMAGE.BIN valida.
    output wire LEDG_1, // Indica que a flash externa contem uma IMAGE.BIN valida apos programacao.
    output wire LEDG_2, // Indica que a flash externa foi apagada com sucesso apos programacao.
    output wire LEDG_3, // Indica que a flash externa foi programada com sucesso.
    output wire LEDG_4, // Indica que a flash externa falhou na programacao.
    output wire LEDG_5, // Indica que a backup da flash externa foi concluida com sucesso.
    output wire LEDG_6, // Indica que a backup da flash externa falhou.
    output wire LEDG_7, // Indica que a backup da flash externa foi salva com sucesso.
    output wire SD_CLK,
    output wire SD_CMD,
    input  wire SD_DAT0, // MISO
    output wire SD_DAT3, // CS
    input  wire SD_WP_N  // Write Protect
);
    wire power_reset, sd_reader_reset, wp_sync;
    wire scan_start, save_start;
    wire copy_start, copy_valid, sector_ready, sector_next, backup_start;
    wire program_display, backup_display;
    wire scan_failed, backup_failed, backup_saved;
    wire blink_on;

    wire spi_enable, done;
    wire [39:0] spi_transmit;
    wire [11:0] spi_last_bit_index;
    wire [31:0] spi_receive;
    wire image_page, read_payload, payload_valid, backup_valid;
    wire [7:0] payload_addr, payload_data;
    wire flash_busy, jedec_ok, erase_ok, program_ok, verify_ok, backup_ok, flash_failed;
    wire sd_read_start, sd_write_start, sd_ready, sd_busy, sd_valid, sd_done, sd_error;
    wire [31:0] sd_sector;
    wire [7:0] sd_data, sd_write_data;
    wire [8:0] sd_index, sd_write_index;
    wire loader_busy, loader_failed, image_ok, image_missing, save_ok;

    assign LEDG_0 = image_ok | (scan_failed & blink_on);
    assign LEDG_1 = program_display & jedec_ok;
    assign LEDG_2 = program_display & erase_ok;
    assign LEDG_3 = program_display & program_ok;
    assign LEDG_4 = program_display & (verify_ok | ((flash_failed | loader_failed) & blink_on));
    assign LEDG_5 = backup_display & jedec_ok;
    assign LEDG_6 = backup_display & backup_ok;
    assign LEDG_7 = backup_saved | (backup_failed & blink_on);

    led_blink #(.BLINK_HALF_CYCLES(BLINK_HALF_CYCLES)) u_led_blink (
        .clock(CLOCK_50),
        .enable(scan_failed | (program_display & (flash_failed | loader_failed)) | backup_failed),
        .blink_on(blink_on)
    );

    sd_flash_workflow u_sd_flash_workflow (
        .CLOCK_50(CLOCK_50), .switches({SW2, SW1, SW0}), .sd_wp_n(SD_WP_N),
        .power_reset(power_reset), .sd_reader_reset(sd_reader_reset), .wp_sync(wp_sync),
        .loader_busy(loader_busy), .loader_failed(loader_failed), .image_ok(image_ok),
        .image_missing(image_missing), .flash_busy(flash_busy), .backup_ok(backup_ok), .save_ok(save_ok),
        .scan_start(scan_start), .save_start(save_start),
        .copy_start(copy_start), .backup_start(backup_start),
        .program_display(program_display), .backup_display(backup_display),
        .scan_failed(scan_failed), .backup_failed(backup_failed), .backup_saved(backup_saved)
    );

    // O flash_controller e o SPI sao instanciados para permitir a programacao da flash externa.
    flash_controller #(.IMAGE_BYTES(IMAGE_BYTES)) u_flash_controller (
        .CLOCK_50(CLOCK_50), .clear_program(copy_start), .program_start(copy_valid), .backup_start(backup_start),
        .source_failed(loader_failed), .sector_ready(sector_ready), .sector_next(sector_next),
        .image_page(image_page), .done(done), .spi_receive(spi_receive),
        .read_payload(read_payload), .payload_valid(payload_valid), .payload_data(payload_data),
        .backup_valid(backup_valid), .busy(flash_busy), .spi_enable(spi_enable),
        .spi_transmit(spi_transmit), .spi_last_bit_index(spi_last_bit_index),
        .jedec_ok(jedec_ok), .erase_ok(erase_ok), .program_ok(program_ok),
        .verify_ok(verify_ok), .backup_ok(backup_ok), .failed(flash_failed)
    );

    // O SPI e instanciado para permitir a programacao da flash externa e a leitura do cartao SD.
    SPI u_spi (
        .clock(CLOCK_50), .enable(spi_enable), .transmit(spi_transmit),
        .last_bit_index(spi_last_bit_index), .payload_addr(payload_addr),
        .read_payload(read_payload), .payload_valid(payload_valid), .payload_data(payload_data),
        .MISO(MISO), .MOSI(MOSI), .CS(CS), .CLK(CLK), .receive(spi_receive), .done(done)
    );

    sd_reader u_sd_reader (
        .clock(CLOCK_50), .reset(sd_reader_reset), .read_start(sd_read_start),
        .write_start(sd_write_start), .write_data(sd_write_data), .write_index(sd_write_index),
        .sector(sd_sector), .sd_miso(SD_DAT0), .sd_mosi(SD_CMD), .sd_clk(SD_CLK),
        .sd_cs(SD_DAT3), .ready(sd_ready), .busy(sd_busy), .data(sd_data),
        .data_index(sd_index), .data_valid(sd_valid), .done(sd_done), .error(sd_error)
    );
    
    // O SD_WP_N e sincronizado para evitar metastabilidade.
    sd_image_loader #(.IMAGE_BYTES(IMAGE_BYTES)) u_sd_image_loader (
        .clock(CLOCK_50), .reset(power_reset), .scan_start(scan_start), .save_start(save_start),
        .copy_start(copy_start), .copy_valid(copy_valid), .flash_erased(erase_ok),
        .flash_failed(flash_failed), .sector_next(sector_next), .sector_ready(sector_ready),
        .sd_ready(sd_ready), .sd_busy(sd_busy), .sd_data(sd_data), .sd_index(sd_index),
        .sd_valid(sd_valid), .sd_done(sd_done), .sd_error(sd_error), .sd_writable(wp_sync),
        .read_start(sd_read_start), .write_start(sd_write_start), .sector(sd_sector),
        .sd_write_index(sd_write_index), .sd_write_data(sd_write_data),
        .image_addr({image_page, payload_addr}), .image_data(payload_data), .backup_valid(backup_valid),
        .backup_data(spi_receive[7:0]), .image_ok(image_ok), .image_missing(image_missing),
        .save_ok(save_ok), .failed(loader_failed), .busy(loader_busy)
    );
endmodule
