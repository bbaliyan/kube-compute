# SPDX-License-Identifier: Apache-2.0
locals {
  # True only in the plan that creates the server token, and in the apply of that plan:
  # plantimestamp() is the same in both. Every later plan renders the first server as a
  # joining one, so a replaced first server must find its peers and cannot start a second
  # cluster. A single node has no peer to join.
  new_cluster    = try(random_password.server_token.keepers.created_at == plantimestamp(), false)
  starts_cluster = var.control_plane_count == 1 || local.new_cluster

  # Naming convention only — node-pool computes the identical formula from its own
  # cluster_name to reference this module's ipset by name, with no Terraform
  # dependency between the two modules. This module owns the ipset resources;
  # node-pool never creates one.
  cluster_ipset_name = "kube-compute-${var.cluster_name}-cluster"

  has_domain    = var.cluster_domain != null
  fqdn_suffix   = local.has_domain ? "${var.cluster_name}.${var.cluster_domain}" : null
  cluster_fqdn  = local.has_domain ? "api.${local.fqdn_suffix}" : null
  wildcard_name = local.has_domain ? "*.${local.fqdn_suffix}" : null

  # Join address of every node but genesis. A single-target DNS name, distinct from
  # cluster_fqdn's round-robin api.* record. Genesis self-registers it through
  # the dns-self-register boot step as soon as it knows its own IP. The
  # precondition on the VMs requires dns_server_address when control_plane_count > 1,
  # so this is a plain string with no dependency on any VM.
  genesis_dns_name     = local.has_domain ? "genesis.${var.cluster_name}.${trimsuffix(var.cluster_domain, ".")}" : null
  registration_address = local.genesis_dns_name

  # A replaced genesis node must probe its peers, not registration_address: that address
  # resolves to genesis itself, and genesis rewrites the genesis DNS record to itself before the
  # probe runs, so the probe would never see the live cluster. A DHCP peer IP is unknown until the VM boots,
  # so it probes cluster_fqdn, which DNS registration publishes: the node resolves the name
  # and skips its own IP. This is the same probe the AWS modules make of their registration
  # address.
  genesis_rejoin_probe_addresses = local.starts_cluster ? [] : [local.cluster_fqdn]

  control_plane_taint = var.cluster_type == "dedicated_control_plane"
  # Cilium operator replica count isn't a per-cluster knob here: kube-images bakes the
  # genesis manifest with a fixed replicas: 1, matching kube-platform's own
  # cilium-app.yaml default (which Argo CD's selfHeal would overwrite anyway) — already
  # the effective end state on every topology.

  # DNS registration (RFC2136): publishes cluster_fqdn -> every resolved control-plane
  # IP, the HA registration/access endpoint (Proxmox has no load-balancer/VIP
  # primitive). Gated on both a domain and a DNS server being supplied — optional per
  # this module's "DNS is optional and name-only" rule.
  dns_registration_enabled = local.has_domain && var.dns_server_address != null
  dns_zone                 = local.has_domain ? "${trimsuffix(var.cluster_domain, ".")}." : null
  dns_record_name          = "api.${var.cluster_name}"

  # Wildcard ingress record: only this module's job on an all_in_one cluster, where
  # the control-plane node is the only place ingress can run. On a
  # dedicated_control_plane cluster the control plane is tainted — proxmox-node-pool
  # publishes the wildcard itself, against its own worker IPs. Registering it here too
  # would point at the wrong nodes and race node-pool's write.
  wildcard_registration_enabled = var.manage_wildcard_dns_record && local.dns_registration_enabled && var.cluster_type == "all_in_one"
  dns_wildcard_record_name      = "*.${var.cluster_name}"

  # "eth0" is the ethernets key itself, not a "primary" alias with a `match` block:
  # cloud-init's NetworkManager renderer ignores `match` and writes the key verbatim as
  # DEVICE=, which leaves an unbindable connection inactive. The guest NIC is named eth0.
  network_data = <<-EOT
    version: 2
    ethernets:
      eth0:
        dhcp4: true
    EOT
}

