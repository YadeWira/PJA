#!/bin/sh
# The check every platform runs (CI): the pja command and dump_streams built
# with the shipped options, every sample of the repository compressed and
# extracted by the command (each must come back byte for byte), the zpaq-std
# plugin built, libpja built and its C test run (pas/lib: with 7-Zip's
# plugin through a real 7-Zip where one is installed), and the SHA-256 of all the codec's streams written to
# hash.txt: the format makes the same bytes on every platform, which the
# last CI job checks.
#
#   FPC=<compiler> PJA_OUT=<dir> sh .github/test.sh
set -eu
FPC=${FPC:-fpc}
OUT=${PJA_OUT:-build/ci}
case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) EXE=.exe ;; *) EXE= ;; esac
if command -v sha256sum > /dev/null; then SHA="sha256sum"; else SHA="shasum -a 256"; fi
rm -rf "$OUT"; mkdir -p "$OUT/u" "$OUT/pu" "$OUT/in" "$OUT/p" "$OUT/x" "$OUT/st"

echo "== build"
# the commit the command names in --version and report (release.yml sets
# it; '' where there is no git)
PJA_COMMIT=${PJA_COMMIT:-$(git rev-parse --short=7 HEAD 2>/dev/null || true)}
export PJA_COMMIT
# the C part (CC: the platform's C compiler). A compiler given by its full
# path (MSYS2's MinGW-w64 gcc on Windows) needs its own folder on PATH for
# its DLLs and its cc1/as; without it, it fails without a word.
case ${CC:-} in /*) PATH=$(dirname "$CC"):$PATH; export PATH ;; esac
sh pas/build_c.sh "$OUT/c" || { echo "the C part did not build (CC=${CC:-cc})"; exit 1; }
$FPC -O3 -dPJA_FAST -Fupas -Fipas -Fo"$OUT/c" -FU"$OUT/u" -o"$OUT/pja$EXE" pas/pjacli.pas > "$OUT/fpc.log" 2>&1 \
  || { cat "$OUT/fpc.log"; exit 1; }
$FPC -O3 -dPJA_FAST -Fupas -Fipas -Fo"$OUT/c" -FU"$OUT/u" -o"$OUT/dump_streams$EXE" pas/tests/dump_streams.pas > "$OUT/fpc.log" 2>&1 \
  || { cat "$OUT/fpc.log"; exit 1; }
# the plugin: a shared library (position-independent code where it is one)
# with the version 7 codecs' C (pjav7c.c, pjasysc.c, b3chunks.c), position-independent too
case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) PIC=; CPIC= ;; *) PIC=-Cg; CPIC=-fPIC ;; esac
# shellcheck disable=SC2086
sh pas/build_c.sh "$OUT/pc" $CPIC || { echo "the plugin's C part did not build (CC=${CC:-cc})"; exit 1; }
$FPC -O3 -dPJA_FAST $PIC -Fupas -Fipas -Fupas/plugin -Fipas/plugin -Fo"$OUT/pc" -FU"$OUT/pu" -o"$OUT/pja_plugin" \
  pas/plugin/pja_zpaqstd.pas > "$OUT/fpc.log" 2>&1 || { cat "$OUT/fpc.log"; exit 1; }
"$OUT/pja$EXE" --version
# the samples inside the binary, on every SIMD path this runner has
"$OUT/pja$EXE" selftest

echo "== libpja"
sh pas/lib/build.sh "$OUT/lib" > "$OUT/lib.log" 2>&1 || { cat "$OUT/lib.log"; echo "FAIL: libpja did not build"; exit 1; }
LIBF=$(tail -1 "$OUT/lib.log")
# the test finds the library by its rpath alone (no DYLD_LIBRARY_PATH: on
# macOS the install name a program records is @rpath/pja.dylib, not the
# path the library was built at)
RP=; case "$(uname -s)" in Linux|Darwin) RP="-Wl,-rpath,$(dirname "$LIBF")" ;; esac
if [ "$(uname -s)" = Darwin ]; then
  ID=$(otool -D "$LIBF" | tail -1)
  [ "$ID" = "@rpath/pja.dylib" ] || { echo "FAIL: libpja's install name is $ID"; exit 1; }
fi
# shellcheck disable=SC2086
${CC:-cc} -O2 -Ipas/lib pas/lib/test_lib.c -o "$OUT/lib/test_lib$EXE" "$LIBF" $RP
"$OUT/lib/test_lib$EXE" tests/jpg/* tests/jls/* tests/j2k/* README.md > "$OUT/lib/test.txt" \
  || { cat "$OUT/lib/test.txt"; echo "FAIL: libpja's test"; exit 1; }
tail -4 "$OUT/lib/test.txt"
# with little memory left: an error, never the end of the host
# (a 64-bit Python does not load the 32-bit library, which the test above did)
if [ "$(uname -s)" = Linux ] && python3 -c 'import ctypes, sys; ctypes.CDLL(sys.argv[1])' "$LIBF" 2> /dev/null; then
  PJA_TEST_THREADS=4 python3 pas/tests/check_low_memory.py "$LIBF" tests/jpg/baseline_color.jpg tests/jpg/two_images.jpg \
    || { echo "FAIL: libpja with little memory"; exit 1; }
fi
# the same on Windows, whose heap and threads are other ones: libpja (0.9.24's
# fails here) and the plugin (its own damage took a larger photo to show)
case "$LIBF" in *.dll)
  L="$OUT/lowmem"; rm -rf "$L"; mkdir -p "$L"
  ${CC:-cc} -O1 -static pas/tests/low_memory_win.c -o "$L/low_memory.exe" -lpsapi \
    || { echo "FAIL: low_memory_win.c did not build"; exit 1; }
  cp "$LIBF" "$L/lib.dll"
  cp "$(ls "$OUT"/pja_plugin* | head -1)" "$L/plugin.dll"
  LM=
  for t in 1 4; do for d in "lib 24000 150" "plugin 36000 300"; do
    # shellcheck disable=SC2086
    set -- $d
    cp tests/jpg/two_images.jpg "$L/$1$t.jpg"
    (cd "$L" && ./low_memory.exe "$1.dll" "$1$t.jpg" $t 0 $2 $3) & LM="$LM $!"
  done; done
  for p in $LM; do wait "$p" || { echo "FAIL: with little memory"; exit 1; }; done ;;
esac
# pjaembed, libpja's calls as a unit for FreePascal programs (ytool):
# the same files taken, the same bytes out
$FPC -O3 -dPJA_FAST -Fupas -Fipas -Fo"$OUT/c" -FU"$OUT/u" -o"$OUT/embed_test$EXE" pas/tests/embed_test.pas > "$OUT/fpc.log" 2>&1 \
  || { cat "$OUT/fpc.log"; exit 1; }
"$OUT/embed_test$EXE" tests/jpg/* tests/jls/* tests/j2k/* README.md > "$OUT/embed.txt" \
  || { cat "$OUT/embed.txt"; echo "FAIL: pjaembed's test"; exit 1; }
E=$(grep ' files taken: ' "$OUT/embed.txt"); L=$(grep ' files taken: ' "$OUT/lib/test.txt")
[ -n "$E" ] && [ "$E" = "$L" ] || { echo "FAIL: pjaembed: $E; libpja: $L"; exit 1; }
echo "pjaembed: $E, as libpja"
# 7-Zip 23 or later (not p7zip, whose IUnknown differs): a copy with the
# plugin in its Codecs folder (the same word size as the library), an
# archive written and extracted. Linux: 7-Zip's package; Windows: the
# 7-Zip installed (64-bit on the runners: the x64 build only)
case "$LIBF" in
  *.dll) SEVEN="/c/Program Files/7-Zip"; SLIB=7z.dll
    [ -f "$SEVEN/$SLIB" ] || { S=$(command -v 7z 2> /dev/null) && SEVEN=$(dirname "$S"); } || SEVEN= ;;
  *.so) SEVEN=/usr/lib/7zip; SLIB=7z.so ;;
  *) SEVEN=; SLIB= ;;
esac
case "${CC:-} $FPC" in *-m32*|*i386*) SEVEN= ;; esac
if [ -z "$SEVEN" ] || [ ! -f "$SEVEN/$SLIB" ] || [ ! -f "$SEVEN/7z$EXE" ]; then
  echo "7-Zip: none of the library's word size here, not tried"
else
  Z="$OUT/7z"; rm -rf "$Z"; mkdir -p "$Z/Codecs" "$OUT/7in" "$OUT/7x"
  cp "$SEVEN/7z$EXE" "$SEVEN/$SLIB" "$Z/"
  cp "$LIBF" "$Z/Codecs/"
  cp tests/jpg/* tests/jls/* tests/j2k/* README.md "$OUT/7in/"
  "$Z/7z$EXE" i | grep -q '37F01 PJA' || { echo "FAIL: 7-Zip does not list PJA"; exit 1; }
  (cd "$OUT/7in" && "../7z/7z$EXE" a -bso0 -bsp0 -m0=PJA -m1=LZMA2 ../a.7z .)
  "$Z/7z$EXE" x -bso0 -bsp0 -o"$OUT/7x" "$OUT/a.7z"
  for f in "$OUT"/7in/*; do
    cmp -s "$f" "$OUT/7x/$(basename "$f")" || { echo "FAIL: 7-Zip: $(basename "$f") does not come back"; exit 1; }
  done
  echo "7-Zip with the PJA plugin: every sample back, $(wc -c < "$OUT/a.7z" | tr -d ' ') bytes"
fi

echo "== the command: every sample, a then x"
cp tests/jpg/* tests/jls/* tests/j2k/* "$OUT/in/"
"$OUT/pja$EXE" a -q --output-dir="$OUT/p" "$OUT"/in/*
"$OUT/pja$EXE" x -q --output-dir="$OUT/x" "$OUT"/p/*.pja
n=0
for f in "$OUT"/in/*; do
  n=$((n + 1))
  cmp -s "$f" "$OUT/x/$(basename "$f")" || { echo "FAIL: $(basename "$f") does not come back"; exit 1; }
done
[ "$n" -ge 30 ] || { echo "FAIL: only $n samples"; exit 1; }
echo "$n samples back byte for byte"

echo "== a name in UTF-8, in what the command writes to a file"
# --json, list and report, to a file, carry the name as UTF-8 on every system
# (on Windows the console's code page would turn it into "?": pjaconsole)
U="$OUT/u8"; rm -rf "$U"; mkdir -p "$U"
name='señal 動画.jpg'
cp tests/jpg/color_plasma.jpg "$U/$name"
"$OUT/pja$EXE" a -q --json --output-dir="$U" "$U/$name" > "$U/a.json" || { echo "FAIL: a on a UTF-8 name"; exit 1; }
"$OUT/pja$EXE" list "$U/señal 動画.pja" > "$U/list.txt" || { echo "FAIL: list on a UTF-8 name"; exit 1; }
"$OUT/pja$EXE" report "$U/$name" > "$U/report.txt" || { echo "FAIL: report on a UTF-8 name"; exit 1; }
for f in a.json list.txt report.txt; do
  LC_ALL=C grep -q "$(printf 'se\303\261al \345\213\225\347\224\273')" "$U/$f" \
    || { echo "FAIL: $f does not carry the name in UTF-8"; cat "$U/$f"; exit 1; }
done
"$OUT/pja$EXE" x -q -f -o "$U/back.jpg" "$U/señal 動画.pja" && cmp -s tests/jpg/color_plasma.jpg "$U/back.jpg" \
  || { echo "FAIL: the UTF-8 name does not come back"; exit 1; }
echo "a.json, list and report: the name in UTF-8"

echo "== -f never replaces the input, whatever name the output gives it"
# a hard link; on Windows also a directory junction and the short 8.3 name
# (up to 0.9.22 only the names were compared there, and the input was lost)
S="$OUT/same"; rm -rf "$S"; mkdir -p "$S/real"
L=a_long_enough_name.jpg
cp tests/jpg/color_plasma.jpg "$S/real/$L"
ln "$S/real/$L" "$S/hard.jpg"
OTHER="$S/hard.jpg"
case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*)
  (cd "$S" && MSYS2_ARG_CONV_EXCL='*' cmd /c "mklink /J jun real") > /dev/null || { echo "FAIL: no junction made"; exit 1; }
  OTHER="$OTHER $S/jun/$L"
  # a volume may give no short names: then it is the long one again
  SHORT=$(cygpath -d "$S/real/$L" | sed 's/.*\\//')
  [ "$SHORT" = "$L" ] && echo "no 8.3 names on this volume: not tried" || OTHER="$OTHER $S/real/$SHORT" ;;
esac
for o in $OTHER; do
  if "$OUT/pja$EXE" a -q -f "$S/real/$L" -o "$o" 2> "$S/err.txt"; then echo "FAIL: $o: the input was replaced"; exit 1; fi
  grep -q 'is the input itself' "$S/err.txt" || { cat "$S/err.txt"; echo "FAIL: $o: another error"; exit 1; }
  cmp -s tests/jpg/color_plasma.jpg "$S/real/$L" || { echo "FAIL: $o: the input changed"; exit 1; }
  echo "$(basename "$(dirname "$o")")/$(basename "$o"): refused, the input untouched"
done
# another file with the same bytes is not the input
cp "$S/real/$L" "$S/other.jpg"
"$OUT/pja$EXE" a -q -f "$S/real/$L" -o "$S/other.jpg" || { echo "FAIL: a file apart was refused"; exit 1; }

echo "== the streams"
"$OUT/dump_streams$EXE" tests/jpg "$OUT/st"
"$OUT/dump_streams$EXE" tests/jls "$OUT/st"
# and version 7's, the C model: the same bytes on every platform too
mkdir -p "$OUT/st7"
PJA_TEST_V7=1 "$OUT/dump_streams$EXE" tests/jpg "$OUT/st7"
for f in "$OUT"/st7/*; do mv "$f" "$OUT/st/v7_$(basename "$f")"; done
(cd "$OUT/st" && $SHA * | sed 's/ [ *]/  /' | sort) > "$OUT/streams.txt"
[ "$(wc -l < "$OUT/streams.txt")" -ge 30 ] || { echo "FAIL: too few streams"; exit 1; }
$SHA "$OUT/streams.txt" | cut -c1-64 > hash.txt
echo "$(wc -l < "$OUT/streams.txt" | tr -d ' ') streams, SHA-256 of their list: $(cat hash.txt)"
# JPEG 2000's (version 8, mode 1: C too), on a line of their own, so that
# the first line stays what it was before them: the file's codestreams
# whole, and in slices of 1500 bytes on 4 threads
mkdir -p "$OUT/stj"
"$OUT/dump_streams$EXE" tests/j2k "$OUT/stj"
mkdir -p "$OUT/stj4"
PJA_J2K_SLICE=1500 "$OUT/dump_streams$EXE" tests/j2k "$OUT/stj4" 4
for f in "$OUT"/stj4/*; do mv "$f" "$OUT/stj/s_$(basename "$f")"; done
(cd "$OUT/stj" && $SHA * | sed 's/ [ *]/  /' | sort) > "$OUT/streams_j2k.txt"
[ "$(wc -l < "$OUT/streams_j2k.txt")" -ge 24 ] || { echo "FAIL: too few JPEG 2000 streams"; exit 1; }
echo "j2k $($SHA "$OUT/streams_j2k.txt" | cut -c1-64)" >> hash.txt
echo "$(wc -l < "$OUT/streams_j2k.txt" | tr -d ' ') JPEG 2000 streams, SHA-256 of their list: $(tail -1 hash.txt)"

echo "== JPEG 2000 stages B to F: each codestream taken apart and put back together"
# the side information and the decisions in pjaj2kcs's blob, rebuilt from
# the blob alone (its digest should be the same on every platform), and
# each codestream as stream version 8's mode 1 and (when it can be) mode 2,
# decoded and compared, and damaged mode 2 streams; each HTJ2K codestream
# as mode 3 and (when it can be) mode 4, and damaged streams of both
mkdir -p "$OUT/uj"
$FPC -O3 -Fupas -Fipas -Fo"$OUT/c" -FU"$OUT/uj" -o"$OUT/test_j2kcs$EXE" pas/tests/test_j2kcs.pas > "$OUT/fpc.log" 2>&1 \
  || { cat "$OUT/fpc.log"; exit 1; }
"$OUT/test_j2kcs$EXE" -q -min 16 -fuzz 20 -mode1 -mode2 -m2fuzz 100 -mode4 -m3fuzz 100 tests/j2k > "$OUT/j2kcs.txt" || { cat "$OUT/j2kcs.txt"; echo "FAIL: test_j2kcs"; exit 1; }
# no memory while the slices' threads run: an error, none left running
$FPC -O3 -Fupas -Fipas -Fo"$OUT/c" -FU"$OUT/uj" -o"$OUT/test_slices_nomem$EXE" pas/tests/test_slices_nomem.pas > "$OUT/fpc.log" 2>&1 \
  || { cat "$OUT/fpc.log"; exit 1; }
PJA_J2K_SLICE=1000 "$OUT/test_slices_nomem$EXE" 20 tests/j2k/rgb_tiles53.j2k || { echo "FAIL: test_slices_nomem"; exit 1; }
# a damaged length of raw bytes: stops where the input ends, the C and the Pascal loop alike
$FPC -O3 -Fupas -Fipas -Fo"$OUT/c" -FU"$OUT/uj" -o"$OUT/test_raw_end$EXE" pas/tests/test_raw_end.pas > "$OUT/fpc.log" 2>&1 \
  || { cat "$OUT/fpc.log"; exit 1; }
"$OUT/test_raw_end$EXE" || { echo "FAIL: test_raw_end"; exit 1; }
grep -E '^(files|fuzz|blobs|mode 1|mode 2|mode 3|mode 4|choice|ht)' "$OUT/j2kcs.txt"
