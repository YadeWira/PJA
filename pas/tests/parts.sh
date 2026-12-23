# Sourced by run_tests.sh and run_codec_tests.sh: the parts of a suite that do
# not depend on each other, run at the same time. Each writes to
# $OUT/part_<name>.log, printed in order once they all end.
#
# PJA_SHARD=1/3 (2/3, 3/3) runs every third test part, for CI's machines:
# together they run them all. Builds are not sharded (shard_tests starts it).
names=(); pids=(); shard=0; shards=0; count=0
shard_tests() {
  [ -n "${PJA_SHARD:-}" ] || return 0
  shard=${PJA_SHARD%/*}; shards=${PJA_SHARD#*/}
  [ "$shard" -ge 1 ] && [ "$shard" -le "$shards" ] || { echo "FAIL: PJA_SHARD=$PJA_SHARD"; exit 1; }
}
part() {   # part <name> <function>: in the background, with set -e of its own
  local name=$1; shift
  if [ "$shards" -gt 0 ]; then
    count=$((count + 1))
    [ $(((count - 1) % shards)) -eq $((shard - 1)) ] || return 0
  fi
  ( set -euo pipefail; t=$SECONDS; "$@"; echo "-- $name: $((SECONDS - t)) s" ) > "$OUT/part_$name.log" 2>&1 &
  names+=("$name"); pids+=($!)
}
parts_end() {   # waits for them all; any that failed ends the suite
  local i bad=
  for i in ${pids[@]+"${!pids[@]}"}; do
    wait "${pids[$i]}" || bad="$bad ${names[$i]}"
    cat "$OUT/part_${names[$i]}.log"
  done
  names=(); pids=()
  [ -z "$bad" ] || { echo "FAIL:$bad"; exit 1; }
}
# brief <n>: a test's last n lines, and before them any that says what failed
brief() {
  awk -v n="$1" '{ a[NR] = $0 }
    END { for (i = 1; i <= NR; i++) if (i > NR - n || (a[i] ~ /FAIL( |:|$)|DIFFERS/ && k++ < 40)) print a[i] }'
}
