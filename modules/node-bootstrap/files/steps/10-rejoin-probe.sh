# SPDX-License-Identifier: Apache-2.0
# Finds the server to join when the join address of this node can be the node itself. That is
# the case for a replaced first server. RKE2 has no --cluster-init flag: a server with no
# "server:" key starts a new cluster, which would split a live one.
# Each probe entry is an IP or a name. A name is resolved on the node, and every IP it gives
# is probed in turn except this node's own. The first IP that answers is the join target, so
# one peer being down does not hide the live cluster. 200, 401 and 403 all mean "the API
# server is up and answering". The pass repeats for 5 minutes, for a slow DNS answer or a
# booting peer. This node cannot know whether silent peers are gone or only out of reach, so
# it never starts a cluster itself.
JOIN_TARGET=""
PROBE_DEADLINE=$(($(date +%s) + 300))
while [ -z "$JOIN_TARGET" ]; do
  for PROBE_ENTRY in $REJOIN_PROBE_ADDRESSES; do
    for PROBE_ADDRESS in $(getent ahostsv4 "$PROBE_ENTRY" | awk '$2 == "STREAM" {print $1}'); do
      [ "$PROBE_ADDRESS" = "$NODE_IP" ] && continue
      PROBE_CODE="$(curl -sk --connect-timeout 3 --max-time 10 -o /dev/null -w '%{http_code}' "https://$PROBE_ADDRESS:6443/readyz" || true)"
      case "$PROBE_CODE" in
        200|401|403)
          JOIN_TARGET="$PROBE_ADDRESS"
          break 3
          ;;
      esac
    done
  done
  if [ "$(date +%s)" -ge "$PROBE_DEADLINE" ]; then
    echo "kube-compute: no other server of this cluster answered on port 6443 ($REJOIN_PROBE_ADDRESSES). This node stops and does not start a second cluster. Restore the path to the other servers, then replace this node again. If there is no cluster to join, see 'Start a new cluster on purpose' in the node-bootstrap README." >&2
    exit 1
  fi
  sleep 5
done
