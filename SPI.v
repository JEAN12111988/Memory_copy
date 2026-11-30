/*
Cada ciclo dura 20ns -> 50MHz
Cada HALF_PERIOD dura 25 ciclos -> 500ns -> 1MHz
*/

module SPI #(
    parameter integer HALF_PERIOD = 25,
    parameter integer STARTUP_CYCLES = 500_000
)(
    input  wire clock,
    input  wire enable,
    input  wire [39:0] transmit,
    input  wire [11:0] last_bit_index,
    input wire [7:0] payload_data,
    input wire read_payload,
    output reg payload_valid = 1'b0,
    output wire [7:0] payload_addr,
    input  wire MISO,
    output reg  MOSI = 1'b0,
    output reg  CS = 1'b1,
    output reg  CLK = 1'b0,
    output reg [31:0] receive = 32'd0,
    output reg done = 1'b0
);

    localparam WAIT_START = 2'd0, TRANSFER = 2'd1, FINISHED = 2'd2;
    reg [1:0] state = WAIT_START;       // estado inicial 2'd0
    reg [31:0] startup_count = 32'd0;   //
    reg [31:0] divider = 32'd0;
    reg [11:0] bit_count = 12'd0;
    reg [11:0] transfer_last_bit = 12'd0;
    reg [39:0] transmit_shift = 40'd0;

    // Prefetch the byte for the next SPI bit from synchronous RAM.
    wire [11:0] next_bit = bit_count + 12'd1;
    wire [11:0] payload_bit = next_bit - 12'd40;
    wire [11:0] read_bit = bit_count - 12'd40;
    // Keep the current receive byte addressed until it has been compared.
    assign payload_addr = read_payload ? read_bit[10:3] :
                          (next_bit >= 12'd40 ? payload_bit[10:3] : 8'd0);

    // Mode 0: change MOSI on falling edges, sample MISO on rising edges.
    // Keep CS low for the entire transfer.
    always @(posedge clock) begin
        payload_valid <= 1'b0;
        if (!enable) begin
            state <= WAIT_START;
            startup_count <= 32'd0;
            divider <= 32'd0;
            bit_count <= 12'd0;
            transmit_shift <= 40'd0;
            MOSI <= 1'b0;
            CS <= 1'b1;     // A memória SPI é ativada com CS baixo, então mantemos CS alto até que seja hora de iniciar a transferência. 
            CLK <= 1'b0;
            receive <= 32'd0;
            done <= 1'b0;
        end else begin
            case (state)
                WAIT_START: begin   
                    if (startup_count == STARTUP_CYCLES - 1) begin /* De 0 a 499998, a comparação é falsa */
                        CS <= 1'b0;             // Quando o contador de inicialização atinge 500.000 ciclos, CS é definido como baixo para iniciar a transferência SPI.
                        transmit_shift <= transmit;
                        transfer_last_bit <= last_bit_index;
                        MOSI <= transmit[39];   // Coloca o bit mais significativo em MOSI.
                        state <= TRANSFER;      // Muda para o estado de transferência para iniciar a comunicação SPI.
                    end else begin
                        startup_count <= startup_count + 32'd1; // Incrementa o contador de inicialização a cada ciclo de clock até atingir 500.000 ciclos.
                    end
                end
                TRANSFER: begin
                    if (divider == HALF_PERIOD - 1) begin
                        divider <= 32'd0;                   // Reinicia o contador de clock.
                        if (!CLK) begin
                            CLK <= 1'b1;                    // Define o clock SPI como alto (borda de subida).
                            receive <= {receive[30:0], MISO};
                            if (read_payload && bit_count >= 12'd40 && bit_count[2:0] == 3'd7)
                                payload_valid <= 1'b1;
                        end else begin
                            CLK <= 1'b0;                            // Define o clock SPI como baixo (borda de descida).
                            if (bit_count == transfer_last_bit) begin
                                // Hold CS low for another half-period after CLK falls.
                                MOSI <= 1'b0;                       // Define MOSI como baixo para evitar transmitir bits indesejados após a transferência.
                                state <= FINISHED;                  // Muda para o estado de finalização da transferência.
                            end else begin
                                bit_count <= next_bit;      // incrementa o contador de bits transmitidos.
                                transmit_shift <= {transmit_shift[38:0], 1'b0};
                                if (next_bit < 12'd40)
                                    MOSI <= transmit_shift[38];
                                else if (read_payload)
                                    MOSI <= 1'b0;
                                else
                                    MOSI <= payload_data[~payload_bit[2:0]];
                            end
                        end
                    end else begin
                        divider <= divider + 32'd1; // incrementa o contador de clock a cada ciclo de clock até atingir HALF_PERIOD - 1 (24), momento em que ocorre a transição do clock SPI.
                    end
                end
                FINISHED: begin
                    if (!done) begin
                        if (divider == HALF_PERIOD - 1) begin
                            CS <= 1'b1;                         // Define CS como alto para desativar a memória SPI.
                            done <= 1'b1;                       // Indica que a transferência SPI foi concluída.
                        end else begin
                            divider <= divider + 32'd1;         // incrementa o contador de clock a cada ciclo de clock até atingir HALF_PERIOD - 1 (24), momento em que CS é definido como alto e a transferência é finalizada.
                        end
                    end
                end
                default: state <= WAIT_START;   // Se ocorrer um estado inválido, retorna ao estado de espera.
            endcase
        end
    end
endmodule
