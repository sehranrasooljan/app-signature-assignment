# Write-up: Blocking AnyDesk and BitTorrent with Suricata

Sehran Rasool Jan

In many offices, two kinds of apps cause regular trouble for the network team. The first is remote desktop tools, which let someone outside take control of a company PC. The second is torrent clients, which eat bandwidth and bring in files nobody has checked. Blocking a website is easy. Blocking an app that changes servers, ports and even its encryption when you block it is not.

For this assignment I picked one of each: **AnyDesk** for remote desktop and **BitTorrent** (qBittorrent 5.3.0, downloading the official Debian ISO). My goal was to block both with Suricata rules I wrote myself, without breaking anything else on the network. Below is how it went, step by step.

## 1. Building the lab

Before writing any rule, I needed a setup where a drop really means a drop. So I gave the Windows 11 VM (10.10.10.2) no internet of its own. Its only way out is through a Kali VM, which works as its router. On Kali, every forwarded packet goes into Suricata through an iptables NFQUEUE rule, and Suricata decides: pass it or drop it.

<p align="center">
<img src="evidence/screenshots/lab_setup.png" width="85%"><br>
<em>Lab setup: all traffic from the Windows VM passes through Suricata on Kali before it reaches the internet</em>
</p>

<p align="center">
<img src="evidence/screenshots/cropped/R11_kali_router_config.png" width="95%"><br>
<em>Kali as the router: IP forwarding on, NAT for 10.10.10.0/24, and FORWARD traffic sent to Suricata (NFQUEUE)</em>
</p>

## 2. The idea behind the rules

With the lab ready, the next question was how the rules should behave. I wanted to switch blocking on and off for one machine without touching the rules, so I split each rule file into two jobs:

1. **Recognise.** Some rules only recognise the app from its traffic and tag that connection.
2. **Block.** Other rules drop tagged traffic, but only for machines on a block list (`anydesk_enforce` or `bittorrent_enforce`).

Blocking a machine is one command, with no restart:

```
sudo suricatasc -c "dataset-add anydesk_enforce ip 10.10.10.2"
```

The block list holds only the IP of the machine I want to block. What gets dropped is decided by the app's own traffic. No rule has a server IP, a peer IP or a bare port number in it. Each log line carries a label, `[IDENTIFY]`, `[MONITOR] ALLOWED` or `[ENFORCE] BLOCKED`, so anyone reading the log can tell what happened.

## 3. Finding AnyDesk's fingerprint

Now I needed something in AnyDesk's traffic that no other app has. I recorded three working sessions: one through AnyDesk's relay servers and two direct between the PCs. Everything was encrypted (TLS), on port 443 to the relays or port 7070 for direct connections. The only readable part was the first message of each connection, the TLS ClientHello. So I compared about 60 of them from Edge, Office, Windows Update and AnyDesk.

Three things stood out:
- **ALPN.** AnyDesk writes its own name in this field: `anydesk/9.8.4/windows`. No other app did this.
- **JA4.** A fingerprint of how the ClientHello is built. Part of it, `_e8f1e7e78f70_1f22a2ca17c4`, was the same on every AnyDesk connection, even direct ones that carry no name.
- **JA3** `c216e752…` on direct connections.

I did not use server names, IPs (more than 10 seen), ports (443, 80, 6568, 7070 and random ones) or certificate names (hidden by TLS 1.3). Later I also added a rule for AnyDesk's LAN discovery packets on UDP 50001–50003, which start with a fixed header.

<p align="center">
<img src="evidence/screenshots/cropped/R02_anydesk_offline_cap1.png" width="100%"><br>
<em>Recorded AnyDesk session replayed through the rules: ALPN (1000001) and JA4 (1000002) on the relay, JA3 (1000003) on the direct link to port 7070</em>
</p>

## 4. BitTorrent: no single fingerprint

