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


# Smooth multi-step CC-CV curves for pps_charge_oplus_strategy (used ONLY when boost=1).
# Keeps the exact same 4530 mV / 4540 mV battery voltage ceiling as stock, eliminating both:
#  1) the stock 5000 mA -> 2500 mA (-50%) mid-charge cliff, and
#  2) premature PPS exit at 1600/1900 mA (~90% SOC) that forced the last 10% into ~1.3-2.7W
#     non-FFC buck trickle. Extending smoothly down to 800 mA (above stock little_cold 700 mA)
#     lets PPS direct-charge carry the battery all the way to ~97-99% SOC safely.
# Cold (little_cold, cool), hot (warm), and stock third_strategy curves remain untouched.
SMOOTH_NORMAL_HIGH_0_85 = make_curve([
    (4530, 5000, 0),
    (4530, 4500, 0),
    (4530, 4000, 0),
    (4530, 3500, 0),
    (4530, 3000, 0),
    (4530, 2500, 0),
    (4530, 2000, 0),
    (4530, 1600, 0),
    (4530, 1300, 0),
    (4530, 1000, 0),
    (4540, 800, 1),
])
SMOOTH_NORMAL_HIGH_85_95 = make_curve([
    (4530, 3000, 0),
    (4530, 2500, 0),
    (4530, 2000, 0),
    (4530, 1600, 0),
    (4530, 1300, 0),
    (4530, 1000, 0),
    (4540, 800, 1),
])

SMOOTH_NORMAL_LOW_0_85 = make_curve([
    (4530, 5000, 0),
    (4530, 4500, 0),
    (4530, 4000, 0),
    (4530, 3500, 0),
    (4530, 3000, 0),
    (4530, 2500, 0),
    (4530, 2000, 0),
    (4530, 1600, 0),
    (4530, 1300, 0),
    (4530, 1000, 0),
    (4540, 800, 1),
])
SMOOTH_NORMAL_LOW_85_95 = make_curve([
    (4530, 2500, 0),
    (4530, 2000, 0),
    (4530, 1600, 0),
    (4530, 1300, 0),
    (4530, 1000, 0),
    (4540, 800, 1),
])

SMOOTH_LITTLE_COOL_0_85 = make_curve([
    (4530, 5000, 0),
    (4530, 4000, 0),
    (4530, 3500, 0),
    (4530, 3000, 0),
    (4530, 2500, 0),
    (4530, 2000, 0),
    (4530, 1600, 0),
    (4530, 1300, 0),
    (4530, 1000, 0),
    (4540, 800, 1),
])
SMOOTH_LITTLE_COOL_85_95 = make_curve([
    (4530, 2000, 0),
    (4530, 1600, 0),
    (4530, 1300, 0),
    (4530, 1000, 0),
    (4540, 800, 1),
])

# Align low-current-full (LCF) thresholds for 20-35C (t4) and 35-43C (t5) with the 800 mA
# exit step so LCF does not kill PPS prematurely at 1450-1800 mA (~90% SOC) without FFC.
# Note: when boost=0, stock third_strategy caps Vbat at 4460/4470 mV (< 4500 mV), so these
# LCF entries (>= 4500 mV) are completely inert when boost=0.
LCF_EXTENDED_TAIL = make_lcf_curve([
    (700, 4540, 0),
    (600, 4535, 0),
    (500, 4520, 0),
    (450, 4510, 0),
    (400, 4500, 1),
])

SOC_0_85 = {
    "strategy_soc_range_min",
    "strategy_soc_range_low",
    "strategy_soc_range_mid_low",
    "strategy_soc_range_mid",
    "strategy_soc_range_mid_high",
}


def replacement_for(stack, pname):
    if "pps_charge_oplus_strategy" in stack:
        soc = stack[-1]
        if soc in SOC_0_85:
            if pname == "strategy_temp_normal_high":
                return SMOOTH_NORMAL_HIGH_0_85
            if pname == "strategy_temp_normal_low":
                return SMOOTH_NORMAL_LOW_0_85
            if pname == "strategy_temp_little_cool":
                return SMOOTH_LITTLE_COOL_0_85
        elif soc == "strategy_soc_range_high":
            if pname == "strategy_temp_normal_high":
                return SMOOTH_NORMAL_HIGH_85_95
            if pname == "strategy_temp_normal_low":
                return SMOOTH_NORMAL_LOW_85_95
            if pname == "strategy_temp_little_cool":
                return SMOOTH_LITTLE_COOL_85_95
        return None
    if ("pps_oplus_lcf_strategy" in stack or "pps_third_lcf_strategy" in stack) and stack[-1] == "strategy_temp_range_curves":
        if pname in ("strategy_temp_range_t4", "strategy_temp_range_t5"):
            return LCF_EXTENDED_TAIL
    return None


def rebuild_fdt(blob: bytes) -> tuple[bytes, int]:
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
    stack = []
    patched = 0

    while pos < end_struct:
        tok = struct.unpack_from(">I", blob, pos)[0]
        pos += 4
        if tok == FDT_BEGIN_NODE:
            nul = blob.index(b"\x00", pos)
            raw_name = blob[pos:nul + 1]
            name = raw_name[:-1].decode("ascii")
            pos = align4(nul + 1)
            stack.append(name)
            out_struct += struct.pack(">I", FDT_BEGIN_NODE)
            out_struct += raw_name
            out_struct += b"\x00" * (align4(len(raw_name)) - len(raw_name))
        elif tok == FDT_END_NODE:
            stack.pop()
            out_struct += struct.pack(">I", FDT_END_NODE)
        elif tok == FDT_PROP:
            plen, nameoff = struct.unpack_from(">2I", blob, pos)
            pos += 8
            pdata = blob[pos:pos + plen]
            pos = align4(pos + plen)
            pnul = strings.index(b"\x00", nameoff)
            pname = strings[nameoff:pnul].decode("ascii")
            repl = replacement_for(stack, pname)
            if repl is not None:
                pdata = repl
                patched += 1
            out_struct += struct.pack(">3I", FDT_PROP, len(pdata), nameoff)
            out_struct += pdata
            out_struct += b"\x00" * (align4(len(pdata)) - len(pdata))
        elif tok == FDT_NOP:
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
    return header + rsvmap + bytes(out_struct) + strings + tail_pad, patched


def main():
    dtb = Path(__file__).resolve().parent / "runtime-live-pps55.dtb"
    orig = dtb.read_bytes()
    rebuilt, patched = rebuild_fdt(orig)
    assert patched == 22, f"Expected 22 tuned curves (18 CC-CV + 4 LCF), got {patched}"
    dtb.write_bytes(rebuilt)
    print(f"Tuned {dtb.name}: {len(orig)} -> {len(rebuilt)} bytes ({patched} tuned curves applied)")


if __name__ == "__main__":
    main()
