"""
Discord Voice WASAPI Loopback Bridge for mw_bot_cpp (?botmic -> Gaming voice channel).
Captures Windows default speaker loopback via PyAudioWPatch and streams 48kHz stereo PCM
into the target Discord voice channel using discord.py[voice] + davey.
"""
import argparse
import asyncio
import audioop
import collections
import ctypes
import json
import logging
import os
import signal
import struct
import subprocess
import sys
import threading
import time

import davey
import discord
import nacl.secret
import pyaudiowpatch as pyaudio

try:
    import pywintypes
    import win32file
    import win32pipe
except Exception:
    pywintypes = None
    win32file = None
    win32pipe = None

try:
    _kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    _kernel32.CancelIoEx.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
    _kernel32.CancelIoEx.restype = ctypes.c_int
    _kernel32_cancel_io_ex = _kernel32.CancelIoEx
except Exception:
    _kernel32_cancel_io_ex = None

BASE_DIR = os.path.dirname(os.path.abspath(__file__))
LOG_PATH = os.path.join(BASE_DIR, "voice_bridge.log")
STOP_FILE_DEFAULT = os.path.join(BASE_DIR, "mw_voice_bridge.stop")
TALK_STATE_PATH = os.path.join(BASE_DIR, "mw_voice_talk.json")
FRAME_BYTES = 3840  # 20ms @ 48000Hz, 2ch, 16-bit PCM
SILENCE_FRAME = b"\x00" * FRAME_BYTES


def log(msg: str) -> None:
    ts = time.strftime("%H:%M:%S")
    line = f"[{ts}] {msg}"
    try:
        print(line, flush=True)
    except Exception:
        pass
    try:
        with open(LOG_PATH, "a", encoding="utf-8") as f:
            f.write(line + "\n")
    except Exception:
        pass


def resolve_default_voice_channel() -> int:
    try:
        with open(os.path.join(BASE_DIR, "mw_channels.json"), "r", encoding="utf-8") as f:
            cfg = json.load(f)
        cid = str(cfg.get("channels", {}).get("voice_chat", "")).strip()
        if cid.isdigit():
            return int(cid)
    except Exception:
        pass
    return 1583110216487018571  # Voice channel


def get_mw_voice_pids() -> tuple[int, ...] | None:
    try:
        out = subprocess.check_output(
            ["tasklist", "/FI", "IMAGENAME eq mw_voice.exe", "/FO", "CSV", "/NH"],
            creationflags=0x08000000,
            timeout=3,
        ).decode("utf-8", errors="ignore")
        pids = []
        for raw_ln in out.splitlines():
            ln = raw_ln.strip()
            if not ln or "mw_voice.exe" not in ln.lower():
                continue
            parts = [p.strip().strip('"') for p in ln.split(",")]
            if len(parts) >= 2 and parts[1].isdigit():
                pids.append(int(parts[1]))
        return tuple(sorted(pids))
    except Exception:
        return None


def is_mw_voice_running() -> bool:
    pids = get_mw_voice_pids()
    if pids is None:
        return True
    return len(pids) > 0


