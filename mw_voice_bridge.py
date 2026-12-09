"""
Discord Voice WASAPI Loopback Bridge for mw_bot_cpp (?botmic -> Gaming voice channel).
Captures Windows default speaker loopback via PyAudioWPatch and streams 48kHz stereo PCM
into the target Discord voice channel using discord.py[voice] + davey.
"""
import argparse
import asyncio
import audioop
import collections
import json
import logging
import os
import signal
import subprocess
import sys
import threading
import time

import discord
import pyaudiowpatch as pyaudio

BASE_DIR = os.path.dirname(os.path.abspath(__file__))
LOG_PATH = os.path.join(BASE_DIR, "voice_bridge.log")
STOP_FILE_DEFAULT = os.path.join(BASE_DIR, "mw_voice_bridge.stop")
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
    return 1486965252368105527  # Gaming voice channel


def is_mw_voice_running() -> bool:
    try:
        out = subprocess.check_output(
            ["tasklist", "/FI", "IMAGENAME eq mw_voice.exe", "/NH"],
            creationflags=0x08000000,
            timeout=3,
        ).decode("utf-8", errors="ignore")
        return "mw_voice.exe" in out.lower()
    except Exception:
        return True


class WasapiLoopbackSource(discord.AudioSource):
    """Thread-safe Windows WASAPI loopback AudioSource emitting 20ms 48kHz stereo PCM frames."""

    def __init__(self) -> None:
        self._pa = pyaudio.PyAudio()
        self._buf = bytearray()
        self._frames: collections.deque[bytes] = collections.deque(maxlen=15)
        self._lock = threading.Lock()
        self._closed = False
        self._rate_state = None
        self._stream = None
        self._frames_emitted = 0
        self._non_silent_frames = 0
        self._recent_max_rms = 0

        loopback = None
        wasapi_idx = None
        try:
            for hi in range(self._pa.get_host_api_count()):
                hinfo = self._pa.get_host_api_info_by_index(hi)
                if "wasapi" in str(hinfo.get("name", "")).lower():
                    wasapi_idx = int(hinfo.get("index", hi))
                    break
        except Exception:
            pass

        # 1) On headless cloud / VB-Cable rigs, prefer dedicated VB-Cable Recording pin ('CABLE Output')
        # on WASAPI because VB-Cable's kernel driver mirrors ALL audio (WASAPI + DirectSound + WaveOut)
        # played into CABLE Input directly to CABLE Output, avoiding silent WASAPI loopback on Windows Server.
        try:
            for i in range(self._pa.get_device_count()):
                info = self._pa.get_device_info_by_index(i)
                nm = str(info.get("name", "")).lower()
                if (
                    int(info.get("maxInputChannels", 0)) > 0
                    and "cable output" in nm
                    and not bool(info.get("isLoopbackDevice", False))
                    and (wasapi_idx is None or int(info.get("hostApi", -1)) == wasapi_idx)
                ):
                    loopback = info
                    break
        except Exception:
            pass

        # 2) Fallback to VB-Cable WASAPI Loopback ('CABLE Input ... [Loopback]') if present
        if loopback is None:
            try:
                for cand in self._pa.get_loopback_device_info_generator():
                    if "cable" in str(cand.get("name", "")).lower():
                        loopback = cand
                        break
            except Exception:
                pass

        # 3) Otherwise use system default WASAPI loopback (local PC speakers/headset)
        if loopback is None:
            try:
                loopback = self._pa.get_default_wasapi_loopback()
            except Exception as exc1:
                log(f"[audio] get_default_wasapi_loopback failed ({exc1}), scanning fallbacks...")
                try:
                    for cand in self._pa.get_loopback_device_info_generator():
                        loopback = cand
                        break
                except Exception:
                    pass
                if loopback is None:
                    for i in range(self._pa.get_device_count()):
                        info = self._pa.get_device_info_by_index(i)
                        if int(info.get("maxInputChannels", 0)) > 0:
                            nm = str(info.get("name", "")).lower()
                            if "cable output" in nm or "cable" in nm or "stereo mix" in nm:
                                loopback = info
                                break
                if loopback is None:
                    self._pa.terminate()
                    raise RuntimeError(f"No audio loopback or VB-Cable device found ({exc1})") from exc1

        self._src_rate = int(round(loopback.get("defaultSampleRate", 48000)))
        self._src_channels = max(1, min(2, int(loopback.get("maxInputChannels", 2))))
        dev_idx = int(loopback["index"])
        dev_name = str(loopback.get("name", "default"))
        frames_per_buf = max(256, int(self._src_rate * 0.02))

        log(f"[audio] Selected device: idx={dev_idx} name='{dev_name}' rate={self._src_rate} ch={self._src_channels}")
        opened = False
        last_open_err = None
        for try_rate in ([self._src_rate, 48000, 44100] if self._src_rate not in (48000, 44100) else [self._src_rate, 48000 if self._src_rate != 48000 else 44100]):
            for try_ch in ([self._src_channels, 2, 1] if self._src_channels not in (1, 2) else [self._src_channels, 1 if self._src_channels == 2 else 2]):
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
                    log(f"[audio] Stream started OK: idx={dev_idx} rate={try_rate} ch={try_ch}")
                    break
                except Exception as oerr:
                    last_open_err = oerr
            if opened:
                break
        if not opened:
            self._pa.terminate()
            raise RuntimeError(f"Failed to open audio stream on idx={dev_idx} '{dev_name}': {last_open_err}")

    def _on_audio(self, in_data, frame_count, time_info, status):
        if self._closed or not in_data:
            return (None, pyaudio.paContinue)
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

    def read(self) -> bytes:
        if self._closed:
            return b""
        self._frames_emitted += 1
        with self._lock:
            if self._frames:
                fr = self._frames.popleft()
                rms = audioop.rms(fr, 2)
                if rms > 20:
                    self._non_silent_frames += 1
                if rms > self._recent_max_rms:
                    self._recent_max_rms = rms
                return fr
        return SILENCE_FRAME

    def is_opus(self) -> bool:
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


