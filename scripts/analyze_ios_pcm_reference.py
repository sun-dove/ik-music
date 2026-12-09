"""离线量化 Apple 完整参考与全部捕获窗口；诊断结果不改变原 PCM 门。"""

from __future__ import annotations

import argparse
from fractions import Fraction
import hashlib
import json
from pathlib import Path
import re
import sys
import tempfile

import numpy as np


EXPECTED_GENERATIONS = {
    ("cold-start-1s", "target"), ("cold-start-6s", "target"),
    *((scene, generation) for scene in (
        "fresh-item-forward", "fresh-item-backward",
        "reattached-tap-forward", "reattached-tap-backward",
    ) for generation in ("old", "new")),
}
HASH = re.compile(r"[0-9a-f]{64}\Z")


def require(condition, message):
    if not condition:
        raise ValueError(message)


def integer(value, label, minimum=0):
    require(type(value) is int and value >= minimum, f"{label}不是有效整数")
    return value


def time_frame(chunk):
    flags = integer(chunk["ptsFlags"], "ptsFlags")
    require(flags & 1 and not flags & (4 | 8 | 16), "参考PTS不是有限数值")
    require(chunk["ptsEpoch"] == 0, "参考PTS epoch不是0")
    return Fraction(chunk["ptsValue"] * 48000, integer(chunk["ptsScale"], "ptsScale", 1))


def validate_chunks(chunks, frames):
    require(isinstance(chunks, list) and chunks, "完整参考缺少chunk表")
    offset, previous_end = 0, None
    for chunk in chunks:
        require(chunk["first"] == offset, "参考chunk数组有缺口/重叠")
        count = integer(chunk["frames"], "chunk.frames", 1)
        at = time_frame(chunk)
        require(previous_end is None or at == previous_end, "参考chunk PTS不连续")
        asbd = chunk["asbd"]
        require(asbd["sampleRate"] == 48000 and asbd["channels"] == 2 and
                asbd["bits"] == 32 and asbd["bytesPerFrame"] == 8 and
                asbd["formatID"] == 1819304813 and asbd["flags"] & 1 and
                not asbd["flags"] & (2 | 32), "参考chunk ASBD不是双声道Float32LE")
        offset += count
        previous_end = at + count
    require(offset == frames, "参考chunk表未覆盖全部帧")


def planar_fnv(words):
    result = 14695981039346656037
    for channel in range(2):
        for word in words[:, channel]:
            result = ((result ^ int(word)) * 1099511628211) & 0xffffffffffffffff
    return f"{result:x}"


def load_reference(manifest_path, pcm_path):
    metadata = json.loads(manifest_path.read_text(encoding="utf-8"))
    require(metadata["schemaVersion"] == 1 and
            metadata["kind"] == "LukMusicApplePCMReference", "参考manifest格式不符")
    frames = integer(metadata["frameCount"], "frameCount", 1)
    require(frames <= 1_048_576 and metadata["sampleRate"] == 48000 and
            metadata["channels"] == 2 and metadata["sampleFormat"] == "Float32" and
            metadata["byteOrder"] == "little" and metadata["nativeByteOrder"] == "little" and
            metadata["interleaved"] is True and
            metadata["channelOrder"] == ["left", "right"] and
            metadata["completeDecode"] is True, "参考格式/完整性标识不符")
    require(pcm_path.stat().st_size == metadata["byteLength"] == frames * 8, "参考PCM长度不符")
    data = pcm_path.read_bytes()
    require(HASH.fullmatch(metadata["pcmSha256"]) and
            hashlib.sha256(data).hexdigest() == metadata["pcmSha256"], "参考PCM SHA256不符")
    require(HASH.fullmatch(metadata["fixtureSha256"]) and
            integer(metadata["fixtureByteLength"], "fixtureByteLength", 1) > 0,
            "参考缺少素材身份")
    words = np.frombuffer(data, dtype="<u4").reshape(-1, 2)
    require(planar_fnv(words) == metadata["planarWordsFnv1a64"], "参考平面整块FNV不符")
    validate_chunks(metadata["chunks"], frames)
    values = words.view("<f4").astype(np.float64)
    require(np.isfinite(values).all(), "参考存在非有限Float32")
    return metadata, words, values