AnyDesk had a clear fingerprint, so I hoped BitTorrent would be similar. It was not. In two minutes of qBittorrent downloading, I found it using many kinds of traffic at once:

- Plain peer connections starting with `BitTorrent protocol`, with the peer ID `-qB5300-`.
- uTP, which is BitTorrent over UDP.
- DHT, for asking other peers who has the file.
- LSD (`BT-SEARCH`), for finding peers on the local network.
- 18 connections of random-looking bytes, which is BitTorrent's own encryption (MSE).

The Debian tracker never answered, and the download still worked. So blocking trackers or torrent websites alone would do nothing.

<p align="center">
<img src="evidence/screenshots/R18_bt_protocol_hierarchy.png" width="80%"><br>
<em>Protocol mix in the BitTorrent recording: DHT and LSD over UDP, the BitTorrent stack over TCP, and unnamed "data" where the encrypted traffic sits</em>
</p>

<p align="center">
<img src="evidence/screenshots/R19_bt_routes_fields.png" width="100%"><br>
<em>Decoded fields: BitTorrent handshakes with the same file hash, uTP from port 28384, DHT queries and LSD searches</em>
</p>

## 5. Checking for false positives

Before blocking anything, I had to make sure these rules would not hit normal traffic. Here is what each match could hit by mistake:

| What I match on | What else it could match |
|---|---|
| ALPN `anydesk/` | Almost nothing. Maybe a rebranded AnyDesk. |
| AnyDesk JA4 / JA3 | An app built on the same TLS library with the same settings. My weakest match: unique in about 60 samples, which is not many. |
| AnyDesk discovery header | Very unlikely. Tested on two clients only. |
| BitTorrent handshake, DHT, LSD, tracker | Other BitTorrent apps only. |
| Encrypted BitTorrent (random 96–608 bytes both ways), only on a machine already seen using BitTorrent | Something like a Tor bridge on that same machine. |
| Known peers (pair already did BitTorrent in the last hour) | A useful service on a peer's IP is blocked for that user for up to an hour. |
| qBittorrent's HTTPS fingerprint (web seed) | Another app with default OpenSSL settings on a BitTorrent machine. Browsers don't match. |

I ran the rules over my normal traffic and nothing fired. Windows Delivery Optimization, Microsoft's own peer-to-peer updater, did not trigger either.

<p align="center">
<img src="evidence/screenshots/cropped/R03_anydesk_fp_check.png" width="60%"><br>
<em>AnyDesk alerts went only to the AnyDesk relay (148.113.9.156:443) and the two PCs on port 7070</em>
</p>

<p align="center">
<img src="evidence/screenshots/R20_bt_offline_and_fp.png" width="100%"><br>
<em>BitTorrent rule hits on the torrent recording, and zero hits on all non-torrent recordings</em>
</p>

## 6. BitTorrent fights back

The rules were clean, so I switched blocking on. AnyDesk stopped. BitTorrent stopped too, but only for about 6 minutes. Then qBittorrent came back with encrypted connections to peers it already knew, and 104 MB got through in 15 seconds. A second leak came from a web seed, where qBittorrent pulls pieces over HTTPS straight from Debian's mirror.

<p align="center">
<img src="evidence/screenshots/R21_bt_route_switch_mse_leak.png" width="100%"><br>
<em>With the first version of the rules on, qBittorrent is still downloading at 1.6 MiB/s with 3 peers</em>
</p>

To close this, the rules had to remember things between connections: which machines and which peer pairs had already used BitTorrent. They also had to judge encrypted traffic by packet size and randomness instead of looking for text. For the web seed, I matched qBittorrent's own HTTPS fingerprint. This was the biggest difference between the two apps. For AnyDesk, one fingerprint covered everything. For BitTorrent, no single thing does.

## 7. R4: making sure every route is blocked

After that fix, I needed proof that no route was left open.

