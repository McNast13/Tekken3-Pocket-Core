// Simulation only: the Pocket's GPU VRAM as the core builds it (s11_vram, FULL_RATE=1, LATENCY 5) with a cycle-level model
// of the two CellularRAM chips in place of the pins, so a GPU testbench sees the real controller's timing (busy, posted
// writes, burst continuation, read latency) on the DDRAM port. Used by tests/gpu/gen_tb_gpuframe.py.
// The chip model follows the controller's own slot plan (pocket/core/memory/psx_vram_psram.sv, "Full rate"): it samples
// the pins at every clk edge one edge after the controller drives them; a segment starts on CE# + ADV# low with CRE low;
// read beat b goes on DQ at the edge that marks it (slot LATENCY + 1 + b), so the controller's input register takes it at
// the next edge; write beat b is on the pins from slot LATENCY + 1 + b and continues while CE# stays low.
// Only die 0 is modelled (every VRAM window is on die 0). PRELOAD = 1 loads vram_preload.hex (one 16-bit
// pixel per line, VRAM order: pixel (x, y) at line y * 1024 + x) from the run directory into the first 2 MB (nvc takes no
// string parameters across languages, hence the fixed name).
`default_nettype none
module vram_sim #(
    parameter int PRELOAD = 0
) (
    input  wire         clk2x,
    input  wire         reset,
    output wire         ddr_busy,
    input  wire [7:0]   ddr_burstcnt,
    input  wire [24:0]  ddr_addr,
    output wire [63:0]  ddr_dout,
    output wire         ddr_dout_ready,
    input  wire         ddr_rd,
    input  wire [63:0]  ddr_din,
    input  wire [7:0]   ddr_be,
    input  wire         ddr_we,
    input  wire [7:0]   dump,               // a change writes VRAM to vram_dump_<value>.hex (1-3, else _n; preload format)
    output reg  [31:0]  n_wr_seg = 0,       // write segments started
    output reg  [31:0]  n_wr_word = 0,      // 64-bit words written
    output reg  [31:0]  n_rd_seg = 0,       // read segments started
    output reg  [31:0]  n_busy_clk = 0      // clocks with a segment on the pins (CE# low)
);
    localparam int LAT = 5;
    wire [5:0]  a;
    wire [15:0] dq0_out, dq1_out;
    wire        dq_oe, chip_clk, adv_n, cre, ce0_n, ce1_n, oe_n, we_n, ub0_n, lb0_n, ub1_n, lb1_n;
    reg  [15:0] dq0_in = 16'd0, dq1_in = 16'd0;

    psx_vram_psram #(.FULL_RATE(1'b1), .LATENCY(LAT), .INIT_US(1)) ctl (
        .clk(clk2x), .reset(reset), .park(1'b0),
        .ddr_busy(ddr_busy), .ddr_burstcnt(ddr_burstcnt), .ddr_addr(ddr_addr), .ddr_dout(ddr_dout),
        .ddr_dout_ready(ddr_dout_ready), .ddr_rd(ddr_rd), .ddr_din(ddr_din), .ddr_be(ddr_be), .ddr_we(ddr_we),
        .aux_req(1'b0), .aux_we(1'b0), .aux_addr(21'b0), .aux_din(32'b0), .aux_dout(), .aux_done(), .card_write(),
        .cram0_a(a), .cram0_dq_out(dq0_out), .cram0_dq_oe(dq_oe), .cram0_dq_in(dq0_in), .cram0_clk(chip_clk),
        .cram0_adv_n(adv_n), .cram0_cre(cre), .cram0_ce0_n(ce0_n), .cram0_ce1_n(ce1_n), .cram0_oe_n(oe_n),
        .cram0_we_n(we_n), .cram0_ub_n(ub0_n), .cram0_lb_n(lb0_n),
        .cram1_a(), .cram1_dq_out(dq1_out), .cram1_dq_oe(), .cram1_dq_in(dq1_in), .cram1_clk(),
        .cram1_adv_n(), .cram1_cre(), .cram1_ce0_n(), .cram1_ce1_n(), .cram1_oe_n(), .cram1_we_n(),
        .cram1_ub_n(ub1_n), .cram1_lb_n(lb1_n));

    reg [15:0] m0 [0:(1 << 21) - 1];       // cram0 die 0, halfword index {word[19:0], beat}
    reg [15:0] m1 [0:(1 << 21) - 1];       // cram1
    reg [15:0] pix [0:(1 << 20) - 1];
    integer i;
    initial begin
        for (i = 0; i < (1 << 21); i = i + 1) begin m0[i] = 16'd0; m1[i] = 16'd0; end
        if (PRELOAD != 0) begin
            $readmemh("vram_preload.hex", pix);
            // pixel x, y: DDR word y * 256 + x / 4, lane x % 4 (lane 0 cram0 beat 0, 1 cram1 beat 0, 2 cram0 beat 1, 3 cram1 beat 1)
            for (i = 0; i < (1 << 20); i = i + 1)
                if (i[0]) m1[{i[19:2], i[1]}] = pix[i]; else m0[{i[19:2], i[1]}] = pix[i];
        end
    end

    reg [7:0] dump_d = 8'd0;
    integer fd, j;
    reg [15:0] dw;
    always @(posedge clk2x) begin
        dump_d <= dump;
        if (dump != dump_d) begin
            // (nvc has no $sformatf)
            case (dump)
                8'd1: fd = $fopen("vram_dump_1.hex", "w");
                8'd2: fd = $fopen("vram_dump_2.hex", "w");
                8'd3: fd = $fopen("vram_dump_3.hex", "w");
                default: fd = $fopen("vram_dump_n.hex", "w");
            endcase
            for (j = 0; j < (1 << 20); j = j + 1) begin
                dw = j[0] ? m1[{j[19:2], j[1]}] : m0[{j[19:2], j[1]}];
                $fwrite(fd, "%h\n", dw);
            end
            $fclose(fd);
        end
    end

    reg        seg = 1'b0, seg_we = 1'b0;
    reg [20:0] hw = 21'd0;                  // halfword address of the next beat
    reg [7:0]  n = 8'd0;                    // edges since the launch was sampled
    always @(posedge clk2x) begin
        if (!ce0_n && !cre) n_busy_clk <= n_busy_clk + 1;
        if (ce0_n || cre || !chip_clk) begin
            seg <= 1'b0;
        end else if (!adv_n) begin
            seg <= 1'b1; seg_we <= !we_n; hw <= {a[4:0], dq0_out}; n <= 8'd1;
            if (!we_n) n_wr_seg <= n_wr_seg + 1; else n_rd_seg <= n_rd_seg + 1;
        end else if (seg) begin
            n <= n + 8'd1;
            if (!seg_we && n >= LAT) begin
                dq0_in <= m0[hw]; dq1_in <= m1[hw]; hw <= hw + 21'd1;
            end
            if (seg_we && n >= LAT + 1) begin
                if (!lb0_n) m0[hw][7:0]  <= dq0_out[7:0];
                if (!ub0_n) m0[hw][15:8] <= dq0_out[15:8];
                if (!lb1_n) m1[hw][7:0]  <= dq1_out[7:0];
                if (!ub1_n) m1[hw][15:8] <= dq1_out[15:8];
                if (hw[0]) n_wr_word <= n_wr_word + 1;
                hw <= hw + 21'd1;
            end
        end
    end
endmodule
`default_nettype wire
