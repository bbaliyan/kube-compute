# SPDX-License-Identifier: Apache-2.0
variable "cluster_name" {
  description = "Cluster name. It sets the clusterName Helm parameter, the iSCSI initiator name and CLUSTER_NAME in node.env."
  type        = string
}

variable "node_name" {
  description = "Unique per-node name, set as this node's cloud-init hostname (and fqdn, when cluster_fqdn_suffix is set). RKE2/kubelet defaults the registered Kubernetes node name to the OS hostname, so every node in a multi-node cluster MUST get a distinct value here."
  type        = string
}

variable "cluster_fqdn" {
  description = "Optional DNS name for the API/kubeconfig server and an extra TLS SAN. Null = use the node IP only."
  type        = string
  default     = null
}

variable "cluster_fqdn_suffix" {
  description = "Optional DNS suffix for the platform web UI hostnames (e.g. 'my-cluster.example.com' gives argocd.my-cluster.example.com). It differs from cluster_fqdn and must not start with 'api.'. Null or empty disables platform ingress."
  type        = string
  default     = null
}

variable "node_fqdn_label" {
  description = "Optional override for the leftmost fqdn label (before cluster_fqdn_suffix). Null (the default) uses node_name. The fqdn suffix already carries the cluster name, so a cluster-name prefix here is redundant."
  type        = string
  default     = null
}

variable "set_hostname" {
  description = "Whether cloud-init sets hostname and fqdn from node_name. true (the default) is required for a node with its own render, because RKE2 registers by OS hostname. false omits both keys, for a render shared by several VMs such as an Auto Scaling group."
  type        = bool
  default     = true
}

variable "node_role" {
  description = "Bootstrap role this node is being installed for: 'server-init' (always starts a new etcd cluster), 'server-join' (joins a live cluster and never starts one), or 'worker' (joins as an agent only, no control plane)."
  type        = string
  validation {
    condition     = contains(["server-init", "server-join", "worker"], var.node_role)
    error_message = "node_role must be one of: server-init, server-join, worker."
  }
}

variable "control_plane_taint" {
  description = "When true, the rke2 server install adds a node-taint: CriticalAddonsOnly=true:NoExecute so user workloads are excluded from this control-plane node. Only meaningful for node_role = server-init or server-join."
  type        = bool
  default     = false
}

variable "cluster_token" {
  description = "Shared secret that joins a server to the cluster (config.yaml token). Required for server-init and server-join. Sensitive: written to the 0600 /etc/rancher/rke2/config.yaml."
  type        = string
  default     = null
  sensitive   = true
}

variable "cluster_agent_token" {
  description = "Separate secret accepted only from agents (config.yaml agent-token), so a worker can join as an agent but never as a server. Set it on every server: a server with a different value fails after a restart. Sensitive: written to the 0600 /etc/rancher/rke2/config.yaml."
  type        = string
  default     = null
  sensitive   = true
}

variable "registration_address" {
  description = "IP or FQDN of the existing cluster's registration endpoint (a control plane's registration_address output). Required for worker, and for server-join unless rejoin_probe_addresses is set. Not allowed for server-init, which joins nothing."
  type        = string
  default     = null
  validation {
    condition     = var.node_role != "server-init" || var.registration_address == null
    error_message = "node_role server-init always starts a new cluster, so it takes no registration_address. Use server-join for a server that must join a live cluster, a replaced first server included."
  }
  validation {
    condition     = var.node_role != "server-join" || var.registration_address != null || length(var.rejoin_probe_addresses) > 0
    error_message = "node_role server-join needs registration_address or rejoin_probe_addresses: without an address RKE2 starts a new cluster."
  }
}

variable "rejoin_probe_addresses" {
  description = "IPs or FQDNs that a server-join node probes in order, its own IP left out. It joins the first server that answers and stops if none does. Use it for a replaced first server, whose join address can be the node itself. Empty (the default) joins registration_address."
  type        = list(string)
  default     = []
  validation {
    condition     = var.node_role != "server-init" || length(var.rejoin_probe_addresses) == 0
    error_message = "node_role server-init always starts a new cluster and probes nothing. Use server-join for a replaced first server."
  }
}

