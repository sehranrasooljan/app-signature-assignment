# Write-up

Sehran Rasool Jan

I blocked two apps: **AnyDesk** (remote desktop) and **BitTorrent**, using qBittorrent 5.3.0 with the official Debian ISO torrents. All the rules are my own Suricata rules.

Under each screenshot there is a **Look at** line that tells you which part of the picture matters.

## 1. The lab

The Windows 11 VM (10.10.10.2) has no internet of its own. Its only way out is through a Kali VM, which acts as its router. On Kali, every forwarded packet goes into Suricata (through an iptables NFQUEUE rule). Suricata then says either "let it through" or "drop it". So if a rule drops something, the Windows VM really loses that traffic.

![Lab setup](evidence/screenshots/lab_setup.png)

*Look at:* the red dashed line. All Windows traffic has to pass through Suricata on Kali before it reaches the internet.

![Kali router setup](evidence/screenshots/cropped/R11_kali_router_config.png)

*Look at:* `eth1` has 10.10.10.1, `ip_forward = 1`, the `MASQUERADE` line, and `FORWARD -j NFQUEUE`. That last one is the line that sends every packet to Suricata.

## 2. How the rules work

Both rule files are built the same simple way:

1. **Spot it.** Some rules recognise the app from something in its traffic and put a tag on that connection. They don't drop anything.
2. **Block it.** Other rules drop tagged traffic, but only if the machine is on a block list. There is one list per app: `anydesk_enforce` and `bittorrent_enforce`.

I switch blocking on for a machine with one command:

```
sudo suricatasc -c "dataset-add anydesk_enforce ip 10.10.10.2"
```

No restart and no rule reload, so connections that are already open keep their tag and get cut straight away.

The block list only holds the IP of the machine I want to block. What actually gets dropped is decided by the app's own traffic pattern. No rule has an AnyDesk server IP, a peer IP or a plain port number in it.

The log lines have labels so you can read them easily:
- `[IDENTIFY]` the app was recognised
- `[MONITOR] ALLOWED` recognised, but blocking is off for this machine
- `[ENFORCE] BLOCKED` the packet was dropped

## 3. How I found what to match on

### AnyDesk

I recorded three working AnyDesk sessions: one going through AnyDesk's relay servers and two going directly between the two PCs. All of the session data was encrypted (TLS), on port 443 to AnyDesk's servers or port 7070 for direct connections. So the only part I could read was the very first message of each connection, the TLS "ClientHello". I lined up about 60 of these from Edge, Office, Windows Update and AnyDesk and looked at what was different.

What I kept:
- **ALPN.** AnyDesk writes its own name in this field: `anydesk/9.8.4/windows`. Nothing else in my traffic did that.
- **JA4.** A fingerprint of how the app builds its ClientHello. The part `_e8f1e7e78f70_1f22a2ca17c4` was the same on every AnyDesk connection, including direct ones that have no name at all.
- **JA3** `c216e752…` on direct connections.

What I threw away:
- The server name (SNI). It changes, and direct connections don't send one.
- IP addresses. I saw more than 10 different AnyDesk servers.
- Ports. AnyDesk used 443, 80, 6568, 7070 and random ones.
- Certificate names. TLS 1.3 hides them.

Later I also looked at AnyDesk's LAN discovery packets (UDP ports 50001–50003). They start with a fixed header, so I wrote a rule for that too.

![AnyDesk capture replayed through the rules](evidence/screenshots/cropped/R02_anydesk_offline_cap1.png)

*Look at:* rule 1000001 (ALPN) and 1000002 (JA4) firing on the connection to port 443, then 1000002 and 1000003 (JA3) on the direct connection to port 7070. `[wDrop]` means "would drop", because this was a replay of a recording, not live traffic.

### BitTorrent

I recorded two minutes of qBittorrent downloading. Unlike AnyDesk, it doesn't use one kind of connection. It uses many at the same time:

- Normal peer connections that start with the text `BitTorrent protocol`. The peer ID even says `-qB5300-` (qBittorrent 5.3.0).
- uTP, which is BitTorrent over UDP.
- DHT, which is how it asks other peers "who has this file?"
- LSD (`BT-SEARCH`), which looks for peers on the local network.
- 18 connections that looked like random bytes. That is BitTorrent's own encryption (called MSE).

