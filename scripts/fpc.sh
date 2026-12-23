#!/bin/bash
# Installs the official Free Pascal 3.2.4 into "$2" and writes "$2/fpc", a
# wrapper with its unit search paths, the compiler every build of PJA uses.
#   scripts/fpc.sh x86_64|i386|aarch64|armhf <folder>
# x86_64, i386 and aarch64 run on that CPU; armhf is the cross compiler from
# x86-64 to 32-bit ARM (armv7, hard float), for binutils-arm-linux-gnueabihf.
# Its package has soft-float units only, so the RTL, the only units PJA
# uses, is built here from FPC's own sources (a few seconds; needs make).
# The package comes from SourceForge, checked against its SHA-256 here.
# Needs curl and tar. FPC_TAR, FPC_SRC=<file>: the package and the sources
# (armhf), already downloaded.
set -e
VER=3.2.4
CPU=$1; PREFIX=${2:?usage: scripts/fpc.sh x86_64|i386|aarch64|armhf <folder>}
NAME=fpc-$VER.$CPU-linux; UNITS=$CPU-linux; EXTRA=
case $CPU in
  x86_64)  PPC=ppcx64;  SHA=7f46704ed33f53e087a3ed8dcbfeb62281059b6c17fdee385cbd39b0dc8fae3e ;;
  i386)    PPC=ppc386;  SHA=6634e3673b4f256d2f63fe2790d6eb6438ef90b576cb8f75daec16e973932862 ;;
  aarch64) PPC=ppca64;  SHA=aeb265a58156fb8122d5183d327ad00607b31360069b78affecc2c0750deca58 ;;
  armhf)   PPC=ppcrossarm; NAME=arm-linux-fpc-$VER.x86_64-linux; UNITS=arm-linux
           EXTRA='-CaEABIHF -CfVFPV3_D16 -CpARMV7A -XParm-linux-gnueabihf-'
           SHA=c5ed590ad1e4ed62066972c7e156d1ca3a5e810c6ee60d5b55073d98123132a9 ;;
  *) echo "scripts/fpc.sh: no package for '$CPU'" >&2; exit 1 ;;
esac
mkdir -p "$PREFIX/root"; PREFIX=$(cd "$PREFIX" && pwd)
# get <file> <folder at SourceForge> <SHA-256>
get() {
  [ -s "$1" ] || curl -sSL --fail --retry 5 --retry-all-errors --max-time 600 -o "$1" \
    "https://sourceforge.net/projects/freepascal/files/$2/download"
  echo "$3  $1" | sha256sum -c - >&2
}
TAR=${FPC_TAR:-$PREFIX/$NAME.tar}
get "$TAR" "Linux/$VER/$NAME.tar" $SHA
# the package holds a tar of .tar.gz files: the compiler with its RTL, and the units
mkdir -p "$PREFIX/parts"
tar xf "$TAR" -C "$PREFIX/parts"
INNER=$(find "$PREFIX/parts/$NAME" -name '*binary*.tar')
tar xf "$INNER" -C "$PREFIX/parts"
for f in "$PREFIX"/parts/*.tar.gz; do tar xzf "$f" -C "$PREFIX/root"; done
FPCROOT="$PREFIX/root/lib/fpc/$VER"
if [ "$CPU" = armhf ]; then
  SRC=${FPC_SRC:-$PREFIX/fpc-$VER.source.tar.gz}
  get "$SRC" "Source/$VER/fpc-$VER.source.tar.gz" dc6c8ad4b89780dbf9b00e281e73f21396cc4070fdc9ba609342e3ba49d04d41
  tar xzf "$SRC" -C "$PREFIX/parts"
  make -C "$PREFIX/parts/fpc-$VER" rtl FPC="$FPCROOT/$PPC" OS_TARGET=linux CPU_TARGET=arm \
    BINUTILSPREFIX=arm-linux-gnueabihf- OPT="-n $EXTRA" > "$PREFIX/rtl.log" 2>&1 \
    || { tail -30 "$PREFIX/rtl.log" >&2; exit 1; }
  rm -rf "${FPCROOT:?}/units/$UNITS"; mkdir -p "$FPCROOT/units/$UNITS"
  cp -r "$PREFIX/parts/fpc-$VER/rtl/units/$UNITS" "$FPCROOT/units/$UNITS/rtl"
fi
cat > "$PREFIX/fpc" <<WRAPPER
#!/bin/bash
ROOT="$FPCROOT"
ARGS=(-n $EXTRA)
for d in "\$ROOT"/units/$UNITS/*; do [ -d "\$d" ] && ARGS+=("-Fu\$d"); done
exec "\$ROOT/$PPC" "\${ARGS[@]}" "\$@"
WRAPPER
chmod +x "$PREFIX/fpc"
echo "$PREFIX/fpc"
