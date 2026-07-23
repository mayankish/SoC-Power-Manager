# Regenerating the circuit diagrams

Run from this repository's root. Requires Yosys and
[netlistsvg](https://github.com/nturley/netlistsvg) (`npm install -g netlistsvg`).

No sub-modules of its own, so both diagrams are a functional split by
output signal (`%ci*` traces backward from each output group to just the
logic that drives it) rather than an architecture view.

```bash
mkdir -p docs/images

# gating-decision logic
yosys -p "
read_verilog rtl/power_manager.v
hierarchy -top power_manager
proc
opt_clean
select -set grp power_manager/core_gate_en_o power_manager/boot_gate_en_o %ci*
select power_manager/* @grp %d
delete
select power_manager
write_json -selected docs/images/power_manager_gating.json
"
netlistsvg docs/images/power_manager_gating.json -o docs/images/power_manager_gating.svg

# AXI register interface
yosys -p "
read_verilog rtl/power_manager.v
hierarchy -top power_manager
proc
opt_clean
select -set grp power_manager/s_awready power_manager/s_wready power_manager/s_bresp power_manager/s_bvalid power_manager/s_arready power_manager/s_rdata power_manager/s_rresp power_manager/s_rvalid %ci*
select power_manager/* @grp %d
delete
select power_manager
write_json -selected docs/images/power_manager_axi.json
"
netlistsvg docs/images/power_manager_axi.json -o docs/images/power_manager_axi.svg
```

White-background fix, if you regenerate from scratch:

```bash
python3 -c "
import re
for f in ['docs/images/power_manager_gating.svg', 'docs/images/power_manager_axi.svg']:
    c = open(f).read()
    m = re.search(r'(<svg\b[^>]*>)', c)
    open(f, 'w').write(c[:m.end()] + '\n  <rect x=\"0\" y=\"0\" width=\"100%\" height=\"100%\" fill=\"#ffffff\"/>' + c[m.end():])
"
```
