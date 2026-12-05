"""在 arm64 真机执行正式核心门和真实 Media3 处理器门，不安装应用。"""
import argparse
import importlib.util
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import uuid

import numpy as np

sys.dont_write_bytecode = True
parser = argparse.ArgumentParser()
parser.add_argument("--sdk", required=True)
parser.add_argument("--jdk", required=True)
parser.add_argument("--media-common-jar", required=True)
parser.add_argument("--flutter-jar", required=True)
parser.add_argument("--guava-jar", required=True)
parser.add_argument("--serial", required=True)
parser.add_argument("--work-root", required=True)
parser.add_argument("--processor-only", action="store_true")
parser.add_argument("--transitions-only", action="store_true")
parser.add_argument("--performance-only", action="store_true")
parser.add_argument("--startup-only", action="store_true")
args = parser.parse_args()
root = Path(__file__).resolve().parent
sdk, jdk = Path(args.sdk).resolve(), Path(args.jdk).resolve()
workspace = Path(args.work_root).resolve()
workspace.mkdir(parents=True, exist_ok=True)
ndk = sdk / "ndk/28.2.13676358/toolchains/llvm/prebuilt/windows-x86_64"
compiler = ndk / "bin/clang++.exe"
adb = [str(sdk / "platform-tools/adb.exe"), "-s", args.serial]
device = "/data/local/tmp/ik-clear-gate-" + uuid.uuid4().hex
assert re.fullmatch(r"/data/local/tmp/ik-clear-gate-[0-9a-f]{32}", device)


def run(command):
    result = subprocess.run([str(value) for value in command], capture_output=True, text=True,
                            encoding="utf-8", errors="replace")
    if result.returncode:
        raise RuntimeError(result.stdout + result.stderr)
    if result.stdout.strip():
        print(result.stdout.strip())


def main():
    with tempfile.TemporaryDirectory(prefix="ik-clear-gate-", dir=workspace) as name:
        work = Path(name).resolve()
        assert work.parent == workspace and work.name.startswith("ik-clear-gate-")
        classes, dex = work / "classes", work / "dex"
        classes.mkdir()
        dex.mkdir()
        sources = [root / "ik_impulse.cpp", root / "ik_impulse_import.cpp", root / "fftconvolver/FFTConvolver.cpp",
                   root / "fftconvolver/AudioFFT.cpp", root / "fftconvolver/Utilities.cpp"]
        options = [compiler, "--target=aarch64-linux-android21", "--sysroot=" + str(ndk / "sysroot"),
                   "-std=c++17", "-O3", "-static-libstdc++", "-Wall", "-Wextra", "-Werror", "-I" + str(root)]
        if not args.processor_only:
            run([*options, *sources, root / "ik_impulse_gate.cpp", "-o", work / "core-gate"])
            run([*options, *sources, root / "ik_impulse_import_gate.cpp", "-o", work / "import-gate"])
        run([*options, "-fPIC", "-shared", *sources, root / "android/ik_impulse_jni.cpp",
             "-o", work / "libik_impulse.so"])
        jars = [args.media_common_jar, args.flutter_jar, args.guava_jar]
        android = sdk / "platforms/android-35/android.jar"
        run([jdk / "bin/javac.exe", "-source", "8", "-target", "8", "-encoding", "UTF-8",
             "-cp", ";".join([*jars, str(android)]), "-d", classes,
             root / "android/IkImpulseProcessor.java", root / "android/IkImpulseProcessorGate.java"])
        run([jdk / "bin/jar.exe", "cf", work / "gate-classes.jar", "-C", classes, "."])
        run([jdk / "bin/java.exe", "-cp", sdk / "build-tools/35.0.0/lib/d8.jar", "com.android.tools.r8.D8",
             "--min-api", "26", "--lib", android, "--output", dex, work / "gate-classes.jar", *jars])
        generators = {}
        for name in ("generate_clear", "generate_presets"):
            spec = importlib.util.spec_from_file_location(name, root / f"{name}.py")
            generator = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(generator)
            generators[name] = generator
        clear = json.loads((root / "data/clear-profile.json").read_text(encoding="utf-8"))
        profiles = [{**clear, "id": 0}, *json.loads((root / "data/kugou/profiles.json").read_text(encoding="utf-8"))]
        fixtures = []
        manifest = []
        for profile in profiles:
            preset_id = profile["id"]
            if preset_id == 0:
                original = generators["generate_clear"].read_source()
                kernels = {48000: original, 44100: generators["generate_clear"].resample_ir(original)}
            else:
                path = root / "data/kugou" / profile["file"]
                assert hashlib.sha256(path.read_bytes()).hexdigest() == profile["sha256"]
                generator = generators["generate_presets"]
                rate, original = generator.read_wave(path)
                other_rate = 44100 if rate == 48000 else 48000
                kernels = {rate: original, other_rate: generator.resample_ir(original, rate, other_rate)}
            for rate, kernel in sorted(kernels.items()):
                metadata = profile["rates"][str(rate)]
                assert len(kernel) == metadata["frames"]
                assert np.argmax(np.abs(kernel), axis=0).tolist() == metadata["peakFrames"]
                manifest.append(f"{preset_id}\t{rate}\t{max(metadata['peakFrames'])}\t{metadata['delayMicroseconds']}")
                for channels in ((1, 2) if preset_id == 0 else (2,)):
                    signal = kernel * np.array([0.5, 0.5 if channels == 1 else 0.25]) * np.float32(profile["gain"])
                    assert np.all(np.isfinite(signal)) and np.max(np.abs(signal)) < 0.98
                    fixture = work / f"expected-{preset_id}-{rate}-{channels}.pcm"
                    np.trunc(signal * 32768).astype("<i2").tofile(fixture)
                    fixtures.append(fixture)
        manifest_path = work / "presets.tsv"
        manifest_path.write_text("\n".join(manifest) + "\n", encoding="utf-8")
        fixtures.append(manifest_path)
        shutil.copy2(root / "data/kugou/effect-35.irs", work / "import-source.irs")
        fixtures.append(work / "import-source.irs")
        try:
            run([*adb, "shell", "mkdir", "-p", device])
            run([*adb, "push", work / "libik_impulse.so", dex / "classes.dex", *fixtures, device + "/"])
            if not args.processor_only:
                run([*adb, "push", work / "core-gate", device + "/core-gate"])
                run([*adb, "shell", "chmod", "755", device + "/core-gate"])
                run([*adb, "shell", device + "/core-gate"])
                run([*adb, "push", work / "import-gate", device + "/import-gate"])
                run([*adb, "shell", "chmod", "755", device + "/import-gate"])
                run([*adb, "shell", device + "/import-gate", device])
            run([*adb, "shell", f"CLASSPATH={device}/classes.dex app_process -Djava.library.path={device} "
                 f"/system/bin com.ryanheise.just_audio.IkImpulseProcessorGate {device}"
                 + (" startup" if args.startup_only else " performance" if args.performance_only else " transitions" if args.transitions_only else "")])
        finally:
            run([*adb, "shell", "rm", "-r", device])


if __name__ == "__main__":
    main()
