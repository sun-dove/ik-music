"""正式 Windows Clear 试听门，验证实际 libmpv DLL 的 PCM 与运行时状态。"""
import argparse
import ctypes as c
import hashlib
import json
from pathlib import Path
import struct
import time
import wave

import numpy as np


class Event(c.Structure):
    _fields_ = [("event_id", c.c_int), ("error", c.c_int),
                ("reply_userdata", c.c_uint64), ("data", c.c_void_p)]


class Log(c.Structure):
    _fields_ = [("prefix", c.c_char_p), ("level", c.c_char_p),
                ("text", c.c_char_p), ("log_level", c.c_int)]


def read_float_wave(path):
    data = path.read_bytes()
    offset = 12
    rate = channels = None
    while offset + 8 <= len(data):
        name, length = struct.unpack_from("<4sI", data, offset)
        chunk = data[offset + 8:offset + 8 + length]
        if name == b"fmt ":
            encoding, channels, rate = struct.unpack_from("<HHI", chunk)
            assert encoding in (3, 65534), encoding
        if name == b"data":
            return rate, np.frombuffer(chunk, dtype="<f4").reshape(-1, channels).copy()
        offset += 8 + length + length % 2
    raise AssertionError("WAV缺少data块")


def write_wave(path, samples, rate):
    samples = np.atleast_2d(samples)
    with wave.open(str(path), "wb") as wav:
        wav.setparams((samples.shape[1], 2, rate, len(samples), "NONE", "not compressed"))
        wav.writeframes(np.rint(samples * 32768).astype("<i2").tobytes())


def independent_kernel(rate, profile):
    source_path = Path(__file__).parent / "data/Clear.wav"
    assert hashlib.sha256(source_path.read_bytes()).hexdigest() == profile["sourceSha256"]
    source_rate, original = read_float_wave(source_path)
    assert source_rate == 48000
    if rate == source_rate:
        return original.astype(np.float64) * profile["gain"]
    length = profile["rates"][str(rate)]["frames"]
    output = np.zeros((length, 2), dtype=np.float64)
    # 从原始 WAV 独立重建64帧Kaiser窗sinc，避免读取生成的C系数。
    ratio = rate / source_rate
    cutoff = ratio * 0.98
    for offset in range(-64, 65):
        positions = np.arange(length) / ratio
        indices = np.floor(positions).astype(np.int64) + offset
        distance = positions - indices
        valid = (indices >= 0) & (indices < len(original)) & (np.abs(distance) <= 64)
        weights = cutoff / ratio * np.sinc(cutoff * distance[valid])
        weights *= np.i0(10 * np.sqrt(1 - (distance[valid] / 64) ** 2)) / np.i0(10)
        output[valid] += original[indices[valid]] * weights[:, None]
    return output.astype(np.float32).astype(np.float64) * profile["gain"]


