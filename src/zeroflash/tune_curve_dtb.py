import struct
from pathlib import Path

FDT_MAGIC = 0xD00DFEED
FDT_BEGIN_NODE = 1
FDT_END_NODE = 2
FDT_PROP = 3
FDT_NOP = 4
FDT_END = 9


def align4(n: int) -> int:
    return (n + 3) & ~3


def align8(n: int) -> int:
    return (n + 7) & ~7


def make_curve(steps):
    """steps: list of (vbat_mv, ibus_ma, exit_flag)"""
    out = bytearray()
    for vbat, ibus, ex in steps:
        out += struct.pack(">5I", 11000, vbat, ibus, ex, 0)
    return bytes(out)


def make_lcf_curve(steps):
    """steps: list of (curr_ma, vbat_mv, exit_flag)"""
    out = bytearray()
    for curr, vbat, ex in steps:
        out += struct.pack(">3I", curr, vbat, ex)
    return bytes(out)


def make_bal_curve(base_vbat, currents):
    """Build balanced silicon_1 curve with OCV-safe tail (-5 mV / -10 mV / -10 mV exit)."""
    n = len(currents)
    steps = []
    for idx, curr in enumerate(currents):
        ex = 1 if idx == n - 1 else 0
        if n >= 3 and idx == n - 3:
            v = base_vbat - 5
        elif n >= 2 and idx >= n - 2:
            v = base_vbat - 10
        else:
            v = base_vbat
        steps.append((v, curr, ex))
    return make_curve(steps)


def make_turbo_curve(base_vbat, exit_vbat, currents):
    """Build turbo silicon_1 curve holding full voltage ceiling until final exit step."""
    n = len(currents)
    steps = []
    for idx, curr in enumerate(currents):
        ex = 1 if idx == n - 1 else 0
        v = exit_vbat if ex else base_vbat
        steps.append((v, curr, ex))
    return make_curve(steps)


# All 21 PJX110 (OnePlus Ace 3 Pro) firmwares exclusively ship the 6100 mAh silicon_1
# Glacier cell, whose stock factory fast-charge envelope in both oplus,ufcs_charge/silicon_1
# and sc8517/silicon_1/svooc_charge_strategy is:
#   - little_cool / normal_high (12-20C / 35-44C): 4560 mV ceiling, 4570 mV SW full
#   - normal_low (20-35C):                         4565 mV ceiling, 4575 mV SW full
#   - normal HW full ceiling:                      4585 mV (FFC FV ceiling: 4590 mV)
#
# Adaptive PPS charger tiers (selected at plug-in from BASE_MAX_VOTER so non-55W chargers
# drop current within 2.5s instead of stalling 5-15s above 4560/4565 mV and triggering
# premature CHG_FULL_VOTER exit into 2.8W trickle):
#   - tier 55 (>4550 mA):       55W (11V/5A)
#   - tier 49 (4151..4550 mA):  49W / 49.5W (11V/4.45-4.5A)
#   - tier 45 (3401..4150 mA):  45W / 44W / 40W (11V/3.5-4.1A)
#   - tier 33 (2801..3400 mA):  33W / 36W (11V/3.0-3.25A) & profile=33
#   - tier 30 (<=2800 mA):      30W / 27W / 25W / 22W (11V/2.0-2.75A)
#
# Cold (little_cold 0-5C, cool 5-12C), hot (warm 44C+ stock/bal, 47C+ turbo), and boost=0 third_strategy remain stock.
SILICON1_FULL_COOL_SW_MV = struct.pack(">I", 4570)
SILICON1_FULL_NORMAL_SW_MV = struct.pack(">I", 4575)
SILICON1_FULL_NORMAL_HW_MV = struct.pack(">I", 4585)
STOCK_HIGH_CURRENT = struct.pack(">6I", 3000, 3000, 2000, 3000, 3000, 3000)
# Turbo-only (+3C) strategy normal_high -> warm ceiling: 44.0C -> 47.0C (51.0C hard upper cap unchanged).
# Stock (third_strategy) and Balanced (oplus_strategy / bal_*_strategy) stay at stock 44.0C.
TURBO_TEMP_RANGE = struct.pack(">7I", 0, 50, 120, 200, 350, 470, 510)

