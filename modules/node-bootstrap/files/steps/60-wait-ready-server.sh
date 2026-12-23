# SPDX-License-Identifier: Apache-2.0
# Waits for readiness, so the bootstrap log reflects real success or failure and not
# "service started" alone. A joining server waits for the first server and for its turn as etcd
# learner, so the limit is 15 minutes. RKE2 keeps running after it: the state stays as it is.
READY=0
READY_DEADLINE=$(($(date +%s) + 900))
while [ "$(date +%s)" -lt "$READY_DEADLINE" ]; do
  if NODE_STATUS="$($KUBECTL --request-timeout=10s get node "$(hostname)" --no-headers 2>/dev/null | awk '{print $2}')" && [[ "$NODE_STATUS" == Ready* ]]; then
    READY=1
    break
  fi
  sleep 5
done
if [ "$READY" -ne 1 ]; then
  echo "kube-compute: node did not report Ready within 900s. Nothing was deleted, and RKE2 keeps trying. See 'If a server does not join' in the node-bootstrap README. Last join error of etcd, if any:" >&2
  journalctl -u rke2-server.service --no-pager | grep 'etcd cluster join failed' | tail -n 1 >&2 || true
  exit 1
fi
echo "kube-compute: node Ready $(date -Is)"
