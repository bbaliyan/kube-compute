# SPDX-License-Identifier: Apache-2.0
# Starts RKE2 without waiting for it. The next step waits until the node is Ready.
# Nothing here retries or deletes server state. RKE2 repeats the join itself while etcd still
# has a learner, a peer is unhealthy or the server does not answer (pollJoin in pkg/etcd of
# k3s), and systemd restarts RKE2 when it exits. A slow start looks like a failed one from
# here, so a deletion could remove the etcd data of a member that joined.
systemctl enable --now --no-block rke2-server.service
