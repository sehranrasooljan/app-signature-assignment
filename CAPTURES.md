# D2: Packet captures and where the indicators are

Open the captures in Wireshark, then use the frame numbers (`Go → Go to Packet`) or the display filters below. Times are those of the lab clock.

## AnyDesk

| Claim | File | Frames / filter |
|---|---|---|
| Working sessions before blocking (Windows 9.8.4) | `AD1_win984_relay_and_direct_before.pcapng` | **161**: relay ClientHello with ALPN `anydesk/9.8.4/windows`. **184**: direct ClientHello to TCP 7070 (no SNI or ALPN), JA3 `c216e752…`. About 14 MB of session follows on 7070. |
| Direct session, reverse direction | `AD2_win984_direct_reverse_before.pcapng` | **31**: direct ClientHello (other PC → my PC:7070) |
| Session through the relay | `AD3_win984_relay_before.pcapng` | **112**: relay ClientHello, ALPN `anydesk/…` |
| **Live session working, then failing with the rules active (Windows 9.8.5)** | `AD4_win985_live_session_before_and_blocked.pcap` | **1162**: relay hello (ALPN `anydesk/9.8.5/windows`). **3731**: direct hello to the other PC on 7070. Session data flows on `tcp.port==64049`. Enforcement went on at 02:21:25. **10283**: first retransmission from the VM (02:21:27.3): the VM's packets are now dropped. **11808, 11990, 12035, 12232, 12283, 12966, 13047**: reconnect ClientHellos on 443 and 6568, none answered. |
| Linux client 8.1.1 (same indicators) | `AD6_linux811_relay_before.pcap` | **22, 54**: relay ClientHellos with ALPN `anydesk/8.1.1/linux`. Frames 256–3693 (`tcp.port==7070`): parallel direct-connection probes to the peer's addresses. |
| LAN discovery format | `AD5_lan_discovery.pcap` | `udp.dstport in {50001 50002 50003}`: 2,445-byte announcements to 239.255.102.18, plus unicast replies |

Filters: `tls.handshake.extensions_alpn_str contains "anydesk"` · `tls.handshake.ja4 contains "_e8f1e7e78f70_1f22a2ca17c4"` · `tls.handshake.ja3 == "c216e752cae6f8755fd27f561d031636"`

## BitTorrent (qBittorrent 5.3.0)

| Claim | File | Frames / filter |
|---|---|---|
| **Torrent transferring before blocking** | `BT1_qbit_transferring_before_10s.pcap` (a 10 s window of the 2-minute baseline, captured with snaplen 512) | **1, 10**: peer-wire handshakes (`bittorrent.protocol.name`). **2**: DHT. **892**: LSD. **223**: uTP SYN from port 28384. Many MB of peer data in 10 s (`Statistics → Conversations`). |
| Every indicator, extracted from the full baseline | `BT2_qbit_indicator_extract.pcap` | **1, 2**: DHT query/response. **34**: LSD `BT-SEARCH`. **53**: uTP SYN. **68**: tracker SYN to port 6969, never answered. **9615**: plain handshake, peer ID `-qB5300-`. **10503, 10514, 10531**: first MSE messages (96–608 random bytes, no plaintext) |
| Route switch: with plain routes blocked, the client moved to MSE encryption | `BT4_route_switch_to_encryption.pcap` | **frames 1, 5**: random-looking MSE payload. `Statistics → Protocol Hierarchy` shows the bulk as TCP "data" with no BitTorrent strings |
| **Torrent failing with the final rules active** | `BT3_qbit_enforced_failing.pcap` (25 s while enforced) | only **686 packets / 254 KB in 25 s**: SYNs, handshakes and DHT queries with no data returned. The same link carried several MB/s before blocking. |
| Final run: web seed cut, browser download untouched (Suricata records, full packets) | `BT5_final_run_flows_edge_vs_webseed.jsonl`, `BT5_final_run_fastlog.txt` | Enforcement on 05:13:02, off 05:14:44. The Edge flow to 194.71.11.166 carried 783 MB with `"tagged": false`. The qBittorrent web-seed flows to 194.71.11.138 were tagged; the one live at 05:13:02 was cut at 05:13:33, and the retries during enforcement delivered 0 bytes. |

Filters: `bittorrent.protocol.name` · `bt-dht` · `lsd` · `udp.srcport==28384` · `tcp.port==6969`
