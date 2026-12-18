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


# All 21 PJX110 (OnePlus Ace 3 Pro) firmwares exclusively ship the 6100 mAh silicon_1
# Glacier cell, whose stock factory fast-charge envelope in both oplus,ufcs_charge/silicon_1
# and sc8517/silicon_1/svooc_charge_strategy is:
#   - little_cool / normal_high (12-20C / 35-44C): 4560 mV ceiling, 4570 mV SW full
#   - normal_low (20-35C):                         4565 mV ceiling, 4575 mV SW full
#   - normal HW full ceiling:                      4585 mV (FFC FV ceiling: 4590 mV)
#
# Three live hot-switch boost modes (zero-reboot):
#   boost=0 (关闭):     stock pps_charge_third_strategy (4460/4470/4480 mV) + stock voters
#   boost=1 (均衡加速): pps_charge_oplus_strategy (12-step silicon_1 + OCV-safe tail taper,
#                       retains LIMIT_FCL_VOTER & stock 41C 3000/3000/2000 mA high_current)
#   boost=2 (极速):     pps_charge_turbo_strategy (12-step max-speed silicon_1 + 4570/4565 mV
#                       exit minimizing 2.8W FFC tail, plus runtime LIMIT_FCL_VOTER filter
#                       and 55W-scaled 4500/4000/3000 mA 41-43C thermal table)
# Cold (little_cold, cool), hot (warm 44C+), and boost=0 third_strategy remain 100% stock.
SILICON1_FULL_COOL_SW_MV = struct.pack(">I", 4570)
SILICON1_FULL_NORMAL_SW_MV = struct.pack(">I", 4575)
SILICON1_FULL_NORMAL_HW_MV = struct.pack(">I", 4585)
STOCK_HIGH_CURRENT = struct.pack(">6I", 3000, 3000, 2000, 3000, 3000, 3000)

# --- boost=1 (均衡加速): pps_charge_oplus_strategy ---
BAL_NORMAL_HIGH_0_85 = make_curve([
    (4560, 5000, 0),
    (4560, 4500, 0),
    (4560, 4200, 0),
    (4560, 3800, 0),
    (4560, 3400, 0),
    (4560, 3000, 0),
    (4560, 2600, 0),
    (4560, 2200, 0),
    (4560, 1800, 0),
    (4555, 1500, 0),
    (4550, 1200, 0),
    (4550, 1000, 1),
])
BAL_NORMAL_HIGH_85_95 = make_curve([
    (4560, 3500, 0),
    (4560, 3000, 0),
    (4560, 2600, 0),
    (4560, 2200, 0),
    (4560, 1800, 0),
    (4555, 1500, 0),
    (4550, 1200, 0),
    (4550, 1000, 1),
])

BAL_NORMAL_LOW_0_85 = make_curve([
    (4565, 5000, 0),
    (4565, 4500, 0),
    (4565, 4200, 0),
    (4565, 3800, 0),
    (4565, 3400, 0),
    (4565, 3000, 0),
    (4565, 2600, 0),
    (4565, 2200, 0),
    (4565, 1800, 0),
    (4560, 1500, 0),
    (4555, 1200, 0),
    (4555, 1000, 1),
])
BAL_NORMAL_LOW_85_95 = make_curve([
    (4565, 3500, 0),
    (4565, 3000, 0),
    (4565, 2600, 0),
    (4565, 2200, 0),
    (4565, 1800, 0),
    (4560, 1500, 0),
    (4555, 1200, 0),
    (4555, 1000, 1),
])

BAL_LITTLE_COOL_0_85 = make_curve([
    (4560, 5000, 0),
    (4560, 4200, 0),
    (4560, 3600, 0),
    (4560, 3000, 0),
    (4560, 2500, 0),
    (4560, 2000, 0),
    (4555, 1600, 0),
    (4550, 1300, 0),
    (4550, 1000, 1),
])
BAL_LITTLE_COOL_85_95 = make_curve([
    (4560, 2500, 0),
    (4560, 2000, 0),
    (4555, 1600, 0),
    (4550, 1300, 0),
    (4550, 1000, 1),
])

# --- boost=2 (极速): pps_charge_turbo_strategy ---
TURBO_NORMAL_HIGH_0_85 = make_curve([
    (4560, 5000, 0),
    (4560, 4600, 0),
    (4560, 4200, 0),
    (4560, 3800, 0),
    (4560, 3400, 0),
    (4560, 3000, 0),
    (4560, 2600, 0),
    (4560, 2200, 0),
    (4560, 1800, 0),
    (4560, 1500, 0),
    (4560, 1200, 0),
    (4565, 1000, 1),
])
TURBO_NORMAL_HIGH_85_95 = make_curve([
    (4560, 4200, 0),
    (4560, 3800, 0),
    (4560, 3400, 0),
    (4560, 3000, 0),
    (4560, 2600, 0),
    (4560, 2200, 0),
    (4560, 1800, 0),
    (4560, 1500, 0),
    (4560, 1200, 0),
    (4565, 1000, 1),
])

TURBO_NORMAL_LOW_0_85 = make_curve([
    (4565, 5000, 0),
    (4565, 4600, 0),
    (4565, 4200, 0),
    (4565, 3800, 0),
    (4565, 3400, 0),
    (4565, 3000, 0),
    (4565, 2600, 0),
    (4565, 2200, 0),
    (4565, 1800, 0),
    (4565, 1500, 0),
    (4565, 1200, 0),
    (4570, 1000, 1),
])
TURBO_NORMAL_LOW_85_95 = make_curve([
    (4565, 4200, 0),
    (4565, 3800, 0),
    (4565, 3400, 0),
    (4565, 3000, 0),
    (4565, 2600, 0),
    (4565, 2200, 0),
    (4565, 1800, 0),
    (4565, 1500, 0),
    (4565, 1200, 0),
    (4570, 1000, 1),
])

