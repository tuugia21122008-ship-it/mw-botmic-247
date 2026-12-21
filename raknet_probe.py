import concurrent.futures
import socket
import sys
import time

MAGIC = bytes([0x00, 0xFF, 0xFF, 0x00, 0xFE, 0xFE, 0xFE, 0xFE, 0xFD, 0xFD, 0xFD, 0xFD, 0x12, 0x34, 0x56, 0x78])
ENDPOINTS = [
    ("43.175.225.29", 51005),
    ("43.175.225.29", 51007),
    ("43.174.231.190", 51001),
    ("43.159.102.254", 51005),
    ("43.175.229.167", 51002),
]

def probe_once(ep: tuple[str, int], pad: int) -> bool:
    pkt = bytes([0x05]) + MAGIC + bytes([6]) + bytes(pad)
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.settimeout(1.1)
    try:
        s.connect(ep)
        local_addr = s.getsockname()
        for _ in range(2):
            try:
                t0 = time.perf_counter()
                s.send(pkt)
                data = s.recv(2048)
                rtt_ms = int((time.perf_counter() - t0) * 1000)
                if data and data[0] == 0x06:
                    print(f"RAKNET_OK {ep} src={local_addr[0]} pad={pad} rtt={rtt_ms}ms len={len(data)}", flush=True)
                    return True
            except socket.timeout:
                continue
    except Exception as exc:
        print(f"RAKNET_FAIL {ep} pad={pad}: {exc}", flush=True)
    finally:
        s.close()
    return False

def main() -> int:
    tasks = [(ep, pad) for pad in (1150, 530) for ep in ENDPOINTS]
    ex = concurrent.futures.ThreadPoolExecutor(max_workers=len(tasks))
    try:
        futs = [ex.submit(probe_once, ep, pad) for ep, pad in tasks]
        for f in concurrent.futures.as_completed(futs):
            if f.result():
                ex.shutdown(wait=False, cancel_futures=True)
                return 0
    finally:
        ex.shutdown(wait=False, cancel_futures=True)
    return 1

if __name__ == "__main__":
    raise SystemExit(main())