**AnyDesk.** When blocked, it tried a new server and port about every 30 seconds (443, 80, 6568, more than 6 servers). Every try was dropped. Connecting directly by IP on port 7070 was dropped too. I used `ss -tnp` to list every connection of the AnyDesk process and kept watching until each one hit a rule and AnyDesk was only retrying routes I had already blocked. On Kali, AnyDesk went offline and its Discovered list stayed empty.

<p align="center">
<img src="evidence/screenshots/cropped/R04_anydesk_direct_by_ip_blocked.png" width="100%"><br>
<em>AnyDesk trying port after port (443, 6568, 80), and the direct connection to 192.168.1.8:7070 being dropped</em>
</p>

<p align="center">
<img src="evidence/screenshots/cropped/R16_discovery_blocked.png" width="70%"><br>
<em>AnyDesk on Kali while blocked: offline status icon and an empty Discovered tab</em>
</p>

**BitTorrent.** With blocking on, I recorded 15–20 seconds at a time, sorted connections by size and checked each big one against the logs. Each leak got its own rule. I stopped when a full minute let through only 5 KB and qBittorrent showed 0 peers and 0 DHT nodes. It stayed like that for about 8 hours.

I did not test AnyDesk through an HTTP proxy, or BitTorrent apps other than qBittorrent.

## 8. R5: cutting sessions that are already running

Blocking new connections is one thing. The brief also asks to kill sessions that are already running, and here my first two tries failed. Suricata refused to reload rules because it was started with `-S`. After fixing that, the reload worked but Suricata forgot its tags, so running sessions were no longer recognised. A test without reloading showed the tagging itself worked fine mid-session. That is why I moved to the block list, which needs no reload at all.

<p align="center">
<img src="evidence/screenshots/cropped/R06_r5_reload_refused.png" width="60%"><br>
<em>First attempt: live reload refused, while the AnyDesk connections stay open</em>
</p>

<p align="center">
<img src="evidence/screenshots/cropped/R07_r5_control_test.png" width="90%"><br>
<em>Without a reload, the rule keeps matching the running session (count goes 408, 885, 1372)</em>
</p>

With the block list, every running session was cut:

**AnyDesk on Linux:** blocking on at 23:46:18, and the session closed with errno_110.

<p align="center">
<img src="evidence/screenshots/cropped/R08_r5_linux_errno110.png" width="45%"><br>
<em>Linux AnyDesk session closed after blocking was switched on</em>
</p>

**AnyDesk on Windows, connected directly:** froze about 2 seconds after blocking, then showed a socket error.

<p align="center">
<img src="evidence/screenshots/cropped/R12_windows_session_live.png" width="100%"><br>
<em>Before: Windows AnyDesk session connected, remote desktop visible</em>
</p>

<p align="center">
<img src="evidence/screenshots/cropped/R14_windows_blocked_socket_error.png" width="45%"><br>
<em>After: the same session lost with a socket error</em>
</p>

<p align="center">
<img src="evidence/screenshots/cropped/R15_windows_enforce_drops.png" width="100%"><br>
<em>Drops on the same direct session (10.10.10.2:64049 to 192.168.1.2:7070), 741 in total</em>
</p>

**BitTorrent:** in the middle of a download, speed fell to 0 and peers to 0.

<p align="center">
<img src="evidence/screenshots/R22_bt_v4_stalled_graph.png" width="100%"><br>
<em>qBittorrent stalled: download speed drops to zero the moment blocking is switched on</em>
</p>

<p align="center">
<img src="evidence/screenshots/R23_bt_v4_held_hours.png" width="100%"><br>
<em>Hours later: still stalled, 0 seeds, 0 peers, 0 DHT nodes</em>
</p>

<p align="center">
<img src="evidence/screenshots/R24_bt_counts.png" width="100%"><br>
<em>BitTorrent rule hits: 1344 known-peer, 29 web-seed, 108305 drops in total</em>
</p>

## 9. R6: nothing else broke