class NamedPipePcmSource(discord.AudioSource):
    """Pipe server that receives 48kHz stereo int16 PCM batches from mw_voice.exe --listen-pipe.

    mw_voice.exe taps its own YouMe render stream in-process and writes audio to
    \\\\.\\pipe\\<pipe_name>; this bridge hosts the server end and feeds Discord.
    """

    def __init__(self, pipe_name: str) -> None:
        if not pipe_name:
            raise RuntimeError("NamedPipePcmSource requires a pipe name")
        if win32pipe is None or win32file is None or pywintypes is None:
            raise RuntimeError("pywin32 is required for named-pipe audio capture")
        self._pipe_name = pipe_name
        self._pipe_path = r"\\.\pipe" + "\\" + pipe_name
        self._buf = bytearray()
        self._frames: collections.deque[bytes] = collections.deque(maxlen=25)
        self._lock = threading.Lock()
        self._closed = False
        self._rate_state = None
        self._frames_emitted = 0
        self._non_silent_frames = 0
        self._recent_max_rms = 0
        self._cb_count = 0
        self._last_cb_ts = time.monotonic()
        self._priming = True
        self._prime_waits = 0
        self._underruns = 0
        self._connected = False
        self._ever_connected = False
        self._conn_epoch = 0
        self._rx_bytes = 0
        self._handle = None
        self._handle_lock = threading.Lock()
        self._stop_evt = threading.Event()
        self._thread = threading.Thread(target=self._reader_loop, name="mw-pcm-pipe", daemon=True)
        self._thread.start()
        log(f"[audio] Named pipe PCM server listening on {self._pipe_path}")

    def _cancel_handle_io(self) -> None:
        if _kernel32_cancel_io_ex is None:
            return
        with self._handle_lock:
            h = self._handle
        if h is None:
            return
        try:
            _kernel32_cancel_io_ex(int(h), None)
        except Exception:
            pass

    def _close_handle(self) -> None:
        with self._handle_lock:
            h = self._handle
            self._handle = None
        if h is not None:
            try:
                win32pipe.DisconnectNamedPipe(h)
            except Exception:
                pass
            try:
                win32file.CloseHandle(h)
            except Exception:
                pass

    def _reader_loop(self) -> None:
        while not self._closed and not self._stop_evt.is_set():
            try:
                h = win32pipe.CreateNamedPipe(
                    self._pipe_path,
                    win32pipe.PIPE_ACCESS_INBOUND,
                    win32pipe.PIPE_TYPE_BYTE | win32pipe.PIPE_READMODE_BYTE | win32pipe.PIPE_WAIT,
                    1,
                    0,
                    65536,
                    0,
                    None,
                )
            except Exception as exc:
                if not self._closed:
                    log(f"[audio] CreateNamedPipe failed ({exc}); retry in 0.5s")
                self._stop_evt.wait(0.5)
                continue
            with self._handle_lock:
                if self._closed:
                    try:
                        win32file.CloseHandle(h)
                    except Exception:
                        pass
                    break
                self._handle = h
            try:
                try:
                    win32pipe.ConnectNamedPipe(h, None)
                except pywintypes.error as cerr:
                    if getattr(cerr, "winerror", None) != 535:  # ERROR_PIPE_CONNECTED
                        if self._closed:
                            break
                        raise
                if self._closed:
                    break
                with self._lock:
                    self._connected = True
                    self._ever_connected = True
                    self._conn_epoch += 1
                    epoch = self._conn_epoch
                log(f"[audio] PCM pipe connected (pipe={self._pipe_name}, epoch={epoch})")
                while not self._closed:
                    try:
                        _rc, data = win32file.ReadFile(h, 16384)
                    except pywintypes.error as rerr:
                        if not self._closed:
                            winerr = getattr(rerr, "winerror", None)
                            if winerr in (109, 232, 233):  # broken pipe / closing / not connected
                                log(f"[audio] PCM pipe disconnected (err={winerr}) -> waiting for writer")
                            else:
                                log(f"[audio] PCM pipe read error ({rerr}) -> waiting for writer")
                        break
                    if not data:
                        if not self._closed:
                            log("[audio] PCM pipe EOF -> waiting for writer")
                        break
                    self._on_pcm_bytes(bytes(data))
            except Exception as exc:
                if not self._closed:
                    log(f"[audio] PCM pipe session error: {exc}")
            finally:
                with self._lock:
                    self._connected = False
                self._close_handle()
                self._stop_evt.wait(0.2)

    def _on_pcm_bytes(self, data: bytes) -> None:
        n = len(data) & ~1
        if n <= 0:
            return
        pcm = data[:n]
        now = time.monotonic()
        with self._lock:
            self._cb_count += 1
            self._last_cb_ts = now
            self._rx_bytes += n
            self._buf.extend(pcm)
            while len(self._buf) >= FRAME_BYTES:
                self._frames.append(bytes(self._buf[:FRAME_BYTES]))
                del self._buf[:FRAME_BYTES]
            if len(self._buf) > FRAME_BYTES * 8:
                del self._buf[:-FRAME_BYTES]

    def reset_jitter_buffer(self) -> None:
        with self._lock:
            self._frames.clear()
            self._buf.clear()
            self._rate_state = None
            self._priming = True
            self._prime_waits = 0
            self._underruns = 0

    def read(self) -> bytes:
        if self._closed:
            return b""
        self._frames_emitted += 1
        fr = None
        with self._lock:
            while len(self._frames) > 10:
                self._frames.popleft()
            if self._priming:
                if len(self._frames) >= 3 or (self._frames and self._prime_waits >= 4):
                    self._priming = False
                    self._prime_waits = 0
                    fr = self._frames.popleft()
                else:
                    if self._frames:
                        self._prime_waits += 1
                    else:
                        self._prime_waits = 0
            else:
                if self._frames:
                    fr = self._frames.popleft()
                else:
                    self._underruns += 1
                    self._priming = True
                    self._prime_waits = 0
        if fr is not None:
            rms = audioop.rms(fr, 2)
            if rms > 20:
                self._non_silent_frames += 1
            if rms > self._recent_max_rms:
                self._recent_max_rms = rms
            return fr
        return SILENCE_FRAME

    def is_opus(self) -> bool:
        return False

    def is_connected(self) -> bool:
        return (not self._closed) and self._connected

    def is_reader_alive(self) -> bool:
        return (not self._closed) and self._thread.is_alive()

    def is_stream_active(self) -> bool:
        return self.is_connected() and self._thread.is_alive()

    def cleanup(self) -> None:
        if self._closed:
            return
        self._closed = True
        self._stop_evt.set()
        # Cancel any pending ConnectNamedPipe/ReadFile before joining so cleanup
        # never blocks the event loop while mw_voice.exe still holds the pipe.
        self._cancel_handle_io()
        try:
            self._thread.join(timeout=1.5)
        except Exception:
            pass
        if self._thread.is_alive():
            log("[audio] PCM pipe reader thread did not exit within 1.5s")
        else:
            self._close_handle()
        log(f"[audio] Closed PCM pipe source (frames_emitted={self._frames_emitted}, rx_bytes={self._rx_bytes})")