def records_from_json(path):
    obj = json.loads(path.read_text(encoding="utf-8"))
    if isinstance(obj, dict) and "generations" in obj:
        records = obj["generations"]
        records = list(records.values()) if isinstance(records, dict) else records
    elif isinstance(obj, list):
        records = obj
    else:
        records = [obj]
    require(all(isinstance(e, dict) and "trace" in e for e in records), "输入不是完整世代JSON")
    return records


def validate_record(record, metadata, allow_unbound=False):
    require(record["referenceFrames"] == metadata["frameCount"] and
            record["referenceChunks"] == metadata["chunks"], "世代参考PTS/ASBD与导出manifest不符")
    exported = record.get("referenceExport")
    if exported is not None:
        require(exported == metadata, "世代引用的完整参考manifest不同")
    else:
        require(allow_unbound, "旧世代未记录参考SHA；必须明确--allow-unbound-historical")
    trace, captured, snapshot = record["trace"], record["capturedWindows"], record["snapshot"]
    require(len(trace) == snapshot["traceCount"] <= snapshot["traceCapacity"], "trace未完整保存")
    require([e["sequence"] for e in trace] == list(range(1, len(trace) + 1)), "trace序号不连续")
    require(snapshot["callbacksEntered"] == snapshot["callbacksCompleted"] and
            snapshot["inFlight"] == 0, "回调未完整收尾")
    callback_rows = [e for e in trace if e["event"] == 1]
    require([e["callback"] for e in callback_rows] ==
            list(range(1, snapshot["callbacksCompleted"] + 1)), "回调缺项/重排")
    payloads = {integer(e["sequence"], "capture.sequence", 1): e["windows"] for e in captured}
    require(len(payloads) == len(captured) and set(payloads) ==
            {e["sequence"] for e in callback_rows}, "捕获窗口与回调没有一一对应")
    blocks = []
    for row in callback_rows:
        frames = integer(row["returned"], "returned")
        require(frames <= row["requested"] and row["contentCapture"] == 1 and
                row["contentLayout"] in (1, 2), "回调帧数/内容捕获无效")
        windows = payloads[row["sequence"]]
        require(len(windows) == 5, "回调缺少五个窗口")
        decoded = []
        for index, raw in enumerate(windows):
            start = integer(row[f"window{index}Start"], "window.start")
            count = integer(row[f"window{index}Count"], "window.count")
            require(count <= 32 and start + count <= frames and isinstance(raw, list) and
                    len(raw) == count * 2 and all(type(e) is int and 0 <= e <= 0xffffffff for e in raw),
                    "窗口长度/位值/边界不完整")
            bits = np.asarray(raw, dtype="<u4").reshape(-1, 2)
            values = bits.view("<f4").astype(np.float64)
            require(np.isfinite(values).all(), "窗口含非有限Float32")
            decoded.append((start, bits, values))
        blocks.append((row, decoded))
    return blocks