variable "agent_token" {
  description = "The rke2 agent join token, used as it is. Set exactly one of agent_token and agent_token_ssm for node_role worker; ignored for other roles. Sensitive: it is written to the 0600 /opt/kube-compute/secrets.env."
  type        = string
  default     = null
  sensitive   = true
}

variable "agent_token_ssm" {
  description = "Where the node reads the rke2 agent join token: the name of an SSM Parameter Store SecureString and its region. The node role must be allowed to read it. Set exactly one of agent_token and agent_token_ssm for node_role worker; ignored for other roles."
  type = object({
    parameter = string
    region    = string
  })
  default = null
  validation {
    condition     = var.node_role != "worker" || (var.agent_token != null) != (var.agent_token_ssm != null)
    error_message = "node_role worker needs exactly one of agent_token and agent_token_ssm."
  }
}

variable "extra_tls_sans" {
  description = "Additional tls-san: entries for the rke2 server cert. Only meaningful for node_role = server-init or server-join."
  type        = list(string)
  default     = []
}

variable "trusted_ca_pem" {
  description = "Optional PEM cert(s) to add to the OS trust store via update-ca-trust, and to pin containerd's TLS verification of a registry_mirror_url host. Effect, not use case: a private CA, or null to skip. Sensitive: written directly into the cloud-init payload as the anchors file, base64-encoded."
  type        = string
  default     = null
  sensitive   = true
}

variable "trusted_ca_in_image" {
  description = "Whether the node image already carries trusted_ca_pem at /etc/pki/ca-trust/source/anchors/trusted-ca.crt. If true, user data omits the PEM, but the value is still used for the containerd TLS pin. The boot program fails if the file is missing."
  type        = bool
  default     = false
}

variable "registry_mirror_url" {
  description = "Optional OCI registry mirror (Nexus/Harbor/Artifactory/any). Null = pull from upstream registries directly."
  type        = string
  default     = null
}

variable "node_labels" {
  description = "Extra node-label: entries applied at rke2 install time, e.g. { \"topology.kubernetes.io/zone\" = \"eu-west-1a\" }. Only meaningful for node_role = worker."
  type        = map(string)
  default     = {}
}

variable "node_taints" {
  description = "Extra node-taint entries applied at RKE2 install time, each a full 'key=value:Effect' string (e.g. ['dedicated=true:NoSchedule']). Only for node_role = worker; server roles use control_plane_taint. Only a taint keeps other pods off a node."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for t in var.node_taints : can(regex("^[^=:]+=[^=:]*:(NoSchedule|PreferNoSchedule|NoExecute)$", t))])
    error_message = "each node_taints entry must be key=value:Effect, where Effect is NoSchedule, PreferNoSchedule, or NoExecute."
  }
}

variable "extra_server_manifests" {
  description = "Arbitrary RKE2 auto-deploy manifest files (filename => full YAML content) written to /var/lib/rancher/rke2/server/manifests/ on server-init/server-join nodes only. This module does not interpret the content."
  type        = map(string)
  default     = {}
}

variable "gitops_platform_enabled" {
  description = "Whether to bootstrap kube-platform at all. false = skip Argo CD and the platform Application entirely (a bare RKE2+Cilium cluster) regardless of gitops_platform_repo_url/_revision. Only meaningful for node_role = server-init."
  type        = bool
  default     = true
}

variable "gitops_platform_repo_url" {
  description = "Source repo of the Argo CD platform Application (kube-platform or a fork). Null or empty (the default) uses local.pinned_platform_repo_url. The genesis node also clones it for its Cilium and Argo CD manifests. Only for server-init."
  type        = string
  default     = null
}

variable "gitops_platform_revision" {
  description = "Branch, tag or SHA the platform Application tracks. The genesis node clones the same ref for its boot manifests (40 hex digits means a commit). Null or empty (the default) uses local.pinned_platform_revision, the promoted stable branch of kube-platform."
  type        = string
  default     = null
}

variable "gitops_workloads_repo_url" {
  description = "Optional source repo of a workloads Application, independent of the platform Application and with no ordering between them. Null or empty (the default) creates none. Only for node_role = server-init."
  type        = string
  default     = null
}

