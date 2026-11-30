#!/usr/bin/env python3
"""Inventar dinamic k8s: noduri din ipam.yml, floating IP din state-ul tofu-k8s."""
import json, os, subprocess, yaml

root = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))
k8s = yaml.safe_load(open(os.path.join(root, 'ipam.yml')))['k8s']
out = json.loads(subprocess.check_output(
    ['tofu', f"-chdir={os.path.join(root, 'tofu-k8s')}", 'output', '-json', 'nodes']))
jump = next(v['fip'] for v in out.values() if v.get('fip'))

inv = {'_meta': {'hostvars': {}},
       'k8s_control': {'hosts': []}, 'k8s_workers': {'hosts': []},
       'k8s': {'children': ['k8s_control', 'k8s_workers'], 'vars': {'k8s_api_fip': jump}}}
for name, n in k8s['nodes'].items():
    hv = {'ansible_host': n['ip'], 'k8s_ip': n['ip']}
    fip = out.get(name, {}).get('fip')
    if fip:
        hv['ansible_host'] = fip
    else:
        hv['ansible_ssh_common_args'] = f'-o ProxyJump=ubuntu@{jump}'
    inv['_meta']['hostvars'][name] = hv
    inv['k8s_control' if n['role'] == 'control' else 'k8s_workers']['hosts'].append(name)
print(json.dumps(inv))