# ---- Join tokens: generated here, not a shared cluster-facts unit — this is the only
# Proxmox unit that ever needs the server token, and node-pool takes the agent token as
# a plain input wired via Terragrunt, so there's no other unit to share generation
# with. Two tokens, least privilege: the server token grants joining etcd/control-plane;
# the agent token is all a worker ever gets, so a compromised worker can't rejoin as
# control-plane/etcd.
resource "random_password" "server_token" {
  length  = 48
  special = false

  # The token is the identity of the cluster, so its age is the age of the cluster. See
  # new_cluster. A token from an earlier release has no keepers and keeps none.
  keepers = { created_at = plantimestamp() }

  # Created last before the servers. If one of these fails, no token exists, and the next
  # apply still starts the cluster.
  depends_on = [
    proxmox_virtual_environment_file.network_data,
    proxmox_virtual_environment_file.vendor_data,
    proxmox_virtual_environment_firewall_ipset.cluster,
  ]

  lifecycle {
    # Every change to a random_password makes a new password. An import, for example, records
    # other settings than these. Only -replace may change the token.
    ignore_changes = all
  }
}

resource "random_password" "agent_token" {
  length  = 48
  special = false

  lifecycle {
    ignore_changes = all # As for the server token: a new value locks out every new worker.
  }
}

resource "proxmox_virtual_environment_firewall_ipset" "cluster" {
  name    = local.cluster_ipset_name
  comment = "kube-compute ${var.cluster_name}: east-west traffic among cluster members (subnet-scoped — see module README)."

  cidr {
    # Only a single-node cluster may leave cluster_network_cidr unset. The placeholder then
    # admits nothing: the node's kernel drops packets from a 127.x source that arrive on its
    # network. 0.0.0.0/31 would not do, as a Linux host on the LAN can send from 0.0.0.1.
    # Do not drop the block instead: the provider then keeps the old members, so a removed
    # cluster_network_cidr would stay admitted.
    # Proxmox reads a single address back without its /32 or /128, so the set would be
    # replaced on every plan: write such a value as Proxmox returns it.
    name = replace(replace(coalesce(var.cluster_network_cidr, "127.0.0.0/31"), "/^([0-9.]+)/32$/", "$1"), "/^(.*:.*)/128$/", "$1")
  }
}

module "vendor_data" {
  source = "../proxmox-vendor-data"

  ssh_authorized_keys = var.ssh_authorized_keys
}

resource "proxmox_virtual_environment_file" "vendor_data" {
  content_type = "snippets"
  datastore_id = var.iso_datastore_id
  node_name    = var.proxmox_node

  source_raw {
    data      = module.vendor_data.data
    file_name = "${var.cluster_name}-vendor-data.yaml"
  }
}

# Key "0" is genesis (server-init), until it is replaced; every other key joins it. The
# GitOps, manifest and DNS self-registration inputs reach genesis only. A joining
# node gets each input's node-bootstrap default, so its render is the same as when
# it had a module call of its own.
#
# node-bootstrap is a pure plan-time render, so there is no run to order against.
# The node orders itself: genesis publishes its dns-self-register record early in
# first boot, and a sibling that resolves registration_address before that lands is
# absorbed by RKE2's own join retries.
module "boot_steps" {
  for_each = { for i in range(var.control_plane_count) : tostring(i) => i }

  source = "../proxmox-boot-steps"

  cluster_name           = var.cluster_name
  node_name              = local.control_plane_names[each.key]
  node_fqdn_label        = "cp-${each.key}"
  iscsi_initiator_prefix = var.iscsi_initiator_prefix

