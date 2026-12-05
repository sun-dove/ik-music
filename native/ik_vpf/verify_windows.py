"""真实 libmpv 成品的 VPF、经典3D、注册生命周期及隔离进程故障门。"""
import argparse
import concurrent.futures
import ctypes as c
import hashlib
import json
import os
from pathlib import Path
import struct
import sys
import tempfile
import time

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "ik_impulse"))
from verify_presets_windows import PresetMpv
from verify_windows import write_wave


def binding(lib):
    for name, arguments in {
        "ik_vpf_import_file": [c.c_int, c.c_char_p, c.c_char_p],
        "ik_vpf_remove_imported": [c.c_int],
        "ik_kugou_import_builtin": [c.c_int, c.c_int],
        "ik_impulse_import_file": [c.c_int, c.c_char_p],
        "ik_impulse_remove_imported": [c.c_int],
    }.items():
        function = getattr(lib, name)
        function.argtypes = arguments
        function.restype = None if "remove" in name else c.c_int


class ProcessEntry(c.Structure):
    _fields_ = [("size", c.c_uint32), ("usage", c.c_uint32), ("pid", c.c_uint32),
                ("heap", c.c_size_t), ("module", c.c_uint32), ("threads", c.c_uint32),
                ("parent", c.c_uint32), ("priority", c.c_long), ("flags", c.c_uint32),
                ("exe", c.c_wchar * 260)]


kernel = c.WinDLL("kernel32", use_last_error=True)
kernel.CreateToolhelp32Snapshot.argtypes = [c.c_uint32, c.c_uint32]
kernel.CreateToolhelp32Snapshot.restype = c.c_void_p
kernel.Process32FirstW.argtypes = [c.c_void_p, c.POINTER(ProcessEntry)]
kernel.Process32NextW.argtypes = [c.c_void_p, c.POINTER(ProcessEntry)]
kernel.OpenProcess.argtypes = [c.c_uint32, c.c_int, c.c_uint32]
kernel.OpenProcess.restype = c.c_void_p
kernel.QueryFullProcessImageNameW.argtypes = [c.c_void_p, c.c_uint32, c.c_wchar_p, c.POINTER(c.c_uint32)]
kernel.CloseHandle.argtypes = [c.c_void_p]
kernel.TerminateProcess.argtypes = [c.c_void_p, c.c_uint32]
ntdll = c.WinDLL("ntdll")
ntdll.NtSuspendProcess.argtypes = [c.c_void_p]


def active_workers(worker_path):
    expected, result = str(worker_path).lower(), []
    snapshot = kernel.CreateToolhelp32Snapshot(2, 0)
    assert snapshot and snapshot != c.c_void_p(-1).value
    entry = ProcessEntry()
    entry.size = c.sizeof(entry)
    available = kernel.Process32FirstW(snapshot, c.byref(entry))
    while available:
        if entry.parent == os.getpid() and entry.exe.lower() == worker_path.name.lower():
            handle = kernel.OpenProcess(0x1000, False, entry.pid)
            if handle:
                path, length = c.create_unicode_buffer(32768), c.c_uint32(32768)
                if kernel.QueryFullProcessImageNameW(handle, 0, path, c.byref(length)) and path.value.lower() == expected:
                    result.append(entry.pid)
                kernel.CloseHandle(handle)
        available = kernel.Process32NextW(snapshot, c.byref(entry))
    kernel.CloseHandle(snapshot)
    return result


def stop_worker(pid, suspend=False):
    handle = kernel.OpenProcess(0x0800 if suspend else 0x0001, False, pid)
    assert handle
    try:
        assert ntdll.NtSuspendProcess(handle) == 0 if suspend else kernel.TerminateProcess(handle, 17)
    finally:
        kernel.CloseHandle(handle)