The Debian tracker never answered, and the download still worked. So blocking trackers or torrent websites alone would do nothing.

Two more kinds of traffic only showed up after I started blocking: encrypted reconnects to peers it already knew, and a "web seed" where qBittorrent pulls pieces over HTTPS straight from Debian's mirror.

![BitTorrent protocol mix](evidence/screenshots/cropped/R18_bt_protocol_hierarchy.png)

*Look at:* `bt-dht` and `lsd` under UDP, and the long `bittorrent` stack under TCP. Also the `data` rows: that is traffic Wireshark couldn't name, which is where the encrypted connections hide.

![BitTorrent fields decoded](evidence/screenshots/cropped/R19_bt_routes_fields.png)

*Look at:* the top block shows `BitTorrent protocol` handshakes with the same file hash (`e75a1a6b…`). The second block shows uTP packets leaving from port 28384.

## 4. What could go wrong with each match

| What I match on | What else could match by mistake |
|---|---|
| ALPN `anydesk/` | Almost nothing. Maybe a rebranded AnyDesk. |
| AnyDesk JA4 / JA3 | Another app built with the same TLS library and the same settings. This is my weakest one. It was unique in about 60 samples, which isn't a lot. |
| AnyDesk discovery header | Very unlikely, but I only tested two clients. |
| BitTorrent handshake, DHT, LSD, tracker requests | Other BitTorrent apps only. |
| Encrypted BitTorrent (random bytes, 96–608 in both directions), only on a machine already caught using BitTorrent | Something like a Tor bridge, running on a machine that also uses BitTorrent. |
| Known peers (this IP pair already did BitTorrent in the last hour) | If a peer's IP also hosts something the user needs, that user can't reach it for up to an hour. |
| qBittorrent's HTTPS fingerprint (for the web seed) | Another app using default OpenSSL settings on a machine already caught using BitTorrent. Browsers don't match. |

