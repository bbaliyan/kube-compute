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
