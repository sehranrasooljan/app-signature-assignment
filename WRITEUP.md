# Write-up

Sehran Rasool Jan

I blocked **AnyDesk** and **BitTorrent (qBittorrent 5.3.0)**. I picked AnyDesk because it was the first option in the brief and it ran on everything I had. For BitTorrent I used qBittorrent with official Debian ISO torrents.

## Setup

The Windows 11 VM can only reach the internet through a Kali VM. Kali runs Suricata 8.0.8 inline through NFQUEUE, so every packet either gets accepted or dropped.

![Lab setup](evidence/screenshots/lab_setup.png)

Both rule sets work the same way. Some rules spot the app and tag the connection. Others drop tagged traffic, but only for machines I've added to a block list (`anydesk_enforce` / `bittorrent_enforce`). I turn blocking on with `suricatasc -c "dataset-add …"`. There's no reload, so connections that are already running keep their tag and get cut. The list holds the *client's* IP. The app indicator decides what gets dropped. No rule has a server IP, ASN or bare port in it.

![Kali routing and NFQUEUE](evidence/screenshots/R11_kali_router_config.png)

## How I found the indicators

**AnyDesk.** I captured three working sessions: one through the relay and two direct. All the session data was TLS, either on 443 to AnyDesk relays or on 7070 for direct connections. So I compared the first message of every TLS connection, about 60 ClientHellos from Edge, Office, Windows Update and AnyDesk.

What stood out:
- AnyDesk puts its own name in the ALPN field: `anydesk/9.8.4/windows`.
- Its JA4 fingerprint (the `_e8f1e7e78f70_1f22a2ca17c4` part) is the same on every route, even direct connections, which have no name.
- Direct connections have a fixed JA3: `c216e752…`.

What I dropped:
- The SNI: it's a hostname, it changes, and direct connections don't have one.
- IPs: I saw more than 10.
- Ports: 443, 80, 6568, 7070 and random ones.
- Certificate names: TLS 1.3 encrypts them.

Later I also decoded the LAN discovery packets (UDP 50001–50003). They have a fixed header.

![Offline replay of capture 1](evidence/screenshots/R02_anydesk_offline_cap1.png)

**BitTorrent.** I captured two minutes of qBittorrent downloading. It doesn't use one route, it uses several:
- Plain peer connections starting with `BitTorrent protocol`. The peer ID even says `-qB5300-`.
- uTP over UDP.
- DHT lookups.
- LSD (`BT-SEARCH`) on the LAN.
- 18 connections that were pure noise. That's MSE encryption.

The tracker never answered and the download still worked, so blocking trackers or websites does nothing.

