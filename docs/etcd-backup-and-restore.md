# etcd backup and restore

RKE2 takes a snapshot of etcd on every server, at 00:00 and 12:00 by default. Without `etcd_snapshot_s3` the snapshots stay on the disks of the servers. If you lose the servers, you lose the snapshots too.

This page tells you how to copy the snapshots to an S3 bucket, and how to restore a cluster that lost all its servers. It uses the restore of RKE2 itself: [Backup and Restore](https://docs.rke2.io/datastore/backup_restore).

> **Not rehearsed yet.** The steps come from the RKE2 documentation, the RKE2 source and the code of this repository. Nobody has run them on real servers. Rehearse them before you depend on them. See [Rehearsal](#rehearsal).

## What a backup must hold

| Part | Why |
|---|---|
| The snapshots in the bucket | They hold every Kubernetes object, the cluster certificates and the encryption keys of the Secrets. |
| The OpenTofu state | It holds the server token. RKE2 cannot read a snapshot without the token that was in use when it took the snapshot. |
| The inputs of the module, with the key pair of the bucket | A new server must get the same configuration. |

The state backend is part of the backup. Turn on versioning for it, and keep it where the loss of the cluster cannot reach it. Keep a second copy of the server token in your secret store: `cluster_token` is a sensitive output on both providers.

**The snapshots do not hold the data in persistent volumes.** A restore brings back a PersistentVolumeClaim, not the files in its volume. The owner of the workload must back up that data in another way.

## Turn on the copies

```hcl
etcd_snapshot_s3 = {
  bucket = "example-etcd-snapshots"
}
```

| Field | Default | Meaning |
|---|---|---|
| `bucket` | required | The name of an existing bucket. The module does not create it. |
| `folder` | `cluster_name` | The folder of this cluster in the bucket. |
| `region` | AWS: `aws_region`. Proxmox: the RKE2 default, `us-east-1` | The region of the bucket. |
| `endpoint` | AWS S3 | `host` or `host:port` of an S3-compatible store. RKE2 always uses HTTPS. |
| `schedule` | `0 */12 * * *` | When each server takes a snapshot. The time between two snapshots is the most data that you can lose. |
| `retention` | `30` | The number of scheduled snapshots in the folder, **for all servers together**. Three servers make three for each run, so 30 is 5 days. |

- **Two clusters can share a bucket.** Each cluster must have its own folder. If two clusters have the same `cluster_name`, set `folder`.
- **On AWS** the servers use their instance role. The module lets the role list the bucket, and read, write and delete objects in the folder. The list permission also shows the names of objects in other folders. If the bucket uses your own KMS key, attach `kms:GenerateDataKey` and `kms:Decrypt` for that key to the role in `node_iam_role_name`.
- **On Proxmox** a VM has no instance role, so `etcd_snapshot_s3_credentials` is required. Give the key pair access to this folder only. The key pair is in the cloud-init snippet and in the OpenTofu state, like the join tokens. The snippet encodes it but does not encrypt it. Whoever can read the snippets can read it.
- **A private CA** needs no input of its own. RKE2 uses the trust store of the node, so `trusted_ca_pem` covers the endpoint.
- **An S3-compatible store** gets path-style requests. RKE2 selects this by itself for an endpoint that is not AWS.

Block public access to the bucket and turn on versioning. A server can delete the snapshots of its cluster, and versioning lets you undo that. On AWS, a pod that can reach the metadata service has the same rights. `pod_identity_enabled` keeps pods away from it.

The RKE2 Secret for the S3 configuration (`etcd-s3-config-secret`) is not used. RKE2 cannot read it during a restore.

### On a running cluster

A server reads its user data at its first boot only. A cluster with more servers gets the setting when you replace them one at a time. To turn it on without a replacement, do these steps on one server at a time:

1. Set the input and run `tofu apply`. On AWS this gives the role its access.
2. Open a root shell on the server.
3. Write `/etc/rancher/rke2/config.yaml.d/35-etcd-snapshot-s3.yaml` with the content below.
4. Run `chmod 600 /etc/rancher/rke2/config.yaml.d/35-etcd-snapshot-s3.yaml`.
5. Run `systemctl restart rke2-server`.
6. Verify that the server is `Ready`: `kubectl get nodes`.
7. Run `rke2 etcd-snapshot save`.
8. Verify that the list shows an `s3://` location: `rke2 etcd-snapshot list`.

```yaml
etcd-s3: true
etcd-s3-bucket: example-etcd-snapshots
# Keep the slash at the end. Without it, RKE2 also lists the folder "example-2".
etcd-s3-folder: example/
etcd-s3-region: eu-west-1
etcd-s3-retention: 30
etcd-snapshot-schedule-cron: "0 */12 * * *"
# Only if they apply:
# etcd-s3-endpoint: s3.example.test
# etcd-s3-access-key: ...
# etcd-s3-secret-key: ...
```

## Restore after the loss of all servers

Use this procedure only if no server can start with its etcd data. If one server still has its data, follow the RKE2 page above instead: a snapshot is older than that data.

How it works: the module cannot boot a server into a restore. A new first server always starts a new, empty cluster by itself. It has the same tokens and the same bucket settings, because they come from the state and the inputs. So you let it start, stop it, and replace its empty etcd with the snapshot. The other servers are created after that. They join the restored cluster at their first boot, as in a new cluster.

### Before you start

1. Write down the time.
2. Verify that the state holds the server token: `tofu state list` shows `random_password.server_token`.
3. Verify that the bucket has a snapshot from before the loss.
4. Find the RKE2 version of the lost cluster. Its minor version must not be higher than the one in the node image. If kube-platform upgrades the cluster, the version is `k8sVersion` in `platform/platform-versions/values.yaml` of the platform repo.
5. Find the address of the first server:
   - AWS: `module.<name>.module.control_plane.aws_instance.control_plane["0"]`
   - Proxmox: `module.<name>.module.control_plane.proxmox_virtual_environment_vm.control_plane["0"]`

   If you call `aws-control-plane` or `proxmox-control-plane` directly, leave out `module.control_plane.`.

### Create the first server

> **Warning:** An old server that still answers takes the new first server into the old cluster. Stop every old server first.

6. Stop every old server at the provider. Do not use `tofu destroy -target`: it also destroys what depends on the servers. If `power_schedule` has a `start_time`, make sure that it does not start them again.

> **Warning:** While the new cluster is empty, Argo CD would deploy everything again, with new volumes. Turn it off for this one apply. Also do not leave the empty cluster running: its snapshots go to the same folder and push out the old ones.

7. Set these inputs for the first apply. Keep the old values.
   - `gitops_platform_enabled = false`
   - `gitops_platform_repo_url_override` = the platform repo. If it was not set, use `https://github.com/bbaliyan/kube-platform.git`.
   - `gitops_workloads_repo_url = null`

   If the cluster has `autoscaled_nodes`, do not change `gitops_platform_enabled` and the repo URL, because the plan refuses it. The platform then starts to deploy. Go through steps 9 to 14 without a pause.

> **Warning:** The next step deletes the disk of the old first server, with the snapshots on it. If you can still read that disk, copy `/var/lib/rancher/rke2/server/db/snapshots` first.

8. Create the first server only: `tofu apply -replace='<address>' -target='<address>'`. On Proxmox, the new VM has no firewall rules until step 23.
9. Open a root shell on the new server. On AWS, use `aws ssm start-session --target <instance ID>` and then `sudo -i`.
10. Wait until `/var/log/kube-compute-bootstrap.log` ends with `bootstrap complete`.

    If `pod_identity_enabled` is true, the log can end with an error about `keys.json` instead. This is expected: the empty cluster has another signing key. The restore brings the old key back. Do not remove `keys.json`.

### Restore the snapshot

11. List the snapshots: `rke2 etcd-snapshot list`.
12. Select the newest `s3://` snapshot from before the loss. Write down its name and its time.
13. Run `systemctl stop rke2-server`.
14. Restore the snapshot. Give its name only, not its location:

    ```bash
    rke2 server --cluster-reset --cluster-reset-restore-path=<snapshot name>
    ```

    RKE2 reads the server token and the bucket settings from `/etc/rancher/rke2`. The command ends by itself with this message: `Managed etcd cluster membership has been reset, restart without --cluster-reset flag now.`

15. Remove the Cilium manifest of the first boot, if it is still there. RKE2 would apply it over the restored version:

    ```bash
    rm -f /var/lib/rancher/rke2/server/manifests/cilium.yaml
    ```

16. Run `systemctl start rke2-server`.
17. Set up `kubectl` in this shell:

    ```bash
    export KUBECONFIG=/etc/rancher/rke2/rke2.yaml PATH="$PATH:/var/lib/rancher/rke2/bin"
    ```

18. Verify that the first server is `Ready`: `kubectl get nodes`. The list also shows the old nodes.
19. Read a Secret that you know. See [Verify](#verify).

### Bring back the other servers

If the cluster has one server, start at step 22.

> **Warning:** A new server with the name of an old Node cannot join. RKE2 keeps a password for each Node name. Delete the old Nodes first.

20. Delete the Node of every other old server: `kubectl delete node <name>`.
21. Verify that they are gone: `kubectl get nodes`.
22. Set the inputs of step 7 back to their old values.
23. Create the other servers. If the cluster has one server, run `tofu apply` without `-replace`. For three servers, the keys are `"1"` and `"2"`:

    ```bash
    tofu apply -replace='<address with key "1">' -replace='<address with key "2">'
    ```

    The plan must not replace the first server. This apply also updates the load balancer and the DNS records.

24. Verify that every server is `Ready` and has a `Running` etcd pod: `kubectl -n kube-system get pods -l component=etcd`.

### Bring back the workers

25. On each worker that still runs, read the `server:` line in `/etc/rancher/rke2/config.yaml`.
26. If it names an IP address that is no longer a server, replace the worker. This is always so on AWS with one server.
27. If it names a working address, run `systemctl restart rke2-agent` on the worker.
28. Delete the Node of every worker that no longer exists: `kubectl delete node <name>`.

### Replace the first server once more

Skip this part if the cluster has one server.

The Node of the first server comes from the snapshot. On AWS with `autoscaled_nodes` or `pod_identity_enabled` it still holds the instance ID of the old server, and Kubernetes does not let you change it. With `pod_identity_enabled`, the boot of step 10 also stopped before its last steps, such as the setup of OS updates.

29. Verify that every other server is healthy, as in step 24.
30. Replace the first server with the usual procedure: see "A change to the user data of a running node" in the README of [`aws-control-plane`](../modules/aws-control-plane/README.md) or [`proxmox-control-plane`](../modules/proxmox-control-plane/README.md).

> **Open point:** a cluster with one server on AWS and `pod_identity_enabled` cannot do this. Its Node keeps the old instance ID, and the EBS CSI driver may then fail to attach volumes. There is no verified procedure for this case.

## Verify

Create a Secret for this test while the cluster is healthy:

```bash
kubectl -n default create secret generic restore-check --from-literal=value="$(date -Is)"
```

After the restore:

1. Run `kubectl -n default get secret restore-check -o jsonpath='{.data.value}' | base64 -d`.
2. Verify that the value is the one that you wrote. RKE2 encrypts Secrets in etcd, so this also proves that the encryption keys are back.
3. Verify that every Node is `Ready`: `kubectl get nodes`.
4. If the cluster uses Argo CD, verify that every Application is Synced and Healthy: `kubectl -n argocd get applications`.
5. Run `rke2 etcd-snapshot save` on a server.
6. Verify that `rke2 etcd-snapshot list` shows the new snapshot with an `s3://` location.

## Rehearsal

Rehearse on a cluster that you can lose. Create the `restore-check` Secret, run `rke2 etcd-snapshot save`, change the Secret, and then delete all servers at the provider. After the restore, the Secret must have its first value.

Record these numbers:

| Number | How to get it |
|---|---|
| RKE2 version of the lost cluster and of the image | `rke2 --version` |
| Number of servers and workers | |
| Name and size of the snapshot | `rke2 etcd-snapshot list` |
| T0: time of the loss | |
| T1: time of the snapshot | Step 12 |
| T2: first boot complete | Step 10 |
| T3: first server `Ready` with the restored data | Step 18 |
| T4: all servers `Ready` | Step 24 |
| T5: all workers `Ready` and Applications Healthy | |
| Data loss | T0 minus T1 |
| Recovery time of the API | T3 minus T0 |
| Recovery time of the cluster | T5 minus T0 |

Record also each step that was wrong or missing, and correct this page.