class WasapiLoopbackSource(discord.AudioSource):
    """Thread-safe Windows WASAPI loopback AudioSource emitting 20ms 48kHz stereo PCM frames."""

    def __init__(self) -> None:
        self._pa = pyaudio.PyAudio()
        self._buf = bytearray()
        self._frames: collections.deque[bytes] = collections.deque(maxlen=25)
        self._lock = threading.Lock()
        self._closed = False
        self._rate_state = None
        self._stream = None
        self._frames_emitted = 0
        self._non_silent_frames = 0
        self._recent_max_rms = 0
        self._cb_count = 0
        self._last_cb_ts = time.monotonic()
        self._priming = True
        self._prime_waits = 0
        self._underruns = 0

        candidates = []
        seen_idx = set()

        def add_cand(dev_info):
            if not dev_info:
                return
            idx = int(dev_info.get("index", -1))
            if idx >= 0 and idx not in seen_idx:
                seen_idx.add(idx)
                candidates.append(dev_info)

        # Fail-closed feedback guard: accept ONLY a VB-Audio virtual cable loopback.
        # Never fall back to the default speakers/headset loopback, which would capture
        # Discord monitor output and re-inject it into the voice channel.
        def is_virtual_cable(name: str) -> bool:
            nm = name.lower()
            if "hi-fi" in nm or "hifi" in nm:
                return False
            return ("cable" in nm and "input" in nm) or "vb-audio" in nm or "virtual cable" in nm

        # 1) Virtual cable WASAPI loopback ('CABLE Input (VB-Audio Virtual Cable) [Loopback]'), NEVER Hi-Fi Cable (Cable 2).
        try:
            for cand in self._pa.get_loopback_device_info_generator():
                nm = str(cand.get("name", ""))
                if is_virtual_cable(nm):
                    add_cand(cand)
        except Exception:
            pass

        # 2) Fallback: VB-Cable recording pin ('CABLE Output', not Hi-Fi), still a virtual cable only.
        try:
            for i in range(self._pa.get_device_count()):
                info = self._pa.get_device_info_by_index(i)
                if int(info.get("maxInputChannels", 0)) > 0:
                    nm = str(info.get("name", ""))
                    if is_virtual_cable(nm) and "output" in nm.lower():
                        add_cand(info)
        except Exception:
            pass

        if not candidates:
            self._pa.terminate()
            raise RuntimeError("No virtual audio cable (VB-Audio CABLE Input) found; refusing speaker loopback (feedback guard)")

        opened = False
        last_open_err = None
        for loopback in candidates:
            src_rate = int(round(loopback.get("defaultSampleRate", 48000)))
            src_ch = max(1, min(2, int(loopback.get("maxInputChannels", 2))))
            dev_idx = int(loopback["index"])
            dev_name = str(loopback.get("name", "default"))
            log(f"[audio] Trying device: idx={dev_idx} name='{dev_name}' rate={src_rate} ch={src_ch}")
            rates = [src_rate] + [r for r in (48000, 44100) if r != src_rate]
            chs = [src_ch] + [c for c in (2, 1) if c != src_ch]
            for try_rate in rates:
                for try_ch in chs:
                    try:
                        fpb = max(256, int(try_rate * 0.02))
                        self._stream = self._pa.open(
                            format=pyaudio.paInt16,
                            channels=try_ch,
                            rate=try_rate,
                            input=True,
                            input_device_index=dev_idx,
                            frames_per_buffer=fpb,
                            stream_callback=self._on_audio,
                        )
                        self._src_rate = try_rate
                        self._src_channels = try_ch
                        self._stream.start_stream()
                        opened = True
                        log(f"[audio] Stream started OK: idx={dev_idx} name='{dev_name}' rate={try_rate} ch={try_ch}")
                        break
                    except Exception as oerr:
                        last_open_err = oerr
                        if self._stream is not None:
                            try:
                                self._stream.close()
                            except Exception:
                                pass
                            self._stream = None
                if opened:
                    break
            if opened:
                break
        if not opened:
            self._pa.terminate()
            raise RuntimeError(f"Failed to open any audio device (tried {len(candidates)}): {last_open_err}")

    def _on_audio(self, in_data, frame_count, time_info, status):
        if self._closed or not in_data:
            return (None, pyaudio.paContinue)
        self._cb_count += 1
        self._last_cb_ts = time.monotonic()
        pcm = in_data
        try:
            if self._src_channels == 1:
                pcm = audioop.tostereo(pcm, 2, 1.0, 1.0)
            if self._src_rate != 48000:
                pcm, self._rate_state = audioop.ratecv(pcm, 2, 2, self._src_rate, 48000, self._rate_state)
        except Exception:
            return (None, pyaudio.paContinue)

        with self._lock:
            self._buf.extend(pcm)
            while len(self._buf) >= FRAME_BYTES:
                self._frames.append(bytes(self._buf[:FRAME_BYTES]))
                del self._buf[:FRAME_BYTES]
            if len(self._buf) > FRAME_BYTES * 8:
                del self._buf[:-FRAME_BYTES]
        return (None, pyaudio.paContinue)

    def reset_jitter_buffer(self) -> None:
        with self._lock:
            self._frames.clear()
            self._buf.clear()
            self._rate_state = None
            self._priming = True
            self._prime_waits = 0
            self._underruns = 0
            self._last_cb_ts = time.monotonic()

    def read(self) -> bytes:
        if self._closed:
            return b""
        self._frames_emitted += 1
        fr = None
        with self._lock:
            # Keep latency tight on VM jitter spikes: if backlog > 10 frames (200ms), drop oldest excess.
            while len(self._frames) > 10:
                self._frames.popleft()
            if self._priming:
                # Rebuild a small 3-frame (60ms) jitter cushion after startup, underrun, or room switch
                # so Windows 15.6ms timer jitter never pins the queue permanently at q=0.
                if len(self._frames) >= 3 or (self._frames and self._prime_waits >= 4):
                    self._priming = False
                    self._prime_waits = 0
                    fr = self._frames.popleft()
                else:
                    if self._frames:
                        self._prime_waits += 1
                    else:
                        self._prime_waits = 0
            else:
                if self._frames:
                    fr = self._frames.popleft()
                else:
                    self._underruns += 1
                    self._priming = True
                    self._prime_waits = 0
        if fr is not None:
            rms = audioop.rms(fr, 2)
            if rms > 20:
                self._non_silent_frames += 1
            if rms > self._recent_max_rms:
                self._recent_max_rms = rms
            return fr
        return SILENCE_FRAME

    def is_opus(self) -> bool:
        return False

    def is_stream_active(self) -> bool:
        if self._closed or self._stream is None:
            return False
        try:
            return bool(self._stream.is_active())
        except Exception:
            return False

    def cleanup(self) -> None:
        if self._closed:
            return
        self._closed = True
        try:
            if self._stream is not None:
                self._stream.stop_stream()
                self._stream.close()
        except Exception:
            pass
        try:
            self._pa.terminate()
        except Exception:
            pass
        log(f"[audio] Closed WASAPI loopback (frames_emitted={self._frames_emitted})")