Two more routes only showed up once I started blocking: encrypted reconnects to peers it already knew, and a web seed (pieces pulled over HTTPS from Debian's mirror).

![BitTorrent protocol mix](evidence/screenshots/R18_bt_protocol_hierarchy.png)

![Decoded BitTorrent routes](evidence/screenshots/R19_bt_routes_fields.png)

## What each indicator costs

| Indicator | What else could match |
|---|---|
| ALPN `anydesk/` | Basically nothing. Maybe a white-label AnyDesk build. |
| AnyDesk JA4/JA3 | Anything built on the same TLS library with the same settings. This one's the riskiest. It was unique in my ~60 samples, but that's not many. |
| Discovery header | Very unlikely. I only checked two clients though. |
| BitTorrent handshake, DHT, LSD, trackers | Other BitTorrent software, nothing else. |
| MSE shape (random 96–608 bytes both ways), only on a machine already seen doing BitTorrent | Something like Tor obfs4 on a machine that also runs BitTorrent. |
| Learned peers (this IP pair already did BitTorrent, kept for 1 hour) | If a peer IP also hosts something the user needs, it's blocked for that user for up to an hour. |
| qBittorrent's HTTPS fingerprint (web seed) | Another app with a default OpenSSL client on a BitTorrent machine. Browsers don't match. |

Nothing fired on my normal traffic. Windows Delivery Optimization, which is Microsoft's own P2P updater, didn't trigger. A big browser download kept going the whole time BitTorrent was blocked.

![False-positive check on AnyDesk captures](evidence/screenshots/R03_anydesk_fp_check.png)

![BitTorrent offline replay and FP check](evidence/screenshots/R20_bt_offline_and_fp.png)

## How the two were different

AnyDesk goes through its own servers and always starts with a readable ClientHello. One fingerprint covered every route. Cutting its server connection also stops the two PCs finding each other.

BitTorrent has no centre. It finds peers four different ways, runs over TCP and UDP, and can encrypt everything. When I blocked the plain routes, it waited about 6 minutes, then reconnected to its known peers with encryption. 104 MB got through in 15 seconds. To stop that I had to remember things across connections (which machines and peer pairs had done BitTorrent before) and check packet sizes and randomness instead of looking for a string.

![qBittorrent switching to encryption](evidence/screenshots/R21_bt_route_switch_mse_leak.png)

What carried over: the tag-then-block-list design, dropping both directions, the log labels, and finding leaks by capturing while blocking was on. JA4 only carried over to qBittorrent's web seed. What didn't carry over: one first-packet fingerprint that covers everything.

## R4: every route, and how I know

**AnyDesk.** When blocked, it switched to a new server and port about every 30 seconds (443, 80, 6568, 6+ servers). Every try got dropped. Typing the other PC's IP to go direct on 7070 got dropped too. I tied connections to the AnyDesk process with `ss -tnp` and kept blocking and watching until every AnyDesk connection hit a rule and it only retried routes I'd already covered. Discovery is off by default on Windows. With blocking on, Kali's AnyDesk went offline and its Discovered list emptied.

![Direct-by-IP blocked](evidence/screenshots/R04_anydesk_direct_by_ip_blocked.png)

![Discovery while blocked](evidence/screenshots/R16_discovery_blocked.png)

**BitTorrent.** With blocking on, I captured 15–20 seconds, sorted connections by bytes, and checked each big one against the logs. Every leak got its own rule. I stopped when a full minute let through just 5 KB and qBittorrent showed 0 peers and 0 DHT nodes. It stayed stuck for about 8 hours.

I didn't test AnyDesk's HTTP proxy mode, or any BitTorrent client other than qBittorrent.

## R5: killing what's already running

My first two attempts failed. A reload was refused while the rules were loaded with `-S`, and even after fixing that, a reload made Suricata forget its tags. A quick test without a reload showed the tagging itself worked fine, so I switched to the block list instead.

![Reload refused](evidence/screenshots/R06_r5_reload_refused.png)

![Control test: matching keeps working mid-session](evidence/screenshots/R07_r5_control_test.png)

AnyDesk on Linux: blocking on at 23:46:18, the session closed with errno_110.

![Linux session killed](evidence/screenshots/R08_r5_linux_errno110.png)

AnyDesk on Windows, direct to the other PC: froze about 2 seconds after blocking went on, then showed a socket error.

![Windows session live](evidence/screenshots/R12_windows_session_live.png)

![Windows session after blocking](evidence/screenshots/R14_windows_blocked_socket_error.png)

![Drops on the direct flow](evidence/screenshots/R15_windows_enforce_drops.png)

BitTorrent: dropped to 0 B/s and 0 peers while downloading.

![qBittorrent stalled](evidence/screenshots/R22_bt_v4_stalled_graph.png)

![Still stalled hours later](evidence/screenshots/R23_bt_v4_held_hours.png)

![BitTorrent rule hits](evidence/screenshots/R24_bt_counts.png)

## R6: nothing else broke

Only tagged traffic from machines on the block list gets dropped. In one AnyDesk run, Suricata accepted 90,394 packets and dropped 1,730, all AnyDesk. In the last BitTorrent run, Edge downloaded the whole 783 MB Debian ISO from the same mirror network while qBittorrent sat at zero.

![NFQ verdict counts](evidence/screenshots/R05_nfq_verdict.png)

![Torrent stalled, browser download still running](evidence/screenshots/R28_bt_final_stalled_edge_runs.png)

## How I'd get around my own rules

- **Use a VPN, SSH tunnel or Tor.** Suricata only sees the tunnel.
- **AnyDesk:** a version with Encrypted ClientHello would hide the ALPN. A new TLS library would change the fingerprints on the direct route.
- **BitTorrent:** force encryption and get peers some other way, so the client never sends plain DHT first. Nothing gets marked, so the encrypted-connection rule never kicks in. A SOCKS5 proxy works too, and so does a client whose web seed uses a common HTTPS library like libcurl.
- **Reloading or restarting Suricata** clears the tags and empties the block lists until they're added back. That happened to me once: about 445 MB got through in the minute after a reload.

## Before shipping to 10,000 appliances

- Test the fingerprints and the MSE check against a lot more normal traffic, and ship them as alert-only first. ALPN and the plain BitTorrent strings can block from day one.
- Keep test captures for every client version and OS, and replay them on every change.
- Save the block list somewhere that survives a reload.
- Size the host and peer tracking for big networks, and measure what the per-packet checks cost.
- Keep the `[IDENTIFY]` / `[MONITOR]` / `[ENFORCE]` labels. Support will need them.

## Answers to the §6 questions

1. **When does each indicator show up?** ALPN, JA4, JA3 and the plain BitTorrent strings are all in the first data packet, so new connections get stopped before anything passes. The MSE check needs the reply, so the key exchange gets through but no data does. Peer and machine memory come from earlier connections, so they only help after one plain exchange. If a connection started before Suricata was watching, I can only catch it later or wait for a reconnect.
2. **Hostname mistake.** `*.net.anydesk.com` partly resolves to Cloudflare IPs shared with other sites, and anyone can put any name in SNI. A hostname rule could hit the wrong thing. That's why I never match the hostname alone: the ALPN or JA4 has to be there too.
3. **Harder one: BitTorrent.** No server to cut, four ways to find peers, UDP as well as TCP, encryption that hides everything from the first byte, and it switches to encryption on its own when blocked. AnyDesk always shows a readable first message and needs its own servers.
4. **Vendor changes an indicator.** I only match the parts that don't change (`anydesk/` without the version, and the stable part of JA4). A nightly job would install the newest version, run it, and alert if the rules stop firing or the app opens connections nothing matches. Three AnyDesk versions already passed unchanged.
5. **500 apps.** I'd build a harness: run each app in a VM, label its connections by process, pull candidate indicators automatically (ALPN, SNI, JA4, first bytes, size/randomness), check them against lots of normal traffic, generate rules from templates, and replay everything in CI on every change.

## Sources

The rules are mine, tested on my own captures and live traffic. I didn't copy any ruleset. I used the Suricata docs (datasets, xbits, entropy, stream keywords), the MSE write-up at jwodder.github.io/kbits/posts/bt-encrypt, AnyDesk's firewall docs, Palo Alto's KB article on blocking BitTorrent, and Fortinet's notes on its BitTorrent IP table. I used Claude (Anthropic) to help with commands, research and drafting. I checked every number in the lab myself and can explain every line.
