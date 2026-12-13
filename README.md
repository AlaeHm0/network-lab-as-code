# network-lab-as-code

A small multi-site WAN running in containers: a provider router and three sites, eBGP between each site and the provider, OSPF inside site A. Every router config is **generated** from one YAML file, and CI boots the whole network, checks it, **breaks it on purpose** and checks that the checks notice.

Personal project, started from a routing lab in my engineering course and extended with automation and testing. Routers are [FRRouting](https://frrouting.org/) (open-source routing suite, Linux) in [containerlab](https://containerlab.dev/).

## Topology

```
                        ┌──────────────┐
                        │ isp  AS65000 │  provider: transit only, filters what sites announce
                        └──┬────┬────┬─┘
         100.64.0.0/30 eBGP│    │    │eBGP 100.64.0.8/30
              ┌────────────┘    │    └────────────┐
       ┌──────┴──────┐  ┌───────┴─────┐  ┌────────┴────┐
       │ a-edge 65001│  │ b-edge 65002│  │ c-edge 65003│
       └──────┬──────┘  └──────┬──────┘  └──────┬──────┘
    OSPF area0│10.1.0.0/30     │10.2.10.0/24    │10.3.10.0/24
       ┌──────┴──────┐      host-b           host-c
       │ a-core      │
       └──────┬──────┘
              │10.1.10.0/24
           host-a
```

| Site | Prefix | Routing |
|---|---|---|
| A | 10.1.0.0/16 | eBGP to the provider on `a-edge`, OSPF area 0 between `a-edge` and `a-core` |
| B | 10.2.0.0/16 | eBGP on `b-edge` |
| C | 10.3.0.0/16 | eBGP on `c-edge` |
| Provider links | 100.64.0.0/30, .4/30, .8/30 | shared address space (RFC 6598), like a real carrier link |

## How it's built

```
lab.yml  ──scripts/render.py──▶  build/lab.clab.yml           (containerlab topology)
(addressing,     (Jinja2)        build/configs/<router>/frr.conf
 AS numbers,                     build/configs/<router>/daemons
 links)
```

- **One source of truth.** Addresses, AS numbers and links live only in `lab.yml`. Templates turn them into configs; nobody edits a router by hand. A typo in a variable fails the render (`StrictUndefined`), not the network.
- **Each edge announces its whole site** as one /16, anchored by a `Null0` route. Inside the site, traffic follows the more specific connected and OSPF routes.
- **The provider filters every site.** An inbound prefix-list per neighbour accepts only that site's own prefix (`le 24`), so a site can't leak or hijack someone else's address space. Sites announce only their own prefix outbound.
- **`a-edge` redistributes BGP into OSPF** so `a-core` learns the other sites' prefixes. Not a default route: see incident 001.

## Tests (`.github/workflows/lab.yml`)

Every push boots the lab on a GitHub runner and runs:

| Step | Expected | What it proves |
|---|---|---|
| `verify.sh` | PASS | 3 BGP sessions Established, OSPF Full, provider table = exactly the 3 site prefixes, all 6 site-to-site pings, traceroute |
| Break OSPF: MTU 1400 on one end | verify **FAILS** | the checks catch a real fault (stuck in ExStart/Exchange) |
| Repair, verify | PASS | the repair works |
| Site B announces 10.3.10.0/24 (a slice of site C) | verify PASS, provider table unchanged | the hijack filter holds |
| Repair, verify | PASS | back to normal |

Router state (`show running-config`, routes, BGP, OSPF) is uploaded as a build artifact on every run.

Evidence from the run on 13 Dec 2026:

```
== Path host-a -> host-c
   1  10.1.10.1     a-core
   2  10.1.0.1      a-edge
   3  100.64.0.1    isp
   4  100.64.0.10   c-edge
   5  10.3.10.10    host-c
ALL CHECKS PASSED

--- b-edge announces it:
 *> 10.2.0.0/16      0.0.0.0     32768 i
 *> 10.3.10.0/24     0.0.0.0     32768 i      <- not its prefix
--- the provider dropped it:
 *>  10.1.0.0/16     100.64.0.2      0 65001 i
 *>  10.2.0.0/16     100.64.0.6      0 65002 i
 *>  10.3.0.0/16     100.64.0.10     0 65003 i
ALL CHECKS PASSED
```

## Incidents (real ones, from building this)

- [001: site A unreachable although every protocol was up](docs/incidents/001-default-route-shadowed.md). An OSPF default route lost to the container's management default route.
- [002: the OSPF repair didn't repair anything](docs/incidents/002-repair-assumed-the-wrong-mtu.md). The rollback assumed MTU 1500; containerlab links are 9500.

## Run it

Needs Linux with Docker (or WSL2), Python 3, and containerlab.

```bash
pip install jinja2 pyyaml
python3 scripts/render.py
cd build && sudo containerlab deploy -t lab.clab.yml && cd ..
sudo bash scripts/verify.sh
sudo bash scripts/break.sh ospf-mtu    # then verify again, then:
sudo bash scripts/break.sh fix
sudo docker exec -it clab-wan-a-edge vtysh   # a router CLI, Cisco-like
cd build && sudo containerlab destroy -t lab.clab.yml --cleanup
```

## Next

- GRE tunnels between sites with OSPF over them, then IPsec (strongSwan) with a capture proving only ESP crosses the provider.
- BFD for faster failure detection; a second provider link for site A and BGP path preference.