TIER_SPEC = {
    "bal_55": {
        "n_0_85":   [5000, 4500, 4200, 3800, 3400, 3000, 2600, 2200, 1800, 1500, 1200, 1000],
        "n_85_95":  [3800, 3400, 3000, 2600, 2200, 1800, 1500, 1200, 1000],
        "lc_0_85":  [5000, 4400, 3800, 3200, 2600, 2100, 1600, 1300, 1000],
        "lc_85_95": [3000, 2500, 2000, 1600, 1300, 1000],
    },
    "turbo_55": {
        "n_0_85":   [5000, 4600, 4200, 3800, 3400, 3000, 2600, 2200, 1800, 1500, 1200, 1000],
        "n_85_95":  [4400, 4000, 3600, 3200, 2800, 2400, 2000, 1600, 1300, 1000],
        "lc_0_85":  [5000, 4400, 3800, 3200, 2600, 2100, 1600, 1300, 1000],
        "lc_85_95": [3600, 3000, 2500, 2000, 1600, 1300, 1000],
    },
    "bal_49": {
        "n_0_85":   [4550, 4150, 3750, 3350, 3000, 2650, 2300, 1950, 1650, 1400, 1200, 1000],
        "n_85_95":  [3800, 3400, 3000, 2600, 2200, 1800, 1500, 1200, 1000],
        "lc_0_85":  [4550, 4100, 3550, 3050, 2550, 2100, 1650, 1300, 1000],
        "lc_85_95": [3000, 2550, 2100, 1650, 1300, 1000],
    },
    "turbo_49": {
        "n_0_85":   [4550, 4150, 3750, 3350, 3000, 2650, 2300, 1950, 1650, 1400, 1200, 1000],
        "n_85_95":  [4550, 4150, 3750, 3350, 3000, 2650, 2300, 1950, 1650, 1300, 1000],
        "lc_0_85":  [4550, 4100, 3550, 3050, 2550, 2100, 1650, 1300, 1000],
        "lc_85_95": [3600, 3050, 2550, 2100, 1650, 1300, 1000],
    },
    "bal_45": {
        "n_0_85":   [4150, 3750, 3350, 3000, 2650, 2300, 1950, 1650, 1400, 1200, 1000],
        "n_85_95":  [3650, 3250, 2850, 2450, 2050, 1700, 1400, 1200, 1000],
        "lc_0_85":  [4150, 3700, 3250, 2800, 2350, 1950, 1600, 1300, 1000],
        "lc_85_95": [3000, 2550, 2100, 1650, 1300, 1000],
    },
    "turbo_45": {
        "n_0_85":   [4150, 3750, 3350, 3000, 2650, 2300, 1950, 1650, 1400, 1200, 1000],
        "n_85_95":  [4150, 3750, 3350, 3000, 2650, 2300, 1950, 1650, 1300, 1000],
        "lc_0_85":  [4150, 3700, 3250, 2800, 2350, 1950, 1600, 1300, 1000],
        "lc_85_95": [3450, 2950, 2500, 2050, 1650, 1300, 1000],
    },
    "bal_33": {
        "n_0_85":   [3400, 2750, 2450, 2150, 1850, 1600, 1400, 1200, 1000],
        "n_85_95":  [3000, 2650, 2300, 1950, 1650, 1400, 1200, 1000],
        "lc_0_85":  [3400, 2700, 2350, 2000, 1650, 1350, 1000],
        "lc_85_95": [2750, 2350, 2000, 1650, 1350, 1000],
    },
    "turbo_33": {
        "n_0_85":   [3400, 2750, 2450, 2150, 1850, 1600, 1400, 1200, 1000],
        "n_85_95":  [3400, 2750, 2450, 2150, 1850, 1600, 1300, 1000],
        "lc_0_85":  [3400, 2700, 2350, 2000, 1650, 1350, 1000],
        "lc_85_95": [3000, 2600, 2200, 1850, 1550, 1300, 1000],
    },
    "bal_30": {
        "n_0_85":   [2800, 2450, 2150, 1850, 1600, 1400, 1200, 1000],
        "n_85_95":  [2600, 2250, 1950, 1650, 1400, 1200, 1000],
        "lc_0_85":  [2800, 2400, 2050, 1700, 1350, 1000],
        "lc_85_95": [2400, 2050, 1700, 1350, 1000],
    },
    "turbo_30": {
        "n_0_85":   [2800, 2450, 2150, 1850, 1600, 1400, 1200, 1000],
        "n_85_95":  [2800, 2450, 2150, 1850, 1600, 1300, 1000],
        "lc_0_85":  [2800, 2400, 2050, 1700, 1350, 1000],
        "lc_85_95": [2600, 2250, 1900, 1600, 1300, 1000],
    },
}

EXTRA_STRATEGY_NODES = [
    ("pps_charge_turbo_strategy",    "turbo_55"),
    ("pps_charge_bal_49_strategy",   "bal_49"),
    ("pps_charge_turbo_49_strategy", "turbo_49"),
    ("pps_charge_bal_45_strategy",   "bal_45"),
    ("pps_charge_turbo_45_strategy", "turbo_45"),
    ("pps_charge_bal_33_strategy",   "bal_33"),
    ("pps_charge_turbo_33_strategy", "turbo_33"),
    ("pps_charge_bal_30_strategy",   "bal_30"),
    ("pps_charge_turbo_30_strategy", "turbo_30"),
]
EXTRA_NODE_NAMES = {name for name, _ in EXTRA_STRATEGY_NODES}

