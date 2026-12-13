#!/usr/bin/env python3
"""Render lab.yml into build/: the containerlab topology and one FRR config per router.

Usage: python3 scripts/render.py [lab.yml]
"""
import ipaddress
import sys
from pathlib import Path

import yaml
from jinja2 import Environment, FileSystemLoader, StrictUndefined

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / "build"


def main(lab_file: str) -> None:
    lab = yaml.safe_load((ROOT / lab_file).read_text())
    env = Environment(
        loader=FileSystemLoader(ROOT / "templates"),
        undefined=StrictUndefined,  # a typo in a variable fails the render, not the lab
        trim_blocks=True,
        lstrip_blocks=True,
    )
    routers = lab["routers"]

    # Per-router view of the links: interfaces, and BGP neighbors on WAN links.
    view = {name: {"interfaces": [], "neighbors": []} for name in routers}
    for link in lab["links"]:
        a, b = link["a"], link["b"]
        for me, other in ((a, b), (b, a)):
            if me[0] not in routers:
                continue  # hosts are configured in the topology, not by FRR
            r = routers[me[0]]
            view[me[0]]["interfaces"].append(
                {
                    "iface": me[1],
                    "ip": me[2],
                    "kind": link["kind"],
                    "peer": other[0],
                    "ospf": bool(r.get("ospf")) and link["kind"] in ("core", "lan"),
                    "passive": link["kind"] == "lan",
                }
            )
            if link["kind"] == "wan":
                peer = routers[other[0]]
                peer_site = peer.get("site")
                view[me[0]]["neighbors"].append(
                    {
                        "name": other[0],
                        "ip": str(ipaddress.ip_interface(other[2]).ip),
                        "asn": peer["asn"],
                        # provider accepts only the site's own prefix; sites accept anything
                        "allowed": lab["sites"][peer_site]["prefix"] if peer_site else "0.0.0.0/0",
                    }
                )

    BUILD.mkdir(exist_ok=True)
    for name, r in routers.items():
        out = BUILD / "configs" / name
        out.mkdir(parents=True, exist_ok=True)
        ctx = {
            "name": name,
            "asn": r.get("asn"),
            "router_id": r["router_id"],
            "ospf": bool(r.get("ospf")),
            "aggregate": lab["sites"][r["site"]]["prefix"] if r.get("asn") and r.get("site") else None,
            **view[name],
        }
        (out / "frr.conf").write_text(env.get_template("frr.conf.j2").render(ctx))
        (out / "daemons").write_text(env.get_template("daemons.j2").render(ctx))
        (out / "vtysh.conf").write_text("service integrated-vtysh-config\n")

    # containerlab topology
    nodes = {}
    for name in routers:
        nodes[name] = {
            "kind": "linux",
            "image": lab["frr_image"],
            "binds": [f"configs/{name}/{f}:/etc/frr/{f}" for f in ("daemons", "frr.conf", "vtysh.conf")],
            # a router forwards packets that aren't addressed to it
            "exec": ["sysctl -w net.ipv4.ip_forward=1"],
        }
    for name, h in lab["hosts"].items():
        site_net = "10.0.0.0/8"  # every site lives in 10/8; keep the management default route
        nodes[name] = {
            "kind": "linux",
            "image": lab["host_image"],
            "exec": [
                f"ip addr add {h['ip']} dev eth1",
                "ip link set eth1 up",
                f"ip route add {site_net} via {h['gateway']}",
            ],
        }
    topo = {
        "name": lab["name"],
        "topology": {
            "nodes": nodes,
            "links": [{"endpoints": [f"{l['a'][0]}:{l['a'][1]}", f"{l['b'][0]}:{l['b'][1]}"]} for l in lab["links"]],
        },
    }
    (BUILD / "lab.clab.yml").write_text(
        "# generated from lab.yml by scripts/render.py\n" + yaml.safe_dump(topo, sort_keys=False)
    )
    print(f"rendered {len(routers)} routers, {len(lab['hosts'])} hosts into {BUILD.relative_to(ROOT)}/")


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "lab.yml")