I ran the rules over my normal traffic and nothing fired. Windows Delivery Optimization (Microsoft's own peer-to-peer updater) didn't trigger, and a big browser download kept going the whole time BitTorrent was blocked.

![AnyDesk false-positive check](evidence/screenshots/cropped/R03_anydesk_fp_check.png)

*Look at:* the three addresses at the bottom. Every alert went to an AnyDesk relay (148.113.9.156:443) or to one of the two PCs on 7070. Nothing hit normal traffic.

![BitTorrent replay and false-positive check](evidence/screenshots/cropped/R20_bt_offline_and_fp.png)

*Look at:* the top list shows hit counts for each BitTorrent rule on the torrent recording. The last line, `BT alerts on non-torrent traffic: 0`, is from running the same rules over all my non-torrent recordings.

## 5. Why the two apps were so different

AnyDesk always goes through its own servers and always starts with a readable ClientHello. One fingerprint was enough for every kind of connection. And if it can't reach its servers, the two PCs can't even find each other.

BitTorrent has no centre. It finds peers in four different ways, uses both TCP and UDP, and can encrypt everything from the first byte. When I blocked the plain connections, qBittorrent waited about 6 minutes and then came back with encrypted connections to peers it already knew. 104 MB got through in 15 seconds.

![qBittorrent still downloading after the first rules](evidence/screenshots/cropped/R21_bt_route_switch_mse_leak.png)

*Look at:* Down Speed 1.6 MiB/s and 3 peers. This was with my first rules on. qBittorrent had switched to encrypted connections, which those rules couldn't see yet.

To stop that, the rules had to remember things between connections (which machines and which peer pairs had done BitTorrent before), and look at packet size and randomness instead of searching for a piece of text.

What worked for both: the "spot it, then block it" design, dropping both directions, the log labels, and finding leaks by recording traffic while blocking was on. What didn't carry over: for AnyDesk one fingerprint covered everything; for BitTorrent no single thing does.

## 6. R4: every route is blocked, and how I know

**AnyDesk.** Once blocked, it kept trying a new server and port about every 30 seconds (443, 80, 6568, more than 6 different servers). Every try was dropped. When I typed the other PC's IP to connect directly on 7070, that was dropped too.

To be sure I hadn't missed anything, I used `ss -tnp` to list every connection opened by the AnyDesk process, and kept watching until every one of them hit a rule and AnyDesk was only retrying things I already blocked. LAN discovery is off by default on Windows. On Kali, with blocking on, AnyDesk showed as offline and its Discovered list was empty.

![AnyDesk retries and direct connection blocked](evidence/screenshots/cropped/R04_anydesk_direct_by_ip_blocked.png)

*Look at:* the counts at the top: 30 blocked on 443, 30 on 6568, 27 on 80. That's AnyDesk trying port after port. Below that, the `[Drop]` lines to `192.168.1.8:7070` are the direct connection by IP being dropped.

![AnyDesk on Kali while blocked](evidence/screenshots/cropped/R16_discovery_blocked.png)

*Look at:* the orange icon to the left of "Enter Remote Address" (AnyDesk can't reach its network) and the empty, greyed-out **Discovered** tab.

**BitTorrent.** With blocking on, I recorded 15–20 seconds of traffic, sorted the connections by size, and checked each big one against the logs. Every connection that got through got its own rule. I stopped when a full minute let through only 5 KB and qBittorrent showed 0 peers and 0 DHT nodes. It stayed like that for about 8 hours.

What I did not test: AnyDesk through an HTTP proxy, and BitTorrent apps other than qBittorrent.

## 7. R5: cutting a session that is already running

My first two tries failed:
1. Suricata refused to reload rules because I had started it with `-S`.
2. After fixing that, a reload worked but Suricata forgot all its tags, so running sessions weren't recognised anymore.

A quick test without reloading showed the tagging itself worked fine mid-session. So I stopped using reloads and switched to the block list.

![Reload refused](evidence/screenshots/cropped/R06_r5_reload_refused.png)

*Look at:* `"Live rule reload not possible if -s or -S option used at runtime."` with `"return":"NOK"`. Below it, `ss` shows the AnyDesk connections still open.

![Rules keep matching mid-session](evidence/screenshots/cropped/R07_r5_control_test.png)

*Look at:* the count for rule 1000004 going up (408, then 885, then 1372) while the session stays open. The rule keeps matching packets on a connection that started earlier.

**AnyDesk on Linux.** I turned blocking on at 23:46:18. The running session closed with errno_110 (a timeout).

![Linux session closed](evidence/screenshots/cropped/R08_r5_linux_errno110.png)

*Look at:* "Session Closed" and `Status: errno_110`.

**AnyDesk on Windows, connected directly to the other PC.** It froze about 2 seconds after blocking went on, then showed a socket error.

![Windows session before blocking](evidence/screenshots/cropped/R12_windows_session_live.png)

*Look at:* the green tick next to the address. The session is connected and the other PC's desktop is showing.

![Windows session after blocking](evidence/screenshots/cropped/R14_windows_blocked_socket_error.png)

*Look at:* "Socket Error, Network connection lost, Status: win_32_10054".

![Drops on that direct connection](evidence/screenshots/cropped/R15_windows_enforce_drops.png)

*Look at:* `[ENFORCE] BLOCKED` on `10.10.10.2:64049 → 192.168.1.2:7070`. That is the same direct session that was already running. `AnyDesk drops: 741` is the total.

**BitTorrent.** While it was downloading, speed dropped to 0 B/s and peers to 0.

![qBittorrent stalled](evidence/screenshots/cropped/R22_bt_v4_stalled_graph.png)

*Look at:* Status `Stalled`, Peers `0`, Down Speed `0 B/s`, and the green line on the right falling to zero when blocking went on.

![Still stalled hours later](evidence/screenshots/cropped/R23_bt_v4_held_hours.png)

*Look at:* Seeds `0`, Peers `0`, ETA `∞`, and `DHT: 0 nodes` at the bottom. The scale is now KiB/s, so what's left is just failed attempts.

![BitTorrent rule hits](evidence/screenshots/cropped/R24_bt_counts.png)

*Look at:* the last line of the output: `learned-peer: 1344  web-seed: 29  drops: 108305`. Below it, `dataset-remove` is how I turned blocking off again.

## 8. R6: nothing else broke

Only tagged traffic from a machine on the block list gets dropped. Everything else passes.

![Suricata's final counts](evidence/screenshots/cropped/R05_nfq_verdict.png)

*Look at:* `Accepted 90394, Dropped 1730`. All 1,730 drops were AnyDesk. Everything else on the machine kept working.

![Torrent stalled while the browser download runs](evidence/screenshots/cropped/R28_bt_final_stalled_edge_runs.png)

*Look at:* on the left, qBittorrent is `Stalled` at 0 B/s. On the right, Edge is downloading the same Debian ISO at 3.3 MB/s from the same mirror network, at the same time.

## 9. How I would get around my own rules

- **VPN, SSH tunnel or Tor.** Suricata only sees the tunnel, not what's inside.
- **AnyDesk:** a future version using Encrypted ClientHello would hide the ALPN. A new TLS library would change the fingerprint used for direct connections.
- **BitTorrent:** force encryption on and get peers some other way, so the app never sends a plain DHT message first. Then the machine never gets marked, and the rule for encrypted traffic never kicks in. A SOCKS5 proxy also works, and so does a client whose web seed uses a common HTTPS library like libcurl.
- **Reloading or restarting Suricata** clears the tags and empties the block lists until they're added back. This happened to me once: about 445 MB got through in the minute after a reload.

## 10. Before putting this on 10,000 firewalls

- Test the fingerprints and the encrypted-BitTorrent check against much more normal traffic, and ship them as alert-only first. ALPN and the plain BitTorrent strings are safe to block from day one.
- Keep recordings for every app version and OS, and replay them after every rule change.
- Save the block list somewhere that survives a reload.
- Check how much memory the host and peer tracking uses on big networks, and how much CPU the per-packet checks cost.
- Keep the `[IDENTIFY]` / `[MONITOR]` / `[ENFORCE]` labels. Support teams will need them to explain why something was blocked.

## 11. Answers to the five questions

**1. At what point in the connection does each match happen?**
ALPN, JA4, JA3 and the plain BitTorrent text are all in the first data packet, so a new connection is stopped before anything useful gets through. The encrypted-BitTorrent check needs the reply too, so the key exchange gets through but no file data does. The "known peer" and "known machine" checks depend on earlier connections, so they only work after BitTorrent has shown itself once in plain form. If a connection started before Suricata was running, I can only catch it later or wait for it to reconnect.

**2. What goes wrong if you match on hostname?**
`*.net.anydesk.com` partly resolves to Cloudflare IPs that are shared with other websites, and anyone can put any name in the SNI field. A hostname-only rule could block the wrong site or be fooled easily. That's why I never match on the hostname alone. The ALPN or JA4 has to be there too.

**3. Which app was harder, and why?**
BitTorrent. There's no server to cut, it has four ways to find peers, it uses UDP as well as TCP, its encryption hides everything from the first byte, and it switches to encryption on its own when blocked. AnyDesk always shows a readable first message and depends on its own servers.

**4. What if the vendor changes what you match on?**
I only match the parts that don't change: `anydesk/` without the version number, and the stable part of the JA4. In production I'd run a nightly job that installs the latest version, uses it, and raises an alert if the rules stop firing or the app opens a connection that nothing matches. Three AnyDesk versions (8.1.1, 9.8.4, 9.8.5) already matched without any change.

**5. How would you do this for 500 apps?**
Automate the same steps I did by hand. Run each app in a VM, tag its connections by process name, and automatically pull out candidates (ALPN, SNI, JA4, first bytes, packet sizes and randomness). Check those candidates against a large set of normal traffic, generate rules from templates, and replay all the recordings automatically every time a rule changes.

## Sources

The rules are my own, tested on my own recordings and live traffic. I didn't copy any existing ruleset. I read the Suricata documentation (datasets, xbits, entropy, stream keywords), the MSE description at jwodder.github.io/kbits/posts/bt-encrypt, AnyDesk's firewall documentation, Palo Alto's knowledge base article on blocking BitTorrent, and Fortinet's notes on its BitTorrent IP list. I used Claude (Anthropic) to help with commands, research and writing. I checked every number in the lab myself and can explain every rule.