  dns_self_register_zone        = each.key == "0" && var.dns_server_address != null ? local.dns_zone : null
  dns_self_register_record_name = each.key == "0" ? "genesis.${var.cluster_name}" : null
  dns_self_register_ttl         = each.key == "0" ? var.dns_record_ttl : 30
  dns_server_address            = each.key == "0" ? var.dns_server_address : null
  dns_server_port               = each.key == "0" ? var.dns_server_port : 53
  dns_transport                 = each.key == "0" ? var.dns_transport : "udp"
  tsig_key_name                 = each.key == "0" ? var.tsig_key_name : null
  tsig_key_algorithm            = each.key == "0" ? var.tsig_key_algorithm : "hmac-sha256"
  tsig_key_secret               = each.key == "0" ? var.tsig_key_secret : null
}

module "node_bootstrap" {
  for_each = { for i in range(var.control_plane_count) : tostring(i) => i }

  source = "../node-bootstrap"

  cluster_name                    = var.cluster_name
  node_name                       = local.control_plane_names[each.key]
  node_fqdn_label                 = "cp-${each.key}"
  cluster_fqdn                    = local.cluster_fqdn
  cluster_fqdn_suffix             = local.fqdn_suffix
  node_role                       = each.key == "0" && local.starts_cluster ? "server-init" : "server-join"
  control_plane_taint             = local.control_plane_taint
  cluster_token                   = random_password.server_token.result
  cluster_agent_token             = random_password.agent_token.result
  registration_address            = each.key == "0" ? null : local.registration_address
  rejoin_probe_addresses          = each.key == "0" ? local.genesis_rejoin_probe_addresses : []
  extra_tls_sans                  = compact([local.wildcard_name, local.genesis_dns_name])
  trusted_ca_pem                  = var.trusted_ca_pem
  registry_mirror_url             = var.registry_mirror_url
  gitops_platform_enabled         = each.key == "0" ? var.gitops_platform_enabled : true
  gitops_platform_repo_url        = each.key == "0" ? var.gitops_platform_repo_url_override : null
  gitops_platform_revision        = each.key == "0" ? var.gitops_platform_revision_override : null
  gitops_workloads_repo_url       = each.key == "0" ? var.gitops_workloads_repo_url : null
  gitops_workloads_revision       = each.key == "0" ? var.gitops_workloads_revision : "main"
  gitops_workloads_path           = each.key == "0" ? var.gitops_workloads_path : "."
  workloads_extra_helm_parameters = each.key == "0" ? var.workloads_extra_helm_parameters : {}
  workloads_helm_values_object    = each.key == "0" ? var.workloads_helm_values_object : null
  cert_mode                       = var.cert_mode
  platform_extra_helm_parameters  = each.key == "0" ? var.platform_extra_helm_parameters : {}
  platform_helm_values_object     = each.key == "0" ? var.platform_helm_values_object : null
  extra_tags                      = var.extra_tags
  provider_steps                  = module.boot_steps[each.key].steps
  provider_files                  = module.boot_steps[each.key].files

  extra_server_manifests = each.key == "0" ? var.extra_server_manifests : {}

  # Same list this module's own VM network config (network_data above)
  # uses — gives kubelet a resolv-conf with no search domain, avoiding a
  # collision between the node's own hostname-derived search domain and a
  # wildcard cluster DNS record (see node-bootstrap's dns_servers variable).
  dns_servers       = var.dns_servers
  graceful_shutdown = var.graceful_shutdown
  os_auto_updates   = var.os_auto_updates

  etcd_snapshot_s3             = var.etcd_snapshot_s3
  etcd_snapshot_s3_credentials = var.etcd_snapshot_s3_credentials
}

# The hostname is a key in node-bootstrap's own cloud-config, so it cannot drift from the
# RKE2 config. vendor_data (SSH keys, guest agent) and network_data are independent of RKE2.
resource "proxmox_virtual_environment_file" "node_init" {
  for_each = { for i in range(var.control_plane_count) : tostring(i) => i }

  content_type = "snippets"
  datastore_id = var.iso_datastore_id
  node_name    = var.proxmox_node
  overwrite    = true

  source_raw {
    data      = module.node_bootstrap[each.key].cloud_init_user_data
    file_name = "${var.cluster_name}-cp-${each.key}-node-init.yaml"
  }
}