variable "gitops_workloads_revision" {
  description = "Branch/tag/SHA the workloads Application tracks. Only meaningful when gitops_workloads_repo_url is set."
  type        = string
  default     = "main"
}

variable "gitops_workloads_path" {
  description = "Path within the workloads repo Argo CD applies. Only meaningful when gitops_workloads_repo_url is set."
  type        = string
  default     = "."
}

variable "workloads_extra_helm_parameters" {
  description = "Additional Helm parameters forwarded verbatim to the workloads Application. Only meaningful when gitops_workloads_repo_url is set."
  type        = map(string)
  default     = {}
}

variable "workloads_helm_values_object" {
  # any and the try() fallback in locals, for the same reasons as
  # platform_helm_values_object below.
  description = "Arbitrary object forwarded to the workloads Application as helm.valuesObject. Use for values a map(string) cannot carry, such as a pod's tolerations."
  type        = any
  default     = null
}

variable "cert_mode" {
  description = "Certificate issuer mode deployed by kube-platform. 'selfsigned' needs no dependencies. 'byo' expects a Secret named byo-ca-tls in the cert-manager namespace. 'acme' requires DNS-01 config (separate setup)."
  type        = string
  default     = "selfsigned"
  validation {
    condition     = contains(["selfsigned", "byo", "acme"], var.cert_mode)
    error_message = "cert_mode must be 'selfsigned', 'byo', or 'acme'."
  }
}

variable "platform_extra_helm_parameters" {
  description = "Additional Helm parameters forwarded verbatim to the kube-platform bootstrap Application."
  type        = map(string)
  default     = {}
}

variable "platform_helm_values_object" {
  # any, not map(any): map(any) forces every top-level value to unify to one
  # common type, which breaks the moment two callers' objects have
  # genuinely different-shaped attributes (e.g. a list value next to
  # a nested object) -- "all map
  # elements must have the same type". Stays `any`; the null-fallback in
  # locals.platform_values_object uses try(), not a `? :` ternary or
  # coalesce(), specifically because try() is the one HCL construct whose
  # own arguments are exempt from static type-consistency checking.
  description = "Arbitrary object forwarded to the platform Application as helm.valuesObject. Use for nested values that cannot be expressed as flat helm.parameters strings."
  type        = any
  default     = null
}

variable "extra_tags" {
  description = "Additional tags forwarded to the platform bootstrap Application (as part of helm.valuesObject.extraTags) so Kubernetes-managed resources can tag themselves consistently with the node's own tags."
  type        = map(string)
  default     = {}
}

variable "dns_servers" {
  description = "Resolver IPs for kubelet and pods, for example the list your VM network config uses. Null or empty (the default) leaves kubelet on the node's own /etc/resolv.conf. A list writes a kubelet resolv.conf with no search domain. See the README, section \"DNS search domains\"."
  type        = list(string)
  default     = null
}

variable "graceful_shutdown" {
  description = "How long kubelet delays an OS shutdown to evict pods. critical_seconds is the part reserved for critical pods and must leave room for an ordinary pod's terminationGracePeriodSeconds. Null disables it. Keep the total well under 2 minutes."
  type = object({
    seconds          = optional(number, 90)
    critical_seconds = optional(number, 30)
  })
  default = {}

  validation {
    condition     = var.graceful_shutdown == null ? true : var.graceful_shutdown.seconds > var.graceful_shutdown.critical_seconds
    error_message = "graceful_shutdown.seconds must exceed critical_seconds: critical pods are evicted inside the same window, not after it."
  }

  validation {
    condition     = var.graceful_shutdown == null ? true : var.graceful_shutdown.critical_seconds > 0
    error_message = "graceful_shutdown.critical_seconds must be greater than zero."
  }
}

variable "os_auto_updates" {
  description = "Install OS updates daily with dnf-automatic, without rebooting, once the node has joined. RKE2 packages are excluded, because system-upgrade-controller upgrades them. Also installs yum-utils, whose needs-restarting reports a due reboot. False leaves packages as baked."
  type        = bool
  default     = true
}