def runtime_gate(mpv, directory, worker, preset):
    rate, request = 48000, 120000
    samples = np.zeros((rate * 60, 2))
    source = directory / "runtime.wav"
    write_wave(source, samples, rate)
    handle = mpv.create(f"@ikimpulse:lavfi=[ikimpulse=preset={preset}:enabled=0:request={request}]")
    result = {}
    try:
        mpv.command(handle, "loadfile", source)
        mpv.wait(handle, lambda: mpv.report(request)["frames"] > 0)
        start = time.perf_counter()
        mpv.command(handle, "af-command", "ikimpulse", "enabled", 1)
        result["enableCommandMs"] = (time.perf_counter() - start) * 1000
        mpv.wait(handle, lambda: mpv.report(request)["enabled"] == 1 and not mpv.report(request)["transitioning"])
        before = mpv.report(request)
        assert before["error"] == 0 and before["preset"] == preset
        mpv.set(handle, "pause", "yes")
        mpv.command(handle, "af-command", "ikimpulse", "enabled", 0)
        request += 1
        mpv.command(handle, "af-command", "ikimpulse", "request", request)
        mpv.set(handle, "pause", "no")
        mpv.wait(handle, lambda: mpv.report(request)["frames"] > 0
                 and not mpv.report(request)["enabled"] and not mpv.report(request)["transitioning"])
        mpv.set(handle, "pause", "yes")
        mpv.command(handle, "af-command", "ikimpulse", "preset", -13000)
        mpv.command(handle, "af-command", "ikimpulse", "enabled", 1)
        request += 1
        mpv.command(handle, "af-command", "ikimpulse", "request", request)
        assert mpv.report(request)["frames"] == 0
        mpv.set(handle, "pause", "no")
        mpv.wait(handle, lambda: mpv.report(request)["enabled"] == 1
                 and not mpv.report(request)["transitioning"])
        assert mpv.report(request)["preset"] == -13000
        result["pauseSelectResume"] = True
        mpv.command(handle, "seek", 5, "absolute+exact")
        mpv.wait(handle, lambda: mpv.prop(handle, "seeking") == "no"
                 and mpv.report(request)["enabled"] == 1 and mpv.report(request)["frames"] > 0)
        assert mpv.report(request)["error"] == 0 and mpv.report(request)["preset"] == -13000
        result["seekKeepsPreset"] = True
        mpv.set(handle, "speed", "1.2")
        mpv.wait(handle, lambda: mpv.report(request)["enabled"] == 1
                 and not mpv.report(request)["transitioning"])
        assert mpv.report(request)["error"] == 0
        result["speedRebuild"] = True
        mpv.set(handle, "speed", "1")
        mpv.wait(handle, lambda: mpv.report(request)["enabled"] == 1
                 and not mpv.report(request)["transitioning"])
        workers = active_workers(worker)
        assert len(workers) == 1, workers
        stop_worker(workers[0])
        mpv.wait(handle, lambda: mpv.report(request)["error"] == 2)
        failed = mpv.report(request)
        assert failed["enabled"] == failed["delay_microseconds"] == 0
        mpv.wait(handle, lambda: mpv.report(request)["frames"] > failed["frames"])
        mpv.command(handle, "af-command", "ikimpulse", "enabled", 1)
        mpv.wait(handle, lambda: mpv.report(request)["enabled"] == 1)
        assert mpv.report(request)["error"] == 0
        result["workerExitBypassAndReopen"] = True
        workers = active_workers(worker)
        assert len(workers) == 1
        stop_worker(workers[0], suspend=True)
        start = time.perf_counter()
        mpv.wait(handle, lambda: mpv.report(request)["error"] == 2)
        result["workerTimeoutMs"] = (time.perf_counter() - start) * 1000
        assert result["workerTimeoutMs"] < 2000
        assert mpv.report(request)["enabled"] == 0
        mpv.command(handle, "af-command", "ikimpulse", "enabled", 1)
        mpv.wait(handle, lambda: mpv.report(request)["enabled"] == 1)
        assert mpv.report(request)["error"] == 0
        result["workerTimeoutBypassAndReopen"] = True
        mpv.lib.ik_vpf_remove_imported(-13000)
        before = mpv.report(request)["frames"]
        mpv.wait(handle, lambda: mpv.report(request)["frames"] > before)
        assert mpv.report(request)["enabled"] == 1
        result["removeActiveRetainsWorker"] = True
        mpv.command(handle, "af-command", "ikimpulse", "enabled", 0)
        request += 1
        mpv.command(handle, "af-command", "ikimpulse", "request", request)
        # The UI deselects before unregistering. The active state above is intentionally
        # destroyed by the graph below because registered lookup rejects future commands.
        mpv.set(handle, "af", "")
    finally:
        mpv.destroy(handle)
    assert not active_workers(worker)
    return result


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--dll", required=True)
    parser.add_argument("--profiles", required=True)
    parser.add_argument("--output-dir", required=True)
    args = parser.parse_args()
    dll, profiles, output = Path(args.dll).resolve(), Path(args.profiles).resolve(), Path(args.output_dir).resolve()
    output.mkdir(parents=True, exist_ok=True)
    worker = dll.parent / "ik_kugou_worker.exe"
    mpv = PresetMpv(dll)
    lib = mpv.lib
    binding(lib)
    assert lib.ik_kugou_engine_available() == 1 and lib.ik_vpf_import_version() == 1
    result = {"dllSha256": hashlib.sha256(dll.read_bytes()).hexdigest(),
              "workerSha256": hashlib.sha256(worker.read_bytes()).hexdigest(), "cases": []}
    with tempfile.TemporaryDirectory(prefix="vpf-gate-", dir=output) as temporary:
        directory = Path(temporary)
        irs = profiles / "通用耳机（脉冲部分）.irs"
        names = ["iPod入耳式耳塞", "AirPods", "AirPods Pro", "通用耳机"]
        import_times = []
        for index, name in enumerate(names):
            preset = -12001 - index
            private = directory / f"导入🎵{index}.vpf"
            private.write_bytes((profiles / f"{name}.vpf").read_bytes())
            source = str(private).encode()
            impulse = str(irs).encode() if index == 3 else None
            start = time.perf_counter()
            assert lib.ik_vpf_import_file(preset, source, impulse) == 0
            import_times.append((time.perf_counter() - start) * 1000)
            assert lib.ik_vpf_import_file(preset, source, impulse) == 0
            assert lib.ik_impulse_import_file(preset, str(irs).encode()) == 8
            private.unlink()
            for rate in (44100, 48000):
                samples = np.zeros((rate * 2, 2))
                frame = np.arange(rate)
                samples[rate // 2:rate // 2 + rate, 0] = 0.10 * np.sin(frame * 0.071)
                samples[rate // 2:rate // 2 + rate, 1] = 0.07 * np.cos(frame * 0.123)
                source_wave = directory / "input.wav"
                write_wave(source_wave, samples, rate)
                request = 110000 + index * 10 + (rate == 48000)
                target = directory / "output.wav"
                started = time.perf_counter()
                actual_rate, actual, report, _, _ = mpv.render(source_wave, target,
                    f"@ikimpulse:lavfi=[ikimpulse=preset={preset}:enabled=1:request={request}]", request)
                elapsed = time.perf_counter() - started
                assert actual_rate == rate and len(actual) > len(samples)
                assert np.isfinite(actual).all() and np.max(np.abs(actual)) <= 0.9991
                assert report["enabled"] == 1 and report["error"] == 0 and report["preset"] == preset
                assert 0 < report["delay_microseconds"] < 500000
                assert np.max(np.abs(actual)) > 0.001
                result["cases"].append({"name": name, "sampleRate": rate,
                    "inputFrames": len(samples), "tailFrames": len(actual) - len(samples),
                    "peak": float(np.max(np.abs(actual))), "report": report,
                    "renderSeconds": elapsed, "sourceRemovedBeforeCreate": True})
        result["importMs"] = import_times
        assert lib.ik_kugou_import_builtin(-13000, 1) == 0
        for rate in (44100, 48000):
            source = directory / "classic.wav"
            samples = np.zeros((rate, 2))
            samples[rate // 2] = [0.125, 0.0625]
            write_wave(source, samples, rate)
            request = 118000 + rate
            _, actual, report, _, _ = mpv.render(source, directory / "classic-output.wav",
                f"@ikimpulse:lavfi=[ikimpulse=preset=-13000:enabled=1:request={request}]", request)
            assert report["enabled"] == 1 and report["error"] == 0
            assert np.isfinite(actual).all() and np.max(np.abs(actual)) > 0.05
            result["cases"].append({"name": "经典3D丽音", "sampleRate": rate, "report": report})

        malformed = directory / "invalid.vpf"
        original = (profiles / "AirPods.vpf").read_bytes()
        for label, data, expected in (("truncated", original[:-1], 2),
                ("header", b"X" + original[1:], 2), ("extra", original + b"X", 2),
                ("nan", original[:18] + struct.pack("<I", 0x7fc00000) + original[22:], 5),
                ("flag", original[:22] + struct.pack("<I", 2) + original[26:], 2)):
            malformed.write_bytes(data)
            assert lib.ik_vpf_import_file(-14000, str(malformed).encode(), None) == expected, label
        assert lib.ik_vpf_import_file(-14000, str(profiles / "通用耳机.vpf").encode(), None) == 7
        assert lib.ik_impulse_import_file(-14000, str(irs).encode()) == 0
        assert lib.ik_kugou_import_builtin(-14000, 1) == 6
        assert lib.ik_vpf_import_file(-14000, str(profiles / "AirPods.vpf").encode(), None) == 6
        lib.ik_impulse_remove_imported(-14000)
        with concurrent.futures.ThreadPoolExecutor(4) as pool:
            results = list(pool.map(lambda _: lib.ik_kugou_import_builtin(-14001, 1), range(4)))
        assert results == [0] * 4
        lib.ik_vpf_remove_imported(-14001)
        result["registration"] = {"malformed": 5, "missingImpulse": True,
            "bidirectionalIdConflict": True, "concurrentIdempotence": True}
        result["runtime"] = runtime_gate(mpv, directory, worker, -12003)
        for index in range(4):
            lib.ik_vpf_remove_imported(-12001 - index)
    (output / "windows-vpf-results.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(result, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
