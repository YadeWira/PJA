#!/bin/bash
# Installs Free Pascal for 32-bit ARM (armv7, hard float) from Debian's armhf
# packages into "$1" (default /tmp/fpc-armhf) and writes "$1/fpc", a wrapper
# that runs the ARM compiler (ppcarm) under qemu-arm on any other CPU and
# makes it a cross compiler: the unit search paths, and the binutils of
# arm-linux-gnueabihf (Debian and Ubuntu: binutils-arm-linux-gnueabihf).
# The compiler is an armhf program: it needs armhf's glibc (libc6:armhf, or
# QEMU_LD_PREFIX naming a folder that holds one) and qemu-user. Used by CI
# for the linux-armv7 static build (scripts/static-musl.sh); needs curl and
# dpkg-deb.
set -e
PREFIX=${1:-/tmp/fpc-armhf}
mkdir -p "$PREFIX"; PREFIX=$(cd "$PREFIX" && pwd)
ROOT="$PREFIX/root"
DEBS="$PREFIX/debs"
VER=3.2.2+dfsg-46
mkdir -p "$ROOT" "$DEBS"
for p in fp-compiler-3.2.2 fp-units-rtl-3.2.2 fp-units-base-3.2.2 \
         fp-units-fcl-3.2.2 fp-units-misc-3.2.2 fp-units-math-3.2.2; do
  deb="$DEBS/$p.deb"
  if [ ! -s "$deb" ]; then
    curl -sS --fail --max-time 120 -o "$deb" \
      "https://deb.debian.org/debian/pool/main/f/fpc/${p}_${VER}_armhf.deb"
  fi
  dpkg-deb -x "$deb" "$ROOT"
done
FPCROOT="$ROOT/usr/lib/arm-linux-gnueabihf/fpc/3.2.2"
cat > "$PREFIX/fpc" <<WRAPPER
#!/bin/bash
ROOT="$FPCROOT"
ARGS=(-n -XParm-linux-gnueabihf-)
for d in "\$ROOT"/units/arm-linux/*; do [ -d "\$d" ] && ARGS+=("-Fu\$d"); done
exec qemu-arm "\$ROOT/ppcarm" "\${ARGS[@]}" "\$@"
WRAPPER
chmod +x "$PREFIX/fpc"
echo "$PREFIX/fpc"
