#!/bin/sh
# The pja command for 32-bit ARM (armv7, hard float) as one static musl
# binary, built on x86-64 and checked under qemu-arm: Android's Termux on
# 32-bit phones and TV boxes, and any armv7 Linux (scripts/static-musl.sh).
#
#   scripts/static-armv7.sh <out dir>
#
# Writes <out dir>/static/pja. Builds the x86-64 pja first, as the reference
# whose .pja bytes the ARM one must write, then Free Pascal for ARM
# (scripts/fpc.sh, in <out dir>/fpc), the C part with the cross gcc,
# and the static binary.
#
# Needs, on Debian 13 x86-64 (CI: a debian:trixie container), with armhf
# added (dpkg --add-architecture armhf): make gcc libc6-dev
# gcc-arm-linux-gnueabihf binutils-arm-linux-gnueabihf libc6-dev-armhf-cross
# qemu-user musl-dev:armhf curl file.
set -eu
OUT=${1:?usage: static-armv7.sh <out dir>}
rm -rf "$OUT"; mkdir -p "$OUT/ref/u"
echo "== the reference (x86-64)"
sh pas/build_c.sh "$OUT/ref/c"
FPC_TAR=${FPC_TAR_X64:-} bash scripts/fpc.sh x86_64 "$OUT/fpc-x64"
"$OUT/fpc-x64/fpc" -O3 -dPJA_FAST -Fupas -Fipas -Fo"$OUT/ref/c" -FU"$OUT/ref/u" -o"$OUT/ref/pja" pas/pjacli.pas \
  > "$OUT/ref/fpc.log" 2>&1 || { cat "$OUT/ref/fpc.log"; exit 1; }
echo "== Free Pascal for ARM"
bash scripts/fpc.sh armhf "$OUT/fpc"
echo "== the C part (armv7)"
CC=arm-linux-gnueabihf-gcc sh pas/build_c.sh "$OUT/c"
FPC="$OUT/fpc/fpc" CROSS=arm-linux-gnueabihf- RUN=qemu-arm \
  sh scripts/static-musl.sh "$OUT/c" "$OUT/static" "$OUT/ref/pja"
file "$OUT/static/pja"
