// ============================================================
// Testbench  : tb_power_manager
// Project    : power_manager - Tesla AI Hardware Portfolio
// Author     : Mayank
// Description: Drives the two advisory status inputs (core_clk_en_i,
//              boot_scan_active_i) directly (no need for real
//              riscv_ooo_core/secure_boot instances - both already have
//              their own dedicated testbenches proving those signals
//              behave correctly; this testbench's job is only to prove
//              power_manager reacts to them correctly). Checks:
//                1. Reset default = gating disabled -> both gate-enable
//                   outputs forced to 1 regardless of advisory inputs.
//                2. STATUS register bit-mirrors the advisory inputs.
//                3. Enabling core gating only: core_gate_en_o follows
//                   core_clk_en_i; boot_gate_en_o stays forced to 1.
//                4. Enabling boot gating only: boot_gate_en_o = 1 while
//                   scan_active=1 (still scanning - clock must NOT stop),
//                   drops to 0 once scan_active=0 (scan finished - gate
//                   forever). This is the exact polarity a first-draft
//                   of this module got backwards (see README) - the
//                   sequence below directly exercises both phases.
//                5. Enabling both simultaneously, independent behavior.
//                6. CTRL register read-back matches what was written.
// ============================================================

`timescale 1ns/1ps

module tb_power_manager;

localparam AW = 8;
localparam DW = 32;

reg clk, rst_n;
reg core_clk_en_i, core_halted_i, core_faulted_i, core_sleeping_i;
reg boot_scan_active_i, boot_done_i, boot_ok_i;
wire core_gate_en_o, boot_gate_en_o;

reg  [AW-1:0] s_awaddr; reg s_awvalid; wire s_awready;
reg  [DW-1:0] s_wdata;  reg [DW/8-1:0] s_wstrb; reg s_wvalid; wire s_wready;
wire [1:0] s_bresp; wire s_bvalid; reg s_bready;
reg  [AW-1:0] s_araddr; reg s_arvalid; wire s_arready;
wire [DW-1:0] s_rdata; wire [1:0] s_rresp; wire s_rvalid; reg s_rready;

power_manager #(.AW(AW), .DW(DW)) dut (
    .clk(clk), .rst_n(rst_n),
    .core_clk_en_i(core_clk_en_i), .core_halted_i(core_halted_i),
    .core_faulted_i(core_faulted_i), .core_sleeping_i(core_sleeping_i),
    .boot_scan_active_i(boot_scan_active_i), .boot_done_i(boot_done_i), .boot_ok_i(boot_ok_i),
    .core_gate_en_o(core_gate_en_o), .boot_gate_en_o(boot_gate_en_o),
    .s_awaddr(s_awaddr), .s_awvalid(s_awvalid), .s_awready(s_awready),
    .s_wdata(s_wdata), .s_wstrb(s_wstrb), .s_wvalid(s_wvalid), .s_wready(s_wready),
    .s_bresp(s_bresp), .s_bvalid(s_bvalid), .s_bready(s_bready),
    .s_araddr(s_araddr), .s_arvalid(s_arvalid), .s_arready(s_arready),
    .s_rdata(s_rdata), .s_rresp(s_rresp), .s_rvalid(s_rvalid), .s_rready(s_rready)
);

initial clk = 1'b0;
always #5 clk = ~clk;

initial begin
    $dumpfile("sim/tb_power_manager.vcd");
    $dumpvars(0, tb_power_manager);
end

integer errors;

task axi_write(input [AW-1:0] a, input [DW-1:0] d);
begin
    @(posedge clk);
    s_awaddr <= a; s_awvalid <= 1'b1;
    s_wdata  <= d; s_wstrb <= 4'hF; s_wvalid <= 1'b1;
    s_bready <= 1'b1;
    @(posedge clk);
    while (!(s_awready && s_wready)) @(posedge clk);
    s_awvalid <= 1'b0; s_wvalid <= 1'b0;
    while (!s_bvalid) @(posedge clk);
    @(posedge clk);
    s_bready <= 1'b0;
end
endtask

task axi_read(input [AW-1:0] a, output [DW-1:0] d);
begin
    @(posedge clk);
    s_araddr <= a; s_arvalid <= 1'b1; s_rready <= 1'b1;
    @(posedge clk);
    while (!s_arready) @(posedge clk);
    s_arvalid <= 1'b0;
    while (!s_rvalid) @(posedge clk);
    d = s_rdata;
    @(posedge clk);
    s_rready <= 1'b0;
end
endtask

reg [DW-1:0] rd;

initial begin
    rst_n = 1'b0;
    core_clk_en_i = 1'b1; core_halted_i = 1'b0; core_faulted_i = 1'b0; core_sleeping_i = 1'b0;
    boot_scan_active_i = 1'b0; boot_done_i = 1'b0; boot_ok_i = 1'b0;
    s_awaddr=0; s_awvalid=0; s_wdata=0; s_wstrb=0; s_wvalid=0; s_bready=0;
    s_araddr=0; s_arvalid=0; s_rready=0;
    errors = 0;
    repeat (4) @(negedge clk);
    rst_n = 1'b1;
    repeat (2) @(posedge clk);

    $display("==============================================");

    // ---- 1. reset default: gating disabled, both outputs forced to 1 ----
    core_clk_en_i = 1'b0;          // "please gate me"
    boot_scan_active_i = 1'b1;     // "still scanning" (would demand enable=1 anyway, but test the disabled-path forcing separately below with scan_active=0 too)
    @(posedge clk); #1;
    if (core_gate_en_o !== 1'b1) begin
        $display("ERROR: gating disabled but core_gate_en_o=%0b (expected 1, forced)", core_gate_en_o);
        errors = errors + 1;
    end else $display("OK: reset default - gating disabled, core_gate_en_o forced to 1 despite core_clk_en_i=0");

    boot_scan_active_i = 1'b0;     // "scan finished" - would demand enable=0, but gating still disabled
    @(posedge clk); #1;
    if (boot_gate_en_o !== 1'b1) begin
        $display("ERROR: gating disabled but boot_gate_en_o=%0b (expected 1, forced)", boot_gate_en_o);
        errors = errors + 1;
    end else $display("OK: reset default - gating disabled, boot_gate_en_o forced to 1 despite scan_active=0");

    // ---- 2. STATUS register mirrors advisory inputs ----
    core_clk_en_i = 1'b0; core_halted_i = 1'b1; core_faulted_i = 1'b0; core_sleeping_i = 1'b1;
    boot_scan_active_i = 1'b1; boot_done_i = 1'b0; boot_ok_i = 1'b0;
    @(posedge clk);
    axi_read(8'h00, rd);
    // {24'b0, boot_ok(7), boot_done(6), scan_active(5), faulted(4), sleeping(3), halted(2), clk_en(1), 0}
    if (rd[7:1] !== 7'b0010110) begin
        $display("ERROR: STATUS[7:1]=%0b, expected 7'b0010110 (boot_ok=0,boot_done=0,scan=1,fault=0,sleep=1,halt=1,clken=0)", rd[7:1]);
        errors = errors + 1;
    end else $display("OK: STATUS register correctly mirrors advisory inputs (%0b)", rd[7:1]);

    // ---- 3. enable core gating only; boot gating stays off ----
    $display("--- enable CORE gating only (CTRL=2'b01) ---");
    axi_write(8'h04, 32'h0000_0001);
    boot_scan_active_i = 1'b1;   // would demand boot_gate_en_o=1 anyway; real test is disabled-path below
    core_clk_en_i = 1'b0;
    @(posedge clk); #1;
    if (core_gate_en_o !== 1'b0) begin
        $display("ERROR: core gating enabled, core_clk_en_i=0, but core_gate_en_o=%0b (expected 0)", core_gate_en_o);
        errors = errors + 1;
    end else $display("OK: core gating enabled - core_gate_en_o follows core_clk_en_i=0 -> 0");

    core_clk_en_i = 1'b1;
    @(posedge clk); #1;
    if (core_gate_en_o !== 1'b1) begin
        $display("ERROR: core gating enabled, core_clk_en_i=1, but core_gate_en_o=%0b (expected 1)", core_gate_en_o);
        errors = errors + 1;
    end else $display("OK: core gating enabled - core_gate_en_o follows core_clk_en_i=1 -> 1");

    boot_scan_active_i = 1'b0;   // scan "finished" but BOOT gating still not enabled
    @(posedge clk); #1;
    if (boot_gate_en_o !== 1'b1) begin
        $display("ERROR: boot gating still disabled but boot_gate_en_o=%0b (expected 1, forced)", boot_gate_en_o);
        errors = errors + 1;
    end else $display("OK: boot gating still disabled - boot_gate_en_o stays forced to 1");

    // ---- 4. enable boot gating only; the exact scenario a first draft
    //         of this module got backwards - see README ----
    $display("--- enable BOOT gating only (CTRL=2'b10) ---");
    axi_write(8'h04, 32'h0000_0002);
    core_clk_en_i = 1'b0;   // core gating now disabled again; must stay forced to 1
    boot_scan_active_i = 1'b1;   // still scanning - clock MUST keep running
    @(posedge clk); #1;
    if (boot_gate_en_o !== 1'b1) begin
        $display("ERROR: boot gating enabled, scan_active=1 (still scanning), but boot_gate_en_o=%0b (expected 1 - must not stop the scan!)", boot_gate_en_o);
        errors = errors + 1;
    end else $display("OK: boot gating enabled, still scanning -> boot_gate_en_o=1 (clock keeps running)");

    if (core_gate_en_o !== 1'b1) begin
        $display("ERROR: core gating disabled but core_gate_en_o=%0b (expected 1, forced)", core_gate_en_o);
        errors = errors + 1;
    end else $display("OK: core gating disabled - core_gate_en_o stays forced to 1");

    boot_scan_active_i = 1'b0;   // scan finished -> gate off, forever (secure_boot latches this)
    @(posedge clk); #1;
    if (boot_gate_en_o !== 1'b0) begin
        $display("ERROR: boot gating enabled, scan finished (scan_active=0), but boot_gate_en_o=%0b (expected 0 - gate off)", boot_gate_en_o);
        errors = errors + 1;
    end else $display("OK: boot gating enabled, scan finished -> boot_gate_en_o=0 (gated off, boot-once-gate-forever)");

    // ---- 5. enable both; independent behavior ----
    $display("--- enable BOTH (CTRL=2'b11) ---");
    axi_write(8'h04, 32'h0000_0003);
    core_clk_en_i = 1'b1; boot_scan_active_i = 1'b0;
    @(posedge clk); #1;
    if (core_gate_en_o !== 1'b1 || boot_gate_en_o !== 1'b0) begin
        $display("ERROR: both enabled - core_gate_en_o=%0b (exp 1) boot_gate_en_o=%0b (exp 0)", core_gate_en_o, boot_gate_en_o);
        errors = errors + 1;
    end else $display("OK: both gating enabled - each output tracks its own input independently");

    // ---- 6. CTRL register read-back ----
    axi_read(8'h04, rd);
    if (rd[1:0] !== 2'b11) begin
        $display("ERROR: CTRL read-back = %0b, expected 2'b11", rd[1:0]);
        errors = errors + 1;
    end else $display("OK: CTRL register read-back = %0b", rd[1:0]);

    repeat (5) @(posedge clk);
    $display("==============================================");
    if (errors == 0)
        $display("TB_POWER_MANAGER: PASS (0 errors)");
    else
        $display("TB_POWER_MANAGER: FAIL (%0d errors)", errors);
    $display("==============================================");
    $finish;
end

initial begin
    #100000;
    $display("TB_POWER_MANAGER: FAIL (global timeout)");
    $finish;
end

endmodule