TURBO_LITTLE_COOL_0_85 = make_curve([
    (4560, 5000, 0),
    (4560, 4400, 0),
    (4560, 3800, 0),
    (4560, 3200, 0),
    (4560, 2600, 0),
    (4560, 2100, 0),
    (4560, 1600, 0),
    (4560, 1300, 0),
    (4565, 1000, 1),
])
TURBO_LITTLE_COOL_85_95 = make_curve([
    (4560, 3200, 0),
    (4560, 2600, 0),
    (4560, 2100, 0),
    (4560, 1600, 0),
    (4560, 1300, 0),
    (4565, 1000, 1),
])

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


def strategy_curve_for(mode: str, soc: str, pname: str):
    if mode == "bal":
        if soc in SOC_0_85:
            return {
                "strategy_temp_normal_high": BAL_NORMAL_HIGH_0_85,
                "strategy_temp_normal_low": BAL_NORMAL_LOW_0_85,
                "strategy_temp_little_cool": BAL_LITTLE_COOL_0_85,
            }.get(pname)
        if soc == "strategy_soc_range_high":
            return {
                "strategy_temp_normal_high": BAL_NORMAL_HIGH_85_95,
                "strategy_temp_normal_low": BAL_NORMAL_LOW_85_95,
                "strategy_temp_little_cool": BAL_LITTLE_COOL_85_95,
            }.get(pname)
    elif mode == "turbo":
        if soc in SOC_0_85:
            return {
                "strategy_temp_normal_high": TURBO_NORMAL_HIGH_0_85,
                "strategy_temp_normal_low": TURBO_NORMAL_LOW_0_85,
                "strategy_temp_little_cool": TURBO_LITTLE_COOL_0_85,
            }.get(pname)
        if soc == "strategy_soc_range_high":
            return {
                "strategy_temp_normal_high": TURBO_NORMAL_HIGH_85_95,
                "strategy_temp_normal_low": TURBO_NORMAL_LOW_85_95,
                "strategy_temp_little_cool": TURBO_LITTLE_COOL_85_95,
            }.get(pname)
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
        return strategy_curve_for("bal", stack[-1], pname)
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
    turbo_clone = bytearray()
    capturing_oplus = False
    skipping_existing_turbo = False
    stack = []
    patched_main = 0
    patched_turbo = 0

    while pos < end_struct:
        tok = struct.unpack_from(">I", blob, pos)[0]
        pos += 4
        if tok == FDT_BEGIN_NODE:
            nul = blob.index(b"\x00", pos)
            raw_name = blob[pos:nul + 1]
            name = raw_name[:-1].decode("ascii")
            pos = align4(nul + 1)
            stack.append(name)

            # Strip any previously generated turbo node so the script is 100% idempotent
            if name == "pps_charge_turbo_strategy":
                skipping_existing_turbo = True
                continue
            if skipping_existing_turbo:
                continue

            emit_node_begin(out_struct, name)
            if name == "pps_charge_oplus_strategy":
                capturing_oplus = True
                turbo_clone = bytearray()
                emit_node_begin(turbo_clone, "pps_charge_turbo_strategy")
            elif capturing_oplus:
                emit_node_begin(turbo_clone, name)
        elif tok == FDT_END_NODE:
            popped = stack.pop()
            if skipping_existing_turbo:
                if popped == "pps_charge_turbo_strategy":
                    skipping_existing_turbo = False
                continue

            out_struct += struct.pack(">I", FDT_END_NODE)
            if capturing_oplus:
                turbo_clone += struct.pack(">I", FDT_END_NODE)
                if popped == "pps_charge_oplus_strategy":
                    capturing_oplus = False
                    # Emit pps_charge_turbo_strategy right after pps_charge_oplus_strategy
                    out_struct += turbo_clone
        elif tok == FDT_PROP:
            plen, nameoff = struct.unpack_from(">2I", blob, pos)
            pos += 8
            pdata = blob[pos:pos + plen]
            pos = align4(pos + plen)
            if skipping_existing_turbo:
                continue

            pnul = strings.index(b"\x00", nameoff)
            pname = strings[nameoff:pnul].decode("ascii")
            repl = replacement_for(stack, pname)
            main_data = pdata if repl is None else repl
            if repl is not None:
                patched_main += 1
            emit_prop(out_struct, nameoff, main_data)

            if capturing_oplus:
                trepl = strategy_curve_for("turbo", stack[-1], pname)
                turbo_data = pdata if trepl is None else trepl
                if trepl is not None:
                    patched_turbo += 1
                emit_prop(turbo_clone, nameoff, turbo_data)
        elif tok == FDT_NOP:
            if not skipping_existing_turbo:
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
    return header + rsvmap + bytes(out_struct) + strings + tail_pad, patched_main, patched_turbo


def main():
    dtb = Path(__file__).resolve().parent / "runtime-live-pps55.dtb"
    orig = dtb.read_bytes()
    rebuilt, patched_main, patched_turbo = rebuild_fdt(orig)
    assert patched_main == 26, f"Expected 26 main tuned props (3 full + 1 high_curr + 18 bal + 4 LCF), got {patched_main}"
    assert patched_turbo == 18, f"Expected 18 turbo tuned curves, got {patched_turbo}"
    dtb.write_bytes(rebuilt)
    print(f"Tuned {dtb.name}: {len(orig)} -> {len(rebuilt)} bytes (main={patched_main}, turbo={patched_turbo})")


if __name__ == "__main__":
    main()
