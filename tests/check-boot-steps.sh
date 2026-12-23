#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Runs steps of the boot program with stubbed commands. tofu can show that a step is in the
# program, but not what the step does when a command fails.
# Run: tests/check-boot-steps.sh
set -euo pipefail

steps="$(cd "$(dirname "$0")/.." && pwd)/modules/node-bootstrap/files/steps"
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT

# expect <exit code> <text the output must hold> <name> <step file> <setup>
# The setup defines the variables and the stubs. The step runs under the shell options of
# 00-prelude.sh, in an empty directory that holds what the stubs record.
expect() {
  local want="$1" text="$2" name="$3" step="$4" setup="$5" got=0
  rm -rf "${dir:?}/run" && mkdir "$dir/run"
  (cd "$dir/run" && bash -c "set -euo pipefail; sleep() { echo \"\$1\" >>sleeps; }; $setup; . '$steps/$step'") \
    >"$dir/output" 2>&1 || got=$?
  if [ "$got" != "$want" ] || ! grep -qF -- "$text" "$dir/output"; then
    echo "FAIL $name: exit $got, want $want with '$text' in:"
    cat "$dir/output"
    exit 1
  fi
  echo "ok   $name"
}

# expect_calls <count> <file> <name>: a stub of the last run recorded this many calls
expect_calls() {
  local got=0
  [ ! -e "$dir/run/$2" ] || got="$(wc -l <"$dir/run/$2")"
  [ "$got" -eq "$1" ] || { echo "FAIL $3: $got calls, want $1"; exit 1; }
  echo "ok   $3"
}

# The upload is always refused. The issuer serves no key before call SERVED_FROM.
keys_step=65-genesis-publish-service-account-keys.sh
keys_setup='
NODE_ROLE=server-init SERVICE_ACCOUNT_ISSUER_URL=https://issuer.test
SERVICE_ACCOUNT_KEYS_BUCKET=keys SERVICE_ACCOUNT_KEYS_REGION=region KUBECTL=kubectl
kubectl() { echo "{\"keys\":[{\"kid\":\"new\"}]}"; }
aws() { echo put >>puts; return 254; }
curl() {
  echo get >>gets
  [ "$(wc -l <gets)" -ge "$SERVED_FROM" ] || return 22
  while [ "$1" != "-o" ]; do shift; done
  echo "{\"keys\":[{\"kid\":\"$SERVED_KID\"}]}" >"$2"
}'

expect 0 "service account keys published" "keys that are served after two misses are accepted" \
  "$keys_step" "$keys_setup; SERVED_FROM=3 SERVED_KID=new"
expect_calls 3 gets "the step asks the issuer again after each miss"
expect 1 "The cluster signing key changed" "stale keys stop the boot" \
  "$keys_step" "$keys_setup; SERVED_FROM=1 SERVED_KID=old"
expect 1 "not published and are not served" "the step stops after all tries" \
  "$keys_step" "$keys_setup; SERVED_FROM=99 SERVED_KID=new"
expect_calls 10 puts "the step tries ten times"

# getent gives two addresses, the first of them this node's own. A clock that sleep moves
# keeps the runs short. PEER_UP_AT is the time from which the peer answers.
probe_step=10-rejoin-probe.sh
probe_setup='
REJOIN_PROBE_ADDRESSES=api.cluster.test NODE_IP=192.0.2.1
echo 0 >clock
date() { cat clock; }
sleep() { echo $(($(cat clock) + $1)) >clock; }
getent() { printf "192.0.2.1 STREAM\n192.0.2.1 DGRAM\n192.0.2.2 STREAM\n"; }
curl() {
  case "$*" in *192.0.2.1:*) echo self >>self ;; esac
  if [ "$(cat clock)" -ge "$PEER_UP_AT" ]; then echo 401; else echo 000; return 7; fi
}
trap "echo \"target=\$JOIN_TARGET\"" EXIT'

expect 1 "does not start a second cluster" "a first server that finds no peer stops" \
  "$probe_step" "$probe_setup; PEER_UP_AT=9999"
expect 0 "target=192.0.2.2" "a first server joins the peer that answers" \
  "$probe_step" "$probe_setup; PEER_UP_AT=0"
expect_calls 0 self "a first server never probes itself"
expect 0 "target=192.0.2.2" "a first server waits for a peer that boots" \
  "$probe_step" "$probe_setup; PEER_UP_AT=200"

# systemctl fails, as it does when RKE2 exits because the join target is not up yet. The
# other stubs record a deletion or a stop of the service.
expect 0 "enable --now --no-block rke2-server.service" "a failed start does not end the join" \
  51-start-server-join.sh '
NODE_ROLE=server-join
hostname() { echo node-1; }
rm() { echo "rm $*" >>deletions; }
timeout() { return 1; }
systemctl() { echo "$*"; [ "$1" != stop ] || echo stop >>deletions; case "$*" in *--no-block*) ;; start*) return 1 ;; esac; }'
expect_calls 0 deletions "a failed start deletes no server state and stops nothing"

ready_setup='
KUBECTL=kubectl
echo 0 >clock
date() { cat clock; }
sleep() { echo $(($(cat clock) + $1)) >clock; }
hostname() { echo node-1; }
kubectl() {
  case "$*" in *--request-timeout=10s*) sleep "$KUBECTL_TAKES" ;; *) sleep 3600 ;; esac
  [ "$(cat clock)" -ge "$READY_AT" ] && echo "node-1 Ready control-plane"
}
rm() { echo "rm $*" >>deletions; }
journalctl() { echo "level=info msg=starting"; echo "etcd cluster join failed: duplicate node name found"; }
trap "echo \"stopped at \$(cat clock)\"" EXIT'
expect 0 "node Ready" "a server that needs ten minutes is accepted" \
  60-wait-ready-server.sh "$ready_setup; KUBECTL_TAKES=0 READY_AT=600"
expect 1 "duplicate node name found" "a server that never joins stops with the reason from etcd" \
  60-wait-ready-server.sh "$ready_setup; KUBECTL_TAKES=0 READY_AT=9999"
expect_calls 0 deletions "a server that never joins keeps its state"
expect 1 "stopped at 900" "an API server that hangs does not make the wait longer" \
  60-wait-ready-server.sh "$ready_setup; KUBECTL_TAKES=10 READY_AT=9999"
