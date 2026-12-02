# Evaluation setup

This directory deploys the honeypot system on OpenStack for the real-world evaluation. All the virtual machines are in the same private network (`10.20.0.0/24`) and have fixed private addresses:

| Virtual machine | Address | Role |
|---|---|---|
| `central` | `.10` | Backend: Cassandra, Elasticsearch, the API and the dashboard |
| `agent` | `.20` | The honeypot agent |
| `applications` | `.30` | The vulnerable applications: [DVWA](https://github.com/digininja/DVWA) and [OWASP Juice Shop](https://github.com/juice-shop/juice-shop) |
| `monitoring` | `.40` | Prometheus and Grafana |
| `attacker` | `.50` | Attack traffic |
| `legitimate-user` | `.60` | Legitimate user traffic |
| `solution-1` ... `solution-4` | `.101` ... `.104` | Other solutions compared with the honeypot |

```
                        attacker, legitimate-user (inside the network or through the floating IPs)
                                     │
Internet ──:80, :3000──► agent  [one agent per app] ┐
Internet ──:80────────► solution-1..4 [other solutions] ┴──► applications [DVWA, Juice Shop]

agent ──logs, alerts (private network, :8081)──► central
Administrators ──:3000, :8081──► central [dashboard] ──► [API] ──► [Cassandra, Elasticsearch]
Administrators ──:3000, :9090──► monitoring [Grafana, Prometheus] ──► exporters on all the VMs
```

- [`terraform/`](terraform) creates the network, the security groups, the virtual machines and the floating IPs, and writes the Ansible inventory.
- [`ansible/`](ansible) installs Docker on the virtual machines, copies the source code, builds the images and starts the containers with Docker Compose.

Every component runs in Docker. The images are built on the virtual machines from the Dockerfiles in `agent/`, `api/` and `dashboard/`.

## Requirements
- An OpenStack project with an external network for the floating IPs and an Ubuntu 22.04 or 24.04 image
- [Terraform](https://developer.hashicorp.com/terraform/install) 1.5 or newer (or OpenTofu)
- Ansible 2.15 or newer (`ansible-core`) with the collections in `ansible/requirements.yml`, and `rsync`
- An SSH key pair (the public key is uploaded to OpenStack)
- The OpenStack credentials, either in `~/.config/openstack/clouds.yaml` or as an OpenStack RC file (`source project-openrc.sh`)

Recommended flavors: 4 vCPUs and 8 GB RAM for `central` (Cassandra and Elasticsearch use 2 GB of heap each), 2 vCPUs and 4 GB RAM for the other virtual machines. The project needs quota for 11 instances, 11 floating IPs and (with `boot_from_volume`) about 400 GB of volumes.

## 1. Create the virtual machines
```bash
cd evaluation/terraform
cp terraform.tfvars.example terraform.tfvars   # set the cloud, the external network, the image, the flavors and admin_cidrs
terraform init
terraform apply
```

The main variables (see `variables.tf` for all of them):

| Variable | Default | Description |
|---|---|---|
| `cloud` | `""` | The cloud in `clouds.yaml`; empty to use the `OS_*` environment variables |
| `external_network_name` | (required) | The external network used by the router and the floating IPs |
| `image_name` | `Ubuntu 24.04` | The image of the virtual machines |
| `ssh_user` | `ubuntu` | The user of the image |
| `central_flavor`, `agent_flavor`, `applications_flavor`, `solution_flavor`, `monitoring_flavor`, `attacker_flavor`, `legitimate_user_flavor` | `m1.large` for `central`, `m1.medium` for the others | The flavors of the virtual machines |
| `boot_from_volume` | `true` | Boot from volumes of `*_volume_size` GB (60 for `central`, 40 for `monitoring`, 20 for `legitimate-user`, 30 for the others); set to `false` on clouds without block storage |
| `admin_cidrs` | `["0.0.0.0/0"]` | The networks allowed to reach SSH, the dashboard (3000) and the API (8081) on `central`, Grafana (`grafana_port`, 3000) and Prometheus (`prometheus_port`, 9090) on `monitoring`. Restrict it to your address |
| `honeypot_ports` | `[80, 3000]` | The ports of the agents open to the Internet (DVWA, Juice Shop) |
| `solutions` | `solution-1` ... `solution-4` | The names of the solution virtual machines (one virtual machine for each name) |
| `solution_public_ports` | `[80]` | The ports of the solution virtual machines open to the Internet (`[]` to keep them private) |

Terraform creates a private network with a router, a key pair, the virtual machines with floating IPs, and the file `ansible/inventory.ini` with the groups `central`, `agents`, `applications`, `solutions`, `monitoring`, `attackers` and `legitimate_users`. The security groups:

| Security group | Virtual machines | Ingress |
|---|---|---|
| `central` | `central` | SSH, 3000 and 8081 from `admin_cidrs`; 8081 from the agent; everything from `monitoring` |
| `lab` | all except `central` | Everything from the other members of `lab`; SSH from `admin_cidrs` |
| `agent` | `agent` | `honeypot_ports` from everyone |
| `solution` | `solution-*` | `solution_public_ports` from everyone |
| `monitoring` | `monitoring` | Grafana and Prometheus from `admin_cidrs` |

`central` is not in `lab`, so the attacker cannot reach the API (its endpoints used by the agents are not authenticated).

`terraform output` shows the addresses of all the virtual machines and the URLs of the dashboard, the API, the agent, Grafana and Prometheus.

## 2. Configure the virtual machines
```bash
cd evaluation/ansible
ansible-galaxy collection install -r requirements.yml
# change admin_password (and the other settings) in group_vars/all.yml
ansible-playbook site.yml
```

The playbook (`site.yml`) runs these roles:

| Role | Hosts | What it does |
|---|---|---|
| `common` | all | Installs Docker and the Compose plugin from the Docker repository |
| `exporters` | all | Starts the node exporter (`9100`) and cAdvisor (`9338`), scraped by Prometheus through the private network |
| `central` | `central` | Copies `api/` and `dashboard/`, writes the API configuration and the Compose file in `/opt/honeypot/central`, builds the images and starts Cassandra, a container which creates the keyspace, Elasticsearch, the API and the dashboard, then waits until the API and the dashboard answer |
| `applications` | `applications` | Starts DVWA (`8080`) and Juice Shop (`3000`) in `/opt/honeypot/applications` |
| `agent` | `agents` | Copies `agent/`, writes one configuration for every application in `/opt/honeypot/agent/config/<application>`, waits until the API and the applications are reachable through the private network, builds the agent image and starts one agent for every application (DVWA on `80`, Juice Shop on `3000`) |
| `monitoring` | `monitoring` | Starts Prometheus, the blackbox exporter and Grafana (with the Prometheus data source and the Node Exporter Full dashboard) in `/opt/honeypot/monitoring` |
| `targets` | `solutions`, `attackers`, `legitimate_users` | Writes `/opt/honeypot/targets.env` with the private URLs of the agents, the applications and the solutions |
| `traffic` | `attackers`, `legitimate_users` | Installs the tools (`nmap`, `sqlmap`, `ab`, ...), a Python virtual environment with `requests` and `locust` in `/opt/honeypot/venv`, and copies `scripts/classification` (traffic scripts and payloads) in `/opt/honeypot/traffic` |

The solution virtual machines only get Docker and the exporters; the compared solutions are deployed on them separately (add the URLs they serve to `extra_probe_targets` to measure their response time).

The central virtual machine is configured before the agents, because an agent registers to the API only when it starts. The UUID received by every agent is kept in its `agent.conf`, and the playbook keeps it when it runs again, so an agent is not registered twice. The dashboard shows one agent for every application.

Cassandra and Elasticsearch are only reachable from the containers of the central virtual machine (their data is kept in Docker volumes). The applications are published on the applications virtual machine, but only the lab network can reach them.

Prometheus scrapes:
- `node` and `cadvisor`: every virtual machine (labels `instance` and `role`)
- `http`: the agents and the applications directly, through the blackbox exporter (`probe_duration_seconds` gives the response time with and without the agent), plus `extra_probe_targets`

Grafana provisions the dashboards of `grafana_dashboards` (downloaded from grafana.com on the monitoring virtual machine, pinned revisions) in the folder _Evaluation_. By default this is _Node Exporter Full_ (1860, revision 46), which shows every virtual machine: choose the job `node` and the virtual machine in `Host` (`agent`, `solution-1`, ...). To add a dashboard, add its ID and revision to `grafana_dashboards` (for example _cAdvisor_ 14282 for the containers); dashboards which ask for import inputs (`__inputs`) must be imported by hand instead.

The settings in `group_vars/all.yml`:

| Variable | Default | Description |
|---|---|---|
| `admin_username`, `admin_password` | `admin`, `change-me` | The account of the dashboard. Change the password, for example with `ansible-vault encrypt_string` |
| `api_port`, `dashboard_port` | `8081`, `3000` | The ports of the API and the dashboard |
| `api_public_address` | floating IP of `central` | The address of the API used by the browser for the WebSocket connection of the dashboard |
| `cassandra_heap_size`, `elasticsearch_heap_size` | `2G`, `2g` | The memory of the databases |
| `agent_operation_mode` | `waf` | `testing`, `waf` or `adaptive` (`adaptive` needs `llm_api_url`) |
| `agent_use_ai_classifier`, `agent_classifier` | `true`, `svc` | The ML classifier (`svc`, `knn` or `random-forest`) |
| `agent_classifier_processes` | `0` | The size of the classifier pool of every agent (`0` = one process for each CPU) |
| `llm_api_url` | `""` | The URL of the LLM API (`llm/app.py`), which is not deployed by this playbook because it needs a GPU server with Ollama |
| `applications` | DVWA and Juice Shop | For every application: the image, the port in the container, the port on the applications virtual machine (`host_port`) and the port of its agent (`agent_port`, must be in the Terraform `honeypot_ports`) |
| `grafana_admin_user`, `grafana_admin_password` | `admin`, `change-me` | The account of Grafana |
| `grafana_port`, `prometheus_port` | `3000`, `9090` | Must match the Terraform variables |
| `prometheus_retention`, `prometheus_scrape_interval` | `30d`, `15s` | |
| `extra_probe_targets` | `[]` | More URLs probed by the blackbox exporter |
| `grafana_dashboards` | Node Exporter Full | The dashboards downloaded from grafana.com and provisioned in Grafana |
| `attacker_apt_packages`, `legitimate_user_apt_packages`, `traffic_python_packages` | | The tools installed on the traffic generators |

The playbook can be run again after changing the code or the settings: it copies the code, rebuilds the images and recreates the containers. The vulnerable applications are recreated as well, so their state is reset. To configure only some virtual machines, use `--limit`, for example `ansible-playbook site.yml --limit agents`.

## 3. Use the setup
- Dashboard: `http://<central floating IP>:3000` (log in with `admin_username` and `admin_password`)
- Agents: `http://<agent floating IP>` for DVWA (the default login is `admin` / `password`, then press "Create / Reset Database") and `http://<agent floating IP>:3000` for Juice Shop
- Grafana: `http://<monitoring floating IP>:3000`, Prometheus: `http://<monitoring floating IP>:9090`
- Traffic generators: `ssh ubuntu@<attacker floating IP>`, then
  ```bash
  set -a; . /opt/honeypot/targets.env; set +a
  . /opt/honeypot/venv/bin/activate
  sqlmap -u "$AGENT_DVWA_URL/vulnerabilities/sqli/?id=1&Submit=Submit" ...
  ```

Useful commands on the virtual machines:
```bash
cd /opt/honeypot/central && sudo docker compose ps                       # state of the central services
cd /opt/honeypot/central && sudo docker compose logs -f api              # logs of the API
cd /opt/honeypot/agent && sudo docker compose logs -f agent-dvwa         # logs of the DVWA agent
cd /opt/honeypot/applications && sudo docker compose logs -f juiceshop   # logs of Juice Shop
cd /opt/honeypot/monitoring && sudo docker compose ps                    # state of Prometheus and Grafana
```

## 4. Remove the setup
```bash
cd evaluation/terraform
terraform destroy
```
This deletes the virtual machines with their volumes, so the collected logs are lost. Export them from the dashboard first.

## Notes
- The agents use HTTP and the agent virtual machine runs one agent for every application, because an agent forwards to a single web server. For HTTPS, set `protocol` to `https` in `roles/agent/templates/agent.conf.j2` and mount a certificate and a key in the agent container (the `agent/ssl` directory is not included in the image).
- Elasticsearch stops accepting logs when its disk is more than 90% full, so keep enough free space on `central` for the duration of the deployment.
- The API endpoints used by the agents are not authenticated, which is why the security groups allow port 8081 only from the agents and `admin_cidrs`.
