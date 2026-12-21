import base64
import concurrent.futures
import os
import re
import socket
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
route 47.52.0.0 255.255.0.0 vpn_gateway
route 47.74.0.0 255.255.0.0 vpn_gateway
route 47.75.0.0 255.255.0.0 vpn_gateway
route 47.89.0.0 255.255.0.0 vpn_gateway
route 47.90.0.0 255.255.0.0 vpn_gateway
route 47.91.0.0 255.255.0.0 vpn_gateway
route 47.106.0.0 255.255.0.0 vpn_gateway
route 47.252.0.0 255.254.0.0 vpn_gateway
route 119.8.0.0 255.255.0.0 vpn_gateway
route 124.243.0.0 255.255.0.0 vpn_gateway
route 128.1.45.0 255.255.255.0 vpn_gateway
route 155.102.59.0 255.255.255.0 vpn_gateway
route 156.59.130.0 255.255.255.0 vpn_gateway
route 164.52.1.0 255.255.255.0 vpn_gateway
data-ciphers AES-128-CBC:AES-256-GCM:AES-128-GCM:CHACHA20-POLY1305
data-ciphers-fallback AES-128-CBC
tls-cipher "DEFAULT:@SECLEVEL=0"
disable-dco
route-delay 2
connect-retry-max 1
connect-timeout 6
"""

URLS = [
    "http://www.vpngate.net/api/iphone/",
    "https://www.vpngate.net/api/iphone/",
]

def _tcp_reachable(ip: str, port: int) -> bool:
    try:
        with socket.create_connection((ip, port), timeout=2.5):
            return True
    except Exception:
        return False

def _extract_remote_port(cfg: str) -> int:
    m = re.search(r"^\s*remote\s+\S+\s+(\d+)", cfg, re.MULTILINE)
    return int(m.group(1)) if m else 0

def main() -> int:
    args = [a.strip() for a in sys.argv[1:] if a.strip()]
    priority_only = "--priority-only" in args
    pos_args = [a for a in args if not a.startswith("--")]
    if not pos_args:
        print("usage: fetch_asia.py <out_dir> [--priority-only]", file=sys.stderr)
        return 2
    out_dir = pos_args[0]
    os.makedirs(out_dir, exist_ok=True)
    raw = ""
    for url in URLS:
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
            with urllib.request.urlopen(req, timeout=25) as resp:
                raw = resp.read().decode("utf-8", errors="ignore")
            if len(raw) > 1000:
                break
        except Exception as exc:
            print(f"[!] fetch {url} failed: {exc}")

    buckets = {
        "vn": [],
        "sghk_udp": [],
        "sghk_tcp": [],
        "jpkr_udp": [],
        "jpkr_tcp": [],
        "sea_udp": [],
        "sea_tcp": [],
    }
    exclude_ips = {
        x.strip() for x in os.environ.get("OVPN_EXCLUDE_IPS", "").split(",") if x.strip()
    }
    ipv4_re = re.compile(r"^\d{1,3}(?:\.\d{1,3}){3}$")
    for line in raw.splitlines():
        if not line or line.startswith("*") or line.startswith("#") or "," not in line:
            continue
        cols = line.split(",")
        if len(cols) < 15:
            continue
        ip = cols[1].strip()
        if not ipv4_re.match(ip):
            continue
        # Skip University of Tsukuba academic cluster (219.100.37.x) which firewalls high UDP game ports
        if ip.startswith("219.100.37.") or ip in exclude_ips:
            continue
        cc = cols[6].strip().upper()
        score = int(cols[2].strip()) if cols[2].strip().isdigit() else 0
        b64 = cols[14].strip()
        if cc in ("VN", "SG", "HK", "TH", "TW", "MY", "ID", "JP", "KR") and b64:
            try:
                cfg = base64.b64decode(b64).decode("utf-8", errors="ignore")
                cleaned_lines = [
                    ln for ln in cfg.splitlines()
                    if not ln.strip().startswith(("redirect-gateway", "cipher ", "data-ciphers"))
                ]
                cleaned_cfg = "\n".join(cleaned_lines)
                is_udp = bool(re.search(r"^\s*proto\s+udp[46]?\b", cfg, re.MULTILINE | re.IGNORECASE))
                port = _extract_remote_port(cfg)
                item = (-score, 0 if is_udp else 1, cc, ip, port, cleaned_cfg)
                if cc == "VN":
                    buckets["vn"].append(item)
                elif cc in ("SG", "HK"):
                    buckets["sghk_udp" if is_udp else "sghk_tcp"].append(item)
                elif cc in ("JP", "KR"):
                    buckets["jpkr_udp" if is_udp else "jpkr_tcp"].append(item)
                else:
                    buckets["sea_udp" if is_udp else "sea_tcp"].append(item)
            except Exception:
                pass

    for b in buckets.values():
        b.sort()

    # Pre-check TCP candidates in parallel (~2s) so dead/firewalled TCP nodes are dropped before OpenVPN tries them.
    vn_tcp = [it for it in buckets["vn"] if it[1] == 1]
    tcp_all = vn_tcp[:12] + buckets["sghk_tcp"][:12]
    if not priority_only:
        tcp_all += buckets["sea_tcp"][:16] + buckets["jpkr_tcp"][:20]
    live_tcp_eps = set()
    if tcp_all:
        with concurrent.futures.ThreadPoolExecutor(max_workers=32) as ex:
            fmap = {ex.submit(_tcp_reachable, it[3], it[4]): (it[3], it[4]) for it in tcp_all if it[4] > 0}
            for f, ep in fmap.items():
                try:
                    if f.result():
                        live_tcp_eps.add(ep)
                except Exception:
                    pass

    live_vn = [it for it in buckets["vn"] if it[1] == 0 or (it[3], it[4]) in live_tcp_eps]
    live_sghk_tcp = [it for it in buckets["sghk_tcp"] if (it[3], it[4]) in live_tcp_eps]
    live_jpkr_tcp = [it for it in buckets["jpkr_tcp"] if (it[3], it[4]) in live_tcp_eps]
    live_sea_tcp = [it for it in buckets["sea_tcp"] if (it[3], it[4]) in live_tcp_eps]

    # Priority: VN -> SG/HK -> SEA UDP (TH/ID/MY/TW) -> JP/KR UDP -> SEA TCP -> JP/KR live TCP.
    selected = []
    seen_ip = set()
    def take(lst, limit):
        n = 0
        for it in lst:
            if it[3] in seen_ip:
                continue
            seen_ip.add(it[3])
            selected.append(it)
            n += 1
            if n >= limit:
                break

    take(live_vn, 12)
    take(buckets["sghk_udp"], 6)
    take(live_sghk_tcp, 6)
    priority_count = len(selected)
    if not priority_only:
        take(buckets["sea_udp"], 8)
        take(buckets["jpkr_udp"], 6)
        take(live_sea_tcp, 6)
        take(live_jpkr_tcp, 8)
        if len(selected) < 32:
            take(buckets["sea_udp"] + buckets["jpkr_udp"] + live_sea_tcp + live_jpkr_tcp, 32 - len(selected))

    auth_path = os.path.join(out_dir, "vpngate_auth.txt")
    with open(auth_path, "w", encoding="ascii") as af:
        af.write("vpn\nvpn\n")
    auth_line = f'auth-user-pass "{auth_path.replace(chr(92), "/")}"\n'
    saved = 0
    for idx, (_ns, proto_i, cc, ip, _port, cfg) in enumerate(selected[:48]):
        proto_tag = "udp" if proto_i == 0 else "tcp"
        p = os.path.join(out_dir, f"asia_{idx:02d}_{cc}_{proto_tag}_{ip}.ovpn")
        with open(p, "w", encoding="utf-8") as f:
            f.write(cfg + "\n" + auth_line + CLEAN_EXTRA_OVPN)
        saved += 1
    print(f"SAVED_OVPN={saved} PRIORITY_COUNT={priority_count} (vn={len(live_vn)} sghk={len(buckets['sghk_udp']) + len(live_sghk_tcp)} live_tcp={len(live_tcp_eps)})")
    return 0 if saved > 0 else 1

if __name__ == "__main__":
    raise SystemExit(main())
