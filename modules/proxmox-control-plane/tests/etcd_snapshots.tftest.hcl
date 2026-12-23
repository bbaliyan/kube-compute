# SPDX-License-Identifier: Apache-2.0
# Off-node etcd snapshots on Proxmox: a VM has no instance role, so a key pair is needed.
mock_provider "proxmox" {
  mock_resource "proxmox_virtual_environment_file" {
    defaults = { id = "local:snippets/example.yaml" }
  }
  mock_resource "proxmox_virtual_environment_vm" {
    defaults = {
      vm_id          = 100
      ipv4_addresses = [["192.168.1.10", "127.0.0.1"]]
    }
  }
}

# An apply would otherwise run nsupdate against the test's DNS server.
override_module {
  target  = module.dns_registration
  outputs = { fqdn = "api.example.example.test.", record_created = true }
}

override_module {
  target  = module.dns_registration_wildcard
  outputs = { fqdn = "*.example.example.test.", record_created = true }
}

variables {
  cluster_name           = "example"
  proxmox_node           = "pve"
  vm_cores               = 4
  vm_memory_mb           = 8192
  vm_disk_gb             = 50
  allowed_ingress_cidrs  = ["192.168.1.0/24"]
  cluster_network_cidr   = "192.168.1.0/24"
  proxmox_template_vm_id = 9000
  control_plane_count    = 3
  cluster_domain         = "example.test"
  dns_server_address     = "192.0.2.53"
  tsig_key_name          = "example-key"
  tsig_key_secret        = "ZXhhbXBsZQ=="
}

run "every_server_uploads_to_the_same_folder" {
  command = apply

  variables {
    etcd_snapshot_s3             = { bucket = "snapshots", endpoint = "s3.example.test" }
    etcd_snapshot_s3_credentials = { access_key = "example-access", secret_key = "example-secret" }
  }

  assert {
    condition = nonsensitive(alltrue([
      for k in ["0", "1", "2"] : yamldecode(one([
        for f in yamldecode(proxmox_virtual_environment_file.node_init[k].source_raw[0].data).write_files :
        base64decode(f.content) if f.path == "/etc/rancher/rke2/config.yaml.d/35-etcd-snapshot-s3.yaml"
        ])) == {
        etcd-s3                     = true
        etcd-s3-bucket              = "snapshots"
        etcd-s3-folder              = "example/"
        etcd-s3-endpoint            = "s3.example.test"
        etcd-s3-retention           = 30
        etcd-s3-access-key          = "example-access"
        etcd-s3-secret-key          = "example-secret"
        etcd-snapshot-schedule-cron = "0 */12 * * *"
      }
    ]))
    error_message = "every server must upload to the cluster's folder with the key pair"
  }
  assert {
    condition = alltrue([
      for f in proxmox_virtual_environment_file.node_init :
      !strcontains(f.source_raw[0].data, "example-access") && !strcontains(f.source_raw[0].data, "example-secret")
    ])
    error_message = "the key pair must not appear as plain text in the user data"
  }
}

run "a_bucket_without_a_key_pair_is_refused" {
  command = plan

  variables {
    etcd_snapshot_s3 = { bucket = "snapshots" }
  }

  expect_failures = [var.etcd_snapshot_s3]
}