# Depends on the VMs, not on node-bootstrap, which is a plan-time render. The record
# appears once the VMs exist, not once the API server answers, because cloud-init runs
# after Terraform returns. A client that resolves too early retries.
module "dns_registration" {
  source = "../dns-registration"

  depends_on = [proxmox_virtual_environment_vm.control_plane]

  enabled            = local.dns_registration_enabled
  dns_zone           = coalesce(local.dns_zone, "invalid.")
  record_name        = local.dns_record_name
  record_addresses   = values(local.cp_ips)
  record_ttl         = var.dns_record_ttl
  dns_server_address = coalesce(var.dns_server_address, "127.0.0.1")
  dns_server_port    = var.dns_server_port
  dns_transport      = var.dns_transport
  tsig_key_name      = coalesce(var.tsig_key_name, "unused")
  tsig_key_algorithm = var.tsig_key_algorithm
  tsig_key_secret    = coalesce(var.tsig_key_secret, "unused")
}

# Only on all_in_one clusters — see wildcard_registration_enabled above for why a
# dedicated_control_plane cluster leaves this to proxmox-node-pool instead. Same
# depends_on/async reasoning as dns_registration above.
module "dns_registration_wildcard" {
  source = "../dns-registration"

  depends_on = [proxmox_virtual_environment_vm.control_plane]

  enabled            = local.wildcard_registration_enabled
  dns_zone           = coalesce(local.dns_zone, "invalid.")
  record_name        = local.dns_wildcard_record_name
  record_addresses   = values(local.cp_ips)
  record_ttl         = var.dns_record_ttl
  dns_server_address = coalesce(var.dns_server_address, "127.0.0.1")
  dns_server_port    = var.dns_server_port
  dns_transport      = var.dns_transport
  tsig_key_name      = coalesce(var.tsig_key_name, "unused")
  tsig_key_algorithm = var.tsig_key_algorithm
  tsig_key_secret    = coalesce(var.tsig_key_secret, "unused")
}

resource "proxmox_virtual_environment_file" "network_data" {
  content_type = "snippets"
  datastore_id = var.iso_datastore_id
  node_name    = var.proxmox_node
  overwrite    = true

  source_raw {
    file_name = "${var.cluster_name}-cp-network-data.yaml"
    data      = local.network_data
  }
}

# One VM per control-plane node; key "0" is genesis. The other nodes do not wait for
# genesis, because a resource cannot depend on its own instances. They join through
# genesis's DNS record and retry until it answers.
resource "proxmox_virtual_environment_vm" "control_plane" {
  for_each = { for i in range(var.control_plane_count) : tostring(i) => i }

  name            = local.control_plane_names[each.key]
  node_name       = var.proxmox_node
  tags            = ["kube-compute", var.cluster_name, "control-plane"]
  on_boot         = true
  started         = true
  stop_on_destroy = true
  pool_id         = var.pool_id
  tablet_device   = false
  scsi_hardware   = "virtio-scsi-single"

  agent {
    enabled = true
    timeout = "15m"
    trim    = true
  }

  cpu {
    cores = var.vm_cores
    type  = var.vm_cpu_type
  }

  memory {
    dedicated = var.vm_memory_mb
  }

  # full = true is not optional: a linked clone stays dependent on the template
  # surviving, which breaks when kube-images' prune-images.sh deletes an old build.
  clone {
    vm_id = var.proxmox_template_vm_id
    full  = true
  }

  disk {
    datastore_id = var.disk_datastore_id
    interface    = "scsi0"
    size         = var.vm_disk_gb
    discard      = "on"
    iothread     = true
    ssd          = true
  }

  serial_device {}

  network_device {
    bridge = var.network_bridge
    model  = "virtio"
    queues = var.vm_cores
    # Proxmox only enforces this VM's firewall rules (below) on a NIC that
    # opts in, and only with the datacenter firewall on (see the README).
    firewall = true
  }

  operating_system {
    type = "l26"
  }

  initialization {
    datastore_id        = var.disk_datastore_id
    user_data_file_id   = proxmox_virtual_environment_file.node_init[each.key].id
    vendor_data_file_id = proxmox_virtual_environment_file.vendor_data.id
    # The network data is identical for every control-plane node.
    network_data_file_id = proxmox_virtual_environment_file.network_data.id
  }

  lifecycle {
    # A new template reaches only new or replaced VMs, so one apply never
    # rebuilds every control-plane node and etcd member. See the README for
    # the rolling replacement.
    # New snippet content replaces the file resource, and its unknown id would
    # then replace the running VM, which applies the snippet at its first boot only.
    ignore_changes = [
      clone,
      initialization[0].user_data_file_id,
      initialization[0].vendor_data_file_id,
      initialization[0].network_data_file_id,
    ]

    precondition {
      condition     = var.control_plane_count == 1 || var.dns_server_address != null
      error_message = "dns_server_address is required when control_plane_count > 1 — multi-node clusters need it to self-register the genesis join address."
    }
  }
}

