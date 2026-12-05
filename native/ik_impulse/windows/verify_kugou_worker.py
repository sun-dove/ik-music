"""隐藏 worker 的 PCM、重置、分块、原预设模块和协议异常正式验收门。"""

import argparse
import array
import hashlib
import json
import math
from pathlib import Path
import struct
import subprocess
import tempfile


MAGIC = 0x594B4757
PROFILE_NAMES = ("AirPods Pro", "AirPods", "iPod入耳式耳塞", "通用耳机")
MODULE_OFFSETS = {
    "卷积": 4, "Bass": 532, "Clarity": 548, "立体声扩展": 560,
    "VHE": 564, "Reverb": 580, "EQ": 620, "压缩": 696,
    "自动音量": 764, "听觉保护": 780, "电子管": 788,
}


def request(command, payload=b"", rate=0, frames=0, effect=0):
    return struct.pack("<8I", MAGIC, 1, command, rate, frames, effect, len(payload), 0) + payload


def initialize(engine, rate, effect, profile="", impulse=""):
    paths = [str(value).encode("utf-16-le") for value in (engine, profile, impulse)]
    payload = struct.pack("<3I", *[len(value) // 2 for value in paths]) + b"".join(paths)
    return request(1, payload, rate=rate, effect=effect)


def parse_responses(data):
    position = 0
    events = []
    while position < len(data):
        assert len(data) - position >= 32, "回复头被截断"
        magic, version, command, status, frames, delay, tail, size = struct.unpack_from("<3Ii4I", data, position)
        position += 32
        assert magic == MAGIC and version == 1
        assert size == frames * 8 and position + size <= len(data)
        events.append({"command": command, "status": status, "frames": frames,
                       "delay": delay, "tail": tail, "payload": data[position:position + size]})
        position += size
    return events


def run(worker, data):
    process = subprocess.run([str(worker)], input=data, capture_output=True,
                             timeout=20, creationflags=subprocess.CREATE_NO_WINDOW)
    assert not process.stderr, process.stderr.decode(errors="replace")
    return process.returncode, parse_responses(process.stdout)


def signal(rate, frames):
    values = array.array("f")
    for frame in range(frames):
        t = frame / rate
        for channel in range(2):
            values.append(0.08 * math.sin(2 * math.pi * (110 + channel * 55) * t)
                          + 0.04 * math.sin(2 * math.pi * (997 + channel * 100) * t)
                          + 0.02 * math.sin(2 * math.pi * (6347 - channel * 251) * t))
    return values


def render(worker, engine, rate, effect, profile="", impulse="", chunk=256, frames=65537):
    values = signal(rate, frames)
    data = bytearray(initialize(engine, rate, effect, profile, impulse))
    for _ in range(2):
        for start in range(0, frames, chunk):
            count = min(chunk, frames - start)
            data.extend(request(2, values[start * 2:(start + count) * 2].tobytes(), frames=count))
        data.extend(request(3))
    data.extend(request(4))
    code, events = run(worker, data)
    assert code == 0 and events and all(event["status"] == 0 for event in events), (profile, code, events)
    audio = [event["payload"] for event in events if event["command"] == 2]
    first = b"".join(audio[:len(audio) // 2])
    second = b"".join(audio[len(audio) // 2:])
    assert first == second and len(first) == frames * 8, "重置或帧数错误"
    output = array.array("f")
    output.frombytes(first)
    assert all(map(math.isfinite, output)), "输出出现无效数值"
    return output, {"rate": rate, "frames": frames, "chunk": chunk,
                    "delayFrames": events[0]["delay"], "tailFrames": events[0]["tail"],
                    "peak": max(map(abs, output)), "resetIdentical": True,
                    "sha256": hashlib.sha256(first).hexdigest()}


def protocol_gate(worker, engine, profiles, temporary):
    invalid = temporary / "无效脉冲.irs"
    invalid.write_bytes(b"invalid impulse")
    valid_init = initialize(engine, 48000, 1)
    cases = [
        ("错误magic", struct.pack("<8I", 1, 1, 1, 48000, 0, 1, 0, 0), 1),
        ("错误版本", struct.pack("<8I", MAGIC, 2, 1, 48000, 0, 1, 0, 0), 1),
        ("未知命令", request(99), 1),
        ("截断头部", valid_init[:17], 0),
        ("截断负载", valid_init[:-3], 1),
        ("缺失引擎", initialize(temporary / "missing.dll", 48000, 1), 2),
        ("引擎指纹错误", initialize(invalid, 48000, 1), 2),
        ("缺失预设", initialize(engine, 48000, 9, temporary / "missing.vpf"), 1),
        ("缺失脉冲", initialize(engine, 48000, 9, profiles / "通用耳机.vpf", temporary / "missing.irs"), 1),
        ("无效脉冲", initialize(engine, 48000, 9, profiles / "通用耳机.vpf", invalid), 1),
        ("无效采样率", initialize(engine, 32000, 1), 1),
        ("无效类型", initialize(engine, 48000, 19), 1),
        ("未初始化处理", request(2, b"\0" * 8, frames=1), 1),
        ("超量帧", valid_init + request(2, frames=8193), 1),
        ("无效PCM", valid_init + request(2, struct.pack("<2f", float("nan"), 0), frames=1), 5),
        ("重复初始化", valid_init * 2, 1),
        ("父端EOF", valid_init, 0),
    ]
    results = []
    for name, data, expected in cases:
        code, events = run(worker, data)
        assert code == expected, (name, code, expected)
        results.append({"name": name, "exit": code,
                        "statuses": [event["status"] for event in events]})
    return results


def module_gate(worker, engine, profiles, temporary):
    results = []
    for name in PROFILE_NAMES:
        profile = profiles / (name + ".vpf")
        source = profile.read_bytes()
        assert len(source) == 814 and source[:18] == b"ViPER4WindowsX\0\0\0\1"
        impulse = profiles / "通用耳机（脉冲部分）.irs" if name == "通用耳机" else ""
        baseline, info = render(worker, engine, 48000, 9, profile, impulse, frames=131072)
        modules = []
        for label, offset in MODULE_OFFSETS.items():
            if struct.unpack_from("<i", source, 18 + offset)[0] == 0:
                continue
            modified = bytearray(source)
            struct.pack_into("<i", modified, 18 + offset, 0)
            variant = temporary / (name + "-" + label + ".vpf")
            variant.write_bytes(modified)
            explicit = "" if label == "卷积" else impulse
            actual, detail = render(worker, engine, 48000, 9, variant, explicit, frames=131072)
            difference = max(abs(a - b) for a, b in zip(actual, baseline))
            assert difference > 0, (name, label, "开关没有响应差异")
            modules.append({"module": label, "payloadOffset": offset,
                            "maximumDifference": difference, "outputSha256": detail["sha256"]})
        results.append({"name": name, "sourceSha256": hashlib.sha256(source).hexdigest(),
                        "originalPreVolume": struct.unpack_from("<f", source, 18)[0],
                        "baseline": info, "modules": modules})
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--worker", required=True)
    parser.add_argument("--engine", required=True)
    parser.add_argument("--profiles", required=True)
    parser.add_argument("--output", required=True)
    args = parser.parse_args()
    worker, engine, profiles = (Path(value).resolve() for value in (args.worker, args.engine, args.profiles))
    output = Path(args.output).resolve()
    result = {"workerSha256": hashlib.sha256(worker.read_bytes()).hexdigest(),
              "engineSha256": hashlib.sha256(engine.read_bytes()).hexdigest(), "pcm": []}
    for rate in (44100, 48000):
        reference = None
        for chunk in (1, 127, 256, 512, 8192):
            actual, detail = render(worker, engine, rate, 1, chunk=chunk, frames=16384)
            if reference is not None:
                assert actual == reference, "经典3D丽音分块结果不一致"
            reference = actual
            result["pcm"].append({"name": "经典3D丽音", **detail})
        for name in PROFILE_NAMES:
            profile = profiles / (name + ".vpf")
            impulse = profiles / "通用耳机（脉冲部分）.irs" if name == "通用耳机" else ""
            reference = None
            for chunk in (127, 512, 8192):
                actual, detail = render(worker, engine, rate, 9, profile, impulse, chunk=chunk)
                if reference is not None:
                    assert actual == reference, (name, "分块结果不一致")
                reference = actual
                result["pcm"].append({"name": name, **detail})
    with tempfile.TemporaryDirectory(prefix="yueyin-worker-gate-") as location:
        temporary = Path(location)
        result["protocol"] = protocol_gate(worker, engine, profiles, temporary)
        result["modules"] = module_gate(worker, engine, profiles, temporary)
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({"result": "PASS", "pcmCases": len(result["pcm"]),
                      "protocolCases": len(result["protocol"]),
                      "moduleCases": sum(len(item["modules"]) for item in result["modules"]),
                      "workerSha256": result["workerSha256"]}, ensure_ascii=False))


if __name__ == "__main__":
    main()
