# Application Signature Engineer Assignment: Submission

Sehran Rasool Jan · Applications: **AnyDesk** and **BitTorrent (qBittorrent 5.3.0)** · both completed

## Contents (the four deliverables asked for in the brief)

| Deliverable | Location |
|---|---|
| **D1: rules** | `rules/anydesk.rules` (SIDs 1000001–1000008), `rules/bittorrent.rules` (SIDs 200000001–200000099). Every rule is commented with what it matches, why it identifies the application, and its false-positive cost. |
| **D2: packet captures** | `captures/`. The frame numbers and display filters for every claim are in **`CAPTURES.md`**. |
| **D3: video** | [Watch the demo video (Google Drive)](https://drive.google.com/drive/folders/1vXVl4SwicdSDwRF7Byr71qb43t6ODKJm?usp=drive_link) |
| **D4: write-up** | **`WRITEUP.md`** |
| Supporting evidence | `evidence/screenshots/` (screenshots referenced in the lab report), `supporting/LAB_REPORT_detailed.docx` (scenario-by-scenario lab report) |
| Deployment | `deployment/suricata-lab.yaml` and the steps below |

## Lab
Windows 11 VM (10.10.10.2) → Kali Linux gateway (10.10.10.1) running **Suricata 8.0.8 inline** → internet. The VM's only network path is through Kali. Also tested: AnyDesk 8.1.1 on Linux and AnyDesk 9.8.4 captures.

## About the rules files
Lines starting with `#` are comments. Suricata ignores them. I wrote them so a reader can see what each rule matches, why, and what it could hit by mistake. The working rules are the lines starting with `alert` or `drop`: **8 in `anydesk.rules`** and **21 in `bittorrent.rules`**. Each one sits right under its explanation.

## Reproducing the setup

**You need:** a Linux box (I used Kali) with Suricata 8 and two network cards, plus a client machine (Windows or Linux) whose only route to the internet is that box. In my lab the client sits on `eth1` (10.10.10.0/24) and the internet is on `eth0`.

**1. Install and start** (from the repo root on the Linux box):
```bash
sudo apt install suricata        # Suricata 8.x
sudo bash deployment/setup.sh eth1 eth0 10.10.10.0/24
```
The script copies the rules and two empty block lists to `/etc/suricata/appctrl/`, turns on routing and NAT, sends forwarded traffic to Suricata (NFQUEUE), checks that the rules load, and starts Suricata inline. At this point the apps are only recognised and logged. Nothing is blocked yet.

**2. On the client**, set the gateway to the Linux box (10.10.10.1 in my lab), then open AnyDesk or a torrent. `/var/log/suricata-lab/fast.log` shows `[IDENTIFY]` and `[MONITOR] ALLOWED` lines.

**3. Block the client**, with no restart. Sessions that are already open get cut too:
```bash
sudo suricatasc -c "dataset-add anydesk_enforce ip 10.10.10.2"
sudo suricatasc -c "dataset-add bittorrent_enforce ip 10.10.10.2"
```
AnyDesk disconnects and qBittorrent drops to 0 B/s. `fast.log` now shows `[Drop] ... [ENFORCE] BLOCKED`. Normal browsing keeps working.

**4. Unblock:**
```bash
sudo suricatasc -c "dataset-remove anydesk_enforce ip 10.10.10.2"
sudo suricatasc -c "dataset-remove bittorrent_enforce ip 10.10.10.2"
```

**Without a lab:** replay a capture through the rules.
```bash
suricata -c deployment/suricata-lab.yaml -r captures/AD1_win984_relay_and_direct_before.pcapng -S rules/anydesk.rules -k none -l /tmp/out/
cat /tmp/out/fast.log
```
With an empty block list, the replay shows the `[IDENTIFY]` and `[MONITOR]` lines. To see the drop rules fire as well, put the client's IP (one per line, e.g. `192.168.1.11` for AD1) in `rules/anydesk_enforce.lst` and run it again. In replay mode Suricata writes `[wDrop]` ("would drop") instead of `[Drop]`.
