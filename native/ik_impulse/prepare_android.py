"""向固定私有 just_audio 插件追加脉冲处理器，保持既有空间音效接线。"""
import argparse
import hashlib
from pathlib import Path
import shutil

parser = argparse.ArgumentParser()
parser.add_argument("--package-dir", required=True)
args = parser.parse_args()
package = Path(args.package_dir).resolve()
if ".ik-packages" not in package.parts:
    raise SystemExit("仅允许修改 .ik-packages 内的隔离构建包")
if "version: 0.9.46" not in (package / "pubspec.yaml").read_text(encoding="utf-8"):
    raise SystemExit("仅支持固定 just_audio 0.9.46")
root = Path(__file__).resolve().parent
java = package / "android/src/main/java/com/ryanheise/just_audio"
player = java / "AudioPlayer.java"
text = player.read_text(encoding="utf-8")
if "private IkImpulseProcessor impulseProcessor;" not in text:
    assert text.count("private ExoPlayer player;") == 1
    assert text.count("new IkSpatialProcessor()") == 1, "需要先接入已有空间音效处理器"
    assert text.count("ExoPlayer.Builder builder = new ExoPlayer.Builder(context,") == 1
    assert text.count("player.release();") == 1
    text = text.replace("private ExoPlayer player;", "private ExoPlayer player;\n    private IkImpulseProcessor impulseProcessor;")
    text = text.replace("ExoPlayer.Builder builder = new ExoPlayer.Builder(context,",
                        "impulseProcessor = new IkImpulseProcessor();\n            ExoPlayer.Builder builder = new ExoPlayer.Builder(context,")
    text = text.replace("new IkSpatialProcessor()", "new IkSpatialProcessor(), impulseProcessor")
    text = text.replace("player.release();", "player.release();\n            impulseProcessor.dispose();\n            impulseProcessor = null;")
    player.write_text(text, encoding="utf-8")
plugin = java / "JustAudioPlugin.java"
text = plugin.read_text(encoding="utf-8")
if "IkImpulseProcessor.attach(messenger);" not in text:
    assert text.count("IkSpatialProcessor.attach(messenger);") == 1
    assert text.count("IkSpatialProcessor.detach();") == 1
    text = text.replace("IkSpatialProcessor.attach(messenger);", "IkSpatialProcessor.attach(messenger);\n        IkImpulseProcessor.attach(messenger);")
    text = text.replace("IkSpatialProcessor.detach();", "IkSpatialProcessor.detach();\n        IkImpulseProcessor.detach();")
    plugin.write_text(text, encoding="utf-8")
shutil.copy2(root / "android/IkImpulseProcessor.java", java)
native = package / "android/src/main/ik_impulse"
native.mkdir(parents=True, exist_ok=True)
for name in ("ik_impulse.cpp", "ik_impulse.h", "ik_impulse_import.cpp", "ik_impulse_import.h", "ik_clear_data.h", "ik_preset_data.h"):
    shutil.copy2(root / name, native / name)
shutil.copytree(root / "fftconvolver", native / "fftconvolver", dirs_exist_ok=True)
for name in ("ik_impulse_jni.cpp", "CMakeLists.txt"):
    shutil.copy2(root / "android" / name, native / name)
spatial_cmake = package / "android/src/main/ik_spatial/CMakeLists.txt"
text = spatial_cmake.read_text(encoding="utf-8")
addition = "add_subdirectory(../ik_impulse ${CMAKE_CURRENT_BINARY_DIR}/ik_impulse)"
if addition not in text:
    spatial_cmake.write_text(text + "\n" + addition + "\n", encoding="utf-8")
proguard = package / "android/ik-spatial.pro"
text = proguard.read_text(encoding="utf-8")
addition = "-keep class com.ryanheise.just_audio.IkImpulseProcessor { *; }"
if addition not in text:
    proguard.write_text(text + addition + "\n", encoding="utf-8")
shutil.copy2(root / "NOTICE.md", package / "Clear-impulse-NOTICE.md")
shutil.copy2(root / "fftconvolver/COPYING.txt", package / "FFTConvolver-LICENSE")
print("多预设脉冲处理器已接入指定私有包，默认关闭不创建卷积核。")
for path in (player, plugin, java / "IkImpulseProcessor.java", spatial_cmake, proguard, *sorted(native.rglob("*"))):
    if path.is_file():
        print(path.relative_to(package), hashlib.sha256(path.read_bytes()).hexdigest())
