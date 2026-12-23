# SPDX-License-Identifier: Apache-2.0
# A drop-in and not part of config.yaml, so a node without the input renders the same user data.
locals {
  etcd_snapshot_settings = var.etcd_snapshot_s3 == null ? null : {
    "etcd-s3"        = true
    "etcd-s3-bucket" = var.etcd_snapshot_s3.bucket
    # RKE2 lists by this value as a plain key prefix. Without the slash, the cluster "demo" also
    # lists the snapshots of "demo-2" in the same bucket.
    "etcd-s3-folder"              = "${coalesce(var.etcd_snapshot_s3.folder, var.cluster_name)}/"
    "etcd-s3-region"              = var.etcd_snapshot_s3.region
    "etcd-s3-endpoint"            = var.etcd_snapshot_s3.endpoint
    "etcd-s3-retention"           = var.etcd_snapshot_s3.retention
    "etcd-s3-access-key"          = try(var.etcd_snapshot_s3_credentials.access_key, null)
    "etcd-s3-secret-key"          = try(var.etcd_snapshot_s3_credentials.secret_key, null)
    "etcd-snapshot-schedule-cron" = var.etcd_snapshot_s3.schedule
  }

  etcd_snapshot_files = var.etcd_snapshot_s3 == null || !local.is_server ? [] : [{
    path        = "/etc/rancher/rke2/config.yaml.d/35-etcd-snapshot-s3.yaml"
    permissions = "0600"
    owner       = "root:root"
    encoding    = "b64"
    content     = base64encode(yamlencode({ for k, v in local.etcd_snapshot_settings : k => v if v != null }))
  }]
}
