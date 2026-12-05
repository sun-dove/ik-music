"""验证运行时导入、负预设 ID、UTF-8 路径与实际 Windows 音频滤镜。"""
import argparse
import ctypes as c
import hashlib
import json
from pathlib import Path
import shutil
import tempfile

import numpy as np

from verify_presets_windows import PresetMpv, independent_kernel
from verify_windows import write_wave


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--dll", required=True)
    parser.add_argument("--output-dir", required=True)
    args = parser.parse_args()
    dll, output = Path(args.dll).resolve(), Path(args.output_dir).resolve()
    output.mkdir(parents=True, exist_ok=True)
    root = Path(__file__).resolve().parent
    profiles = json.loads((root / "data/kugou/profiles.json").read_text(encoding="utf-8"))
    mpv = PresetMpv(dll)
    lib = mpv.lib
    assert lib.ik_impulse_import_version() == 1
    lib.ik_impulse_import_file.argtypes = [c.c_int, c.c_char_p]
    lib.ik_impulse_import_file.restype = c.c_int
    lib.ik_impulse_remove_imported.argtypes = [c.c_int]
    lib.ik_impulse_remove_imported.restype = None
    results = {"dllSha256": hashlib.sha256(dll.read_bytes()).hexdigest(), "cases": []}
    with tempfile.TemporaryDirectory(prefix="import-gate-", dir=output) as directory:
        work = Path(directory)
        unicode_path = work / "导入音效🎵.irs"
        for index, profile in enumerate(profiles):
            preset = -index - 1
            shutil.copyfile(root / "data/kugou" / profile["file"], unicode_path)
            path = str(unicode_path).encode("utf-8")
            assert lib.ik_impulse_import_file(preset, path) == 0
            assert lib.ik_impulse_import_file(preset, path) == 0
            for rate in (44100, 48000):
                samples = np.zeros((rate, 2))
                positions = (rate * 2 // 5, rate * 7 // 10)
                samples[positions[0], 0] = samples[positions[1], 1] = 0.125
                source, target = work / "source.wav", work / "rendered.wav"
                write_wave(source, samples, rate)
                request = 9000 + index * 2 + (rate == 48000)
                actual_rate, actual, report, _, _ = mpv.render(source, target,
                    f"@ikimpulse:lavfi=[ikimpulse=preset={preset}:enabled=1:request={request}]", request)
                kernel = independent_kernel(profile, rate)
                expected = np.zeros((len(samples) + len(kernel) - 1, 2))
                for channel, start in enumerate(positions):
                    expected[start:start + len(kernel), channel] = kernel[:, channel] * 0.125
                assert actual_rate == rate and actual.shape == expected.shape
                error = float(np.max(np.abs(actual - expected)))
                assert error < 2e-6, (preset, rate, error)
                assert report["enabled"] == 1 and report["preset"] == preset and report["error"] == 0
                assert report["delay_microseconds"] == profile["rates"][str(rate)]["delayMicroseconds"]
                results["cases"].append({"preset": preset, "sourcePreset": profile["id"],
                    "rate": rate, "maximumError": error, "frames": len(actual), "report": report})
            lib.ik_impulse_remove_imported(preset)

        # 同一负 ID 的内容冲突保持原核，注册表移除后的已创建滤镜继续处理。
        path = str(unicode_path).encode("utf-8")
        shutil.copyfile(root / "data/kugou/effect-35.irs", unicode_path)
        assert lib.ik_impulse_import_file(-99, path) == 0
        shutil.copyfile(root / "data/kugou/effect-109.irs", unicode_path)
        assert lib.ik_impulse_import_file(-99, path) == 8
        source = work / "runtime.wav"
        write_wave(source, np.zeros((48000 * 5, 2)), 48000)
        request = 9900
        handle = mpv.create(f"@ikimpulse:lavfi=[ikimpulse=preset=-99:enabled=1:request={request}]")
        try:
            mpv.command(handle, "loadfile", source)
            mpv.wait(handle, lambda: mpv.report(request)["frames"] > 0
                and mpv.report(request)["enabled"] == 1 and not mpv.report(request)["transitioning"])
            before = mpv.report(request)
            assert before["preset"] == -99 and before["enabled"] == 1
            lib.ik_impulse_remove_imported(-99)
            mpv.wait(handle, lambda: mpv.report(request)["frames"] > before["frames"])
            assert mpv.report(request)["enabled"] == 1
            shutil.copyfile(root / "data/kugou/effect-35.irs", unicode_path)
            assert lib.ik_impulse_import_file(-99, path) == 0
            mpv.command(handle, "af-command", "ikimpulse", "enabled", "0")
            mpv.command(handle, "af-command", "ikimpulse", "request", request + 1)
            mpv.wait(handle, lambda: mpv.report(request + 1)["frames"] > 0
                and not mpv.report(request + 1)["enabled"] and not mpv.report(request + 1)["transitioning"])
            mpv.command(handle, "af-command", "ikimpulse", "preset", "0")
            mpv.command(handle, "af-command", "ikimpulse", "request", request + 2)
            mpv.wait(handle, lambda: mpv.report(request + 2)["preset"] == 0)
            lib.ik_impulse_remove_imported(-99)
            results["runtime"] = {"conflictPreserved": True, "removeKeepsActiveState": True,
                                  "switchNegativeToBuiltin": True, "unicodeAndEmojiPath": True}
        finally:
            mpv.destroy(handle)
        assert lib.ik_impulse_preset_count() == 9
    (output / "windows-import-signal-results.json").write_text(
        json.dumps(results, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(results, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
