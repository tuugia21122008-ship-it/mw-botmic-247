import socket
import sys

MAGIC = bytes([0x00, 0xFF, 0xFF, 0x00, 0xFE, 0xFE, 0xFE, 0xFE, 0xFD, 0xFD, 0xFD, 0xFD, 0x12, 0x34, 0x56, 0x78])
PKT = bytes([0x05]) + MAGIC + bytes([6]) + bytes(1150)

def main() -> int:
    for ep in [("43.175.225.29", 51007), ("43.174.231.190", 51001)]:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.settimeout(2.2)
        try:
            s.sendto(PKT, ep)
            data, _ = s.recvfrom(2048)
            if data and data[0] == 0x06:
                print(f"RAKNET_OK {ep} len={len(data)}")
                return 0
        except Exception as exc:
            print(f"RAKNET_FAIL {ep}: {exc}")
        finally:
            s.close()
    return 1

if __name__ == "__main__":
    raise SystemExit(main())
