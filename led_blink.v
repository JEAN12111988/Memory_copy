module led_blink #(
    parameter integer BLINK_HALF_CYCLES = 12_500_000
)(
    input  wire clock,
    input  wire enable,
    output reg  blink_on = 1'b0
);
    localparam integer BLINK_COUNT_WIDTH = BLINK_HALF_CYCLES > 1 ? $clog2(BLINK_HALF_CYCLES) : 1;
    reg [BLINK_COUNT_WIDTH-1:0] blink_count = 0;

    always @(posedge clock) begin
        if (!enable) begin
            blink_count <= 0;
            blink_on <= 1'b0;
        end else if (blink_count == BLINK_HALF_CYCLES - 1) begin
            blink_count <= 0;
            blink_on <= ~blink_on;
        end else
            blink_count <= blink_count + 1'b1;
    end
endmodule
