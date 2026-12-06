# Write-up: Application Signature Engineer Assignment

Sehran Rasool Jan

**Applications:** AnyDesk (remote access) and BitTorrent, using the **qBittorrent 5.3.0** client. I chose AnyDesk because it is the brief's first choice, installs on every platform in my lab, and uses more than one transport (relay, fallback ports, direct peer-to-peer, LAN discovery). qBittorrent is a mainstream client built on libtorrent, and it was legally tested with official Debian ISO torrents. **Lab:** a Windows 11 VM whose only network path is a Kali Linux gateway. Suricata 8.0.8 runs there inline (iptables → NFQUEUE), so every packet gets an accept or drop verdict. Rules are in `rules/`, captures and frame pointers in `captures/` and `CAPTURES.md`, and deployment in `README.md`.

**Design shared by both rule sets.** Identification rules always run and tag a connection (a flowbit). A small set of enforce rules drops tagged traffic, in both directions, only for clients listed in a per-application runtime dataset (`anydesk_enforce`, `bittorrent_enforce`). Enforcement is switched on with `suricatasc -c "dataset-add …"`. Nothing is reloaded, so connections that are already running keep their tag and are cut (R5). The dataset holds the *client's* address, which scopes the policy. What gets dropped is decided only by the application indicator. No rule contains a destination IP, range, ASN or bare port.

## 1. How I found the indicators

**AnyDesk.** I recorded three working Windows 9.8.4 sessions: one through the relay, and one direct session in each direction. Using the protocol hierarchy and conversation statistics, I found that the session payload was always TLS, either on TCP 443 to AnyDesk relays or on TCP 7070 for direct sessions. I then extracted every TLS ClientHello in the captures (about 60, from Edge, Office, Windows Update and AnyDesk) and compared SNI, ALPN, JA3 and JA4 side by side.
- **Rejected:**
  - the SNI `relay-*.net.anydesk.com`, which is a hostname (fails R3), rotates between sessions, and is absent on direct connections
  - server IPs, more than ten across four providers
  - ports: 443, 80, 6568, 7070 and random hole-punched ports
  - certificate names, which TLS 1.3 encrypts
  - mutual-TLS record sizes, too weak and version-fragile
- **Kept:**
  - the **ALPN value `anydesk/<version>/<os>`**, where the application announces itself
  - the **JA4 fingerprint parts b and c** (`_e8f1e7e78f70_1f22a2ca17c4`), which stayed identical on every route, including direct connections that carry no ALPN or SNI
  - the **JA3 of the direct ClientHello** (`c216e752cae6f8755fd27f561d031636`)
- **LAN discovery:** I later decoded AnyDesk's discovery datagrams (UDP 50001–50003 to 239.255.102.18). Both clients I captured use a fixed header: byte 0 is `0x42`, bytes 9–11 are zero, and bytes 17–20 are `59 e9 00 03`.

**BitTorrent.** I recorded two minutes of qBittorrent downloading on the gateway and classified every flow.
- **Plain peer wire:** it starts with `\x13BitTorrent protocol`, and the peer ID reveals the client (`-qB5300-`).
- **uTP:** UDP from the client's port 28384, carrying 10–25 MB per flow.
- **DHT:** bencoded `d1:ad2:id20:…1:y1:q` queries.
- **LSD:** multicast `BT-SEARCH * HTTP/1.1`.
- **The tracker:** it never answered, yet the download still worked, which shows that blocking a tracker or a website does nothing.
- **18 connections with no plaintext:** this is Message Stream Encryption (MSE).