def metrics(actual, expected, actual_bits=None, expected_bits=None):
    actual, expected = np.asarray(actual).ravel(), np.asarray(expected).ravel()
    require(actual.shape == expected.shape and actual.size > 0, "残差样本对无效")
    residual = actual - expected
    energy = float(expected @ expected)
    actual_energy = float(actual @ actual)
    ac, ex = actual - actual.mean(), expected - expected.mean()
    denominator = float(np.linalg.norm(ac) * np.linalg.norm(ex))
    gain = float(actual @ expected) / energy if energy > 0 else None
    result = {
        "samples": int(actual.size), "maximumAbsoluteError": float(np.abs(residual).max()),
        "rmsError": float(np.sqrt(np.mean(residual * residual))),
        "relativeRmsError": float(np.linalg.norm(residual) / np.sqrt(energy)) if energy > 0 else None,
        "pearsonCorrelation": float(np.clip((ac @ ex) / denominator, -1, 1)) if denominator > 0 else None,
        "leastSquaresGainActualOverReference": gain,
        "gainAdjustedRmsError": float(np.sqrt(np.mean((actual - gain * expected) ** 2))) if gain is not None else None,
        "actualRms": float(np.sqrt(actual_energy / actual.size)),
        "referenceRms": float(np.sqrt(energy / actual.size)),
    }
    if actual_bits is not None:
        result["bitEqualSamples"] = int(np.count_nonzero(actual_bits.ravel() == expected_bits.ravel()))
    return result


def at_offset(reference_words, reference, windows, offset):
    details, actuals, expecteds, actual_bits, expected_bits = [], [], [], [], []
    for index, (start, bits, values) in enumerate(windows):
        count = len(bits)
        if not count:
            details.append({"window": index, "status": "empty", "samples": 0})
            continue
        lower, upper = offset + start, offset + start + count
        if lower < 0 or upper > len(reference):
            details.append({"window": index, "status": "outsideReference", "samples": count * 2})
            continue
        expected = reference[lower:upper]
        expected_word = reference_words[lower:upper]
        details.append({"window": index, "status": "compared", "referenceOffset": lower,
                        **metrics(values, expected, bits, expected_word),
                        "channels": [metrics(values[:, ch], expected[:, ch], bits[:, ch], expected_word[:, ch]) for ch in range(2)]})
        actuals.append(values.ravel())
        expecteds.append(expected.ravel())
        actual_bits.append(bits.ravel())
        expected_bits.append(expected_word.ravel())
    aggregate = metrics(np.concatenate(actuals), np.concatenate(expecteds),
                        np.concatenate(actual_bits), np.concatenate(expected_bits)) if actuals else None
    return {"referenceBlockOffset": offset, "windows": details, "aggregate": aggregate,
            "allCapturedSamplesCompared": all(e["status"] != "outsideReference" for e in details)}


def full_reference_search(reference, frames, windows):
    """对完整参考中所有完整回调起点计算五窗口联合Pearson，不抽样。"""
    require(0 < frames <= len(reference), "回调长度无法在完整参考中搜索")
    pattern = np.zeros((frames, 2), dtype=np.float64)
    actual, count = [], 0
    for start, _, values in windows:
        pattern[start:start + len(values)] += values
        actual.extend(values.ravel())
        count += values.size
    require(count > 0, "无可搜索窗口")
    actual = np.asarray(actual)
    centered_energy = float(((actual - actual.mean()) ** 2).sum())
    if centered_energy == 0:
        return {"status": "constantCapturedSignal", "offsetsExamined": 0}
    n = len(reference) - frames + 1
    fft_size = 1 << (len(reference) + frames - 2).bit_length()
    product = np.zeros(n)
    for channel in range(2):
        convolution = np.fft.irfft(np.fft.rfft(reference[:, channel], fft_size) *
                                   np.fft.rfft(pattern[::-1, channel], fft_size), fft_size)
        product += convolution[frames - 1:frames - 1 + n]
    ref_sum, ref_square = np.zeros(n), np.zeros(n)
    cumulative = np.concatenate(([0.0], np.cumsum(reference.sum(axis=1))))
    cumulative_square = np.concatenate(([0.0], np.cumsum((reference * reference).sum(axis=1))))
    for start, _, values in windows:
        size = len(values)
        ref_sum += cumulative[start + size:start + size + n] - cumulative[start:start + n]
        ref_square += cumulative_square[start + size:start + size + n] - cumulative_square[start:start + n]
    numerator = product - ref_sum * float(actual.sum()) / count
    denominator = np.sqrt(np.maximum(0, ref_square - ref_sum * ref_sum / count) * centered_energy)
    correlations = np.divide(numerator, denominator, out=np.full(n, -np.inf), where=denominator > 0)
    valid = np.isfinite(correlations)
    require(valid.any(), "完整参考内没有可计算相关的位置")
    correlations[valid] = np.clip(correlations[valid], -1, 1)
    best = int(np.argmax(correlations))
    ranked = np.argsort(correlations)[-min(3, n):][::-1]
    return {"status": "diagnosticOnly", "offsetsExamined": n, "searchFirstOffset": 0,
            "searchLastOffset": n - 1, "searchDomain": "all_full_callback_offsets_in_reference",
            "constantReferenceOffsets": int(np.count_nonzero(~valid)),
            "bestOffset": best, "bestCorrelation": float(correlations[best]),
            "topOffsets": [{"offset": int(i), "correlation": float(correlations[i])}
                           for i in ranked if np.isfinite(correlations[i])],
            "searchUsesAllFiveWindows": True, "contentGateDecision": "unchanged"}


