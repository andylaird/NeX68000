#!/bin/sh
# Build the disk controller firmware (WSL: riscv64-unknown-elf-gcc). Output: next/build/fw/fw.hex and fw_hi.hex
# (32-bit words for $readmemh: the RAM's first 8 KB and the 4 KB above), fw.elf, fw.map, and the size.
set -e
here=$(dirname "$0")
out="$here/../build/fw"
mkdir -p "$out"
riscv64-unknown-elf-gcc -march=rv32i -mabi=ilp32 -Os -ffreestanding -nostdlib -fno-builtin-memset \
  -ffunction-sections -fdata-sections -Wl,--gc-sections -Wl,--no-warn-rwx-segments -Wall -Wextra \
  -T "$here/link.ld" -Wl,-Map,"$out/fw.map" -o "$out/fw.elf" "$here/start.S" "$here/main.c" -lgcc
riscv64-unknown-elf-objcopy -O binary "$out/fw.elf" "$out/fw.bin"
size=$(stat -c %s "$out/fw.bin")
python3 - "$out/fw.bin" "$out/fw.hex" "$out/fw_hi.hex" <<'EOF'
import sys
d = open(sys.argv[1], 'rb').read()
if len(d) > 12288: raise SystemExit(f"firmware is {len(d)} bytes: more than the 12 KB RAM")
d += bytes(-len(d) % 4)
words = [int.from_bytes(d[i:i+4], 'little') for i in range(0, len(d), 4)]
for name, part in ((sys.argv[2], words[:2048]), (sys.argv[3], words[2048:] or [0])):
    with open(name, 'w') as f:
        for w in part: f.write(f"{w:08x}\n")
EOF
riscv64-unknown-elf-size "$out/fw.elf"
echo "fw.bin: $size bytes of 12288"
