import base64
import os
import sys
import urllib.request

EXTRA_OVPN = """
pull-filter ignore "redirect-gateway"
pull-filter ignore "dhcp-option"
pull-filter ignore "block-outside-dns"
route-nopull
route 43.0.0.0 255.0.0.0 vpn_gateway
route 49.51.0.0 255.255.0.0 vpn_gateway
route 101.32.0.0 255.252.0.0 vpn_gateway
route 119.28.0.0 255.254.0.0 vpn_gateway
route 129.226.0.0 255.255.0.0 vpn_gateway
route 150.109.0.0 255.255.0.0 vpn_gateway
route 170.106.0.0 255.255.0.0 vpn_gateway
data-ciphers AES-128-CBC:AES-256-GCM:AES-128-GCM:CHACHA20-POLY1305
data-ciphers-fallback AES-128-CBC
tls-cipher "DEFAULT:@SECLEVEL=0"
connect-retry-max 1
connect-timeout 8
"""

# Note: do NOT combine route-nopull with vpn_gateway; use pull-filter ignore "redirect-gateway" alone so PUSH_REPLY route-gateway is preserved!
CLEAN_EXTRA_OVPN = """
pull-filter ignore "redirect-gateway"
pull-filter ignore "dhcp-option"
pull-filter ignore "block-outside-dns"
route 43.0.0.0 255.0.0.0 vpn_gateway
route 49.51.0.0 255.255.0.0 vpn_gateway
route 101.32.0.0 255.252.0.0 vpn_gateway
route 119.28.0.0 255.254.0.0 vpn_gateway
route 129.226.0.0 255.255.0.0 vpn_gateway
route 150.109.0.0 255.255.0.0 vpn_gateway
route 170.106.0.0 255.255.0.0 vpn_gateway
data-ciphers AES-128-CBC:AES-256-GCM:AES-128-GCM:CHACHA20-POLY1305
data-ciphers-fallback AES-128-CBC
tls-cipher "DEFAULT:@SECLEVEL=0"
connect-retry-max 1
connect-timeout 8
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
        cc = cols[6].strip().upper()
        score = int(cols[2]) if cols[2].strip().isdigit() else 0
        b64 = cols[14].strip()
        if cc in ("JP", "KR", "SG", "VN", "TH", "TW", "HK") and b64:
            try:
                cfg = base64.b64decode(b64).decode("utf-8", errors="ignore")
                # Strip deprecated cipher / redirect-gateway lines so OpenVPN 2.7 accepts the config cleanly
                cleaned_lines = [
                    ln for ln in cfg.splitlines()
                    if not ln.strip().startswith(("redirect-gateway", "cipher ", "data-ciphers"))
                ]
                proto_bonus = 100000000 if "proto udp" in cfg else 0
                cands.append((score + proto_bonus, cc, cols[1].strip(), "\n".join(cleaned_lines)))
            except Exception:
                pass

    cands.sort(key=lambda x: x[0], reverse=True)
    saved = 0
    for idx, (sc, cc, ip, cfg) in enumerate(cands[:12]):
        p = os.path.join(out_dir, f"asia_{idx:02d}_{cc}_{ip}.ovpn")
        with open(p, "w", encoding="utf-8") as f:
            f.write(cfg + "\n" + CLEAN_EXTRA_OVPN)
        saved += 1
    print(f"SAVED_OVPN={saved}")
    return 0 if saved > 0 else 1

if __name__ == "__main__":
    raise SystemExit(main())
