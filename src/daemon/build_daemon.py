import hashlib
import os
import shutil
import subprocess
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent
SRC = HERE / "onepps_ctld.c"
OUT = REPO / "bin" / "onepps_ctld"

CLANG = os.environ.get("CLANG", "clang")
LLD = os.environ.get("LLD", "ld.lld")
READOBJ = os.environ.get("READOBJ", "llvm-readobj")
STRIP = os.environ.get("STRIP", "llvm-strip")


def main():
    with tempfile.TemporaryDirectory(prefix="onepps_ctld_build_") as tmp:
        stage = Path(tmp)
        c_file = stage / "onepps_ctld.c"
        o_file = stage / "onepps_ctld.o"
        elf_file = stage / "onepps_ctld"
        shutil.copy2(SRC, c_file)

        subprocess.run([
            CLANG,
            "--target=aarch64-linux-gnu",
            "-O2",
            "-ffreestanding",
            "-fno-builtin",
            "-fno-stack-protector",
            "-fno-asynchronous-unwind-tables",
            "-fno-unwind-tables",
            "-fno-ident",
            "-Wall", "-Wextra", "-Werror",
            "-c", str(c_file), "-o", str(o_file),
        ], check=True)

        subprocess.run([
            LLD,
            "-static",
            "--gc-sections",
            "--build-id=none",
            "-e", "_start",
            str(o_file), "-o", str(elf_file),
        ], check=True)

        subprocess.run([STRIP, "--strip-all", str(elf_file)], check=True)

        hdr = subprocess.check_output([READOBJ, "-h", "-l", str(elf_file)], text=True)
        assert "EM_AARCH64" in hdr, "Not an AArch64 ELF"
        assert "PT_INTERP" not in hdr and "PT_DYNAMIC" not in hdr, "Daemon must be fully static"

        OUT.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(elf_file, OUT)

    raw = OUT.read_bytes()
    print(f"OK: {OUT} ({len(raw)} bytes, sha256={hashlib.sha256(raw).hexdigest()})")


if __name__ == "__main__":
    main()
