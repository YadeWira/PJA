#!/bin/bash
# The codec test suite (doc/CODEC.md), layer by layer.
#
#   pas/run_codec_tests.sh                       what is in the repo
#   JPEG_CORPUS=dir1:dir2 pas/run_codec_tests.sh  plus the round trip over those directories
#
# Each test demands its own minimum count: one that runs zero cells is not green.
# The parts that do not depend on each other run at the same time (tests/parts.sh).
set -euo pipefail
FPC=${FPC:-fpc}
PAS=$(cd "$(dirname "$0")" && pwd); PJA=$(dirname "$PAS"); OUT=${PAS_OUT:-$PAS/build/codec}
mkdir -p "$OUT"
. "$PAS/tests/parts.sh"

echo "== source guards"
python3 "$PAS/collisions.py" "$PAS"
python3 "$PAS/results.py" "$PAS"

echo "== build"
# the C part (stream version 7's model), and the same without SSE2
build_c() { "$PAS/build_c.sh" "$OUT/c"; }
build_cplain() { "$PAS/build_c.sh" "$OUT/cplain" -DPJA_V7_PLAIN; }
part build-c build_c; part build-c-plain build_cplain
parts_end
build_tests() {
  for prog in test_jpeg test_jpeg_corrupt test_tolerances test_jls test_arith test_codec test_codec_corrupt test_threads test_versions test_j2k test_j2kcs test_slices_nomem test_raw_end; do
    $FPC -O2 -g -gl -Fu"$PAS" -Fi"$PAS" -Fo"$OUT/c" -FU"$OUT" -FE"$OUT" "$PAS/tests/$prog.pas" > "$OUT/fpc_tests.log" 2>&1 \
      || { cat "$OUT/fpc_tests.log"; exit 1; }
  done

  $FPC -O2 -Fu"$PAS" -Fi"$PAS" -Fo"$OUT/c" -FU"$OUT" -FE"$OUT" "$PAS/tests/dump_streams.pas" > "$OUT/fpc_tests.log" 2>&1 \
    || { cat "$OUT/fpc_tests.log"; exit 1; }
}
FAST=$OUT/fast; PLAIN=$OUT/plain; mkdir -p "$FAST" "$PLAIN"
build_fast() {
  $FPC -O3 -dPJA_FAST -Fu"$PAS" -Fi"$PAS" -Fo"$OUT/c" -FU"$FAST" -FE"$FAST" "$PAS/tests/dump_streams.pas" > "$OUT/fpc_fast.log" 2>&1 \
    || { cat "$OUT/fpc_fast.log"; exit 1; }
}
# version 7 with the C part built without SSE2 (and so without its SSE4.1 copy)
build_plain() {
  $FPC -O3 -dPJA_FAST -Fu"$PAS" -Fi"$PAS" -Fo"$OUT/cplain" -FU"$PLAIN" -FE"$PLAIN" "$PAS/tests/dump_streams.pas" > "$OUT/fpc_plain.log" 2>&1 \
    || { cat "$OUT/fpc_plain.log"; exit 1; }
}
part build-tests build_tests; part build-fast build_fast; part build-plain build_plain
parts_end

# ${dirs[@]+...}: bash before 4.4 (macOS's 3.2) takes an empty array for
# an unset one under set -u
IFS=: read -ra dirs <<< "${JPEG_CORPUS:-}"

