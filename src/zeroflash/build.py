import hashlib
import json
import os
import shutil
import struct
import subprocess
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent
PAYLOAD55 = HERE / "runtime-live-pps55.dtb"
CLANG = os.environ.get("CLANG", "clang")
LLD = os.environ.get("LLD", "ld.lld")
NAME = "pjx110_pps_runtime"

# Reference vermagic suffix (Android 14 GKI 6.1 CONFIG_MODVERSIONS=y skips release prefix
# before the first space and verifies the 17 frozen GKI CRCs + vermagic suffix below).
VERMAGIC = "6.1.118-android14-11-o-g16ddc6ff732a SMP preempt mod_unload modversions aarch64"
MODULE_SIZE = 0x440
EXPECTED_ADSP_PHANDLE = 2074
EXPECTED_VPPS_PHANDLE = 2075

# 17 frozen Android 14 GKI 6.1 core kernel symbols (100% identical CRCs across all 21 ROMs:
# 6.1.75 / 6.1.118 / 6.1.141 / 6.1.157). Zero cross-module CRC dependency on oplus_chg_v2.
VERSIONS = {
    "module_layout": "ea759d7f",
    "_printk": "92997ed8",
    "register_kprobe": "0472cf3b",
    "unregister_kprobe": "eb78b1ed",
    "of_find_node_opts_by_path": "748c8ec0",
    "of_find_property": "e35274a3",
    "of_property_read_variable_u32_array": "94a3f9c7",
    "of_get_child_by_name": "a3308a92",
    "kfree": "037a0cba",
    "__module_get": "82f3eefb",
    "_raw_spin_lock_irqsave": "34db050b",
    "_raw_spin_unlock_irqrestore": "d35cce70",
    "mutex_lock": "d5977bfb",
    "mutex_unlock": "ed55cabd",
    "of_platform_device_create": "ad524976",
    "put_device": "c0052169",
    "param_ops_int": "a3b1eb1d",
}


def locate_fdt_phandle_offsets(blob: bytes) -> dict:
    magic, totalsize, off_struct, off_strings, _off_rsvmap, _ver, _comp, _cpu, _sz_str, sz_struct = \
        struct.unpack_from(">10I", blob, 0)
    assert magic == 0xd00dfeed and totalsize == len(blob)
    pos = off_struct
    stack = []
    found = {}
    while pos < off_struct + sz_struct:
        tok = struct.unpack_from(">I", blob, pos)[0]
        pos += 4
        if tok == 1:
            end = blob.index(b"\x00", pos)
            name = blob[pos:end].decode("ascii")
            pos = (end + 4) & ~3
            stack.append(name)
        elif tok == 2:
            stack.pop()
        elif tok == 3:
            plen, nameoff = struct.unpack_from(">2I", blob, pos)
            pos += 8
            val_off = pos
            pdata = blob[pos:pos + plen]
            pos = (pos + plen + 3) & ~3
            nend = blob.index(b"\x00", off_strings + nameoff)
            pname = blob[off_strings + nameoff:nend].decode("ascii")
            path = "/" + "/".join(s for s in stack if s)
            if plen == 4 and pname in ("phandle", "oplus,pps_ic", "oplus,cp_ic", "oplus,dpdm_switch_ic"):
                found[(path, pname)] = (val_off, struct.unpack(">I", pdata)[0])
        elif tok == 9:
            break
    return found


def fmt_array(name: str, raw: bytes) -> str:
    values = ",\n".join(
        "    " + ", ".join(f"0x{b:02x}" for b in raw[i:i + 16])
        for i in range(0, len(raw), 16)
    )
    return f"static const unsigned char {name}[] __attribute__((aligned(8))) = {{\n{values}\n}};\n"