async def run_bridge(token: str, channel_id: int, stop_file: str, watch_voice: bool, max_duration: float) -> int:
    intents = discord.Intents.none()
    intents.guilds = True
    intents.voice_states = True

    client = discord.Client(intents=intents)
    stop_event = asyncio.Event()
    started_at = time.monotonic()

    def request_stop(reason: str) -> None:
        if not stop_event.is_set():
            log(f"[*] Stopping voice bridge: {reason}")
            stop_event.set()

    @client.event
    async def on_ready() -> None:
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
        try:
            vc = await ch.connect(timeout=20.0, reconnect=True, self_deaf=False, self_mute=False)
            dave_ver = getattr(getattr(vc, "_connection", None), "dave_protocol_version", None)
            log(f"[+] Connected to voice channel '{ch.name}' ({ch.id}) dave_ver={dave_ver}")
            source = WasapiLoopbackSource()
            vc.play(source, after=lambda err: log(f"[audio] player stopped err={err}") if err else None)
            log("[+] Streaming WASAPI loopback -> Discord Voice")

            missing_voice_streak = 0
            tick = 0
            while not stop_event.is_set():
                await asyncio.sleep(1.0)
                tick += 1
                if tick % 5 == 0 and source is not None and vc is not None:
                    conn = getattr(vc, "_connection", None)
                    ds = getattr(conn, "dave_session", None)
                    log(
                        f"[stat] connected={vc.is_connected()} playing={vc.is_playing()} "
                        f"can_enc={getattr(conn, 'can_encrypt', None)} dave_ready={getattr(ds, 'ready', None) if ds else None} "
                        f"dave_ver={getattr(conn, 'dave_protocol_version', None)} "
                        f"frames={source._frames_emitted} audio_frames={source._non_silent_frames} "
                        f"peak_rms={source._recent_max_rms} q={len(source._frames)}"
                    )
                    source._recent_max_rms = 0
                if stop_file and os.path.exists(stop_file):
                    request_stop("stop_file")
                    break
                if max_duration > 0 and (time.monotonic() - started_at) >= max_duration:
                    request_stop("max_duration_reached")
                    break
                if watch_voice:
                    if is_mw_voice_running():
                        missing_voice_streak = 0
                    else:
                        missing_voice_streak += 1
                        if missing_voice_streak >= 4:
                            request_stop("mw_voice_exited")
                            break
                if vc and not vc.is_connected():
                    log("[!] Voice client disconnected unexpectedly")
                    break
        except Exception as exc:
            log(f"[!] Voice bridge error: {exc}")
        finally:
            try:
                if vc and vc.is_playing():
                    vc.stop()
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
        with open(args.token_file, "r", encoding="utf-8") as f:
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
    log(f"[*] Starting mw_voice_bridge.py (pid={os.getpid()}, channel={ch_id}, watch_voice={not args.no_watch_voice})")
    return asyncio.run(run_bridge(token, ch_id, args.stop_file, not args.no_watch_voice, args.duration))


if __name__ == "__main__":
    raise SystemExit(main())
