import base64
import os
import sys
import urllib.request

CLEAN_EXTRA_OVPN = """
pull-filter ignore "redirect-gateway"
pull-filter ignore "dhcp-option"
pull-filter ignore "block-outside-dns"
route 43.0.0.0 255.0.0.0 vpn_gateway
route 49.51.0.0 255.255.0.0 vpn_gateway
route 101.32.0.0 255.252.0.0 vpn_gateway
route 119.28.0.0 255.254.0.0 vpn_gateway
route 124.156.0.0 255.255.0.0 vpn_gateway
route 129.226.0.0 255.255.0.0 vpn_gateway
route 150.109.0.0 255.255.0.0 vpn_gateway
route 162.62.0.0 255.255.0.0 vpn_gateway
route 170.106.0.0 255.255.0.0 vpn_gateway
data-ciphers AES-128-CBC:AES-256-GCM:AES-128-GCM:CHACHA20-POLY1305
data-ciphers-fallback AES-128-CBC
tls-cipher "DEFAULT:@SECLEVEL=0"
disable-dco
sndbuf 393216
rcvbuf 393216
fast-io
route-delay 1
connect-retry-max 1
connect-timeout 5
"""

URLS = [
    "http://www.vpngate.net/api/iphone/",
    "https://www.vpngate.net/api/iphone/",
]

def main() -> int:
    out_dir = sys.argv[1]
    os.makedirs(out_dir, exist_ok=True)
    raw = ""
    for url in URLS:
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
            raw = urllib.request.urlopen(req, timeout=25).read().decode("utf-8", errors="ignore")
            if len(raw) > 1000:
                break
        except Exception as exc:
            print(f"[!] fetch {url} failed: {exc}")

    cands = []
    for line in raw.splitlines():
        if not line or line.startswith("*") or line.startswith("#") or "," not in line:
            continue
        cols = line.split(",")
        if len(cols) < 15:
            continue
        ip = cols[1].strip()
        # Skip University of Tsukuba academic cluster (219.100.37.x) which firewalls high UDP game ports
        if ip.startswith("219.100.37."):
            continue
        cc = cols[6].strip().upper()
        score = int(cols[2].strip()) if cols[2].strip().isdigit() else 0
        ping_ms = int(cols[3].strip()) if cols[3].strip().isdigit() else 999
        speed_bps = int(cols[4].strip()) if cols[4].strip().isdigit() else 0
        b64 = cols[14].strip()
        if cc in ("SG", "JP", "HK", "TW", "KR", "VN", "TH", "MY", "ID") and b64:
            try:
                cfg = base64.b64decode(b64).decode("utf-8", errors="ignore")
                cleaned_lines = [
                    ln for ln in cfg.splitlines()
                    if not ln.strip().startswith(("redirect-gateway", "cipher ", "data-ciphers"))
                ]
                # From US GitHub runners -> MiniWorld SEA relays, high-bandwidth UDP nodes in SG/JP/KR/HK/TW give lowest RTT.
                is_udp = 0 if "proto udp" in cfg else 1
                slow_pen = 0 if speed_bps >= 20_000_000 else (1 if speed_bps >= 5_000_000 else 2)
                geo_tier = 0 if cc in ("SG", "JP", "HK", "TW", "KR") else (1 if cc == "VN" else 2)
                cands.append((is_udp, slow_pen, geo_tier, ping_ms, -speed_bps, -score, cc, ip, "\n".join(cleaned_lines)))
            except Exception:
                pass

    cands.sort(key=lambda x: (x[0], x[1], x[2], x[3], x[4], x[5]))
    saved = 0
    for idx, (is_udp, slow_pen, geo_tier, ping_ms, neg_spd, neg_sc, cc, ip, cfg) in enumerate(cands[:20]):
        p = os.path.join(out_dir, f"asia_{idx:02d}_{cc}_{ip}.ovpn")
        with open(p, "w", encoding="utf-8") as f:
            f.write(cfg + "\n" + CLEAN_EXTRA_OVPN)
        saved += 1
    print(f"SAVED_OVPN={saved}")
    return 0 if saved > 0 else 1

if __name__ == "__main__":
    raise SystemExit(main())