Blocking two apps is only useful if the rest of the network keeps working. Only tagged traffic from a machine on the block list is dropped.

<p align="center">
<img src="evidence/screenshots/cropped/R05_nfq_verdict.png" width="70%"><br>
<em>One AnyDesk run: 90,394 packets accepted, 1,730 dropped, all of them AnyDesk</em>
</p>

<p align="center">
<img src="evidence/screenshots/R28_bt_final_stalled_edge_runs.png" width="100%"><br>
<em>qBittorrent stalled at 0 B/s while Edge downloads the same Debian ISO from the same mirror network</em>
</p>

## 10. How someone could get around these rules

Having blocked both apps, I tried to think like a user who wants around the block:

- **VPN, SSH tunnel or Tor.** Suricata only sees the tunnel.
- **AnyDesk:** a future version with Encrypted ClientHello would hide the ALPN. A new TLS library would change the direct-connection fingerprint.
- **BitTorrent:** force encryption on and get peers another way, so no plain DHT is ever sent. The machine never gets marked and the encrypted-traffic rule never starts. A SOCKS5 proxy also works.
- **Reloading or restarting Suricata** clears tags and block lists until they are added back. This happened to me once: about 445 MB got through in the minute after a reload.

## 11. Before putting this on 10,000 firewalls

Those gaps lead straight into what I would do before shipping:

- Test the fingerprints and the encrypted-BitTorrent check on much more normal traffic, and ship them as alert-only first. ALPN and plain BitTorrent text can block from day one.
- Keep recordings for every app version and OS, and replay them after every rule change.
- Save the block list somewhere that survives a reload.
- Measure memory for host and peer tracking on big networks, and CPU for the per-packet checks.
- Keep the `[IDENTIFY]` / `[MONITOR]` / `[ENFORCE]` labels so support teams can explain any block.

## 12. Answers to the five questions

**1. At what point in the connection does each match happen?**
ALPN, JA4, JA3 and plain BitTorrent text are in the first data packet, so a new connection is stopped before anything useful passes. The encrypted-BitTorrent check needs the reply, so the key exchange passes but no file data. The known-peer and known-machine checks need an earlier plain BitTorrent connection. A connection that started before Suricata was running can only be caught later or on reconnect.

**2. What goes wrong if you match on hostname?**
`*.net.anydesk.com` partly resolves to Cloudflare IPs shared with other websites, and anyone can put any name in SNI. A hostname-only rule could block the wrong site or be fooled easily. So I never match the hostname alone; the ALPN or JA4 must also be present.

**3. Which app was harder, and why?**
BitTorrent. There is no server to cut, it has four ways to find peers, it uses UDP and TCP, its encryption hides everything from the first byte, and it switches to encryption by itself when blocked. AnyDesk always shows a readable first message and needs its own servers.

**4. What if the vendor changes what you match on?**
I match only the stable parts: `anydesk/` without the version, and the stable part of JA4. In production, a nightly job would install the latest version, use it, and raise an alert if the rules stop firing or an unmatched connection appears. Three AnyDesk versions (8.1.1, 9.8.4, 9.8.5) already matched without changes.

**5. How would you do this for 500 apps?**
Automate what I did by hand: run each app in a VM, tag its connections by process name, pull out candidates (ALPN, SNI, JA4, first bytes, packet sizes, randomness), test them against a large set of normal traffic, generate rules from templates, and replay all recordings on every rule change.

## Sources

The rules are my own, tested on my own recordings and live traffic. I did not copy any ruleset. I read the Suricata documentation (datasets, xbits, entropy, stream keywords), the MSE description at jwodder.github.io/kbits/posts/bt-encrypt, AnyDesk's firewall documentation, Palo Alto's knowledge base article on blocking BitTorrent, and Fortinet's notes on its BitTorrent IP list. I used Claude (Anthropic) to help with commands, research and writing. I checked every number in the lab myself and can explain every rule.
