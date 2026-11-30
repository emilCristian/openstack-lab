terraform {
  required_providers {
    openstack = { source = "terraform-provider-openstack/openstack", version = "~> 3.0" }
  }
}
provider "openstack" {} # citeste OS_* din k8s/app-cred.env

locals {
  ipam  = yamldecode(file("${path.module}/../ipam.yml"))
  k8s   = local.ipam.k8s
  admin = local.ipam.firewall.admin_sources
}

data "openstack_networking_network_v2" "public" { name = "public" }
data "openstack_networking_subnet_v2" "fip" { name = local.k8s.fip_subnet }

resource "openstack_compute_keypair_v2" "k8s" {
  name       = "k8s"
  public_key = file(pathexpand("~/.ssh/kolla_lab.pub"))
}

# --- retea ---
resource "openstack_networking_network_v2" "k8s" { name = local.k8s.network.name }

resource "openstack_networking_subnet_v2" "k8s" {
  name            = "${local.k8s.network.name}-sub"
  network_id      = openstack_networking_network_v2.k8s.id
  cidr            = local.k8s.network.cidr
  gateway_ip      = local.k8s.network.gateway
  dns_nameservers = local.k8s.network.dns
}

resource "openstack_networking_router_v2" "k8s" {
  name                = "k8s-router"
  external_network_id = data.openstack_networking_network_v2.public.id
}

resource "openstack_networking_router_interface_v2" "k8s" {
  router_id = openstack_networking_router_v2.k8s.id
  subnet_id = openstack_networking_subnet_v2.k8s.id
}

# --- security groups ---
resource "openstack_networking_secgroup_v2" "k8s" {
  name        = "k8s-nodes"
  description = "Noduri Kubernetes"
}

# tot traficul intre noduri (etcd, kubelet, VXLAN-ul CNI etc.)
resource "openstack_networking_secgroup_rule_v2" "intra" {
  for_each          = toset(["tcp", "udp", "icmp"])
  security_group_id = openstack_networking_secgroup_v2.k8s.id
  direction         = "ingress"
  ethertype         = "IPv4"
  protocol          = each.key
  remote_group_id   = openstack_networking_secgroup_v2.k8s.id
}

# SSH si API-ul Kubernetes doar din IP-urile de admin
resource "openstack_networking_secgroup_rule_v2" "admin" {
  for_each = { for p in setproduct(local.admin, [22, 6443]) : "${p[0]}-${p[1]}" => p }
  security_group_id = openstack_networking_secgroup_v2.k8s.id
  direction         = "ingress"
  ethertype         = "IPv4"
  protocol          = "tcp"
  port_range_min    = each.value[1]
  port_range_max    = each.value[1]
  remote_ip_prefix  = each.value[0]
}

resource "openstack_networking_secgroup_rule_v2" "icmp_any" {
  security_group_id = openstack_networking_secgroup_v2.k8s.id
  direction         = "ingress"
  ethertype         = "IPv4"
  protocol          = "icmp"
  remote_ip_prefix  = "0.0.0.0/0"
}

# --- noduri ---
resource "openstack_networking_port_v2" "node" {
  for_each           = local.k8s.nodes
  name               = each.key
  network_id         = openstack_networking_network_v2.k8s.id
  security_group_ids = [openstack_networking_secgroup_v2.k8s.id]
  fixed_ip {
    subnet_id  = openstack_networking_subnet_v2.k8s.id
    ip_address = each.value.ip
  }
}

resource "openstack_compute_instance_v2" "node" {
  for_each    = local.k8s.nodes
  name        = each.key
  image_name  = "ubuntu-24.04"
  flavor_name = each.value.flavor
  key_pair    = openstack_compute_keypair_v2.k8s.name
  metadata    = { role = each.value.role }
  network { port = openstack_networking_port_v2.node[each.key].id }
}

resource "openstack_networking_floatingip_v2" "node" {
  for_each  = { for k, v in local.k8s.nodes : k => v if try(v.fip, false) }
  pool      = data.openstack_networking_network_v2.public.name
  subnet_id = data.openstack_networking_subnet_v2.fip.id
}

resource "openstack_networking_floatingip_associate_v2" "node" {
  for_each    = openstack_networking_floatingip_v2.node
  floating_ip = each.value.address
  port_id     = openstack_networking_port_v2.node[each.key].id
  depends_on  = [openstack_networking_router_interface_v2.k8s]
}

output "nodes" {
  value = { for k, v in local.k8s.nodes : k => {
    ip  = v.ip
    fip = try(openstack_networking_floatingip_v2.node[k].address, null)
  } }
}