locals {
  # Resolved IP per control-plane VM, via the guest agent — same pattern node-proxmox uses.
  cp_ips = {
    for k, vm in proxmox_virtual_environment_vm.control_plane :
    k => try(
      [for ip in flatten(vm.ipv4_addresses) : ip if !startswith(ip, "127.")][0], null
    )
  }

  all_cp_vm_ids = { for k, vm in proxmox_virtual_environment_vm.control_plane : k => vm.vm_id }
}

resource "proxmox_virtual_environment_firewall_options" "control_plane" {
  for_each = local.all_cp_vm_ids

  node_name = var.proxmox_node
  vm_id     = each.value
  enabled   = true
  dhcp      = true
  # IPv6 neighbour discovery and router advertisements, which Proxmox allows
  # by default but bpg turns off unless set: without them the VMs lose IPv6
  # routing once the firewall is enforced.
  ndp           = true
  input_policy  = "DROP"
  output_policy = "ACCEPT"

  # vm_id isn't ForceNew on this resource, so replacing the underlying VM
  # (e.g. a new proxmox_template_vm_id from a rebuilt image — clone_vm_id IS
  # ForceNew on the VM itself) otherwise leaves this resource in place,
  # pointed at the new vm_id via a plain in-place update. bpg/proxmox's
  # firewall_rules resource then fails ("could not find rule with signature
  # ... during repositioning") because it tries to reposition rules it
  # remembers from the old VM against the new VM's actually-empty ruleset.
  # Forcing replacement whenever the VM replaces keeps this resource's
  # lifecycle tied to the VM it belongs to, avoiding the broken update path
  # entirely.
  #
  # The trigger is this node's own VM id: the id changes only on replacement,
  # so an in-place update or another node's replacement leaves it alone.
  lifecycle {
    replace_triggered_by = [
      proxmox_virtual_environment_vm.control_plane[each.key].id,
    ]
  }
}

resource "proxmox_virtual_environment_firewall_rules" "control_plane" {
  for_each = local.all_cp_vm_ids

  node_name = var.proxmox_node
  vm_id     = each.value

  # See firewall_options.control_plane's identical lifecycle block above.
  lifecycle {
    replace_triggered_by = [
      proxmox_virtual_environment_vm.control_plane[each.key].id,
    ]
  }

  rule {
    type    = "in"
    action  = "ACCEPT"
    source  = "+${local.cluster_ipset_name}"
    comment = "all traffic among cluster members"
  }

  dynamic "rule" {
    for_each = setproduct(var.allowed_ingress_cidrs, var.ingress_ports)
    content {
      type    = "in"
      action  = "ACCEPT"
      proto   = "tcp"
      dport   = tostring(rule.value[1])
      source  = rule.value[0]
      comment = "cluster access port ${rule.value[1]}"
    }
  }
}
