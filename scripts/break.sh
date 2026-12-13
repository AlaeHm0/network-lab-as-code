#!/usr/bin/env bash
# Break the lab on purpose, to prove the checks mean something. `fix` reverts every case.
# Usage: scripts/break.sh ospf-mtu | bgp-hijack | fix
set -euo pipefail
LAB=wan
vtysh() { docker exec "clab-$LAB-$1" vtysh "${@:2}"; }

case "${1:-}" in
  ospf-mtu)
    # Classic OSPF fault: MTU mismatch. Hellos still pass, but the database exchange
    # stalls, so the neighbour never reaches Full and site A loses its routes.
    # Expected: verify.sh FAILS.
    docker exec "clab-$LAB-a-core" ip link set eth1 mtu 1400
    vtysh a-edge -c 'clear ip ospf process'
    echo "broken: a-core eth1 MTU 1400, a-edge side still 1500"
    ;;
  bgp-hijack)
    # Site B announces a more specific slice of site C's space (10.3.10.0/24). Without
    # filtering, the provider would prefer it (longest prefix wins) and send site C's
    # traffic to site B. The provider's inbound prefix-list must drop it.
    # Expected: verify.sh still PASSES.
    vtysh b-edge -c 'configure terminal' \
      -c 'ip prefix-list OWN seq 20 permit 10.3.10.0/24' \
      -c 'router bgp 65002' -c 'address-family ipv4 unicast' -c 'network 10.3.10.0/24'
    echo "b-edge now announces 10.3.10.0/24 (site C's LAN)"
    ;;
  fix)
    # Restoring the MTU isn't enough: ospfd keeps the MTU it read when the interface came
    # up. Bounce the link so it re-reads it, then restart the adjacency on both sides.
    docker exec "clab-$LAB-a-core" ip link set eth1 mtu 1500
    docker exec "clab-$LAB-a-core" ip link set eth1 down
    docker exec "clab-$LAB-a-core" ip link set eth1 up
    vtysh a-core -c 'clear ip ospf process'
    vtysh b-edge -c 'configure terminal' \
      -c 'router bgp 65002' -c 'address-family ipv4 unicast' -c 'no network 10.3.10.0/24' \
      -c 'exit-address-family' -c 'exit' \
      -c 'no ip prefix-list OWN seq 20 permit 10.3.10.0/24' || true
    vtysh a-edge -c 'clear ip ospf process'
    echo "restored"
    ;;
  *)
    echo "usage: $0 ospf-mtu | bgp-hijack | fix" >&2
    exit 2
    ;;
esac
