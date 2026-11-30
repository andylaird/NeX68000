#!/bin/sh
# Firmware size and stack check: links with a 16 KB limit (so it links even when over 12 KB), prints the sections, the
# largest symbols and the deepest stack frames (gcc -fstack-usage). Run: wsl sh next/fw/measure.sh
here=$(cd "$(dirname "$0")" && pwd)
out="$here/../build/fw/measure"
mkdir -p "$out"
sed "s/LENGTH = 12K/LENGTH = 16K/" "$here/link.ld" > "$out/l12.ld"
cd "$out" || exit 1
riscv64-unknown-elf-gcc -march=rv32i -mabi=ilp32 -Os -ffreestanding -nostdlib -fno-builtin-memset -fstack-usage \
  -T "$out/l12.ld" -o "$out/fw12.elf" "$here/start.S" "$here/main.c" -lgcc 2>&1 | grep -v -i rwx
riscv64-unknown-elf-size "$out/fw12.elf"
echo "largest symbols:"
riscv64-unknown-elf-nm --size-sort -S "$out/fw12.elf" | tail -8
echo "stack frames:"
sort -t"$(printf '\t')" -k2 -n "$out"/*.su | tail -10
