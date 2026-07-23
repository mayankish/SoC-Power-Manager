// ============================================================
// Module      : power_manager
// Project     : power_manager - Tesla AI Hardware Portfolio
// Author      : Mayank
// Description : SoC-level coarse power coordinator. Consumes two advisory
//               sideband status signals that were purpose-built by their
//               own modules for exactly this consumer:
//                 - riscv_ooo_core.core_clk_en  ("advisory: 0 while
//                   halted/faulted/asleep - an SoC-level power manager's
//                   coarse whole-core clock-gate input", per that
//                   module's own header)
//                 - secure_boot.scan_active     ("boot-once-gate-forever" -
//                   goes low permanently once boot_done latches, per that
//                   module's own header)
//               and turns each into a software-gated `enable` line for a
//               clock_gate_behavioral.v ICG instantiated in chip_top,
//               external to both source modules.
//
// Why this does NOT reach inside riscv_ooo_core or secure_boot:
//   Both of those modules are already built and verified. Feeding a
//   power-manager-gated clock into either one's own always-block clock
//   tree would mean re-deriving that whatever race-free behavior was
//   already proven for it still holds under a gated clock - real risk,
//   for a coarse SoC-integration pass, of reintroducing exactly the kind
//   of timing bug this portfolio has spent real effort finding and fixing
//   elsewhere (see core_axi_adapter/README.md). Instead, each source
//   module exposes one already-combinational advisory output; this module
//   only ever reads those outputs and writes brand-new outputs of its
//   own. Nothing here can affect the timing of either source module.
//
// Why power_gated_tensor_coprocessor is NOT wired in here:
//   That module already does its own fine-grained, autonomous, formally-
//   verified runtime power gating (wake_ahead_controller.v) with no
//   external trigger needed or wanted - it is a complete, self-contained
//   IP block from the SoC's point of view. Reaching into it here would
//   duplicate/second-guess machinery that's already correct and already
//   the single most heavily-verified block in this whole portfolio.
//   Software wanting its power/activity telemetry reads that module's own
//   AXI status register directly (S0 on soc_crossbar) - the SoC-level
//   power manager's job is coordinating the two blocks that don't manage
//   themselves (the core, and secure_boot), not overriding the one that
//   already does.
//
// Reset default is GATING DISABLED (both PM_CTRL enable bits reset to 0):
//   out of reset, both gate-enable outputs are forced to 1 (clock always
//   toggles) regardless of the advisory inputs, until software explicitly
//   opts in via PM_CTRL. This matches how real power management usually
//   works - firmware enables gating only after establishing a known-good
//   state, rather than the SoC silently gating clocks before software is
//   ready for that - and it also means a bring-up/debug simulation that
//   never touches PM_CTRL sees plain, ungated clocks everywhere.
// ============================================================

module power_manager #(
    parameter AW = 8,
    parameter DW = 32
)(
    input  wire clk,
    input  wire rst_n,

    // ---- Advisory status inputs (read-only; see header) ----
    input  wire core_clk_en_i,       // riscv_ooo_core.core_clk_en
    input  wire core_halted_i,       // riscv_ooo_core.core_halted   (telemetry only)
    input  wire core_faulted_i,      // riscv_ooo_core.core_faulted  (telemetry only)
    input  wire core_sleeping_i,     // riscv_ooo_core.core_sleeping (telemetry only)
    input  wire boot_scan_active_i,  // secure_boot.scan_active
    input  wire boot_done_i,         // secure_boot.boot_done        (telemetry only)
    input  wire boot_ok_i,           // secure_boot.boot_ok          (telemetry only)

    // ---- Gate-enable outputs: wire straight into clock_gate_behavioral's
    //      `enable` port at chip_top, one ICG per gated clock domain ----
    output wire core_gate_en_o,      // 1 = core clock free-runs, 0 = gated off
    output wire boot_gate_en_o,      // 1 = secure_boot clock free-runs, 0 = gated off

    // ---- AXI4-Lite slave (S3 on soc_crossbar, base 0x3000) ----
    input  wire [AW-1:0]  s_awaddr,
    input  wire           s_awvalid,
    output reg            s_awready,
    input  wire [DW-1:0]  s_wdata,
    input  wire [DW/8-1:0] s_wstrb,
    input  wire           s_wvalid,
    output reg            s_wready,
    output reg  [1:0]     s_bresp,
    output reg             s_bvalid,
    input  wire            s_bready,
    input  wire [AW-1:0]   s_araddr,
    input  wire            s_arvalid,
    output reg             s_arready,
    output reg  [DW-1:0]   s_rdata,
    output reg  [1:0]      s_rresp,
    output reg             s_rvalid,
    input  wire            s_rready
);

