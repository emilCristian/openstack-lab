#!/usr/bin/env python3
"""Inventar dinamic: ansible_host pentru fiecare host, citit din ipam.yml.
Grupurile rămân în hosts.yml; scriptul dă doar IP-ul de conectare."""
import json
import os
import sys

import yaml

IPAM = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "ipam.yml")
with open(IPAM) as f:
    d = yaml.safe_load(f)

hostvars = {}
for name, h in d["hosts"].items():
    if h.get("type") == "proxmox":          # G8 nu e gestionat de Ansible
        continue
    hostvars[name] = {"ansible_host": h["interfaces"]["admin"]["ip"]}

for name, vm in d["vms"].items():
    if not vm.get("managed_by_tofu"):       # Ansible-host însuși
        continue
    ip = next(n["ip"] for n in vm["nics"] if n["network"] == "g8_mgmt")
    hostvars[name] = {"ansible_host": ip}

if len(sys.argv) > 2 and sys.argv[1] == "--host":
    print(json.dumps(hostvars.get(sys.argv[2], {})))
else:
    print(json.dumps({"_meta": {"hostvars": hostvars}, "all": {"hosts": sorted(hostvars)}}))
