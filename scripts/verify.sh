#!/usr/bin/env bash
# Checks the running lab: routing adjacencies, routing policy, end-to-end reachability.
# Exit code 0 = every check passed. Used by CI and after every change.
# Usage: scripts/verify.sh [timeout_seconds]   (waits up to that long for convergence)
set -uo pipefail

LAB=wan
TIMEOUT=${1:-90}
vtysh() { docker exec "clab-$LAB-$1" vtysh -c "$2"; }
fails=0
pass() { echo "  PASS  $1"; }
fail() { echo "  FAIL  $1"; fails=$((fails + 1)); }

# Wait for BGP to converge (all provider sessions Established) before judging anything.
deadline=$((SECONDS + TIMEOUT))
until [ "$(vtysh isp 'show bgp ipv4 unicast summary json' | jq '[.peers[] | select(.state == "Established")] | length')" = 3 ] \
  || [ $SECONDS -ge $deadline ]; do sleep 3; done

echo "== BGP sessions (provider side)"
for peer in 100.64.0.2 100.64.0.6 100.64.0.10; do
  state=$(vtysh isp 'show bgp ipv4 unicast summary json' | jq -r --arg p "$peer" '.peers[$p].state // "missing"')
  [ "$state" = Established ] && pass "isp <-> $peer $state" || fail "isp <-> $peer $state"
done

echo "== OSPF inside site A"
until [ "$(vtysh a-edge 'show ip ospf neighbor json' | jq -r '[.neighbors[][]? | .nbrState // .converged] | map(tostring) | any(test("Full"))')" = true ] \
  || [ $SECONDS -ge $deadline ]; do sleep 3; done
state=$(vtysh a-edge 'show ip ospf neighbor json' | jq -r '[.neighbors[][]? | (.nbrState // .converged)] | first // "none"')
[[ "$state" == Full* ]] && pass "a-edge <-> a-core $state" || fail "a-edge <-> a-core $state"

echo "== Routing policy: the provider carries exactly the three site prefixes"
prefixes=$(vtysh isp 'show bgp ipv4 unicast json' | jq -r '.routes | keys | sort | join(" ")')
[ "$prefixes" = "10.1.0.0/16 10.2.0.0/16 10.3.0.0/16" ] && pass "isp table: $prefixes" || fail "isp table: '$prefixes'"

echo "== Reachability between sites"
declare -A ip=([host-a]=10.1.10.10 [host-b]=10.2.10.10 [host-c]=10.3.10.10)
for src in host-a host-b host-c; do
  for dst in host-a host-b host-c; do
    [ "$src" = "$dst" ] && continue
    # Sessions being up doesn't mean routes have reached every router yet
    # (BGP -> OSPF redistribution takes a few more seconds): retry until the deadline.
    ok=0
    until docker exec "clab-$LAB-$src" ping -c 2 -W 1 -q "${ip[$dst]}" >/dev/null 2>&1 && ok=1 \
      || [ $SECONDS -ge $deadline ]; do sleep 2; done
    if [ $ok -eq 1 ]; then
      pass "$src -> $dst"
    else
      fail "$src -> $dst"
    fi
  done
done

echo "== Path host-a -> host-c"
docker exec "clab-$LAB-host-a" traceroute -n -m 6 -w 1 -q 1 "${ip[host-c]}" 2>&1 | sed 's/^/  /'

echo
if [ $fails -eq 0 ]; then echo "ALL CHECKS PASSED"; else echo "$fails CHECK(S) FAILED"; fi
exit $fails