def label_offset(row, chunks):
    flags = row["startFlags"]
    if not flags & 1 or flags & (4 | 8 | 16) or row["startScale"] <= 0 or row["startEpoch"] != 0:
        return None
    frame = Fraction(row["startValue"] * 48000, row["startScale"])
    for chunk in chunks:
        relative = frame - time_frame(chunk)
        if 0 <= relative < chunk["frames"] and relative.denominator == 1:
            return chunk["first"] + int(relative)
    return None


def analyze_records(records, metadata, words, reference, allow_unbound=False):
    keys = [(e["scene"], e["generation"]) for e in records]
    require(len(keys) == len(set(keys)) and set(keys) == EXPECTED_GENERATIONS,
            "必须提供六场景十世代，不能重复、抽样或跳过")
    generations, callback_count, window_count, sample_count = [], 0, 0, 0
    search_cache = {}
    for record in records:
        callbacks = []
        for row, windows in validate_record(record, metadata, allow_unbound):
            callback_count += 1
            window_count += len(windows)
            sample_count += sum(v.size for _, _, v in windows)
            result = {"sequence": row["sequence"], "callback": row["callback"],
                      "returned": row["returned"], "firstNonzeroFrame": row["firstNonzeroFrame"],
                      "capturedSamples": sum(v.size for _, _, v in windows),
                      "originalContentHash": f"{row['contentHash'] & 0xffffffffffffffff:x}"}
            expected = label_offset(row, metadata["chunks"])
            result["atPts"] = at_offset(words, reference, windows, expected) if expected is not None else {
                "status": "invalid_or_unmapped_pts", "allCapturedSamplesCompared": False}
            if row["firstNonzeroFrame"] < 0:
                require(all(not np.any(v) for _, _, v in windows), "全零标识与捕获窗口不符")
                result["globalSearch"] = {"status": "zero_sink_not_unique_content", "contentGateDecision": "unchanged"}
            else:
                signature = (row["returned"], tuple((start, bits.tobytes()) for start, bits, _ in windows))
                if signature not in search_cache:
                    search_cache[signature] = full_reference_search(reference, row["returned"], windows)
                search = dict(search_cache[signature])
                if "bestOffset" in search:
                    search["allWindowResiduals"] = at_offset(words, reference, windows, search["bestOffset"])
                    search["offsetMinusPtsFrames"] = search["bestOffset"] - expected if expected is not None else None
                result["globalSearch"] = search
            callbacks.append(result)
        generations.append({"scene": record["scene"], "generation": record["generation"],
                            "targetSeconds": record["targetSeconds"],
                            "referenceBinding": "sha256_bound" if record.get("referenceExport") else "historical_pts_only_unbound",
                            "originalIssues": record["issues"],
                            "originalExecutionIssues": record.get("executionIssues", []),
                            "callbacks": callbacks})
    return {"schemaVersion": 1, "purpose": "离线残差诊断，不替代逐位/hash/生命周期门",
            "pcmSha256": metadata["pcmSha256"], "frameCount": len(reference),
            "generations": generations, "coverage": {"generations": len(generations),
            "callbacks": callback_count, "capturedWindows": window_count,
            "capturedSamplesIncludingRepeatedWindows": sample_count, "uniqueWindowSearches": len(search_cache)},
            "historicalReferenceNotCryptographicallyBound": any(not e.get("referenceExport") for e in records),
            "contentGateDecision": "unchanged", "nativeProductionTapModified": False,
            "uncapturedCallbackSamples": "not_exported_not_compared"}