# Align low-current-full (LCF) thresholds for 20-35C (t4) and 35-43C (t5) with silicon_1
# voltage windows (4575..4535 mV / 4570..4530 mV) and the 1000 mA exit step.
# Completely inert when boost=0 (third_strategy caps Vbat at 4460/4470 mV < 4530 mV).
LCF_SILICON1_T4 = make_lcf_curve([
    (900, 4575, 0),
    (800, 4565, 0),
    (700, 4555, 0),
    (600, 4545, 0),
    (500, 4535, 1),
])
LCF_SILICON1_T5 = make_lcf_curve([
    (900, 4570, 0),
    (800, 4560, 0),
    (700, 4550, 0),
    (600, 4540, 0),
    (500, 4530, 1),
])

SOC_0_85 = {
    "strategy_soc_range_min",
    "strategy_soc_range_low",
    "strategy_soc_range_mid_low",
    "strategy_soc_range_mid",
    "strategy_soc_range_mid_high",
}


def strategy_curve_for(tier_key: str, soc: str, pname: str):
    spec = TIER_SPEC.get(tier_key)
    if not spec:
        return None
    is_turbo = tier_key.startswith("turbo_")
    if is_turbo and soc == "pps_charge_oplus_strategy" and pname == "oplus,temp_range":
        return TURBO_TEMP_RANGE
    if soc in SOC_0_85:
        if pname == "strategy_temp_normal_high":
            return make_turbo_curve(4560, 4565, spec["n_0_85"]) if is_turbo else make_bal_curve(4560, spec["n_0_85"])
        if pname == "strategy_temp_normal_low":
            return make_turbo_curve(4565, 4570, spec["n_0_85"]) if is_turbo else make_bal_curve(4565, spec["n_0_85"])
        if pname == "strategy_temp_little_cool":
            return make_turbo_curve(4560, 4565, spec["lc_0_85"]) if is_turbo else make_bal_curve(4560, spec["lc_0_85"])
    elif soc == "strategy_soc_range_high":
        if pname == "strategy_temp_normal_high":
            return make_turbo_curve(4560, 4565, spec["n_85_95"]) if is_turbo else make_bal_curve(4560, spec["n_85_95"])
        if pname == "strategy_temp_normal_low":
            return make_turbo_curve(4565, 4570, spec["n_85_95"]) if is_turbo else make_bal_curve(4565, spec["n_85_95"])
        if pname == "strategy_temp_little_cool":
            return make_turbo_curve(4560, 4565, spec["lc_85_95"]) if is_turbo else make_bal_curve(4560, spec["lc_85_95"])
    return None


def replacement_for(stack, pname):
    if stack and stack[-1] == "oplus,pps_charge":
        if pname == "oplus,pps_full_cool_sw_vbat":
            return SILICON1_FULL_COOL_SW_MV
        if pname == "oplus,pps_full_normal_sw_vbat":
            return SILICON1_FULL_NORMAL_SW_MV
        if pname == "oplus,pps_full_normal_hw_vbat":
            return SILICON1_FULL_NORMAL_HW_MV
        if pname == "oplus,pps_strategy_high_current":
            return STOCK_HIGH_CURRENT
        return None
    if "pps_charge_oplus_strategy" in stack:
        return strategy_curve_for("bal_55", stack[-1], pname)
    if ("pps_oplus_lcf_strategy" in stack or "pps_third_lcf_strategy" in stack) and stack[-1] == "strategy_temp_range_curves":
        if pname == "strategy_temp_range_t4":
            return LCF_SILICON1_T4
        if pname == "strategy_temp_range_t5":
            return LCF_SILICON1_T5
    return None


def emit_node_begin(out: bytearray, name: str):
    raw_name = name.encode("ascii") + b"\x00"
    out += struct.pack(">I", FDT_BEGIN_NODE)
    out += raw_name
    out += b"\x00" * (align4(len(raw_name)) - len(raw_name))


def emit_prop(out: bytearray, nameoff: int, pdata: bytes):
    out += struct.pack(">3I", FDT_PROP, len(pdata), nameoff)
    out += pdata
    out += b"\x00" * (align4(len(pdata)) - len(pdata))