class Mpv:
    def __init__(self, dll):
        self.lib = lib = c.CDLL(str(dll))
        lib.mpv_create.restype = c.c_void_p
        lib.mpv_initialize.argtypes = [c.c_void_p]
        lib.mpv_set_option_string.argtypes = [c.c_void_p, c.c_char_p, c.c_char_p]
        lib.mpv_set_property_string.argtypes = [c.c_void_p, c.c_char_p, c.c_char_p]
        lib.mpv_get_property_string.argtypes = [c.c_void_p, c.c_char_p]
        lib.mpv_get_property_string.restype = c.c_void_p
        lib.mpv_free.argtypes = [c.c_void_p]
        lib.mpv_command.argtypes = [c.c_void_p, c.POINTER(c.c_char_p)]
        lib.mpv_terminate_destroy.argtypes = [c.c_void_p]
        lib.mpv_request_log_messages.argtypes = [c.c_void_p, c.c_char_p]
        lib.mpv_wait_event.argtypes = [c.c_void_p, c.c_double]
        lib.mpv_wait_event.restype = c.POINTER(Event)
        lib.ik_spatial_processed_frames.argtypes = [c.c_int64]
        lib.ik_spatial_processed_frames.restype = c.c_int64
        assert lib.ik_impulse_abi_version() == 1
        assert lib.ik_spatial_abi_version() == 1
        for field in ("frames", "enabled", "transitioning", "sample_rate", "delay_microseconds", "error"):
            method = getattr(lib, "ik_impulse_report_" + field)
            method.argtypes = [c.c_int64]
            method.restype = c.c_int64

    def report(self, request):
        return {field: getattr(self.lib, "ik_impulse_report_" + field)(request)
                for field in ("frames", "enabled", "transitioning", "sample_rate", "delay_microseconds", "error")}

    def create(self, filters="", output=None, speed=1, pause=False, pitch=True):
        handle = self.lib.mpv_create()
        assert handle
        options = {"config": "no", "vo": "null", "ao": "pcm" if output else "null",
                   "audio-format": "float", "audio-channels": "stereo", "volume": "100",
                   "keep-open": "yes", "idle": "yes", "af": filters,
                   "speed": str(speed), "pause": "yes" if pause else "no",
                   "audio-pitch-correction": "yes" if pitch else "no"}
        if output:
            options["ao-pcm-file"] = str(output)
        for name, value in options.items():
            result = self.lib.mpv_set_option_string(handle, name.encode(), value.encode())
            assert result >= 0, (name, result)
        assert self.lib.mpv_initialize(handle) == 0
        self.lib.mpv_request_log_messages(handle, b"v")
        return handle

    def prop(self, handle, name):
        ptr = self.lib.mpv_get_property_string(handle, name.encode())
        if not ptr:
            return ""
        result = c.string_at(ptr).decode("utf-8", "replace")
        self.lib.mpv_free(ptr)
        return result

    def set(self, handle, name, value):
        result = self.lib.mpv_set_property_string(handle, name.encode(), str(value).encode())
        assert result >= 0, (name, value, result)

    def command(self, handle, *arguments):
        strings = [str(value).encode() for value in arguments]
        values = (c.c_char_p * (len(strings) + 1))(*strings, None)
        result = self.lib.mpv_command(handle, values)
        # FFmpeg6 send_command(all)末尾sink的ENOSYS会覆盖节点成功码。
        # 仅af-command允许这一返回值，调用后须用当前请求的原生帧证明生效。
        if arguments[0] == "af-command" and result == -12:
            return
        assert result >= 0, (arguments, result)

    def wait(self, handle, predicate, timeout=15):
        logs = []
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            event = self.lib.mpv_wait_event(handle, 0.01).contents
            if event.event_id == 2:
                log = c.cast(event.data, c.POINTER(Log)).contents
                text = log.text.decode("utf-8", "replace").strip()
                logs.append((log.prefix.decode(), log.level.decode(), text))
            if predicate():
                return logs
        raise AssertionError(("等待播放状态超时", logs[-30:]))

    def destroy(self, handle):
        self.lib.mpv_terminate_destroy(handle)

    def render(self, source, target, filters, request, speed=1, pitch=True):
        handle = self.create(filters, target, speed, pitch=pitch)
        try:
            self.command(handle, "loadfile", str(source))
            logs = self.wait(handle, lambda: self.prop(handle, "eof-reached") == "yes")
            while True:
                event = self.lib.mpv_wait_event(handle, 0).contents
                if event.event_id == 0:
                    break
                if event.event_id == 2:
                    log = c.cast(event.data, c.POINTER(Log)).contents
                    logs.append((log.prefix.decode(), log.level.decode(), log.text.decode().strip()))
            report = self.report(request)
            spatial_frames = self.lib.ik_spatial_processed_frames(43)
        finally:
            self.destroy(handle)
        errors = [entry for entry in logs if entry[1] in ("fatal", "error")]
        assert not errors, errors
        rate, samples = read_float_wave(target)
        return rate, samples, report, spatial_frames, logs


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--dll", required=True)
    parser.add_argument("--output-dir", required=True)
    args = parser.parse_args()
    dll = Path(args.dll).resolve()
    output = Path(args.output_dir).resolve()
    output.mkdir(parents=True, exist_ok=True)
    mpv = Mpv(dll)
    results = {"dll_sha256": hashlib.sha256(dll.read_bytes()).hexdigest(),
               "dll_bytes": dll.stat().st_size, "cases": []}
    profile = json.loads((Path(__file__).parent / "data/clear-profile.json").read_text(encoding="utf-8"))
    for rate in (44100, 48000):
        samples = np.zeros((rate, 2), dtype=np.float32)
        samples[rate // 3, 0] = 0.25
        samples[rate * 2 // 3, 1] = 0.25
        source = output / f"input-{rate}.wav"
        write_wave(source, samples, rate)
        _, baseline, _, _, _ = mpv.render(source, output / f"bypass-{rate}.wav", "", 42)
        _, disabled, report, _, _ = mpv.render(source, output / f"disabled-{rate}.wav",
            "@ikimpulse:lavfi=[ikimpulse=enabled=0:request=42]", 42)
        assert np.array_equal(baseline, disabled), "关闭节点须逐样本恢复原声"
        assert report["frames"] > 0 and report["enabled"] == report["delay_microseconds"] == 0, report
        _, enabled, report, _, _ = mpv.render(source, output / f"enabled-{rate}.wav",
            "@ikimpulse:lavfi=[ikimpulse=enabled=1:request=42]", 42)
        assert report["frames"] > 0 and report["enabled"] == 1 and report["error"] == 0, report
        assert report["sample_rate"] == rate and 120000 < report["delay_microseconds"] < 130000, report
        assert len(enabled) > len(baseline), "EOF须排出完整卷积尾音"
        assert np.max(np.abs(enabled)) > 0 and not np.array_equal(baseline, enabled[:len(baseline)])
        kernel = independent_kernel(rate, profile)
        expected = np.zeros((len(samples) + len(kernel) - 1, 2), dtype=np.float64)
        expected[rate // 3:rate // 3 + len(kernel), 0] = kernel[:, 0] * 0.25
        expected[rate * 2 // 3:rate * 2 // 3 + len(kernel), 1] = kernel[:, 1] * 0.25
        assert len(enabled) == len(expected), (len(enabled), len(expected))
        golden_error = float(np.max(np.abs(enabled - expected)))
        assert golden_error < 2e-6, (rate, golden_error)
        warmup_source = output / f"warmup-input-{rate}.wav"
        warmup_position = np.arange(rate) / rate
        warmup_samples = np.column_stack((0.1 * np.sin(warmup_position * 440 * 2 * np.pi),
                                          0.1 * np.sin(warmup_position * 660 * 2 * np.pi)))
        write_wave(warmup_source, warmup_samples, rate)
        _, warmup_dry, _, _, _ = mpv.render(warmup_source, output / f"warmup-dry-{rate}.wav", "", 42)
        _, warmup_wet, _, _, _ = mpv.render(warmup_source, output / f"warmup-wet-{rate}.wav",
            "@ikimpulse:lavfi=[ikimpulse=enabled=1:request=42]", 42)
        warmup_frames = profile["rates"][str(rate)]["peakFrames"][0]
        assert np.array_equal(warmup_dry[:warmup_frames], warmup_wet[:warmup_frames]), "暖机期间须保持原声"
        tail_source = output / f"tail-input-{rate}.wav"
        tail_samples = np.zeros((rate // 2, 2), dtype=np.float32)
        tail_samples[-1] = 0.25
        write_wave(tail_source, tail_samples, rate)
        _, tail, _, _, _ = mpv.render(tail_source, output / f"tail-{rate}.wav",
            "@ikimpulse:lavfi=[ikimpulse=enabled=1:request=42]", 42)
        first_nonzero = np.flatnonzero(np.abs(tail[:, 0]) > 1e-7)[0]
        assert first_nonzero > len(tail_samples), "末帧脉冲须在EOF后继续输出"
        chain = "@ikspatial:lavfi=[equalizer=f=1000:t=q:w=1:g=-6,ikhrtf=strength=0.65:request=43],@ikimpulse:lavfi=[ikimpulse=enabled=1:request=42]"
        _, combined, report, spatial_frames, _ = mpv.render(source, output / f"combined-{rate}.wav", chain, 42)
        assert report["frames"] > 0 and spatial_frames > 0 and report["error"] == 0
        assert np.max(np.abs(combined)) > 0 and not np.array_equal(combined, enabled)
        results["cases"].append({"rate": rate, "bypass_exact": True, "complete_kernel_max_error": golden_error,
                                 "eof_tail_frames": len(enabled)-len(baseline),
                                 "warmup_dry_exact_frames": warmup_frames,
                                 "impulse_report": report, "hrtf_frames": spatial_frames})

    source = output / "input-48000.wav"
    mono = output / "mono.wav"
    write_wave(mono, np.full((48000, 1), 0.125, dtype=np.float32), 48000)
    _, _, report, _, _ = mpv.render(mono, output / "mono-render.wav",
        "@ikimpulse:lavfi=[ikimpulse=enabled=1:request=42]", 42)
    assert report["enabled"] == 1 and report["error"] == 0
    results["mono_to_stereo"] = True

    # 真实实时播放器验证现有图开关、请求隔离、seek和停止重载。
    live = output / "live.wav"
    write_wave(live, np.zeros((48000 * 8, 2), dtype=np.float32), 48000)
    filters = "@ikimpulse:lavfi=[ikimpulse=enabled=0:request=100]"
    handle = mpv.create(filters)
    try:
        mpv.command(handle, "loadfile", str(live))
        mpv.wait(handle, lambda: mpv.report(100)["frames"] > 0)
        enable_started = time.perf_counter()
        mpv.command(handle, "af-command", "ikimpulse", "enabled", "1")
        enable_prepare_ms = (time.perf_counter() - enable_started) * 1000
        mpv.command(handle, "af-command", "ikimpulse", "request", "101")
        mpv.wait(handle, lambda: mpv.report(101)["enabled"] == 1 and mpv.report(101)["frames"] > 0)
        active = mpv.report(101)
        assert mpv.report(100)["frames"] == 0 and active["delay_microseconds"] > 0
        mpv.set(handle, "pause", "yes")
        paused_frames = mpv.report(101)["frames"]
        mpv.wait(handle, lambda: mpv.prop(handle, "pause") == "yes")
        mpv.set(handle, "pause", "no")
        mpv.wait(handle, lambda: mpv.report(101)["frames"] > paused_frames)
        stored_af = mpv.prop(handle, "af")
        mpv.command(handle, "af-command", "ikimpulse", "enabled", "0")
        mpv.command(handle, "af-command", "ikimpulse", "request", "102")
        mpv.wait(handle, lambda: mpv.report(102)["frames"] > 7200 and mpv.report(102)["transitioning"] == 0)
        disabled = mpv.report(102)
        assert disabled["enabled"] == disabled["delay_microseconds"] == disabled["error"] == 0
        # 直接重建内部图也须沿用运行时关闭状态，保存的af仍含旧参数。
        mpv.command(handle, "seek", "2", "absolute+exact")
        mpv.wait(handle, lambda: mpv.report(102)["frames"] > 0)
        assert mpv.report(102)["enabled"] == mpv.report(102)["delay_microseconds"] == 0
        # 应用持久化当前链再seek，重建后必须保持本次配置。
        current = "@ikimpulse:lavfi=[ikimpulse=enabled=1:request=103]"
        mpv.set(handle, "af", current)
        mpv.command(handle, "seek", "4", "absolute+exact")
        mpv.wait(handle, lambda: mpv.report(103)["enabled"] == 1 and mpv.report(103)["frames"] > 0)
        seek = mpv.report(103)
        mpv.command(handle, "stop")
        mpv.wait(handle, lambda: mpv.prop(handle, "idle-active") == "yes" and mpv.report(103)["frames"] == 0)
        assert mpv.report(103)["frames"] == 0
        mpv.set(handle, "af", "@ikimpulse:lavfi=[ikimpulse=enabled=0:request=104]")
        mpv.command(handle, "loadfile", str(live))
        mpv.wait(handle, lambda: mpv.report(104)["frames"] > 0)
        assert mpv.report(104)["enabled"] == 0 and mpv.report(103)["frames"] == 0
        results["runtime"] = {"active": active, "disabled": disabled, "seek": seek,
                              "pause_resume": True, "stop_reload": True, "off_survives_internal_reset": True,
                              "enable_prepare_ms": enable_prepare_ms,
                              "stored_af_after_commands": stored_af}
    finally:
        mpv.destroy(handle)
    results["speed"] = []
    for speed in (1, 1.25, 2):
        _, baseline, _, _, _ = mpv.render(source, output / f"speed-bypass-{speed}.wav", "", 42, speed, pitch=False)
        _, effect, report, _, logs = mpv.render(source, output / f"speed-effect-{speed}.wav",
            "@ikimpulse:lavfi=[ikimpulse=enabled=1:request=42]", 42, speed, pitch=False)
        difference = int(np.argmax(np.abs(effect[:, 0]))) - int(np.argmax(np.abs(baseline[:, 0])))
        media_delay = difference / 48000 * speed
        assert abs(media_delay - report["delay_microseconds"] / 1e6) < 0.002, (speed, difference, report)
        results["speed"].append({"speed": speed, "output_delay_ms": difference / 48,
                                 "media_delay_ms": media_delay * 1000})
    results["pitch_preserving_speed"] = []
    for speed in (1.25, 2):
        _, effect, report, _, logs = mpv.render(source, output / f"pitch-speed-{speed}.wav",
            "@ikimpulse:lavfi=[ikimpulse=enabled=1:request=42]", 42, speed, pitch=True)
        chain_log = [text for prefix, level, text in logs if prefix == "af"]
        impulse_index = next(i for i, text in enumerate(chain_log) if "[lavfi]" in text)
        speed_index = next(i for i, text in enumerate(chain_log) if "[userspeed]" in text)
        assert impulse_index < speed_index and np.all(np.isfinite(effect))
        assert report["enabled"] == 1 and report["error"] == 0
        results["pitch_preserving_speed"].append({"speed": speed, "impulse_before_speed": True,
                                                   "chain_log": chain_log})
    # 30秒确定性双声道信号，真实解码/滤镜/PCM耗时对照。
    duration = 30
    position = np.arange(48000 * duration) / 48000
    music = np.column_stack((0.1 * np.sin(position * (220 + 330 * position) * 2 * np.pi),
                             0.1 * np.sin(position * (440 + 200 * position) * 2 * np.pi)))
    performance_source = output / "performance-input.wav"
    write_wave(performance_source, music, 48000)
    results["performance"] = {}
    for label, filters in (("bypass", ""), ("impulse", "@ikimpulse:lavfi=[ikimpulse=enabled=1:request=500]")):
        cpu_start = time.process_time()
        wall_start = time.perf_counter()
        _, rendered, report, _, _ = mpv.render(performance_source, output / f"performance-{label}.wav", filters, 500)
        wall_seconds = time.perf_counter() - wall_start
        cpu_seconds = time.process_time() - cpu_start
        assert np.all(np.isfinite(rendered)) and np.max(np.abs(rendered)) <= 1
        assert wall_seconds < duration
        results["performance"][label] = {"media_seconds": duration, "cpu_seconds": cpu_seconds,
                                           "wall_seconds": wall_seconds, "cpu_fraction_realtime": cpu_seconds / duration}
    (output / "windows-signal-results.json").write_text(json.dumps(results, ensure_ascii=False, indent=2), encoding="utf-8")
    print(json.dumps(results, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