Live testing revealed two more routes that a passive capture never showed: encrypted reconnection to peers the client already knew, and an **HTTPS web seed** (pieces fetched from Debian's mirror).
- **Rejected:**
  - port 28384, which a user can change
  - "unknown protocol on this host", which would cut that host's unknown-protocol games and VPNs
  - every IP list
- **Kept:** the plaintext protocol strings; the MSE handshake *shape*; a memory of hosts and peer pairs that were already identified; and qBittorrent's own TLS fingerprint for the web seed.

## 2. Each indicator and its cost

| Indicator (rules) | What else carries it |
|---|---|
| ALPN `anydesk/` (1000001) | Essentially nothing. A white-label AnyDesk build would match, which an administrator would want anyway. |
| JA4 b+c and JA3 (1000002/3) | Any software built with the same TLS library *and* the same cipher and extension configuration. It is unique among my ~60 hellos, but that is a small corpus, so this is the highest-cost AnyDesk indicator. |
| Discovery header (1000007/8) | Very low (about 64 fixed bits), but verified on only two clients. |
| BitTorrent handshake, DHT, LSD, tracker strings (200000001–007) | Only BitTorrent-family software: other clients, and seedbox tools. |
| MSE shape + "host seen doing BitTorrent" (200000010–013) | An obfuscated protocol with the same opening shape, such as Tor obfs4 or some obfuscating proxies, but only on a host that also runs BitTorrent. Hosts never seen doing plain BitTorrent are never affected. |
| Learned peer pair, 1 h (200000014/015) | A peer IP that also serves something the same user needs (a seedbox hosting a website, a large carrier-grade NAT address) is blocked for that one host for up to an hour. |
| libtorrent TLS JA4 for the web seed (200000016) | Other software with a default-OpenSSL client and no ALPN, on a BitTorrent host. A browser fetching the same file is not affected: Edge's fingerprint differs. |

Zero BitTorrent or AnyDesk alerts fired when I replayed all my non-target traffic (Windows, Office, browser, QUIC, DNS). Windows Delivery Optimization, Microsoft's own peer-to-peer update service and the closest structural look-alike, was not flagged. Neither was a large browser download running throughout the BitTorrent demonstration (783 MB of Debian ISO from the same mirror network, untouched while qBittorrent was blocked).

## 3. How the two applications differed

AnyDesk is **centralised and always TLS**. Its own servers broker every session and swap the peers' addresses, and every connection opens with a readable ClientHello. A single first-packet fingerprint therefore covers every route, and cutting the control channel also prevents the peers from finding each other. BitTorrent is **decentralised**: it has four independent peer-discovery mechanisms, two transports, and optional encryption that removes all plaintext from byte zero. When I blocked its plain routes, it waited about six minutes and then re-dialled its 491 known peers with MSE, and 104 MB leaked in 15 seconds. Closing that took state carried *across* connections (xbits on the host and on the peer pair) and a statistical test (sizes and entropy) rather than a signature.

**What transferred:**
- the identify → tag → dataset-enforce architecture
- inbound plus outbound drops
- the monitor/enforce logging
- finding leaks by capturing during enforcement and ranking flows by bytes
- JA4, which transferred only to qBittorrent's web seed

**What did not transfer:** a single first-packet indicator that covers everything.

## 4. R4: closing every route, and how I know

**AnyDesk:** relay and control (443), fallback rotation, direct 7070, direct through NAT on random ports, and LAN discovery.
- Under enforcement, the client rotated to a new server *and* port roughly every 30 s (443, 80 and 6568 across six or more servers), and every attempt was dropped by the ALPN and JA4 rules.
- Direct-by-IP sessions, which skip AnyDesk's servers, were dropped by the JA4 and JA3 rules.
- I attributed flows to the process (`ss -tnp` → `users:(("anydesk",…))`) and kept blocking and watching until every AnyDesk-owned flow hit a rule and the client only cycled through routes already covered.

**BitTorrent:** plain TCP, uTP, DHT, LSD, trackers, MSE, known peers and the web seed.
- I found routes by measurement rather than guesswork: with enforcement on, a 15–20 s full capture on the gateway, flows ranked by bytes, and every large flow checked against the logs. Each leak became a rule.
- The loop ended when a 60-second window delivered **5 KB** to the client (unenforced it carried hundreds of MB per minute), and qBittorrent showed **0 peers and DHT 0 nodes**. It stayed stalled for about eight hours.

**Untested:** AnyDesk's HTTP-proxy (CONNECT) mode, and BitTorrent clients other than qBittorrent.

## 5. How I would bypass my own rules

- **Tunnel either application** (a VPN, SSH port-forwarding, Tor). Suricata then sees only the tunnel, and a separate tunnel policy is needed.
- **AnyDesk:**
  - a release using Encrypted ClientHello would hide the ALPN
  - a new TLS library or cipher list would change JA3/JA4, blinding the direct-route rules
  - proxy mode is untested
- **BitTorrent:**
  - set encryption to "required" and feed the client peers out-of-band, so it never speaks plain DHT or PEX first. The host mark and the learned peer pairs are then never created, and only the MSE-shape rule would remain, gated by a mark that never gets set.
  - route the client through a SOCKS5 proxy
  - use a client whose web-seed HTTPS comes from a common library (for example libcurl), whose fingerprint matches ordinary downloaders
- **Reloading or restarting Suricata** clears tags and empties the enforce datasets, which opens a window until the policy is re-applied. I hit this myself: about 445 MB passed in the minute after one reload.

## 6. Before shipping to 10,000 appliances

- Replay every fingerprint and heuristic (JA4/JA3, MSE shape, libtorrent JA4) against a large benign corpus, and ship those as *alert* first. ALPN and the plaintext BitTorrent strings remain the blocking anchors.
- Keep a client-version matrix (Windows, macOS, Linux, mobile) with regression captures in CI.
- Persist the policy: the enforce dataset is runtime state and must survive reloads. Use a state file, or the product's policy engine.
- Size the host and IP-pair tables for networks with thousands of peers, and measure the throughput cost of the per-packet flowbit and dataset checks.
- Keep readable `[IDENTIFY]` / `[MONITOR]` / `[ENFORCE]` log messages and per-rule metadata for support triage.

## 7. Answers to the questions in §6

1. **When each indicator becomes available.**
   - AnyDesk ALPN, JA4 and JA3, and the BitTorrent handshake, DHT, LSD and tracker strings, all appear in the **first payload packet** of a flow. New connections are therefore **prevented**: nothing of the session or the file transfer passes.
   - The MSE shape needs the **responder's first message**, so the 96–608-byte key exchange passes, but the flow is cut before any encrypted data.
   - Host and peer-pair memory comes from **earlier flows**. It prevents future connections only after one plaintext exchange has been seen. If a flow started before Suricata was watching, I can only detect it after the fact, or wait for a reconnect.
   - Running sessions die because enforcement is a data change that keeps the existing tags.
2. **Hostname precision failure.** `*.net.anydesk.com` resolved partly to Cloudflare anycast addresses shared with unrelated sites, and SNI can be set freely or domain-fronted, so a hostname rule could hit an unrelated service or a proxy that only touches the name. I eliminate this by never matching a hostname alone: the ALPN or the JA4 must be present in the same flow.
3. **BitTorrent is harder.**
   - Its discovery does not depend on any server the firewall can recognise (DHT, PEX, LSD).
   - It carries data over UDP as well as TCP.
   - MSE makes the stream look random from byte zero.
   - It actively falls back from plain to encrypted connections when blocked.

   AnyDesk always exposes a readable ClientHello and depends on its own control servers to connect peers.
4. **Finding out about a vendor update before a customer does:** match only the stable parts (`anydesk/` without the version; JA4 parts b+c without part a). A nightly job installs the newest client in a VM, runs a scripted session or download, replays it through the rules, and alerts when expected SIDs stop firing, or when the client's process opens flows that hit no rule. My rules already survived three AnyDesk versions (9.8.4, 9.8.5, 8.1.1) unchanged.
5. **Making the 500th application cheap:**
   - a capture harness: a VM plus a scripted run of the application, with process-to-flow labelling
   - automatic extraction of candidate indicators per flow (ALPN, SNI, JA4 a/b/c, first bytes, size and entropy shape)
   - uniqueness scoring against a benign corpus
   - rules generated from templates (identify plus tag, with shared monitor and enforce rules keyed on a per-application dataset)
   - CI that replays every application's captures and the benign corpus on every change

## 8. Sources and assistance

All rules are my own and were verified on my captures and live traffic. No public ruleset was copied.

**References:**
- Suricata documentation: datasets, xbits, the entropy keyword, flow and stream keywords
- the MSE specification write-up at jwodder.github.io/kbits/posts/bt-encrypt
- AnyDesk's firewall documentation, for the discovery ports
- Palo Alto Networks' knowledge-base article on blocking BitTorrent (it denies unknown-tcp and unknown-udp)
- Fortinet community notes on its BitTorrent IP table (`exp_bt`)

**AI assistance:** I used an AI assistant (Claude, by Anthropic) for analysis commands, research and drafting. I reproduced every value in my lab and can explain any line.
