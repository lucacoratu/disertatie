variable "cloud" {
  description = "The name of the cloud in clouds.yaml. Leave empty to use the OS_* environment variables (OpenStack RC file)"
  type        = string
  default     = ""
}

variable "endpoint_type" {
  description = "The endpoints of the service catalog used by Terraform: public, internal or admin. It must match \"interface\" in clouds.yaml (Terraform does not read it from there)"
  type        = string
  default     = "public"

  validation {
    condition     = contains(["public", "internal", "admin"], var.endpoint_type)
    error_message = "The endpoint type must be public, internal or admin."
  }
}

variable "name_prefix" {
  description = "Prefix of the names of the virtual machines, their ports and the key pair (<name_prefix>-<vm>, <name_prefix>-key). The network, the subnet and the router are named by network_name and subnet_router_name"
  type        = string
  default     = "doctorat"
}

variable "image_name" {
  description = "The image of the virtual machines (the Ansible playbooks support Ubuntu 22.04 and 24.04)"
  type        = string
  default     = "Ubuntu 24.04"
}

variable "ssh_user" {
  description = "The user used by Ansible to connect to the virtual machines (depends on the image)"
  type        = string
  default     = "ubuntu"
}

variable "ntp_flavor" {
  description = "The flavor of the NTP server virtual machine (chrony needs very few resources)"
  type        = string
  default     = "m1.small"
}

variable "ntp_volume_size" {
  description = "The size in GB of the boot volume of the NTP server virtual machine"
  type        = number
  default     = 20
}

variable "central_flavor" {
  description = "The flavor of the central virtual machine (API, Cassandra, Elasticsearch and dashboard). At least 4 vCPUs and 8 GB RAM are recommended"
  type        = string
  default     = "m1.large"
}

variable "central_volume_size" {
  description = "The size in GB of the boot volume of the central virtual machine (it stores the logs)"
  type        = number
  default     = 60
}

variable "agent_flavor" {
  description = "The flavor of the honeypot agent virtual machine. At least 2 vCPUs and 4 GB RAM are recommended"
  type        = string
  default     = "m1.medium"
}

variable "agent_volume_size" {
  description = "The size in GB of the boot volume of the agent virtual machine"
  type        = number
  default     = 30
}

variable "applications_flavor" {
  description = "The flavor of the virtual machine of the vulnerable applications (DVWA and Juice Shop)"
  type        = string
  default     = "m1.medium"
}

variable "applications_volume_size" {
  description = "The size in GB of the boot volume of the virtual machine of the vulnerable applications"
  type        = number
  default     = 30
}

variable "solutions" {
  description = "The names of the virtual machines of the other solutions compared with the honeypot"
  type        = list(string)
  default     = ["solution-1", "solution-2", "solution-3", "solution-4"]

  validation {
    condition     = length(var.solutions) == length(distinct(var.solutions)) && length(var.solutions) <= 50
    error_message = "The names of the solutions must be unique and there can be at most 50 solutions."
  }

  validation {
    condition = alltrue([
      for name in var.solutions :
      can(regex("^[a-z0-9][a-z0-9-]*$", name)) && !contains(["ntp", "central", "agent", "applications", "monitoring", "attacker", "legitimate-user"], name)
    ])
    error_message = "The names of the solutions must contain lowercase letters, digits and dashes, and must differ from the other virtual machines (ntp, central, agent, applications, monitoring, attacker, legitimate-user)."
  }
}

variable "solution_flavor" {
  description = "The flavor of the solution virtual machines"
  type        = string
  default     = "m1.medium"
}

variable "solution_volume_size" {
  description = "The size in GB of the boot volumes of the solution virtual machines"
  type        = number
  default     = 30
}

variable "monitoring_flavor" {
  description = "The flavor of the monitoring virtual machine (Prometheus and Grafana)"
  type        = string
  default     = "m1.medium"
}

variable "monitoring_volume_size" {
  description = "The size in GB of the boot volume of the monitoring virtual machine (it stores the Prometheus data)"
  type        = number
  default     = 40
}

variable "grafana_port" {
  description = "The port of Grafana (used in the outputs, must match grafana_port in Ansible)"
  type        = number
  default     = 3000
}

variable "prometheus_port" {
  description = "The port of Prometheus (used in the outputs, must match prometheus_port in Ansible)"
  type        = number
  default     = 9090
}

variable "attacker_flavor" {
  description = "The flavor of the attacker virtual machine"
  type        = string
  default     = "m1.medium"
}

variable "attacker_volume_size" {
  description = "The size in GB of the boot volume of the attacker virtual machine"
  type        = number
  default     = 30
}

variable "legitimate_user_flavor" {
  description = "The flavor of the virtual machine which simulates the legitimate users"
  type        = string
  default     = "m1.medium"
}

variable "legitimate_user_volume_size" {
  description = "The size in GB of the boot volume of the virtual machine which simulates the legitimate users"
  type        = number
  default     = 20
}

variable "external_network_name" {
  description = "The name of the external (public) network, used for the router and the floating IPs"
  type        = string
}

variable "network_name" {
  description = "The name of the private network of the virtual machines"
  type        = string
  default     = "adaptive_honeypot_testing_network"
}

variable "network_mtu" {
  description = "The MTU of the private network, given to the virtual machines by DHCP and used by Docker (Ansible). It must be below the path MTU to the Internet: on a path smaller than the MTU, large packets (for example TLS certificates) are dropped and HTTPS connections time out"
  type        = number
  default     = 1400
}

variable "subnet_router_name" {
  description = "The name of the private subnet and of the router"
  type        = string
  default     = "adaptive_honeypot_testing"
}

variable "subnet_cidr" {
  description = "The CIDR of the private subnet created for the virtual machines (the addresses are allocated by DHCP)"
  type        = string
  default     = "10.20.0.0/24"
}

variable "dns_nameservers" {
  description = "The DNS servers of the private subnet"
  type        = list(string)
  default     = ["1.1.1.1", "8.8.8.8"]
}

variable "public_key_path" {
  description = "The path of the SSH public key uploaded as a key pair"
  type        = string
  default     = "~/.ssh/id_ed25519.pub"
}

variable "private_key_path" {
  description = "The path of the SSH private key used by Ansible (written in the generated inventory)"
  type        = string
  default     = "~/.ssh/id_ed25519"
}

variable "boot_from_volume" {
  description = "Boot the virtual machines from volumes of the given sizes. Set to false on clouds without block storage (the disk of the flavor is used)"
  type        = bool
  default     = true
}
