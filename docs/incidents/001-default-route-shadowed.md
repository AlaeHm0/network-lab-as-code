# 001: Site A unreachable although every routing protocol was up

**Date:** 13 Dec 2026, first CI run.

## Symptom

`verify.sh`: BGP sessions Established, OSPF Full, provider table correct, and yet:

```
FAIL  host-a -> host-b      PASS  host-b -> host-c
FAIL  host-a -> host-c      PASS  host-c -> host-b
FAIL  host-b -> host-a
FAIL  host-c -> host-a

traceroute host-a -> host-c
 1  10.1.10.1  0.006 ms      (a-core answers)
 2  *                        (lost after a-core)
```

Sites B and C, which have no OSPF, worked. Only traffic through `a-core` failed.

## Cause

`a-edge` gave `a-core` a way out with `default-information originate` (an OSPF default route, administrative distance 110).

But containerlab connects every container to a management network, and Docker installs a **kernel default route** via that network (distance 0). On `a-core` the kernel default won, so packets for 10.2.0.0/16 and 10.3.0.0/16 left through the management interface and disappeared.

Protocols being "up" said nothing about which route the forwarding table actually used.

## Fix

`a-edge` redistributes its BGP routes into OSPF instead of originating a default. `a-core` now has `10.2.0.0/16` and `10.3.0.0/16` from OSPF, and a /16 beats a /0 by longest-prefix match whatever the distance.

## Rule

Check the forwarding table (`show ip route <dst>`, `ip route get <dst>`), not only the adjacencies. A default route can be shadowed by another default with a better administrative distance. In real networks the same thing happens with a leftover static default or a management VRF that isn't one.

## Check

`verify.sh` pings every site pair and runs a traceroute, so a shadowed route fails CI.
