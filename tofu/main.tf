locals {
  ipam = yamldecode(file("${path.root}/../ipam.yml"))
  vms  = { for name, vm in local.ipam.vms : name => vm if vm.managed_by_tofu }
}

output "vm_names" {
  value = keys(local.vms)
}
