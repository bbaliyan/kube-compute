# SPDX-License-Identifier: Apache-2.0
# Off-node etcd snapshots: a drop-in with RKE2's own keys, on servers only and only when asked.

variables {
  cluster_name             = "test"
  node_name                = "test-node"
  node_role                = "server-init"
  cluster_token            = "tok"
  cluster_agent_token      = "agenttok"
  gitops_platform_repo_url = "https://example.test/platform.git"
}

run "nothing_changes_by_default" {
  command = plan

  assert {
    condition     = !anytrue([for f in local.write_files : strcontains(f.path, "etcd-snapshot")]) && !strcontains(local.rke2_config, "etcd-s3")
    error_message = "no snapshot setting may be rendered unless asked"
  }
}

run "a_bucket_alone_renders_the_defaults" {
  command = plan

  variables {
    etcd_snapshot_s3 = { bucket = "snapshots" }
  }

  assert {
    condition = nonsensitive(yamldecode(one([
      for f in local.write_files : base64decode(f.content) if f.path == "/etc/rancher/rke2/config.yaml.d/35-etcd-snapshot-s3.yaml"
      ]))) == {
      etcd-s3                     = true
      etcd-s3-bucket              = "snapshots"
      etcd-s3-folder              = "test/"
      etcd-s3-retention           = 30
      etcd-snapshot-schedule-cron = "0 */12 * * *"
    }
    error_message = "a bucket alone must give the cluster's own folder, the schedule and the retention, and no key pair"
  }
}

run "every_field_and_the_key_pair_reach_a_joining_server" {
  command = plan

  variables {
    node_role            = "server-join"
    registration_address = "api.test.example"
    etcd_snapshot_s3 = {
      bucket    = "snapshots"
      folder    = "site-a/test"
      region    = "eu-west-1"
      endpoint  = "s3.example.test:9000"
      schedule  = "0 */6 * * *"
      retention = 12
    }
    etcd_snapshot_s3_credentials = { access_key = "example-access", secret_key = "example: \"secret\"" }
  }

  assert {
    condition = nonsensitive(yamldecode(one([
      for f in local.write_files : base64decode(f.content) if f.path == "/etc/rancher/rke2/config.yaml.d/35-etcd-snapshot-s3.yaml"
      ]))) == {
      etcd-s3                     = true
      etcd-s3-bucket              = "snapshots"
      etcd-s3-folder              = "site-a/test/"
      etcd-s3-region              = "eu-west-1"
      etcd-s3-endpoint            = "s3.example.test:9000"
      etcd-s3-retention           = 12
      etcd-s3-access-key          = "example-access"
      etcd-s3-secret-key          = "example: \"secret\""
      etcd-snapshot-schedule-cron = "0 */6 * * *"
    }
    error_message = "every server must get the same snapshot settings"
  }
  assert {
    condition     = one([for f in local.write_files : f.permissions if strcontains(f.path, "etcd-snapshot")]) == "0600"
    error_message = "the file can hold a secret key, so only root may read it"
  }
  assert {
    condition     = !strcontains(output.cloud_init_user_data, "example-access") && !strcontains(output.cloud_init_user_data, "example: ")
    error_message = "the key pair must not appear as plain text in the user data"
  }
}

run "a_worker_gets_no_snapshot_settings" {
  command = plan

  variables {
    node_role            = "worker"
    registration_address = "api.test.example"
    agent_token          = "agenttok"
    etcd_snapshot_s3     = { bucket = "snapshots" }
  }

  assert {
    condition     = !anytrue([for f in local.write_files : strcontains(f.path, "etcd-snapshot")])
    error_message = "a worker runs no etcd"
  }
}

run "an_endpoint_with_a_scheme_is_refused" {
  command = plan

  variables {
    etcd_snapshot_s3 = { bucket = "snapshots", endpoint = "https://s3.example.test" }
  }

  expect_failures = [var.etcd_snapshot_s3]
}

run "a_folder_with_a_wildcard_is_refused" {
  command = plan

  variables {
    etcd_snapshot_s3 = { bucket = "snapshots", folder = "*" }
  }

  expect_failures = [var.etcd_snapshot_s3]
}

run "a_folder_that_ends_in_a_slash_is_refused" {
  command = plan

  variables {
    etcd_snapshot_s3 = { bucket = "snapshots", folder = "test/" }
  }

  expect_failures = [var.etcd_snapshot_s3]
}

run "a_bucket_arn_is_refused" {
  command = plan

  variables {
    etcd_snapshot_s3 = { bucket = "arn:aws:s3:::snapshots" }
  }

  expect_failures = [var.etcd_snapshot_s3]
}

run "a_retention_of_zero_is_refused" {
  command = plan

  variables {
    etcd_snapshot_s3 = { bucket = "snapshots", retention = 0 }
  }

  expect_failures = [var.etcd_snapshot_s3]
}

run "a_key_pair_without_a_bucket_is_refused" {
  command = plan

  variables {
    etcd_snapshot_s3_credentials = { access_key = "example-access", secret_key = "example-secret" }
  }

  expect_failures = [var.etcd_snapshot_s3_credentials]
}
