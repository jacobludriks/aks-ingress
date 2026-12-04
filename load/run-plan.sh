#!/usr/bin/env bash
# Runs on the load generator: works through a plan of k6 steps against one origin gateway.
# Usage: run-plan.sh <target host name or address> <TLS name>
# Expects beside it: ingress.js, plan.tsv, and certs/ with ca.crt, client.pem and rogue-ca.crt.
# Writes results/: k6/<step>.json and .log, steps.tsv, and status (running, done or failed: ...).
set -uo pipefail
cd "$(dirname "$0")"

target=$1
hostname=$2
results=results
mkdir -p "$results/k6"
echo running > "$results/status"
# Thousands of connections at once need as many file descriptors.
ulimit -n 65535 || echo 'The open file limit stays at' "$(ulimit -n)"

fail() {
  echo "failed: $*" | tee "$results/status"
  exit 1
}

resolve() {
  getent ahostsv4 "$target" | head -n 1 | cut -d ' ' -f 1
}

# Busy and total CPU time of this machine so far, in ticks.
cpu_ticks() {
  local label user nice system idle iowait irq softirq steal rest
  read -r label user nice system idle iowait irq softirq steal rest < /proc/stat
  local busy=$((user + nice + system + ${irq:-0} + ${softirq:-0} + ${steal:-0}))
  echo "$busy $((busy + idle + ${iowait:-0}))"
}

# Writes the busiest five seconds, as a percentage of all cores, to the file until killed.
watch_cpu() {
  local file=$1 peak=0 busy total was_busy was_total percent
  read -r was_busy was_total <<< "$(cpu_ticks)"
  echo 0 > "$file"
  while sleep 5; do
    read -r busy total <<< "$(cpu_ticks)"
    if ((total > was_total)); then
      percent=$((100 * (busy - was_busy) / (total - was_total)))
      if ((percent > peak)); then
        peak=$percent
        echo "$peak" > "$file"
      fi
    fi
    was_busy=$busy was_total=$total
  done
}

# A changed allowlist takes the origin gateway a while to follow.
address=''
for attempt in $(seq 60); do
  address=$(resolve)
  if [ -n "$address" ] && curl -sS -m 10 -o /dev/null --fail --resolve "$hostname:443:$address" \
    --cacert certs/ca.crt --cert certs/client.pem "https://$hostname/payload/1kb" 2> "$results/admission.log"; then
    break
  fi
  [ "$attempt" -lt 60 ] || fail "no successful request to $target ($address) as $hostname: $(cat "$results/admission.log")"
  sleep 10
done
echo "Admitted: $target ($address) answers as $hostname"

printf 'id\tphase\trun\tpayload\tconnection\trate\tseconds\tstart\tend\texit\tcpu\n' > "$results/steps.tsv"
declare -A ramp_ended
smoke_failures=''

while IFS=$'\t' read -r id phase run payload connection rate seconds max_errors min_achieved max_p99 <&3; do
  key="$run/$payload/$connection"
  if [ "$phase" = ramp ] && [ -n "${ramp_ended[$key]:-}" ]; then continue; fi
  # The smoke steps come first; nothing is measured on a load path that does not work.
  if [ "$phase" != smoke ] && [ "$phase" != control ] && [ -n "$smoke_failures" ]; then break; fi
  address=$(resolve)
  [ -n "$address" ] || fail "$target does not resolve"
  # The control step trusts only the rogue CA, so every request must be refused by k6 itself. It is
  # about the server certificate, so it does not depend on how an origin gateway refuses a client
  # certificate (a TLS alert from one, HTTP 400 from Application Gateway).
  ca=certs/ca.crt
  if [ "$phase" = control ]; then ca=certs/rogue-ca.crt; fi

  echo "$id: $phase run $run, $payload, $connection connections, $rate/s for ${seconds}s"
  watch_cpu "$results/cpu" &
  watcher=$!
  start=$(date +%s)
  # HTTP/1.1, as the edge stand-in speaks it. SSL_CERT_FILE and SSL_CERT_DIR leave the named CA as
  # the only one trusted.
  GODEBUG=http2client=0 SSL_CERT_FILE="$PWD/$ca" SSL_CERT_DIR=/nonexistent \
    TARGET_ADDRESS="$address" TARGET_HOST="$hostname" CLIENT_CERTIFICATE="$PWD/certs/client.pem" \
    PAYLOAD="$payload" CONNECTION="$connection" RATE="$rate" SECONDS_PER_STEP="$seconds" \
    MAX_ERROR_RATE="$max_errors" MIN_ACHIEVED="$min_achieved" MAX_P99_MS="$max_p99" \
    SUMMARY_FILE="$results/k6/$id.json" \
    k6 run --quiet --no-usage-report ingress.js > "$results/k6/$id.log" 2>&1
  code=$?
  end=$(date +%s)
  kill "$watcher" 2> /dev/null
  wait "$watcher" 2> /dev/null
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$phase" "$run" "$payload" "$connection" "$rate" \
    "$seconds" "$start" "$end" "$code" "$(cat "$results/cpu")" >> "$results/steps.tsv"
  tail -n 1 "$results/k6/$id.log"

  # 99 is k6's exit code for a crossed threshold; anything else but 0 means the step did not run.
  if [ "$code" -ne 0 ] && [ "$code" -ne 99 ]; then
    tail -n 20 "$results/k6/$id.log"
    fail "k6 exited with $code in step $id"
  fi
  case "$phase" in
    control)
      if ! grep -q 'x509: certificate signed by unknown authority' "$results/k6/$id.log"; then
        smoke_failures="$smoke_failures $id(server certificate not verified against the given CA)"
      fi
      ;;
    smoke) [ "$code" -eq 0 ] || smoke_failures="$smoke_failures $id" ;;
    ramp) [ "$code" -eq 0 ] || ramp_ended[$key]=yes ;;
  esac
  # Longer after a step that was not sustained, so that its backlog does not spill into the next.
  if [ "$code" -eq 0 ]; then sleep 3; else sleep 10; fi
done 3< plan.tsv

rm -f "$results/cpu"
[ -z "$smoke_failures" ] || fail "smoke steps:$smoke_failures"
echo done > "$results/status"