def self_test():
    rng = np.random.default_rng(20261209)
    values = rng.normal(0, 0.1, (256, 2)).astype("<f4").astype(np.float64)
    bits = values.astype("<f4").view("<u4")
    offsets = [0, 16, 32, 0, 32]

    def windows(gain=1.0):
        return [(i, (values[37+i:37+i+8] * gain).astype("<f4").view("<u4"),
                 (values[37+i:37+i+8] * gain).astype("<f4").astype(np.float64)) for i in offsets]

    def rejected(action, label):
        try:
            action()
        except ValueError:
            return
        raise ValueError(f"自测应当拒绝：{label}")

    exact = windows()
    search = full_reference_search(values, 48, exact)
    require(search["bestOffset"] == 37 and search["offsetsExamined"] == 209, "自测完整偏移搜索失败")
    direct = at_offset(bits, values, exact, 37)
    require(direct["aggregate"]["maximumAbsoluteError"] == 0 and
            direct["aggregate"]["bitEqualSamples"] == 80, "自测精确比较失败")
    scaled = windows(0.5)
    require(full_reference_search(values, 48, scaled)["bestOffset"] == 37, "自测增益搜索失败")
    residual = at_offset(bits, values, scaled, 37)["aggregate"]
    require(abs(residual["leastSquaresGainActualOverReference"] - 0.5) < 1e-12 and
            residual["rmsError"] > 0 and residual["pearsonCorrelation"] > 0.999999, "自测增益诊断失败")
    require(at_offset(bits, values, exact, 38)["aggregate"]["rmsError"] > 0, "自测错位未报告残差")
    require(not at_offset(bits, values, exact, -1)["allCapturedSamplesCompared"], "自测越界未标注")
    require(metrics([0, 0], [0, 0])["pearsonCorrelation"] is None, "自测静音伪造相关")
    chunks = [{"first": 0, "frames": 256, "ptsValue": 0, "ptsScale": 48000,
               "ptsFlags": 1, "ptsEpoch": 0,
               "asbd": {"sampleRate": 48000, "channels": 2, "bits": 32,
                        "bytesPerFrame": 8, "formatID": 1819304813, "flags": 9}}]
    pcm = bits.tobytes()
    metadata = {"schemaVersion": 1, "kind": "LukMusicApplePCMReference",
                "sampleRate": 48000, "channels": 2, "frameCount": 256,
                "sampleFormat": "Float32", "byteOrder": "little", "nativeByteOrder": "little", "interleaved": True,
                "channelOrder": ["left", "right"], "completeDecode": True,
                "byteLength": len(pcm), "pcmSha256": hashlib.sha256(pcm).hexdigest(),
                "fixtureSha256": hashlib.sha256(b"fixture").hexdigest(), "fixtureByteLength": 7,
                "planarWordsFnv1a64": planar_fnv(bits), "chunks": chunks}
    # 只创建本次独有临时目录，退出自动清理，测试样本不留在仓库。
    with tempfile.TemporaryDirectory(prefix="lukmusic-pcm-reference-self-") as directory:
        pcm_path, manifest_path = Path(directory) / "reference.f32le", Path(directory) / "manifest.json"
        pcm_path.write_bytes(pcm)
        manifest_path.write_text(json.dumps(metadata), encoding="utf-8")
        _, loaded_words, loaded = load_reference(manifest_path, pcm_path)
        require(np.array_equal(loaded_words, bits) and np.array_equal(loaded, values), "自测端序导入失败")
        pcm_path.write_bytes(bytes([pcm[0] ^ 1]) + pcm[1:])
        rejected(lambda: load_reference(manifest_path, pcm_path), "错误hash")
    row = {"sequence": 1, "event": 1, "callback": 1, "returned": 48, "requested": 48,
           "contentCapture": 1, "contentLayout": 1, "firstNonzeroFrame": 0,
           "startFlags": 1, "startValue": 37, "startScale": 48000, "startEpoch": 0,
           "contentHash": 1}
    for index, offset in enumerate(offsets):
        row[f"window{index}Start"], row[f"window{index}Count"] = offset, 8
    record = {"referenceFrames": 256, "referenceChunks": chunks, "referenceExport": metadata,
              "trace": [row], "snapshot": {"traceCount": 1, "traceCapacity": 512,
              "callbacksEntered": 1, "callbacksCompleted": 1, "inFlight": 0},
              "capturedWindows": [{"sequence": 1, "windows": [b.ravel().tolist() for _, b, _ in exact]}],
              "issues": ["原严格内容门失败"], "targetSeconds": 1}
    require(len(validate_record(record, metadata)) == 1, "自测完整窗口读取失败")
    damaged = json.loads(json.dumps(record))
    damaged["capturedWindows"][0]["windows"].pop()
    rejected(lambda: validate_record(damaged, metadata), "缺窗口")
    historical = {key: value for key, value in record.items() if key != "referenceExport"}
    rejected(lambda: validate_record(historical, metadata), "旧记录未明确允许")
    require(len(validate_record(historical, metadata, True)) == 1, "旧记录诊断标识失败")
    records = [{**record, "scene": scene, "generation": generation}
               for scene, generation in sorted(EXPECTED_GENERATIONS)]
    report = analyze_records(records, metadata, bits, values)
    require(report["coverage"]["generations"] == 10 and
            report["coverage"]["capturedWindows"] == 50 and
            report["coverage"]["capturedSamplesIncludingRepeatedWindows"] == 800 and
            all(e["originalIssues"] == record["issues"] for e in report["generations"]) and
            report["contentGateDecision"] == "unchanged", "全十世代诊断改变旧门或覆盖不全")
    rejected(lambda: analyze_records(records[:-1], metadata, bits, values), "缺世代")
    print(json.dumps({"selfTest": "passed", "scenarios": 11,
                      "realAppleReference": "not_run", "contentGateDecision": "unchanged"}, ensure_ascii=False))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path)
    parser.add_argument("--pcm", type=Path)
    parser.add_argument("--evidence", action="append", type=Path)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--allow-unbound-historical", action="store_true",
                        help="明确允许旧十世代没有reference SHA绑定，仅作诊断，报告会标未绑定")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        self_test()
        return
    require(args.manifest and args.pcm and args.evidence and args.output, "需manifest、PCM、全部世代evidence和output")
    metadata, words, reference = load_reference(args.manifest, args.pcm)
    records = [record for path in args.evidence for record in records_from_json(path)]
    result = analyze_records(records, metadata, words, reference, args.allow_unbound_historical)
    with args.output.open("x", encoding="utf-8") as destination:
        json.dump(result, destination, ensure_ascii=False, indent=2, allow_nan=False)
        destination.write("\n")
    print(json.dumps({"output": str(args.output), "coverage": result["coverage"],
                      "historicalReferenceNotCryptographicallyBound": result["historicalReferenceNotCryptographicallyBound"],
                      "contentGateDecision": "unchanged"}, ensure_ascii=False))


if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError, TypeError) as error:
        print(f"PCM诊断输入或完整性失败：{error}", file=sys.stderr)
        raise SystemExit(1) from error
