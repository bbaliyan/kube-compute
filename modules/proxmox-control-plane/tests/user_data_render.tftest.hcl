# SPDX-License-Identifier: Apache-2.0
# Pins the rendered user data of every control-plane node to a known hash, so a
# refactor of how it is built cannot change what a node boots with. The tokens
# and the mocked addresses are fixed, so the render is stable.
mock_provider "proxmox" {
  mock_resource "proxmox_virtual_environment_file" {
    defaults = { id = "local:snippets/demo.yaml" }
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
  outputs = { fqdn = "api.demo.example.test.", record_created = true }
}

override_module {
  target  = module.dns_registration_wildcard
  outputs = { fqdn = "*.demo.example.test.", record_created = true }
}

override_resource {
  target = random_password.server_token
  values = { result = "server-token-for-the-render-test" }
}

override_resource {
  target = random_password.agent_token
  values = { result = "agent-token-for-the-render-test" }
}

variables {
  cluster_name           = "demo"
  proxmox_node           = "pve"
  vm_cores               = 4
  vm_memory_mb           = 8192
  vm_disk_gb             = 50
  control_plane_count    = 3
  cluster_domain         = "example.test"
  cluster_network_cidr   = "192.168.1.0/24"
  allowed_ingress_cidrs  = ["192.168.1.0/24"]
  proxmox_template_vm_id = 9000
  dns_server_address     = "192.168.1.53"
  tsig_key_name          = "kube-compute"
  tsig_key_secret        = "ZmFrZXNlY3JldA=="
}

run "user_data_is_unchanged" {
  command = apply

  assert {
    condition     = sha256(proxmox_virtual_environment_file.node_init["0"].source_raw[0].data) == "cb1f8c95cb8bf2392836f8542ae1b8a061e6ddd4214d0c4fbd63f11b7ca50540"
    error_message = "the genesis user data must render as before: got ${try(nonsensitive(sha256(proxmox_virtual_environment_file.node_init["0"].source_raw[0].data)), "?")}"
  }

  assert {
    condition     = sha256(proxmox_virtual_environment_file.node_init["1"].source_raw[0].data) == "aecceb40bbd849c6027546255d91f2a2b0002b010d811d1d83d5b7a5f39e68c1"
    error_message = "the second node user data must render as before: got ${try(nonsensitive(sha256(proxmox_virtual_environment_file.node_init["1"].source_raw[0].data)), "?")}"
  }

  assert {
    condition     = sha256(proxmox_virtual_environment_file.node_init["2"].source_raw[0].data) == "4cb1017f092ddd08bf3af8aac1059472ff23813b79335bd877994b1371c35283"
    error_message = "the third node user data must render as before: got ${try(nonsensitive(sha256(proxmox_virtual_environment_file.node_init["2"].source_raw[0].data)), "?")}"
  }
}

run "every_server_carries_the_agent_token" {
  command = apply
  assert {
    condition = alltrue([
      for k in ["0", "1", "2"] : anytrue([
        for f in yamldecode(proxmox_virtual_environment_file.node_init[k].source_raw[0].data).write_files :
        strcontains(base64decode(f.content), "agent-token: \"agent-token-for-the-render-test\"\n")
        if f.path == "/etc/rancher/rke2/config.yaml"
      ])
    ])
    error_message = "every control-plane node must carry the agent-token: a joined server with a different value fails after a restart"
  }
  assert {
    condition = alltrue([
      for k in ["0", "1", "2"] :
      !strcontains(proxmox_virtual_environment_file.node_init[k].source_raw[0].data, "agent-token-for-the-render-test")
    ])
    error_message = "the agent token must not appear as plaintext in the cloud-init payload"
  }
}
