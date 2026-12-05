// t3_fps_overlay check: video timing (640 x 240 active per field) + game-frame PC pulses at a chosen rate; checks the BCD count
// after each 60-frame window and writes the last field as fps.ppm. Run: tests/fps/run.sh
`timescale 1ns/1ps
`default_nettype none
module tb_fps;
    reg clk1x = 0, clk_vid = 0;
    always #14.76 clk1x = ~clk1x;          // 33.87 MHz
    always #9.31  clk_vid = ~clk_vid;      // 53.7 MHz
    reg ce = 0, hs = 0, vs = 0, hbl = 1, vbl = 1;
    reg [23:0] rgb = 24'h808080;
    reg [31:0] pc = 32'h80000000;
    wire [23:0] out;
    reg enable = 1;
    t3_fps_overlay dut (.clk1x(clk1x), .pc(pc), .clk_vid(clk_vid), .enable(enable), .ce(ce), .hs(hs), .vs(vs), .hbl(hbl), .vbl(vbl),
                        .rgb_in(rgb), .rgb_out(out));
    // video: ce every 2nd clk_vid; line = 640 active + 160 blank; field = 240 active + 22 blank lines
    integer hx = 0, vy = 0, frames = 0, div = 0;
    integer fh, px;
    reg capture = 0;
    always @(posedge clk_vid) begin
        div <= div + 1; ce <= (div % 2) == 0;
        if ((div % 2) == 0) begin
            hbl <= !(hx < 640) ; vbl <= !(vy < 240);
            hs <= (hx >= 660 && hx < 700); vs <= (vy >= 245 && vy < 248);
            rgb <= {hx[7:0], vy[7:0], 8'h80};
            if (hx == 799) begin hx <= 0; if (vy == 261) begin vy <= 0; frames <= frames + 1; end else vy <= vy + 1; end
            else hx <= hx + 1;
        end
    end
    // write the overlay's output for one whole field (pixels sampled with ce, active area only)
    always @(posedge clk_vid) if (capture && ce && !hbl && !vbl) $fwrite(fh, "%c%c%c", out[23:16], out[15:8], out[7:0]);
    // game frames: RATE per 60 video frames (pulse the PC to 0x801BBC78 for a few clocks once per game frame)
    integer rate, k, errors = 0;
    task automatic run_rate(input integer r);
        integer f0, n;
        begin
            rate = r; n = 0;
            f0 = frames;
            while (frames < f0 + 120) begin
                @(posedge vs);
                if (((frames - f0) * r) / 60 != ((frames - f0 + 1) * r) / 60) begin
                    repeat (2000) @(posedge clk1x);
                    pc <= 32'h801BBC78; repeat (3) @(posedge clk1x); pc <= 32'h801BBC7C;
                end
            end
        end
    endtask
    function [7:0] bcd(input integer v); bcd = ((v / 10) << 4) | (v % 10); endfunction
    initial begin
        repeat (3) @(posedge vs);
        run_rate(45); #1; $display("rate 45 -> shown %h", dut.shown); if (dut.shown !== bcd(45)) errors = errors + 1;
        run_rate(60); #1; $display("rate 60 -> shown %h", dut.shown); if (dut.shown !== bcd(60)) errors = errors + 1;
        run_rate(30); #1; $display("rate 30 -> shown %h", dut.shown); if (dut.shown !== bcd(30)) errors = errors + 1;
        run_rate(59); #1; $display("rate 59 -> shown %h", dut.shown); if (dut.shown !== bcd(59)) errors = errors + 1;
        // picture of the current value (59 -> green): one field
        @(posedge vs); @(negedge vbl);
        fh = $fopen("fps.ppm", "wb"); $fwrite(fh, "P6\n640 240\n255\n"); capture = 1;
        @(posedge vbl); capture = 0; $fclose(fh);
        enable = 0;
        $display("%s errors=%0d", errors ? "FAIL" : "PASS", errors);
        $finish;
    end
endmodule
