# power_manager

A coarse, software-controlled power coordinator: it reads two advisory
status signals — "is the core idle" and "is a boot scan still running" —
purpose-built by their own modules, and turns each into an independent,
software-gated enable line for an external clock-gating cell, one per
gated clock domain.

## Tech stack

| Layer | Tool |
|---|---|
| HDL | Verilog (IEEE 1364-2005) |
| Simulation | Icarus Verilog (`iverilog` / `vvp`) |
| Waveform viewing | GTKWave |
| Synthesis / netlist extraction | Yosys (`write_json`) |
| Circuit diagrams | [netlistsvg](https://github.com/nturley/netlistsvg) |

## Background

Dynamic power management — deciding, at runtime, when a piece of digital
logic can have its clock (or its power) turned off because it currently
has nothing useful to do — is one of the oldest and most effective
techniques for reducing a chip's power draw, precisely because
unclocked logic burns close to zero dynamic power regardless of how
complex it is. The general design-space survey of these techniques
(policy-driven gating, predictive vs. reactive triggers, the trade-off
between how fine-grained a gating domain is and how much overhead
coordinating it costs) is well established in the power-management
literature [1], and the specific mechanism used here — inserting a
clock-gating cell that a control signal enables or disables, verified
at the RTL level rather than trusted to a synthesis tool's automatic
clock-gating pass — is a standard, well-studied technique for getting
predictable, verifiable power savings out of exactly this kind of
"logic that is sometimes idle" scenario [2].

The design choice worth calling out is *where* the gating happens. This
module does not reach inside the core or the boot-scan logic and gate
either one's internal clock tree directly — it only reads an
already-computed, already-combinational advisory signal that each
source module exposes for exactly this purpose, and drives brand-new
outputs of its own. Nothing this module does can affect either source
module's internal timing, which matters because re-deriving that a
module's internal race-free behavior still holds under a newly gated
clock is real, easy-to-get-wrong verification work — better avoided
entirely than redone under time pressure.

## Architecture

Two circuit-level views, generated directly from the RTL (Yosys
`write_json` + [netlistsvg](https://github.com/nturley/netlistsvg)),
split along the module's two functions:

**Gating-decision logic** — the core-gate and boot-gate enable
derivation from the two advisory inputs and the control register:

![power_manager gating logic](docs/images/power_manager_gating.svg)

**AXI4-Lite register interface** — the software-visible status/control
registers built on top of the gating logic above:

![power_manager AXI register interface](docs/images/power_manager_axi.svg)

## Reset default: gating disabled

Out of reset, both gate-enable outputs are forced high (clocks always
toggle) regardless of the advisory inputs, until software explicitly
opts in by writing the control register. This mirrors how real power
management firmware works — gating is enabled only after the system has
reached a known-good state — and it means a bring-up or debug simulation
that never touches the control register sees plain, ungated clocks
everywhere.

## A polarity bug, found and fixed before first simulation

The first draft of the boot-gating expression had the enable polarity
backwards: it gated the boot-scan module's clock *off* while the scan
was still actively running, which would have frozen the scan itself
mid-computation. The correct behavior is the opposite — the clock must
keep running for the entire duration of the scan, and only gate off
once the scan reports it has finished. This was caught by re-deriving
the intended behavior from the boot-scan module's own definition of
"still scanning" before running anything, and fixed to follow that
signal directly rather than its inverse. The testbench exercises both
phases explicitly — clock enabled while still scanning, clock gated off
once the scan completes — so this polarity is actually tested, not just
asserted in a comment.

## Registers (32-bit, byte offsets)

| Offset | Name | Access | Meaning |
|--------|------|--------|---------|
| 0x00 | PM_STATUS | RO | `{24'b0, boot_ok, boot_done, scan_active, core_faulted, core_sleeping, core_halted, core_clk_en, 0}` |
| 0x04 | PM_CTRL | RW | bit0 = core-gate enable, bit1 = boot-gate enable (both reset to 0) |

## Verified

`tb/tb_power_manager.v` drives the two advisory inputs directly (each
source module already has its own dedicated testbench proving those
signals are correct — this testbench's only job is proving this module
reacts to them correctly): reset default forces both outputs high
regardless of inputs; the status register mirrors the advisory inputs
exactly; core gating alone follows its input independently of boot
gating; boot gating alone shows the correct polarity described above;
both gates enabled simultaneously behave independently; and the control
register reads back what was written.

```bash
iverilog -g2005 -o sim/tb.vvp rtl/power_manager.v tb/tb_power_manager.v
vvp sim/tb.vvp
# TB_POWER_MANAGER: PASS (0 errors)
```

### Proof of execution

GTKWave capture of the run above — `boot_scan_active_i` held high while
`boot_gate_en_o` stays high (never gates the scan mid-run), and
`pm_ctrl_r` toggling `core_gate_en_o`/`boot_gate_en_o` independently
once software writes the control register:

![power_manager simulation waveform](docs/images/power_manager_waveform.png)

Full-resolution waveform: [`docs/images/gtkwave_out.pdf`](docs/images/gtkwave_out.pdf).

Circuit diagram regeneration commands: `docs/NETLIST_DIAGRAMS.md`.

## What's out of scope

No DVFS, no retention, no per-core voltage domains — this gates two
clocks on or off, nothing more. No automatic policy — software must
explicitly opt in by writing the control register; there is no hidden
idle timer or heuristic deciding to gate on its own.

## References

1. L. Benini, A. Bogliolo, and G. De Micheli, "A Survey of Design
   Techniques for System-Level Dynamic Power Management," *IEEE
   Transactions on Very Large Scale Integration (VLSI) Systems*, vol. 8,
   no. 3, pp. 299–316, 2000.
2. M. Donno, A. Ivaldi, L. Benini, and E. Macii, "Clock-Tree Power
   Optimization Based on RTL Clock-Gating," *Proceedings of the 40th
   Design Automation Conference (DAC)*, pp. 622–627, 2003.
