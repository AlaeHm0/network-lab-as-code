# 002: The OSPF repair didn't repair anything

**Date:** 13 Dec 2026, CI runs 4 and 5.

## Symptom

The drill breaks OSPF with an MTU mismatch (`a-core eth1` set to 1400), checks that `verify.sh` fails (it did), then repairs. After the repair the adjacency stayed stuck:

```
a-core:  10.255.1.1  ExStart/-   ...  eth1:10.1.0.2
a-edge:  10.255.1.2  Exchange/-  ...  eth2:10.1.0.1
FAIL  a-edge <-> a-core Exchange/-
```

ExStart/Exchange is the textbook signature of an MTU mismatch, so the mismatch was still there.

## What I tried first (wrong)

1. Run 4: assumed ospfd kept the old MTU and bounced the link. Still stuck.
2. Run 5: removed the interface from OSPF and added it back, to force a fresh read. Still stuck.

Both were guesses about the software. Neither checked the actual numbers.

## Cause

The repair set the MTU back to **1500**. Containerlab creates its links with **MTU 9500**. The "repaired" link was 1500 on one end and 9500 on the other: still a mismatch, just a different one.

## Fix

The repair now copies the MTU from the other end of the link (`/sys/class/net/eth2/mtu` on `a-edge`) instead of assuming a value.

## Rule

Before "restoring" a value, read what it was. A rollback written from memory is a second change, not a rollback. When a fix doesn't work, compare the real values on both ends (`ip link show`, `show ip ospf interface`) before theorising about why the software ignored it.
