#!/usr/bin/env bash
# One-step lab setup on a Kali/Debian box with Suricata 8 installed.
# Run from the repo root:   sudo bash deployment/setup.sh [LAN_IF] [WAN_IF] [LAN_NET]
# Defaults match my lab: clients on eth1 (10.10.10.0/24), internet on eth0.
set -e
LAN_IF=${1:-eth1}; WAN_IF=${2:-eth0}; LAN_NET=${3:-10.10.10.0/24}
RULES_DIR=/etc/suricata/appctrl

# 1. rules + empty block lists (block lists must sit next to the rules files)
mkdir -p "$RULES_DIR"
cp rules/anydesk.rules rules/bittorrent.rules "$RULES_DIR/"
: > "$RULES_DIR/anydesk_enforce.lst"
: > "$RULES_DIR/bittorrent_enforce.lst"
cp deployment/suricata-lab.yaml /etc/suricata/suricata-lab.yaml

# 2. routing: clients reach the internet only through this box
sysctl -w net.ipv4.ip_forward=1
iptables -t nat -C POSTROUTING -s "$LAN_NET" -o "$WAN_IF" -j MASQUERADE 2>/dev/null || \
  iptables -t nat -A POSTROUTING -s "$LAN_NET" -o "$WAN_IF" -j MASQUERADE

# 3. send every forwarded packet to Suricata (queue 0)
iptables -C FORWARD -j NFQUEUE --queue-num 0 --queue-bypass 2>/dev/null || \
  iptables -I FORWARD -j NFQUEUE --queue-num 0 --queue-bypass

# 4. check the rules load, then start Suricata inline
suricata -T -c /etc/suricata/suricata-lab.yaml
mkdir -p /var/log/suricata-lab
suricata -c /etc/suricata/suricata-lab.yaml -q 0 -k none -l /var/log/suricata-lab -D \
  --pidfile /var/run/suricata-lab.pid

echo
echo "Suricata is running. Rules are loaded but nothing is blocked yet (monitor mode)."
echo "Block a client:   sudo suricatasc -c \"dataset-add anydesk_enforce ip <client-ip>\""
echo "                  sudo suricatasc -c \"dataset-add bittorrent_enforce ip <client-ip>\""
echo "Unblock:          sudo suricatasc -c \"dataset-remove anydesk_enforce ip <client-ip>\""
echo "Watch:            tail -f /var/log/suricata-lab/fast.log"