localparam ADDR_STATUS = 8'h00;   // RO  telemetry mirror
localparam ADDR_CTRL   = 8'h04;   // RW  bit0=CORE_GATE_EN, bit1=BOOT_GATE_EN

reg [1:0] pm_ctrl_r;   // [0]=core gating allowed, [1]=boot gating allowed

wire core_gate_allowed = pm_ctrl_r[0];
wire boot_gate_allowed = pm_ctrl_r[1];

// Core: while gating is disallowed, force the ICG enable high (never gate).
// While allowed, follow the core's own advisory signal directly.
assign core_gate_en_o = !core_gate_allowed ? 1'b1 : core_clk_en_i;

// Boot: while gating is disallowed, force the ICG enable high (never gate).
// While allowed, enable = scan_active directly - the clock must keep
// toggling WHILE secure_boot is still scanning (scan_active=1), then gate
// off the moment scan_active drops to 0 (scan finished). secure_boot
// latches scan_active low permanently once boot_done sets, so "gate
// forever" falls out for free from that latch - not re-implemented here.
assign boot_gate_en_o = !boot_gate_allowed ? 1'b1 : boot_scan_active_i;

wire [DW-1:0] status_word = {
    24'b0,
    boot_ok_i,          // bit 7
    boot_done_i,        // bit 6
    boot_scan_active_i, // bit 5
    core_faulted_i,     // bit 4
    core_sleeping_i,    // bit 3
    core_halted_i,      // bit 2
    core_clk_en_i,      // bit 1
    1'b0                // bit 0 reserved
};

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        pm_ctrl_r <= 2'b00;   // gating disabled by default - see header
    end
end

// ---- AXI4-Lite write channel: only ADDR_CTRL is writable; any other
//      address is accepted (OKAY) as a no-op, matching secure_boot's
//      "writes never fault" convention for a small status/config block ----
reg wr_pending;
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        s_awready <= 1'b0; s_wready <= 1'b0; s_bvalid <= 1'b0; s_bresp <= 2'b00;
        wr_pending <= 1'b0;
    end else begin
        s_awready <= 1'b0; s_wready <= 1'b0;
        if (!wr_pending) begin
            if (s_awvalid && s_wvalid) begin
                s_awready  <= 1'b1;
                s_wready   <= 1'b1;
                wr_pending <= 1'b1;
                if (s_awaddr == ADDR_CTRL) begin
                    if (s_wstrb[0]) pm_ctrl_r <= s_wdata[1:0];
                end
            end
        end else if (!s_bvalid) begin
            s_bvalid <= 1'b1;
            s_bresp  <= 2'b00;
        end else if (s_bvalid && s_bready) begin
            s_bvalid   <= 1'b0;
            wr_pending <= 1'b0;
        end
    end
end

reg rd_pending;
reg [AW-1:0] ar_addr_r;
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        s_arready <= 1'b0; s_rvalid <= 1'b0; s_rresp <= 2'b00; s_rdata <= {DW{1'b0}};
        rd_pending <= 1'b0;
    end else begin
        s_arready <= 1'b0;
        if (!rd_pending) begin
            if (s_arvalid) begin
                s_arready  <= 1'b1;
                ar_addr_r  <= s_araddr;
                rd_pending <= 1'b1;
            end
        end else if (!s_rvalid) begin
            case (ar_addr_r)
                ADDR_STATUS: s_rdata <= status_word;
                ADDR_CTRL:   s_rdata <= {{(DW-2){1'b0}}, pm_ctrl_r};
                default:     s_rdata <= {DW{1'b0}};
            endcase
            s_rresp  <= 2'b00;
            s_rvalid <= 1'b1;
        end else if (s_rvalid && s_rready) begin
            s_rvalid   <= 1'b0;
            rd_pending <= 1'b0;
        end
    end
end

endmodule