def rebuild_fdt(blob: bytes) -> tuple[bytes, int, int]:
    (
        magic, totalsize, off_struct, off_strings, off_rsvmap,
        version, last_comp, boot_cpu, sz_strings, sz_struct,
    ) = struct.unpack_from(">10I", blob, 0)
    assert magic == FDT_MAGIC and totalsize == len(blob)

    rsvmap = blob[off_rsvmap:off_struct]
    strings = blob[off_strings:off_strings + sz_strings]

    pos = off_struct
    end_struct = off_struct + sz_struct
    out_struct = bytearray()
    extra_clones = {}
    capturing_oplus = False
    skipping_node = None
    stack = []
    patched_main = 0
    patched_extra = 0

    while pos < end_struct:
        tok = struct.unpack_from(">I", blob, pos)[0]
        pos += 4
        if tok == FDT_BEGIN_NODE:
            nul = blob.index(b"\x00", pos)
            raw_name = blob[pos:nul + 1]
            name = raw_name[:-1].decode("ascii")
            pos = align4(nul + 1)
            stack.append(name)

            # Strip any previously generated extra strategy nodes so the script is 100% idempotent
            if skipping_node is None and name in EXTRA_NODE_NAMES:
                skipping_node = name
                continue
            if skipping_node is not None:
                continue

            emit_node_begin(out_struct, name)
            if name == "pps_charge_oplus_strategy":
                capturing_oplus = True
                extra_clones = {}
                for node_name, _ in EXTRA_STRATEGY_NODES:
                    buf = bytearray()
                    emit_node_begin(buf, node_name)
                    extra_clones[node_name] = buf
            elif capturing_oplus:
                for buf in extra_clones.values():
                    emit_node_begin(buf, name)
        elif tok == FDT_END_NODE:
            popped = stack.pop()
            if skipping_node is not None:
                if popped == skipping_node:
                    skipping_node = None
                continue

            out_struct += struct.pack(">I", FDT_END_NODE)
            if capturing_oplus:
                for buf in extra_clones.values():
                    buf += struct.pack(">I", FDT_END_NODE)
                if popped == "pps_charge_oplus_strategy":
                    capturing_oplus = False
                    for node_name, _ in EXTRA_STRATEGY_NODES:
                        out_struct += extra_clones[node_name]
        elif tok == FDT_PROP:
            plen, nameoff = struct.unpack_from(">2I", blob, pos)
            pos += 8
            pdata = blob[pos:pos + plen]
            pos = align4(pos + plen)
            if skipping_node is not None:
                continue

            pnul = strings.index(b"\x00", nameoff)
            pname = strings[nameoff:pnul].decode("ascii")
            repl = replacement_for(stack, pname)
            main_data = pdata if repl is None else repl
            if repl is not None:
                patched_main += 1
            emit_prop(out_struct, nameoff, main_data)

            if capturing_oplus:
                for node_name, tier_key in EXTRA_STRATEGY_NODES:
                    erepl = strategy_curve_for(tier_key, stack[-1], pname)
                    edata = pdata if erepl is None else erepl
                    if erepl is not None:
                        patched_extra += 1
                    emit_prop(extra_clones[node_name], nameoff, edata)
        elif tok == FDT_NOP:
            if skipping_node is None:
                out_struct += struct.pack(">I", FDT_NOP)
        elif tok == FDT_END:
            out_struct += struct.pack(">I", FDT_END)
            break
        else:
            raise ValueError(f"Unknown FDT token {tok}")

    new_off_rsvmap = 40
    new_off_struct = new_off_rsvmap + len(rsvmap)
    new_sz_struct = len(out_struct)
    new_off_strings = new_off_struct + new_sz_struct
    new_sz_strings = len(strings)
    raw_total = new_off_strings + new_sz_strings
    new_totalsize = align8(raw_total)
    tail_pad = b"\x00" * (new_totalsize - raw_total)

    header = struct.pack(
        ">10I",
        FDT_MAGIC,
        new_totalsize,
        new_off_struct,
        new_off_strings,
        new_off_rsvmap,
        version,
        last_comp,
        boot_cpu,
        new_sz_strings,
        new_sz_struct,
    )
    return header + rsvmap + bytes(out_struct) + strings + tail_pad, patched_main, patched_extra


def main():
    dtb = Path(__file__).resolve().parent / "runtime-live-pps55.dtb"
    orig = dtb.read_bytes()
    rebuilt, patched_main, patched_extra = rebuild_fdt(orig)
    assert patched_main == 26, f"Expected 26 main tuned props (3 full + 1 high_curr + 18 bal_55 + 4 LCF), got {patched_main}"
    turbo_nodes = sum(1 for _, k in EXTRA_STRATEGY_NODES if k.startswith("turbo_"))
    expected_extra = 18 * len(EXTRA_STRATEGY_NODES) + turbo_nodes
    assert patched_extra == expected_extra, f"Expected {expected_extra} extra tier props (curves + turbo temp_range), got {patched_extra}"
    dtb.write_bytes(rebuilt)
    print(f"Tuned {dtb.name}: {len(orig)} -> {len(rebuilt)} bytes (main={patched_main}, extra={patched_extra}, nodes={len(EXTRA_STRATEGY_NODES)})")


if __name__ == "__main__":
    main()