class DiscordToYouMeReceiver:
    """Receives Discord Voice RTP+AEAD+DAVE Opus packets from allowed speaker and plays PCM to Hi-Fi Cable Input."""

    def __init__(self, vc: discord.VoiceClient) -> None:
        self._vc = vc
        self._conn = getattr(vc, "_connection", None)
        self._ssrc_to_uid: dict[int, int] = {}
        self._decoders: dict[int, discord.opus.Decoder] = {}
        self._active = False
        self._allowed_uid = 0
        self._rx_pkts = 0
        self._pcm_frames = 0
        self._err_count = 0
        self._pa = None
        self._out_stream = None
        self._out_rate = 48000
        self._rate_state = None
        self._out_lock = threading.Lock()
        self._listener_attached = False
        self._ws_hooked = False
        self._next_retry_at = 0.0
        self._attach_hooks()

    def _attach_hooks(self) -> None:
        if self._conn is None:
            return
        try:
            self._conn.add_socket_listener(self._on_udp_packet)
            self._listener_attached = True
        except Exception as exc:
            log(f"[talk_rx] add_socket_listener failed: {exc}")
        self._hook_ws()

    def reattach(self, vc: discord.VoiceClient) -> None:
        old_conn = self._conn
        if self._listener_attached and old_conn is not None:
            try:
                old_conn.remove_socket_listener(self._on_udp_packet)
            except Exception:
                pass
            self._listener_attached = False
        self._vc = vc
        self._conn = getattr(vc, "_connection", None)
        self._ws_hooked = False
        self._attach_hooks()

    def _hook_ws(self) -> None:
        ws = getattr(self._conn, "ws", None)
        if ws is None or getattr(ws, "_mw_talk_hooked", False):
            return
        orig_recv = ws.received_message

        async def wrapped_recv(msg):
            try:
                if isinstance(msg, dict) and msg.get("op") == 5:
                    d = msg.get("d") or {}
                    ssrc = d.get("ssrc")
                    uid = d.get("user_id")
                    if ssrc is not None and uid is not None:
                        self._ssrc_to_uid[int(ssrc)] = int(uid)
            except Exception:
                pass
            return await orig_recv(msg)

        ws.received_message = wrapped_recv
        ws._mw_talk_hooked = True
        self._ws_hooked = True

    def _ensure_output_stream(self) -> bool:
        if self._out_stream is not None:
            return True
        try:
            self._pa = pyaudio.PyAudio()
            target = None
            # Prefer Cable 2 ('Hi-Fi Cable Input') so Discord voice never echoes back into Cable 1 ('CABLE Input').
            for i in range(self._pa.get_device_count()):
                info = self._pa.get_device_info_by_index(i)
                if int(info.get("maxOutputChannels", 0)) > 0:
                    nm = str(info.get("name", "")).lower()
                    if "hi-fi cable input" in nm or "hifi cable input" in nm:
                        target = info
                        break
            if target is None:
                for i in range(self._pa.get_device_count()):
                    info = self._pa.get_device_info_by_index(i)
                    if int(info.get("maxOutputChannels", 0)) > 0:
                        nm = str(info.get("name", "")).lower()
                        if "hi-fi" in nm or "cable-a" in nm or "vb-audio" in nm:
                            if "cable input (vb-audio virtual cable)" not in nm:
                                target = info
                                break
            if target is None:
                log("[talk_rx] No secondary virtual cable ('Hi-Fi Cable Input') found for 2-way mic!")
                self._pa.terminate()
                self._pa = None
                return False
            idx = int(target["index"])
            rate = int(round(target.get("defaultSampleRate", 48000)))
            for try_rate in ([rate] + [r for r in (48000, 44100) if r != rate]):
                try:
                    self._out_stream = self._pa.open(
                        format=pyaudio.paInt16,
                        channels=2,
                        rate=try_rate,
                        output=True,
                        output_device_index=idx,
                        frames_per_buffer=int(try_rate * 0.02),
                    )
                    self._out_rate = try_rate
                    log(f"[talk_rx] Opened 2-way mic output: idx={idx} name='{target['name']}' rate={try_rate}")
                    return True
                except Exception:
                    pass
            self._pa.terminate()
            self._pa = None
        except Exception as exc:
            log(f"[talk_rx] Output stream open error: {exc}")
            try:
                if self._out_stream is not None:
                    self._out_stream.close()
            except Exception:
                pass
            self._out_stream = None
            try:
                if self._pa is not None:
                    self._pa.terminate()
            except Exception:
                pass
            self._pa = None
        return False

    def _close_output_stream(self) -> None:
        with self._out_lock:
            try:
                if self._out_stream is not None:
                    self._out_stream.stop_stream()
                    self._out_stream.close()
            except Exception:
                pass
            self._out_stream = None
            try:
                if self._pa is not None:
                    self._pa.terminate()
            except Exception:
                pass
            self._pa = None
            self._rate_state = None

    def sync_state(self) -> None:
        self._hook_ws()
        want_active = False
        want_uid = 0
        try:
            if os.path.exists(TALK_STATE_PATH):
                with open(TALK_STATE_PATH, "r", encoding="utf-8") as f:
                    st = json.load(f)
                want_active = bool(st.get("active", False))
                u = str(st.get("user_id", "")).strip()
                if u.isdigit():
                    want_uid = int(u)
        except Exception:
            pass
        if want_active != self._active or want_uid != self._allowed_uid:
            uid_changed = (want_uid != self._allowed_uid)
            self._allowed_uid = want_uid
            if want_active:
                now = time.monotonic()
                if not self._active and not uid_changed and now < self._next_retry_at:
                    return
                if self._ensure_output_stream():
                    self._active = True
                    self._next_retry_at = 0.0
                    log(f"[talk_rx] Enabled Discord->YouMe mic relay (allowed_uid={want_uid})")
                else:
                    self._active = False
                    self._next_retry_at = now + 15.0
                    log(f"[talk_rx] Failed to open output stream for Discord->YouMe mic relay (allowed_uid={want_uid}); retry in 15s")
            else:
                self._active = False
                self._next_retry_at = 0.0
                self._close_output_stream()
                log("[talk_rx] Disabled Discord->YouMe mic relay")

    def _on_udp_packet(self, data: bytes) -> None:
        if not self._active or not data or len(data) < 20:
            return
        # Ignore RTCP (200..204) and non-RTPv2
        b0 = data[0]
        pt = data[1] & 0x7F
        if (b0 >> 6) != 2 or pt != 120:
            return
        try:
            ssrc = struct.unpack_from(">I", data, 8)[0]
            uid = self._ssrc_to_uid.get(ssrc, 0)
            if self._allowed_uid and uid and uid != self._allowed_uid:
                return
            if self._allowed_uid and uid == 0:
                return

            cc = b0 & 0x0F
            has_ext = bool(b0 & 0x10)
            hdr_len = 12 + cc * 4
            if has_ext:
                if len(data) < hdr_len + 4:
                    return
                ext_words = struct.unpack_from(">H", data, hdr_len + 2)[0]
                aad_len = hdr_len + 4
            else:
                ext_words = 0
                aad_len = hdr_len

            secret_key = getattr(self._conn, "secret_key", None)
            mode = getattr(self._conn, "mode", "")
            if not secret_key or "xchacha20_poly1305" not in mode:
                return
            if len(data) < aad_len + 20:
                return

            aad = data[:aad_len]
            nonce = bytearray(24)
            nonce[:4] = data[-4:]
            ciphertext = data[aad_len:-4]
            box = nacl.secret.Aead(bytes(secret_key))
            plain = box.decrypt(ciphertext, aad, bytes(nonce))
            if has_ext:
                ext_bytes = ext_words * 4
                if len(plain) < ext_bytes:
                    return
                opus = plain[ext_bytes:]
            else:
                opus = plain
            if not opus:
                return

            ds = getattr(self._conn, "dave_session", None)
            if ds is not None and getattr(ds, "ready", False) and uid:
                opus = ds.decrypt(uid, davey.MediaType.audio, opus)
                if not opus:
                    return

            self._rx_pkts += 1
            dec = self._decoders.get(ssrc)
            if dec is None:
                dec = discord.opus.Decoder()
                self._decoders[ssrc] = dec
            pcm = dec.decode(opus, fec=False)
            if not pcm:
                return
            with self._out_lock:
                if self._out_stream is not None:
                    if self._out_rate != 48000:
                        pcm, self._rate_state = audioop.ratecv(pcm, 2, 2, 48000, self._out_rate, self._rate_state)
                    self._out_stream.write(pcm)
                    self._pcm_frames += 1
        except Exception:
            self._err_count += 1

    def cleanup(self) -> None:
        self._active = False
        if self._listener_attached and self._conn is not None:
            try:
                self._conn.remove_socket_listener(self._on_udp_packet)
            except Exception:
                pass
            self._listener_attached = False
        self._close_output_stream()