variable "provider_steps" {
  description = "Boot steps owned by one provider. The provider module builds them, so this module holds no provider logic. Each has a name and cloud-init runcmd commands (a command is a list of strings). They run in order before the module's own commands."
  type = list(object({
    name     = string
    commands = list(list(string))
  }))
  default = []

  validation {
    condition     = length(distinct([for step in var.provider_steps : step.name])) == length(var.provider_steps)
    error_message = "provider_steps: every step name must be unique."
  }
}

variable "provider_files" {
  description = "Files that the provider steps need, written by cloud-init before any command runs. Sensitive content is allowed."
  type = list(object({
    path        = string
    content     = string
    permissions = optional(string, "0644")
  }))
  default = []
}

variable "service_account_issuer_url" {
  description = "Service account token issuer for every server. Sets the kube-apiserver flag service-account-issuer to this exact URL, with no trailing slash. Null keeps the RKE2 default issuer."
  type        = string
  default     = null

  validation {
    condition     = var.service_account_issuer_url == null || (startswith(coalesce(var.service_account_issuer_url, "-"), "https://") && !endswith(coalesce(var.service_account_issuer_url, "-"), "/"))
    error_message = "service_account_issuer_url must start with https:// and must not end with a slash: it has to equal the iss claim of the tokens."
  }
}

variable "service_account_keys_s3" {
  description = "Where the genesis node publishes the public signing keys of the service account issuer: an S3 bucket and its region. It uploads keys.json after the node is Ready. Needs service_account_issuer_url and an AWS node role that may put that one object. Null publishes nothing."
  type = object({
    bucket = string
    region = string
  })
  default = null

  validation {
    condition     = var.service_account_keys_s3 == null || var.service_account_issuer_url != null
    error_message = "service_account_keys_s3 needs service_account_issuer_url."
  }
}

variable "etcd_snapshot_s3" {
  description = "Copies the scheduled etcd snapshots of every server to one folder of an S3 bucket. folder defaults to cluster_name. endpoint is host or host:port of an S3-compatible store. retention counts the snapshots of all servers together. Null keeps snapshots on the server disks only. Servers only."
  type = object({
    bucket    = string
    folder    = optional(string)
    region    = optional(string)
    endpoint  = optional(string)
    schedule  = optional(string, "0 */12 * * *")
    retention = optional(number, 30)
  })
  default = null

  validation {
    condition     = var.etcd_snapshot_s3 == null || can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", var.etcd_snapshot_s3.bucket))
    error_message = "etcd_snapshot_s3.bucket must be a bucket name, not a URL or an ARN."
  }

  validation {
    condition     = try(var.etcd_snapshot_s3.folder, null) == null || can(regex("^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$", var.etcd_snapshot_s3.folder))
    error_message = "etcd_snapshot_s3.folder must hold only letters, digits, '.', '_', '-' and '/', and must not start or end with '/'."
  }

  validation {
    condition     = try(var.etcd_snapshot_s3.endpoint, null) == null || can(regex("^[A-Za-z0-9.-]+(:[0-9]+)?$", var.etcd_snapshot_s3.endpoint))
    error_message = "etcd_snapshot_s3.endpoint must be host or host:port, with no scheme and no path. RKE2 always uses HTTPS."
  }

  validation {
    condition     = var.etcd_snapshot_s3 == null || try(var.etcd_snapshot_s3.retention >= 1 && floor(var.etcd_snapshot_s3.retention) == var.etcd_snapshot_s3.retention, false)
    error_message = "etcd_snapshot_s3.retention must be a whole number of 1 or more."
  }
}

variable "etcd_snapshot_s3_credentials" {
  description = "Key pair for etcd_snapshot_s3. Null lets RKE2 use the instance role of the node. Sensitive: written to a 0600 file in /etc/rancher/rke2/config.yaml.d."
  type = object({
    access_key = string
    secret_key = string
  })
  default   = null
  sensitive = true

  validation {
    condition     = var.etcd_snapshot_s3_credentials == null || var.etcd_snapshot_s3 != null
    error_message = "etcd_snapshot_s3_credentials needs etcd_snapshot_s3."
  }
}
