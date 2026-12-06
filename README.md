# Application Signature Engineer Assignment: Submission

Sehran Rasool Jan · Applications: **AnyDesk** and **BitTorrent (qBittorrent 5.3.0)** · both completed

## Contents (the four deliverables asked for in the brief)

| Deliverable | Location |
|---|---|
| **D1: rules** | `rules/anydesk.rules` (SIDs 1000001–1000008), `rules/bittorrent.rules` (SIDs 200000001–200000099). Every rule is commented with what it matches, why it identifies the application, and its false-positive cost. |
| **D2: packet captures** | `captures/`. The frame numbers and display filters for every claim are in **`CAPTURES.md`**. |
| **D3: video** | VIDEO LINK: _add the unlisted YouTube / Drive link here_ |
| **D4: write-up** | **`WRITEUP.md`** (also `WRITEUP.pdf`) |
| Supporting evidence | `evidence/screenshots/` (screenshots referenced in the lab report), `supporting/LAB_REPORT_detailed.docx` (scenario-by-scenario lab report) |
| Deployment | `deployment/suricata-lab.yaml` and the steps below |

## Lab
Windows 11 VM (10.10.10.2) → Kali Linux gateway (10.10.10.1) running **Suricata 8.0.8 inline** → internet. The VM's only network path is through Kali. Also tested: AnyDesk 8.1.1 on Linux and AnyDesk 9.8.4 captures.

## Deploying (Kali)
```bash
# routing + inline queue
sudo sysctl -w net.ipv4.ip_forward=1
sudo iptables -t nat -A POSTROUTING -s 10.10.10.0/24 -o eth0 -j MASQUERADE
sudo iptables -I FORWARD -j NFQUEUE --queue-num 0 --queue-bypass
# suricata-lab.yaml loads rules/anydesk.rules + rules/bittorrent.rules via rule-files
# (put an empty anydesk_enforce.lst / bittorrent_enforce.lst next to each rules file)
sudo suricata -c suricata-lab.yaml -q 0 -k none -l live_logs/ -D --pidfile /var/run/suricata-lab.pid

# enforcement on / off per client (no rule reload; running sessions are cut)
sudo suricatasc -c "dataset-add anydesk_enforce ip 10.10.10.2"
sudo suricatasc -c "dataset-add bittorrent_enforce ip 10.10.10.2"
sudo suricatasc -c "dataset-remove anydesk_enforce ip 10.10.10.2"
```
Logs: `[IDENTIFY]` = recognised, `[MONITOR] ALLOWED` = recognised while enforcement is off, `[ENFORCE] BLOCKED` = dropped (`[Drop]` in fast.log).

Offline check of a capture: `suricata -c suricata-lab.yaml -r captures/<file> -S rules/<file>.rules -k none -l /tmp/out/` (offline mode reports `[wDrop]`, "would drop").