async def run_bridge(token: str, channel_id: int, stop_file: str, watch_voice: bool, max_duration: float, pcm_pipe: str = "") -> int:
    intents = discord.Intents.none()
    intents.guilds = True
    intents.voice_states = True

    client = discord.Client(intents=intents)
    stop_event = asyncio.Event()
    started_at = time.monotonic()
    bridge_started = False
    use_pipe = bool((pcm_pipe or "").strip())

    def make_audio_source():
        if use_pipe:
            return NamedPipePcmSource(pcm_pipe.strip())
        return WasapiLoopbackSource()

    def request_stop(reason: str) -> None:
        if not stop_event.is_set():
            log(f"[*] Stopping voice bridge: {reason}")
            stop_event.set()

    @client.event
    async def on_ready() -> None:
        nonlocal bridge_started
        if bridge_started:
            log(f"[*] Gateway re-ready received as {client.user} (bridge already running, ignoring duplicate on_ready)")
            return
        bridge_started = True
        log(f"[+] Voice bridge logged in as {client.user} -> connecting to channel {channel_id}")
        ch = client.get_channel(channel_id)
        if ch is None:
            try:
                ch = await client.fetch_channel(channel_id)
            except Exception as exc:
                log(f"[!] fetch_channel({channel_id}) failed: {exc}")
                request_stop("channel_not_found")
                return

        if not isinstance(ch, (discord.VoiceChannel, discord.StageChannel)):
            log(f"[!] Channel {channel_id} is not a voice channel (type={type(ch).__name__})")
            request_stop("not_voice_channel")
            return

        vc = None
        source = None
        receiver = None
        diag = {
            "udp_ok": 0,
            "udp_err": 0,
            "last_udp_err": "",
            "dave_tx_seq": 0,
            "last_speak_ts": 0.0,
        }

        def attach_voice_diag_hooks(target_vc: discord.VoiceClient | None) -> None:
            if target_vc is None:
                return
            t_conn = getattr(target_vc, "_connection", None)
            if t_conn is not None and not getattr(t_conn, "_mw_udp_hooked", False):
                orig_send_pkt = t_conn.send_packet

                def wrapped_send_packet(packet: bytes) -> None:
                    try:
                        orig_send_pkt(packet)
                        diag["udp_ok"] += 1
                    except Exception as uerr:
                        diag["udp_err"] += 1
                        diag["last_udp_err"] = str(uerr)
                        if diag["udp_err"] == 1 or (diag["udp_err"] % 50) == 0:
                            log(f"[!] Voice UDP send_packet error (#{diag['udp_err']}): {uerr}")
                        raise

                t_conn.send_packet = wrapped_send_packet
                t_conn._mw_udp_hooked = True

            t_ws = getattr(t_conn, "ws", None) if t_conn is not None else None
            if t_ws is not None and not getattr(t_ws, "_mw_diag_hooked", False):
                orig_recv_json = t_ws.received_message

                async def wrapped_recv_json(msg):
                    try:
                        if isinstance(msg, dict):
                            op = msg.get("op")
                            d = msg.get("d") or {}
                            if op in (21, 22, 24, 31):
                                log(f"[dave] rx op={op} d={d}")
                            if op in (22, 24):
                                diag["dave_tx_seq"] += 1
                    except Exception:
                        pass
                    return await orig_recv_json(msg)

                t_ws.received_message = wrapped_recv_json

                orig_recv_bin = getattr(t_ws, "received_binary_message", None)
                if orig_recv_bin is not None:
                    async def wrapped_recv_bin(msg: bytes):
                        op = msg[2] if (isinstance(msg, (bytes, bytearray)) and len(msg) >= 3) else -1
                        if op in (29, 30):
                            tid = struct.unpack_from(">H", msg, 3)[0] if len(msg) >= 5 else -1
                            log(f"[dave] rx bin op={op} tid={tid} len={len(msg)}")
                        res = await orig_recv_bin(msg)
                        if op in (29, 30):
                            diag["dave_tx_seq"] += 1
                        return res

                    t_ws.received_binary_message = wrapped_recv_bin
                t_ws._mw_diag_hooked = True

        async def reassert_speaking(target_vc: discord.VoiceClient | None, reason: str, toggle: bool = False) -> None:
            if target_vc is None or not target_vc.is_connected():
                return
            now_mono = time.monotonic()
            if not toggle and (now_mono - diag["last_speak_ts"]) < 1.5:
                return
            t_conn = getattr(target_vc, "_connection", None)
            t_ws = getattr(t_conn, "ws", None) if t_conn is not None else None
            if t_ws is None:
                return
            try:
                if toggle:
                    await t_ws.speak(discord.SpeakingState.none)
                    await asyncio.sleep(0.05)
                await t_ws.speak(discord.SpeakingState.voice)
                diag["last_speak_ts"] = time.monotonic()
                log(f"[voice] Re-asserted OP 5 SPEAKING ({reason}, toggle={toggle})")
            except Exception as serr:
                log(f"[!] Re-assert OP 5 SPEAKING failed ({reason}): {serr}")

        try:
            source = make_audio_source()

            async def connect_and_play() -> discord.VoiceClient:
                nonlocal source, receiver
                if source is None or source._closed:
                    source = make_audio_source()
                existing_vc = getattr(getattr(ch, "guild", None), "voice_client", None)
                if existing_vc is not None:
                    try:
                        await existing_vc.disconnect(force=True)
                    except Exception:
                        pass
                new_vc = await ch.connect(timeout=20.0, reconnect=True, self_deaf=False, self_mute=False)
                attach_voice_diag_hooks(new_vc)
                dave_ver = getattr(getattr(new_vc, "_connection", None), "dave_protocol_version", None)
                log(f"[+] Connected to voice channel '{ch.name}' ({ch.id}) dave_ver={dave_ver}")
                if not new_vc.is_playing():
                    new_vc.play(source, after=lambda err: log(f"[audio] player stopped err={err}") if err else None)
                log("[+] Streaming " + (f"PCM named pipe ({pcm_pipe})" if use_pipe else "WASAPI loopback") + " -> Discord Voice")
                if receiver is None:
                    receiver = DiscordToYouMeReceiver(new_vc)
                else:
                    receiver.reattach(new_vc)
                # Wait briefly for DAVE MLS handshake to complete, then re-send OP 5 SPEAKING
                # so listeners receive a post-DAVE SSRC->UserID speaking frame.
                if isinstance(dave_ver, int) and dave_ver >= 1:
                    t_conn = getattr(new_vc, "_connection", None)
                    for _ in range(25):
                        t_ds = getattr(t_conn, "dave_session", None) if t_conn else None
                        if t_ds is not None and getattr(t_ds, "ready", False):
                            break
                        await asyncio.sleep(0.1)
                await reassert_speaking(new_vc, "post_connect", toggle=False)
                return new_vc

            vc = await connect_and_play()

            missing_voice_streak = 0
            disconnected_streak = 0
            dave_stuck_streak = 0
            dave_member_desync_streak = 0
            enc_stall_streak = 0
            udp_stall_streak = 0
            reconnect_fail_streak = 0
            last_frames_emitted = -1
            frames_stalled_streak = 0
            last_cb_count = -1
            cb_stalled_streak = 0
            last_ws_id = id(getattr(getattr(vc, "_connection", None), "ws", None)) if vc else 0
            prev_dave_ready = None
            prev_dave_epoch = None
            prev_dave_tx_seq = diag["dave_tx_seq"]
            prev_listeners: set[int] = set()
            prev_pipe_connected = False
            prev_pipe_epoch = 0
            silent_ticks = 0
            last_audio_frames_seen = source._non_silent_frames if source is not None else 0
            last_speak_audio_frames = last_audio_frames_seen
            last_periodic_speak_ts = time.monotonic()
            prev_enc_ok = -1
            prev_enc_fail = 0
            prev_udp_ok = diag["udp_ok"]
            prev_udp_err = diag["udp_err"]
            tick = 0
            while not stop_event.is_set():
                await asyncio.sleep(1.0)
                tick += 1
                if receiver is not None:
                    receiver.sync_state()

                is_conn = bool(vc and vc.is_connected())
                conn = getattr(vc, "_connection", None) if vc else None
                ds = getattr(conn, "dave_session", None) if conn else None
                dave_ver = getattr(conn, "dave_protocol_version", None) if conn else None
                can_enc = getattr(conn, "can_encrypt", None) if conn else None
                dave_ready = (getattr(ds, "ready", None) if ds else None) if conn else None
                dave_epoch = getattr(ds, "epoch", None) if ds is not None else None
                dave_users: set[int] = set()
                enc_ok = 0
                enc_fail = 0
                if ds is not None:
                    try:
                        for raw_du in ds.get_user_ids():
                            s_du = str(raw_du)
                            if s_du.isdigit():
                                dave_users.add(int(s_du))
                    except Exception:
                        pass
                    try:
                        est = ds.get_encryption_stats()
                        enc_ok = int(getattr(est, "successes", 0))
                        enc_fail = int(getattr(est, "failures", 0))
                    except Exception:
                        pass

                my_id = client.user.id if client.user is not None else 0
                voice_states_map = getattr(getattr(vc, "channel", None), "voice_states", None) or {}
                other_voice_ids = [uid for uid in voice_states_map.keys() if uid != my_id]
                active_listener_ids = [
                    uid for uid, vst in voice_states_map.items()
                    if uid != my_id and not getattr(vst, "deaf", False) and not getattr(vst, "self_deaf", False)
                ]

                cur_voice_pids = None if use_pipe else await asyncio.to_thread(get_mw_voice_pids)

                if use_pipe:
                    # Listener-specific liveness: only this listener's pipe connection matters.
                    this_connected = bool(source is not None and source.is_connected())
                    this_epoch = int(getattr(source, "_conn_epoch", 0)) if source is not None else 0
                    pipe_reconnected = (this_connected and (not prev_pipe_connected or this_epoch != prev_pipe_epoch))
                    if this_connected:
                        prev_pipe_connected = True
                        prev_pipe_epoch = this_epoch
                    else:
                        prev_pipe_connected = False

                if is_conn:
                    attach_voice_diag_hooks(vc)
                    cur_ws = getattr(conn, "ws", None)
                    cur_ws_id = id(cur_ws) if cur_ws is not None else 0
                    ws_changed = (cur_ws_id != 0 and last_ws_id != 0 and cur_ws_id != last_ws_id)
                    if cur_ws_id != 0:
                        last_ws_id = cur_ws_id
                    if disconnected_streak > 0 or ws_changed:
                        if disconnected_streak > 0:
                            log(f"[+] Voice client recovered after {disconnected_streak}s disconnect")
                        else:
                            log("[+] Voice WebSocket rotated -> reattaching hooks & re-asserting speaking state")
                        disconnected_streak = 0
                        reconnect_fail_streak = 0
                        if receiver is not None:
                            receiver.reattach(vc)
                        await reassert_speaking(vc, "ws_recovered", toggle=True)

                    if use_pipe and pipe_reconnected:
                        log(f"[audio] Listener PCM pipe connected (pipe={pcm_pipe}, epoch={prev_pipe_epoch}) -> resetting jitter buffer & OP 5")
                        if source is not None:
                            source.reset_jitter_buffer()
                        await reassert_speaking(vc, "pipe_connected", toggle=True)

                    if not vc.is_playing():
                        try:
                            if source is None or source._closed:
                                log("[audio] Audio source closed -> reopening fresh capture source")
                                source = make_audio_source()
                            vc.play(source, after=lambda err: log(f"[audio] player stopped err={err}") if err else None)
                            frames_stalled_streak = 0
                            cb_stalled_streak = 0
                            last_frames_emitted = source._frames_emitted
                            last_cb_count = source._cb_count
                            await reassert_speaking(vc, "player_resumed", toggle=False)
                            log("[+] Resumed audio player")
                        except Exception as play_err:
                            log(f"[!] Resume player failed: {play_err}")
                    elif source is not None:
                        need_reopen_audio = False
                        reopen_reason = ""
                        if source._frames_emitted == last_frames_emitted:
                            frames_stalled_streak += 1
                            if frames_stalled_streak >= 10:
                                need_reopen_audio = True
                                reopen_reason = "player frames frozen 10s"
                        else:
                            last_frames_emitted = source._frames_emitted
                            frames_stalled_streak = 0

                        if not source.is_stream_active() or source._cb_count == last_cb_count:
                            cb_stalled_streak += 1
                            if cb_stalled_streak >= 6:
                                need_reopen_audio = True
                                reopen_reason = f"WASAPI loopback callback stalled {cb_stalled_streak}s (active={source.is_stream_active()}, cb={source._cb_count})"
                        else:
                            last_cb_count = source._cb_count
                            cb_stalled_streak = 0

                        if need_reopen_audio:
                            log(f"[!] Audio stalled ({reopen_reason}) -> swapping fresh capture source")
                            old_source = source
                            new_source = None
                            try:
                                new_source = make_audio_source()
                            except Exception as reopen_err:
                                log(f"[!] Failed to reopen audio source: {reopen_err}")
                                frames_stalled_streak = 0
                                cb_stalled_streak = 0
                            if new_source is not None:
                                swapped = False
                                if vc.is_playing():
                                    try:
                                        vc.source = new_source
                                        source = new_source
                                        swapped = True
                                    except Exception as swap_err:
                                        log(f"[!] vc.source hot-swap failed ({swap_err}), falling back to stop+play")
                                if not swapped:
                                    old_player = getattr(vc, "_player", None)
                                    try:
                                        vc.stop()
                                    except Exception:
                                        pass
                                    if old_player is not None and old_player.is_alive():
                                        old_player.join(timeout=0.5)
                                    try:
                                        vc.play(new_source, after=lambda err: log(f"[audio] player stopped err={err}") if err else None)
                                        source = new_source
                                        swapped = True
                                    except Exception as play_err:
                                        log(f"[!] Failed to play reopened WASAPI source: {play_err}")
                                        try:
                                            new_source.cleanup()
                                        except Exception:
                                            pass
                                if swapped:
                                    try:
                                        old_source.cleanup()
                                    except Exception:
                                        pass
                                    frames_stalled_streak = 0
                                    cb_stalled_streak = 0
                                    last_frames_emitted = source._frames_emitted
                                    last_cb_count = source._cb_count
                                    prev_pipe_connected = False
                                    prev_pipe_epoch = 0
                                    await reassert_speaking(vc, "audio_reopened", toggle=True)

                    # Re-assert OP 5 SPEAKING on DAVE transitions, new listeners, wake-from-silence, and periodic keepalive.
                    cur_listeners_set = set(other_voice_ids)
                    new_listeners = cur_listeners_set - prev_listeners
                    prev_listeners = cur_listeners_set

                    cur_audio_frames = source._non_silent_frames if source is not None else 0
                    audio_advanced_now = (cur_audio_frames > last_audio_frames_seen)
                    woke_from_silence = (silent_ticks >= 5 and audio_advanced_now)
                    if audio_advanced_now:
                        silent_ticks = 0
                        last_audio_frames_seen = cur_audio_frames
                    else:
                        silent_ticks += 1

                    dave_just_ready = (dave_ready is True and prev_dave_ready is not True)
                    dave_epoch_changed = (dave_epoch is not None and prev_dave_epoch is not None and dave_epoch != prev_dave_epoch)
                    dave_tx_bumped = (diag["dave_tx_seq"] != prev_dave_tx_seq)
                    prev_dave_ready = dave_ready
                    prev_dave_epoch = dave_epoch
                    prev_dave_tx_seq = diag["dave_tx_seq"]

                    if dave_just_ready or dave_epoch_changed or dave_tx_bumped:
                        await reassert_speaking(vc, f"dave_transition(epoch={dave_epoch},ready={dave_ready})", toggle=True)
                    elif new_listeners:
                        await reassert_speaking(vc, f"listener_joined({sorted(new_listeners)})", toggle=True)
                    elif woke_from_silence:
                        await reassert_speaking(vc, "audio_resumed_after_silence", toggle=True)
                    elif (time.monotonic() - last_periodic_speak_ts) >= 25.0 and cur_audio_frames > last_speak_audio_frames:
                        last_periodic_speak_ts = time.monotonic()
                        last_speak_audio_frames = cur_audio_frames
                        await reassert_speaking(vc, "periodic_active_audio", toggle=False)

                    # Only treat DAVE not-ready as stuck when at least one other listener is in the voice channel.
                    # Use voice_states (NOT channel.members) because intents.members is False so member cache is empty.
                    if other_voice_ids and isinstance(dave_ver, int) and dave_ver >= 1 and (can_enc is not True or dave_ready is False):
                        dave_stuck_streak += 1
                    else:
                        dave_stuck_streak = 0

                    # Detect DAVE MLS membership desync: non-deafened listeners exist in channel,
                    # DAVE claims ready, yet none of them are in our MLS encryption group.
                    if active_listener_ids and isinstance(dave_ver, int) and dave_ver >= 1 and can_enc is True and dave_ready is True:
                        if not any(uid in dave_users for uid in active_listener_ids):
                            dave_member_desync_streak += 1
                        else:
                            dave_member_desync_streak = 0
                    else:
                        dave_member_desync_streak = 0

                    # Detect silent encryption or UDP send stalls while player is supposedly emitting frames.
                    if other_voice_ids and can_enc is True and dave_ready is True and source is not None and source._frames_emitted > 50:
                        if (enc_fail - prev_enc_fail) >= 5 or (prev_enc_ok >= 0 and enc_ok == prev_enc_ok and frames_stalled_streak == 0):
                            enc_stall_streak += 1
                        else:
                            enc_stall_streak = 0
                    else:
                        enc_stall_streak = 0
                    prev_enc_ok = enc_ok
                    prev_enc_fail = enc_fail

                    if source is not None and source._frames_emitted > 50:
                        if (diag["udp_err"] - prev_udp_err) >= 10 or (diag["udp_ok"] == prev_udp_ok and frames_stalled_streak == 0):
                            udp_stall_streak += 1
                        else:
                            udp_stall_streak = 0
                    else:
                        udp_stall_streak = 0
                    prev_udp_ok = diag["udp_ok"]
                    prev_udp_err = diag["udp_err"]
                else:
                    disconnected_streak += 1
                    dave_stuck_streak = 0
                    dave_member_desync_streak = 0
                    enc_stall_streak = 0
                    udp_stall_streak = 0
                    frames_stalled_streak = 0
                    cb_stalled_streak = 0

                if tick % 5 == 0 and source is not None and vc is not None:
                    talk_info = (
                        f" talk_active={receiver._active} talk_rx={receiver._rx_pkts} talk_pcm={receiver._pcm_frames} talk_err={receiver._err_count}"
                        if (receiver is not None and receiver._active)
                        else ""
                    )
                    log(
                        f"[stat] connected={is_conn} playing={vc.is_playing()} "
                        f"can_enc={can_enc} dave_ready={dave_ready} "
                        f"dave_ver={dave_ver} epoch={dave_epoch} dave_u={len(dave_users)} listeners={len(other_voice_ids)} "
                        f"enc_ok={enc_ok} enc_fail={enc_fail} udp_ok={diag['udp_ok']} udp_err={diag['udp_err']} "
                        f"frames={source._frames_emitted} audio_frames={source._non_silent_frames} "
                        f"cb={source._cb_count} active={source.is_stream_active()} "
                        f"peak_rms={source._recent_max_rms} q={len(source._frames)} underrun={source._underruns}{talk_info}"
                    )
                    source._recent_max_rms = 0

                if stop_file and os.path.exists(stop_file):
                    request_stop("stop_file")
                    break
                if max_duration > 0 and (time.monotonic() - started_at) >= max_duration:
                    request_stop("max_duration_reached")
                    break
                if watch_voice:
                    if use_pipe:
                        if source is not None and source.is_connected():
                            missing_voice_streak = 0
                        else:
                            missing_voice_streak += 1
                            if missing_voice_streak >= 15:
                                request_stop("pcm_pipe_closed")
                                break
                    elif cur_voice_pids is None or len(cur_voice_pids) > 0:
                        missing_voice_streak = 0
                    else:
                        missing_voice_streak += 1
                        if missing_voice_streak >= 15:
                            request_stop("mw_voice_exited")
                            break

                need_hard_reconnect = False
                reconnect_reason = ""
                if dave_stuck_streak >= 8:
                    need_hard_reconnect = True
                    reconnect_reason = f"dave_stuck_{dave_stuck_streak}s(can_enc={can_enc},dave_ready={dave_ready},listeners={len(other_voice_ids)})"
                elif dave_member_desync_streak >= 10:
                    need_hard_reconnect = True
                    reconnect_reason = f"dave_member_desync_{dave_member_desync_streak}s(active={active_listener_ids},dave_u={sorted(dave_users)},epoch={dave_epoch})"
                elif enc_stall_streak >= 8:
                    need_hard_reconnect = True
                    reconnect_reason = f"dave_enc_stall_{enc_stall_streak}s(enc_ok={enc_ok},enc_fail={enc_fail})"
                elif udp_stall_streak >= 8:
                    need_hard_reconnect = True
                    reconnect_reason = f"udp_send_stall_{udp_stall_streak}s(udp_ok={diag['udp_ok']},udp_err={diag['udp_err']},last={diag['last_udp_err']})"
                elif disconnected_streak >= 15:
                    need_hard_reconnect = True
                    reconnect_reason = f"disconnected_{disconnected_streak}s"

                if need_hard_reconnect:
                    log(f"[!] Triggering clean voice reconnect: {reconnect_reason}")
                    try:
                        if vc and vc.is_playing():
                            old_p = getattr(vc, "_player", None)
                            vc.stop()
                            if old_p is not None and old_p.is_alive():
                                old_p.join(timeout=0.5)
                    except Exception:
                        pass
                    try:
                        if source is not None:
                            source.cleanup()
                    except Exception:
                        pass
                    source = None
                    try:
                        if vc is not None:
                            await vc.disconnect(force=True)
                    except Exception:
                        pass
                    vc = None
                    disconnected_streak = 0
                    dave_stuck_streak = 0
                    dave_member_desync_streak = 0
                    enc_stall_streak = 0
                    udp_stall_streak = 0
                    frames_stalled_streak = 0
                    cb_stalled_streak = 0
                    last_frames_emitted = -1
                    last_cb_count = -1
                    last_ws_id = 0
                    prev_pipe_connected = False
                    prev_pipe_epoch = 0
                    prev_dave_ready = None
                    prev_dave_epoch = None
                    prev_enc_ok = -1
                    prev_enc_fail = 0
                    await asyncio.sleep(1.5)
                    try:
                        vc = await connect_and_play()
                        last_ws_id = id(getattr(getattr(vc, "_connection", None), "ws", None))
                        prev_dave_tx_seq = diag["dave_tx_seq"]
                        prev_udp_ok = diag["udp_ok"]
                        prev_udp_err = diag["udp_err"]
                        reconnect_fail_streak = 0
                    except Exception as rerr:
                        reconnect_fail_streak += 1
                        log(f"[!] Voice reconnect attempt #{reconnect_fail_streak} failed: {rerr}")
                        if reconnect_fail_streak >= 5:
                            log("[!] Too many voice reconnect failures, exiting bridge")
                            break
                        await asyncio.sleep(3.0)
        except Exception as exc:
            log(f"[!] Voice bridge error: {exc}")
        finally:
            try:
                if vc and vc.is_playing():
                    vc.stop()
            except Exception:
                pass
            try:
                if receiver is not None:
                    receiver.cleanup()
            except Exception:
                pass
            try:
                if source is not None:
                    source.cleanup()
            except Exception:
                pass
            try:
                if vc is not None:
                    await vc.disconnect(force=True)
                    log("[+] Disconnected from voice channel")
            except Exception:
                pass
            try:
                await client.close()
            except Exception:
                pass

    def _sig_handler(signum, frame):
        try:
            client.loop.call_soon_threadsafe(request_stop, f"signal_{signum}")
        except Exception:
            pass

    signal.signal(signal.SIGINT, _sig_handler)
    signal.signal(signal.SIGTERM, _sig_handler)

    try:
        await client.start(token)
    except asyncio.CancelledError:
        pass
    finally:
        if not client.is_closed():
            await client.close()
    return 0


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--channel-id", type=int, default=0)
    ap.add_argument("--pcm-pipe", default="")
    ap.add_argument("--token-file", default=os.path.join(BASE_DIR, "token.txt"))
    ap.add_argument("--stop-file", default=STOP_FILE_DEFAULT)
    ap.add_argument("--no-watch-voice", action="store_true")
    ap.add_argument("--duration", type=float, default=0.0)
    args = ap.parse_args()

    try:
        with open(LOG_PATH, "w", encoding="utf-8") as f:
            f.write("")
    except Exception:
        pass

    if args.stop_file and os.path.exists(args.stop_file):
        try:
            os.remove(args.stop_file)
        except Exception:
            pass

    token = os.environ.get("DISCORD_TOKEN", "").strip()
    if not token and os.path.exists(args.token_file):
        with open(args.token_file, "r", encoding="utf-8-sig") as f:
            token = f.read().strip()
    if not token:
        log("[!] Missing DISCORD_TOKEN / token.txt")
        return 1

    ch_id = args.channel_id if args.channel_id > 0 else resolve_default_voice_channel()
    # Route discord.py voice/player warnings and errors into voice_bridge.log
    fh = logging.FileHandler(LOG_PATH, encoding="utf-8")
    fh.setFormatter(logging.Formatter("[%(asctime)s] [%(name)s %(levelname)s] %(message)s", "%H:%M:%S"))
    for lname in ("discord.voice_state", "discord.player", "discord.gateway"):
        lg = logging.getLogger(lname)
        lg.setLevel(logging.INFO)
        lg.addHandler(fh)
    log(f"[*] Starting mw_voice_bridge.py (pid={os.getpid()}, channel={ch_id}, watch_voice={not args.no_watch_voice}, pcm_pipe={args.pcm_pipe or '-'})")
    return asyncio.run(run_bridge(token, ch_id, args.stop_file, not args.no_watch_voice, args.duration, args.pcm_pipe))


if __name__ == "__main__":
    raise SystemExit(main())
