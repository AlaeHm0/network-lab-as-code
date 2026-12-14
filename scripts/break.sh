#!/usr/bin/env bash
# Break the lab on purpose, to prove the checks mean something. `fix` reverts every case.
# Usage: scripts/break.sh ospf-mtu | bgp-hijack | fix
set -euo pipefail
LAB=wan
vtysh() { docker exec "clab-$LAB-$1" vtysh "${@:2}"; }
peer_mtu() { docker exec "clab-$LAB-a-edge" cat /sys/class/net/eth2/mtu; }

case "${1:-}" in
  ospf-mtu)
    # Classic OSPF fault: MTU mismatch. Hellos still pass, but the database exchange
    # stalls (a router rejects DBD packets announcing a bigger MTU than its own), so the
    # neighbour never reaches Full and site A loses its routes. Expected: verify FAILS.
    docker exec "clab-$LAB-a-core" ip link set eth1 mtu 1400
    vtysh a-core -c 'configure terminal' -c 'interface eth1' -c 'no ip ospf area 0' -c 'ip ospf area 0'
    echo "broken: a-core eth1 MTU 1400, a-edge eth2 MTU $(peer_mtu)"
    ;;
  bgp-hijack)
    # Site B announces a more specific slice of site C's space (10.3.10.0/24). Without
    # filtering, the provider would prefer it (longest prefix wins) and send site C's
    # traffic to site B. The provider's inbound prefix-list must drop it.
    # The static route (pointing at the provider, so B's own traffic is unaffected) puts the
    # prefix in B's routing table: FRR only announces a `network` that exists there.
    # Expected: verify still PASSES and the provider's table is unchanged.
    vtysh b-edge -c 'configure terminal' \
      -c 'ip route 10.3.10.0/24 100.64.0.5' \
      -c 'ip prefix-list OWN seq 20 permit 10.3.10.0/24' \
      -c 'router bgp 65002' -c 'address-family ipv4 unicast' -c 'network 10.3.10.0/24'
    echo "b-edge now announces 10.3.10.0/24 (site C's LAN)"
    ;;
  fix)
    # Restore the MTU, then take the interface out of OSPF and back in so the adjacency
    # restarts at once instead of waiting for retransmissions.
    # Copy the MTU from the other end of the link (containerlab uses 9500, not 1500:
    # assuming 1500 here kept the mismatch alive, see docs/incidents/002).
    docker exec "clab-$LAB-a-core" ip link set eth1 mtu "$(peer_mtu)"
    vtysh a-core -c 'configure terminal' -c 'interface eth1' -c 'no ip ospf area 0' -c 'ip ospf area 0'
    vtysh b-edge -c 'configure terminal' \
      -c 'router bgp 65002' -c 'address-family ipv4 unicast' -c 'no network 10.3.10.0/24' \
      -c 'exit-address-family' -c 'exit' \
      -c 'no ip prefix-list OWN seq 20 permit 10.3.10.0/24' \
      -c 'no ip route 10.3.10.0/24 100.64.0.5' >/dev/null 2>&1 || true  # quiet: nothing to remove if no hijack ran
    echo "restored"
    ;;
  *)
    echo "usage: $0 ospf-mtu | bgp-hijack | fix" >&2
    exit 2
    ;;
esac
