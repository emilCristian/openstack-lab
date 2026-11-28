terraform {
  required_providers {
    proxmox = { source = "bpg/proxmox", version = "~> 0.109" }
  }
}

provider "proxmox" {} # citește PROXMOX_VE_* din mediu

variable "only" {
  description = "Dacă nu e gol, creează doar aceste VM-uri (ex. [\"wg-gw\"])"
  type        = list(string)
  default     = []
}

variable "ssh_public_key_file" {
  type    = string
  default = "~/.ssh/kolla_lab.pub"
}

locals {
  ipam    = yamldecode(file("${path.root}/../ipam.yml"))
  px      = local.ipam.proxmox
  nets    = local.ipam.networks
  storage = { ssd = local.px.storage_ssd, hdd = local.px.storage_hdd }
  vms = {
    for name, vm in local.ipam.vms : name => vm
    if vm.managed_by_tofu && (length(var.only) == 0 || contains(var.only, name))
  }
}

resource "proxmox_virtual_environment_vm" "vm" {
  for_each        = local.vms
  name            = each.key
  node_name       = local.px.node
  tags            = sort(try(each.value.roles, []))
  stop_on_destroy = true

  clone {
    vm_id = local.px.template_id
    full  = true
  }

  agent { enabled = true }
  serial_device {}

  cpu {
    cores = each.value.vcpu
    type  = "host"
  }

  memory { dedicated = each.value.ram_gb * 1024 }

  dynamic "disk" {
    for_each = { for i, d in each.value.disks : i => d }
    content {
      interface    = "scsi${disk.key}"
      datastore_id = local.storage[disk.value.storage]
      size         = disk.value.size_gb
      ssd          = try(disk.value.ssd, false) || disk.value.storage == "ssd"
      discard      = "on"
      file_format  = "raw"
    }
  }

  dynamic "network_device" {
    for_each = each.value.nics
    content {
      bridge  = local.px.bridge
      model   = "virtio"
      vlan_id = try(local.nets[network_device.value.network].untagged, false) ? null : local.nets[network_device.value.network].vlan
    }
  }

  initialization {
    datastore_id = local.px.storage_ssd

    dns {
      servers = local.ipam.dns_servers
      domain  = local.ipam.domain
    }




    # Regulă (ipam.yml): plăcile fără IP sunt ULTIMELE în lista nics.
    # Proxmox nu păstrează ip_config gol, deci le omitem cu totul.
    dynamic "ip_config" {
      for_each = [for n in each.value.nics : n if n.ip != null]
      content {
        ipv4 {
          address = "${ip_config.value.ip}/${split("/", local.nets[ip_config.value.network].cidr)[1]}"
          gateway = try(ip_config.value.gateway, false) ? coalesce(
            try(local.nets[ip_config.value.network].internet_via, null),
            local.nets[ip_config.value.network].gateway
          ) : null
        }
      }
    }


    

    user_account {
      username = "ubuntu"
      keys     = [trimspace(file(pathexpand(var.ssh_public_key_file)))]
    }
  }
}

output "vms" {
  value = { for n, v in proxmox_virtual_environment_vm.vm : n => v.ipv4_addresses }
}