def main():
    raw55 = PAYLOAD55.read_bytes()
    assert 10368 <= len(raw55) <= 131072 and len(raw55) % 8 == 0, f"pps55 payload size mismatch ({len(raw55)})"

    ph_map = locate_fdt_phandle_offsets(raw55)
    off_adsp_ph, val_adsp_ph = ph_map[("/soc/qcom,pmic_glink/qcom,battery_charger/oplus,adsp_pps", "phandle")]
    off_vpps_ic, val_vpps_ic = ph_map[("/soc/oplus,virtual_pps", "oplus,pps_ic")]
    off_vpps_ph, val_vpps_ph = ph_map[("/soc/oplus,virtual_pps", "phandle")]
    off_ppsc_ic, val_ppsc_ic = ph_map[("/soc/oplus,pps_charge", "oplus,pps_ic")]
    off_ppsc_cp, val_ppsc_cp = ph_map[("/soc/oplus,pps_charge", "oplus,cp_ic")]
    off_ppsc_dp, val_ppsc_dp = ph_map[("/soc/oplus,pps_charge", "oplus,dpdm_switch_ic")]
    assert val_adsp_ph == val_vpps_ic == EXPECTED_ADSP_PHANDLE
    assert val_vpps_ph == val_ppsc_ic == EXPECTED_VPPS_PHANDLE

    out = HERE / "build"
    out.mkdir(parents=True, exist_ok=True)

    (out / "activation_payload.h").write_text(
        f"#define PROFILE_ADSP_PHANDLE {val_adsp_ph}U\n"
        f"#define PROFILE_VIRTUAL_PPS_PHANDLE {val_vpps_ph}U\n"
        f"#define PROFILE_CP_PHANDLE {val_ppsc_cp}U\n"
        f"#define PROFILE_DPDM_PHANDLE {val_ppsc_dp}U\n"
        f"#define FDT_OFF_ADSP_PH {off_adsp_ph}U\n"
        f"#define FDT_OFF_VPPS_PPS_IC {off_vpps_ic}U\n"
        f"#define FDT_OFF_VPPS_PH {off_vpps_ph}U\n"
        f"#define FDT_OFF_PPSC_PPS_IC {off_ppsc_ic}U\n"
        f"#define FDT_OFF_PPSC_CP_IC {off_ppsc_cp}U\n"
        f"#define FDT_OFF_PPSC_DPDM_IC {off_ppsc_dp}U\n"
        + fmt_array("pps55_fdt_payload", raw55),
        encoding="ascii",
    )

    ver_entries = ", ".join(f'{{0x{crc}ULL, "{sym}"}}' for sym, crc in VERSIONS.items())
    (out / "activation_profile.h").write_text(
        f'#define ACTIVATION_PROFILE_VERMAGIC "{VERMAGIC}"\n'
        f"#define ACTIVATION_PROFILE_VERSIONS {ver_entries}\n",
        encoding="ascii",
    )

    flags = [
        "--target=aarch64-linux-gnu", "-O2", "-ffreestanding", "-fno-builtin",
        "-fno-stack-protector", "-fno-asynchronous-unwind-tables", "-fno-unwind-tables",
        "-fno-PIC", "-fno-PIE", "-fno-optimize-sibling-calls", "-fdirect-access-external-data",
        "-fsanitize=kcfi", "-fsanitize=shadow-call-stack", "-ffixed-x18",
        "-mbranch-protection=pac-ret+leaf", "-mgeneral-regs-only",
        "-Wall", "-Wextra", "-Werror",
    ]
    objs = []
    for src in ["pjx110_pps_runtime.c", "module_meta.c"]:
        obj = out / (Path(src).stem + ".o")
        subprocess.run([CLANG, *flags, "-I", str(out), "-c", str(HERE / src), "-o", str(obj)], check=True)
        objs.append(str(obj))

    ko = HERE / f"{NAME}.ko"
    subprocess.run([LLD, "-r", "--build-id=sha1", "-z", "noexecstack", *objs, "-o", str(ko)], check=True)

    dst_ko = REPO / "ko" / f"{NAME}.ko"
    dst_ko.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(ko, dst_ko)

    print(json.dumps({
        "ko": str(dst_ko),
        "bytes": dst_ko.stat().st_size,
        "sha256": hashlib.sha256(dst_ko.read_bytes()).hexdigest(),
        "vermagic": VERMAGIC,
        "module_size": MODULE_SIZE,
    }, indent=2))


if __name__ == "__main__":
    main()
