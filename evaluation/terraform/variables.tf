variable "cloud" {
  description = "The name of the cloud in clouds.yaml. Leave empty to use the OS_* environment variables (OpenStack RC file)"
  type        = string
  default     = ""
}

variable "name_prefix" {
  description = "Prefix added to the names of all the created resources"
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
  description = "The names of the virtual machines of the other solutions compared with the honeypot (they get the addresses .101, .102, ... of the subnet)"
  type        = list(string)
  default     = ["solution-1", "solution-2", "solution-3", "solution-4"]

  validation {
    condition     = length(var.solutions) == length(distinct(var.solutions)) && length(var.solutions) <= 50
    error_message = "The names of the solutions must be unique and there can be at most 50 solutions."
  }

  validation {
    condition = alltrue([
      for name in var.solutions :
      can(regex("^[a-z0-9][a-z0-9-]*$", name)) && !contains(["central", "agent", "applications", "monitoring", "attacker", "legitimate-user"], name)
    ])
    error_message = "The names of the solutions must contain lowercase letters, digits and dashes, and must differ from the other virtual machines (central, agent, applications, monitoring, attacker, legitimate-user)."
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

variable "solution_public_ports" {
  description = "The ports of the solution virtual machines open to the Internet (empty to reach them only from the private network)"
  type        = list(number)
  default     = [80]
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
  description = "The port of Grafana, open to admin_cidrs"
  type        = number
  default     = 3000
}

variable "prometheus_port" {
  description = "The port of Prometheus, open to admin_cidrs"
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

variable "subnet_cidr" {
  description = "The CIDR of the private subnet created for the virtual machines (at least a /24: the virtual machines use fixed host numbers up to .150 and DHCP uses .200 - .250)"
  type        = string
  default     = "10.20.0.0/24"

  validation {
    condition     = can(cidrhost(var.subnet_cidr, 250)) && tonumber(split("/", var.subnet_cidr)[1]) <= 24
    error_message = "The subnet must be a /24 or larger."
  }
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

variable "admin_cidrs" {
  description = "The networks allowed to access SSH, the dashboard and the API (the dashboard opens a WebSocket connection to the API from the browser), Grafana and Prometheus"
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "honeypot_ports" {
  description = "The ports of the honeypot agent open to the Internet (one agent for every application: DVWA on 80, Juice Shop on 3000, see applications in ansible/group_vars/all.yml)"
  type        = list(number)
  default     = [80, 3000]
}

variable "boot_from_volume" {
  description = "Boot the virtual machines from volumes of the given sizes. Set to false on clouds without block storage (the disk of the flavor is used)"
  type        = bool
  default     = true
}