t_jpeg() {
  echo "== layer 1: JPEG <-> coefficients"
  "$OUT/test_jpeg" "$PJA/tests/jpg" 11 | brief 1
  # every bit of the first 2 KB and every truncation: no exception; the same
  # verdicts with the Huffman scans in C (pjasysc.c) and in Pascal
  "$OUT/test_jpeg" "$PJA/tests/jpg" 11 > "$OUT/jpeg_c.txt"; PJA_NOASM=1 "$OUT/test_jpeg" "$PJA/tests/jpg" 11 > "$OUT/jpeg_pas.txt"
  cmp -s "$OUT/jpeg_c.txt" "$OUT/jpeg_pas.txt" || { echo "FAIL: test_jpeg differs with PJA_NOASM=1"; exit 1; }
  "$OUT/test_jpeg_corrupt" "$PJA/tests/jpg" 2048 | brief 1 | tee "$OUT/corrupt_c.txt"
  PJA_NOASM=1 "$OUT/test_jpeg_corrupt" "$PJA/tests/jpg" 2048 | brief 1 > "$OUT/corrupt_pas.txt"
  cmp -s "$OUT/corrupt_c.txt" "$OUT/corrupt_pas.txt" || { echo "FAIL: other verdicts with PJA_NOASM=1"; cat "$OUT/corrupt_pas.txt"; exit 1; }
  # what libjpeg does not do but other encoders do: extra RSTs, EOB runs cut by the table
  "$OUT/test_tolerances" "$PJA/tests/jpg" | brief 1
}
t_jls_arith() {
  echo "== layer 1, JPEG-LS: samples"
  "$OUT/test_jls" "$PJA/tests/jls" 8 | brief 1
  "$OUT/test_jpeg_corrupt" "$PJA/tests/jls" 256 | brief 1

  echo "== layer 2: arithmetic coder"
  "$OUT/test_arith" | brief 1
  # the raw bytes: a good stream never reads past its input, a damaged length stops there
  "$OUT/test_raw_end" | brief 1
}
t_model() {
  echo "== layers 3 and 4: model and stream"
  "$OUT/test_codec" "$PJA/tests/jpg" 11 | brief 2
  "$OUT/test_codec" "$PJA/tests/jls" 8 | brief 2
  echo "-- the fast model"
  PJA_TEST_FAST=1 "$OUT/test_codec" "$PJA/tests/jpg" 11 | brief 2
}
# every bit of the first 128 bytes of each stream and every truncation: no
# exception. On the checked build, the one that catches an access out of
# range; 128 and not more because a damaged header can declare a huge image.
t_damaged_jpg() {
  echo "-- damaged streams: JPEG"
  "$OUT/test_codec_corrupt" "$PJA/tests/jpg" 128 | brief 1
}
t_damaged_jls() {
  echo "-- damaged streams: JPEG-LS"
  "$OUT/test_codec_corrupt" "$PJA/tests/jls" 64 | brief 1
}
t_damaged_fast() {
  echo "-- damaged streams: JPEG, the fast model"
  PJA_TEST_FAST=1 "$OUT/test_codec_corrupt" "$PJA/tests/jpg" 128 | brief 1
}
t_damaged_v7() {
  echo "-- damaged streams: JPEG, stream version 7"
  PJA_TEST_V7=1 "$OUT/test_codec_corrupt" "$PJA/tests/jpg" 128 | brief 1
}
t_v7() {
  echo "-- stream version 7 (the C model)"
  PJA_TEST_V7=1 "$OUT/test_codec" "$PJA/tests/jpg" 11 | brief 2
  # bands decoded last first (PJA_BANDS_REVERSE=1, one thread): no band reads
  # what an earlier one decodes. Several bands each, one with a fractional
  # vertical sampling (luma 1x3, chroma 1x2: a chroma row maps to the luma of
  # the band before), one 4:2:0
  SAMP=$OUT/sampling; rm -rf "$SAMP"; mkdir -p "$SAMP"
  python3 "$PAS/tests/mkjpg_sampling.py" "$SAMP/y13c12.jpg" 100 200 13,12,12 1 > /dev/null
  python3 "$PAS/tests/mkjpg_sampling.py" "$SAMP/y22c11.jpg" 150 200 22,11,11 2 > /dev/null
  PJA_BANDS_REVERSE=1 PJA_TEST_V7=1 "$OUT/test_codec" "$SAMP" 2 | brief 2
  # threads the system will not give (a host at its limit): the bands left run
  # on the caller's thread, the same stream and the same JPEG back
  "$OUT/test_threads" "$SAMP/y13c12.jpg" | brief 1
}
t_corpus() {
  for d in ${dirs[@]+"${dirs[@]}"}; do "$OUT/test_jpeg" "$d" 1 | brief 1; done
  for d in ${dirs[@]+"${dirs[@]}"}; do "$OUT/test_codec" "$d" 1 | brief 2; done
  for d in ${dirs[@]+"${dirs[@]}"}; do PJA_TEST_V7=1 "$OUT/test_codec" "$d" 1 | brief 2; done
}
t_j2k() {
  echo "-- stream version 8 (the JPEG 2000 family): the codestreams found, every sample back, and damaged streams"
  "$OUT/test_j2k" "$PJA/tests/j2k" | brief 1
  "$OUT/test_codec" "$PJA/tests/j2k" 7 | brief 2
  "$OUT/test_codec_corrupt" "$PJA/tests/j2k" 128 | brief 1
  echo "-- JPEG 2000 stage B: each codestream taken apart, put back together from the blob alone, and damaged copies"
  "$OUT/test_j2kcs" -q -min 16 -fuzz 100 "$PJA/tests/j2k" | grep -E '^(files|fuzz|blobs)'
  echo "-- JPEG 2000 stage C: stream version 8's mode 1, the same stream on 1 and 4 threads, in slices too, and damaged"
  "$OUT/test_j2kcs" -q -min 16 -mode1 "$PJA/tests/j2k" | grep -E '^mode 1'
  m1=$(PJA_J2K_SLICE=1500 "$OUT/test_j2kcs" -q -min 16 -mode1 -threads 1 "$PJA/tests/j2k" | grep '^mode 1' | sed 's/.*digest //')
  m4=$(PJA_J2K_SLICE=1500 "$OUT/test_j2kcs" -q -min 16 -mode1 -threads 4 "$PJA/tests/j2k" | grep '^mode 1' | sed 's/.*digest //')
  [ -n "$m1" ] && [ "$m1" = "$m4" ] || { echo "FAIL: mode 1 in slices differs on 1 and 4 threads ($m1, $m4)"; exit 1; }
  echo "mode 1 in slices of 1500 bytes: the same streams on 1 and 4 threads ($m1)"
  PJA_J2K_SLICE=1500 "$OUT/test_codec_corrupt" "$PJA/tests/j2k" 128 | brief 1
}
t_j2k_nomem() {
  echo "-- JPEG 2000 in slices on threads with no memory at some point: an error, no thread left running, nothing wrong given back"
  PJA_J2K_SLICE=1000 "$OUT/test_slices_nomem" 40 "$PJA/tests/j2k/rgb_tiles53.j2k" | brief 2
}
t_j2k_mode2() {
  echo "-- JPEG 2000 stage D: mode 2 (the pixels), the same stream on 1 and 4 threads, in slices too, and damaged streams"
  r=$("$OUT/test_j2kcs" -q -min 16 -mode1 -mode2 -m2fuzz 300 "$PJA/tests/j2k" | grep -E '^(mode 2|choice|CHOICE lossless_com)')
  echo "$r" | grep -v '^CHOICE'
  echo "$r" | grep -q 'mode 2 fuzz: 1500 damaged streams' || { echo "FAIL: mode 2 fuzz"; exit 1; }
  # the five lossless codestreams taken, the rate-truncated ones not; each
  # taken stream's SIZ set past the caps: refused at once
  echo "$r" | grep -q 'refused 12, failed 0' || { echo "FAIL: mode 2 takes other codestreams"; exit 1; }
  echo "$r" | grep -q 'mode 2 caps: 10 streams' || { echo "FAIL: mode 2's caps"; exit 1; }
  echo "$r" | grep -q 'mode 0 0, mode 1 15, mode 2 2' || { echo "FAIL: mode 2 not chosen for the two lossless samples"; exit 1; }
  # mode 2 under half the codestream, mode 1 smaller still: mode 1 is tried
  echo "$r" | grep -q '^CHOICE lossless_com.j2k #0 .* -> mode 1 ' || { echo "FAIL: the choice did not try mode 1"; exit 1; }
  m1=$("$OUT/test_j2kcs" -q -min 16 -mode2 -threads 1 "$PJA/tests/j2k" | grep '^mode 2:' | sed 's/.*digest //')
  m4=$(PJA_J2K_SLICE=1500 "$OUT/test_j2kcs" -q -min 16 -mode2 -threads 4 "$PJA/tests/j2k" | grep '^mode 2:' | sed 's/.*digest //')
  m5=$(PJA_J2K_SLICE=1500 "$OUT/test_j2kcs" -q -min 16 -mode2 -threads 1 "$PJA/tests/j2k" | grep '^mode 2:' | sed 's/.*digest //')
  [ -n "$m4" ] && [ "$m4" = "$m5" ] || { echo "FAIL: mode 2 in slices differs on 1 and 4 threads ($m4, $m5)"; exit 1; }
  echo "mode 2: streams $m1; in slices of 1500 bytes, the same on 1 and 4 threads ($m4)"
}
t_j2k_ht() {
  echo "-- JPEG 2000 stage F: modes 3 and 4 (HTJ2K), the HT blobs, damaged codestreams, blobs and streams, slices on 1 and 4 threads"
  r=$("$OUT/test_j2kcs" -q -mode4 -fuzz 100 -m3fuzz 400 "$PJA/tests/j2k" | grep -E '^(ht|mode 3|mode 4|choice HT|fuzz)')
  echo "$r"
  echo "$r" | grep -q '^ht: 4 HT codestreams rebuilt from their blob, failed 0' || { echo "FAIL: the HT blobs"; exit 1; }
  echo "$r" | grep -q '^mode 3: 4 codestreams, .*refused 0, failed 0' || { echo "FAIL: mode 3"; exit 1; }
  echo "$r" | grep -q '^mode 3 fuzz: 1600 damaged streams' || { echo "FAIL: mode 3 fuzz"; exit 1; }
  echo "$r" | grep -q 'FAILED 0$' || { echo "FAIL: HT fuzz"; exit 1; }
  # the two lossless samples as their pixels, the two lossy ones not
  echo "$r" | grep -q '^mode 4: 2 codestreams, .*refused 2, failed 0' || { echo "FAIL: mode 4"; exit 1; }
  echo "$r" | grep -q '^mode 4 fuzz: 800 damaged streams' || { echo "FAIL: mode 4 fuzz"; exit 1; }
  echo "$r" | grep -q 'mode 0 0, mode 3 2, mode 4 2$' || { echo "FAIL: the HT choice"; exit 1; }
  m1=$(PJA_J2K_SLICE=1500 "$OUT/test_j2kcs" -q -mode4 -threads 1 "$PJA/tests/j2k" | grep -E '^mode (3|4):' | sed 's/.*digest //' | tr '\n' ' ')
  m4=$(PJA_J2K_SLICE=1500 "$OUT/test_j2kcs" -q -mode4 -threads 4 "$PJA/tests/j2k" | grep -E '^mode (3|4):' | sed 's/.*digest //' | tr '\n' ' ')
  [ -n "$m1" ] && [ "$m1" = "$m4" ] || { echo "FAIL: modes 3 and 4 in slices differ on 1 and 4 threads ($m1, $m4)"; exit 1; }
  echo "modes 3 and 4 in slices of 1500 bytes: the same streams on 1 and 4 threads ($m1)"
}
t_j2k_limits() {
  # small codestreams that ask much work: 65535 tiles of 2 tile-parts each
  # (1.9 MB, taken), 2 million code-blocks in 111 bytes (refused at the
  # entries' bound); seconds, not the minutes the work grew to before
  LIM=$OUT/limits; rm -rf "$LIM"; mkdir -p "$LIM"
  python3 "$PAS/tests/mkj2k_limits.py" tileparts "$LIM/tileparts.j2k" 65535 2
  python3 "$PAS/tests/mkj2k_limits.py" codeblocks "$LIM/codeblocks.j2k"
  # mode 2: 82 bytes that declare a plane 2^21 samples wide, or 2^24 samples
  python3 "$PAS/tests/mkj2k_limits.py" blank "$LIM/blank_wide.j2k" 2097152 1
  python3 "$PAS/tests/mkj2k_limits.py" blank "$LIM/blank_tall.j2k" 4096 4096
  t0=$SECONDS
  r=$("$OUT/test_j2kcs" -q -mode1 "$LIM/tileparts.j2k" | grep '^files')
  [ "$r" = "files 1, codestreams 1: rebuilt byte for byte 1, refused 0, FAILED 0" ] || { echo "FAIL: tile-parts: $r"; exit 1; }
  r=$("$OUT/test_j2kcs" -q -mode1 "$LIM/codeblocks.j2k" | grep -c "refused .*limits: packet entries")
  [ "$r" = 1 ] || { echo "FAIL: code-blocks not refused at the entries' bound"; exit 1; }
  r=$("$OUT/test_j2kcs" -mode2 "$LIM/blank_wide.j2k" "$LIM/blank_tall.j2k" | grep -E '^MODE2REFUSED' | sed 's/.*#0 //' | sort | tr '\n' ,)
  [ "$r" = "too many samples for its bytes,too wide," ] || { echo "FAIL: mode 2's caps on blank codestreams: $r"; exit 1; }
  [ $((SECONDS - t0)) -le 90 ] || { echo "FAIL: the limits' codestreams took $((SECONDS - t0)) s"; exit 1; }
  echo "limits: 65535 tiles x 2 tile-parts taken, 2 million code-blocks in 111 bytes refused, mode 2 past its caps refused ($((SECONDS - t0)) s)"
}
t_versions() {
  echo "-- what a later release writes: FutureVersion (codec byte 0 from 9 to 255, PATCH, version 8, .pja)"
  "$OUT/test_versions" "$PJA/tests/jpg" "$PJA/tests/jls" "$PJA/tests/j2k" | brief 2
}
t_fast_build() {
  echo "== the fast build (PJA_FAST, with and without asm) writes the same streams as the reference"
  SRC_DIRS=("$PJA/tests/jpg" "$PJA/tests/jls" "$PJA/tests/j2k" "slices:$PJA/tests/j2k" ${dirs[@]+"${dirs[@]}"} "fast:$PJA/tests/jpg" "v7:$PJA/tests/jpg")
  for d in ${dirs[@]+"${dirs[@]}"}; do SRC_DIRS+=("v7:$d"); done
  for d in "${SRC_DIRS[@]}"; do
    # fast:DIR = the same, with the fast model; v7:DIR, with stream version 7's
    unset PJA_TEST_FAST PJA_TEST_V7 PJA_J2K_SLICE; tag=
    if [ "${d#fast:}" != "$d" ]; then d=${d#fast:}; export PJA_TEST_FAST=1; tag=" (fast model)"; fi
    if [ "${d#v7:}" != "$d" ]; then d=${d#v7:}; export PJA_TEST_V7=1; tag=" (version 7)"; fi
    # slices:DIR, JPEG 2000 codestreams cut in slices of 1500 bytes (mode 1)
    if [ "${d#slices:}" != "$d" ]; then d=${d#slices:}; export PJA_J2K_SLICE=1500; tag=" (mode 1 in slices)"; fi
    [ -d "$d" ] || continue
    R=$OUT/streams_ref; F1=$OUT/streams_fast; F2=$OUT/streams_fast_noasm; F3=$OUT/streams_fast_t4
    rm -rf "$R" "$F1" "$F2" "$F3"; mkdir -p "$R" "$F1" "$F2" "$F3"
    PJA_NOASM=1 "$OUT/dump_streams" "$d" "$R"
    "$FAST/dump_streams" "$d" "$F1"
    PJA_NOASM=1 "$FAST/dump_streams" "$d" "$F2"
    "$FAST/dump_streams" "$d" "$F3" 4
    n=$(ls "$R" | wc -l)
    [ "$n" -ge 1 ] || { echo "FAIL: no streams from $d"; exit 1; }
    diff -rq "$R" "$F1" > /dev/null && diff -rq "$R" "$F2" > /dev/null && diff -rq "$R" "$F3" > /dev/null \
      || { echo "FAIL: the builds differ on $d"; diff -rq "$R" "$F1" | head -3; exit 1; }
    if [ -n "${PJA_TEST_V7:-}" ]; then
      F4=$OUT/streams_plain; rm -rf "$F4"; mkdir -p "$F4"
      "$PLAIN/dump_streams" "$d" "$F4"
      diff -rq "$R" "$F4" > /dev/null || { echo "FAIL: C without SSE2 differs on $d"; diff -rq "$R" "$F4" | head -3; exit 1; }
      # the SSE4.1 copy of the C loop, where the AVX2 one would run
      F5=$OUT/streams_noavx2; rm -rf "$F5"; mkdir -p "$F5"
      PJA_NOAVX2=1 "$FAST/dump_streams" "$d" "$F5"
      diff -rq "$R" "$F5" > /dev/null || { echo "FAIL: the SSE4.1 copy differs on $d"; diff -rq "$R" "$F5" | head -3; exit 1; }
      tag="$tag, = C without SSE2 = SSE4.1 copy"
    fi
    echo "$n streams from $(basename "$d")$tag: reference = fast = fast without asm = fast with 4 threads"
  done
}

# the damaged streams' tests start a thread for each processor: an eighth of
# them each, since several run at once
n=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4); n=$((n / 8)); [ "$n" -ge 2 ] || n=2
export PJA_TEST_THREADS=${PJA_TEST_THREADS:-$n}
# the order spreads the long ones over PJA_SHARD's three machines
shard_tests
part damaged-jpg t_damaged_jpg; part jpeg t_jpeg; part damaged-jls t_damaged_jls
part j2k t_j2k; part damaged-fast t_damaged_fast; part damaged-v7 t_damaged_v7
part versions t_versions; part jls-arith t_jls_arith; part model t_model
part j2k-mode2 t_j2k_mode2; part v7 t_v7; part corpus t_corpus
part j2k-ht t_j2k_ht; part fast-build t_fast_build
parts_end
# alone: it has a time limit
part j2k-limits t_j2k_limits
parts_end
part j2k-nomem t_j2k_nomem
parts_end
