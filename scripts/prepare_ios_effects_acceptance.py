"""仅在独立音效门中增加 XCTest 源码与真实脉冲素材，不改正式工程文件。"""

import argparse
import hashlib
from pathlib import Path
import re
import shutil


def once(text: str, before: str, after: str) -> str:
    if text.count(before) != 1:
        raise ValueError(f'验收工程接缝不唯一：{before[:70]}')
    return text.replace(before, after, 1)


def prepare(root: Path) -> None:
    project = root / 'ios/Runner.xcodeproj/project.pbxproj'
    text = project.read_text(encoding='utf-8')
    if 'LukMusicEffectsLifecycleTests.mm' in text:
        raise ValueError('工程已接入独立音效门，不能重复修改')
    names = ['LukMusicEffectsLifecycleTests.mm', 'LukMusicEffectsDspTests.mm']
    for name in names:
        if not (root / 'ios/RunnerTests' / name).is_file():
            raise ValueError(f'缺少正式验收源码：{name}')
    builds = []
    references = []
    members = []
    sources = []
    for index, name in enumerate(names):
        source_id = f'A7180001000000000000000{index * 2 + 1}'
        build_id = f'A7180001000000000000000{index * 2 + 2}'
        builds.append(f'\t\t{build_id} /* {name} in Sources */ = {{isa = PBXBuildFile; fileRef = {source_id} /* {name} */; }};')
        references.append(f'\t\t{source_id} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.cpp.objcpp; path = {name}; sourceTree = "<group>"; }};')
        members.append(f'\t\t\t\t{source_id} /* {name} */,')
        sources.append(f'\t\t\t\t{build_id} /* {name} in Sources */,')
    folder = 'lukmusic-effects-fixtures'
    builds.append(f'\t\tA71800010000000000000006 /* {folder} in Resources */ = {{isa = PBXBuildFile; fileRef = A71800010000000000000005 /* {folder} */; }};')
    references.append(f'\t\tA71800010000000000000005 /* {folder} */ = {{isa = PBXFileReference; lastKnownFileType = folder; name = "{folder}"; path = "../build/ios/{folder}"; sourceTree = SOURCE_ROOT; }};')
    members.append(f'\t\t\t\tA71800010000000000000005 /* {folder} */,')
    text = once(text, '/* End PBXBuildFile section */', '\n'.join(builds) + '\n/* End PBXBuildFile section */')
    text = once(text, '/* End PBXFileReference section */', '\n'.join(references) + '\n/* End PBXFileReference section */')
    marker = '\t\t\t\tA71600010000000000000005 /* LukMusicPcmTapTests.swift */,'
    text = once(text, marker, marker + '\n' + '\n'.join(members))
    marker = '\t\t\t\tA71600010000000000000004 /* LukMusicPcmTapTests.swift in Sources */,'
    text = once(text, marker, marker + '\n' + '\n'.join(sources))
    marker = '\t\t\t\tA71600010000000000000006 /* lukmusic-pcm-fixtures in Resources */,'
    text = once(text, marker, marker + f'\n\t\t\t\tA71800010000000000000006 /* {folder} in Resources */,')
    for config in ('331C8088294A63A400263BE5', '331C8089294A63A400263BE5', '331C808A294A63A400263BE5'):
        match = re.search(r'(\t\t' + config + r' /\* \w+ \*/ = \{\n\t\t\tisa = XCBuildConfiguration;\n\t\t\tbuildSettings = \{)', text)
        if not match:
            raise ValueError('RunnerTests 编译配置接缝变化')
        text = once(text, match.group(0), match.group(0) + '''
                CLANG_CXX_LANGUAGE_STANDARD = "c++17";
                GCC_PREPROCESSOR_DEFINITIONS = ("$(inherited)", "LUKMUSIC_EFFECTS_ACCEPTANCE=1");
                HEADER_SEARCH_PATHS = ("$(inherited)", "$(SRCROOT)/../native/ik_spatial/ios");
                OTHER_LDFLAGS = ("$(inherited)", "-framework", "just_audio", "-framework", "AVFoundation", "-framework", "MediaToolbox");''')
    podspec = root / '.ik-packages/just_audio/darwin/just_audio.podspec'
    pod = podspec.read_text(encoding='utf-8')
    pod = once(pod, 'FFTCONVOLVER_DONT_USE_SSE=1',
               'FFTCONVOLVER_DONT_USE_SSE=1 LUKMUSIC_EFFECTS_ACCEPTANCE=1')

    fixtures = {
        '通用耳机（脉冲部分）.irs': 'f914c3adc2143b71428d8fbbc0933e6275205f7bd5aef3c5d1a41243a4dfdd28',
        '通用汽车音效.irs': '962ed1c46c0ba81a8e4451a1017043083c2c3d467a95a3816a44778508d220b2',
        '虚拟空间氛围感音效.irs': 'ed18183ad9ae663714c72f4b43dcd4a0811860b9aa0c931169805e8843086a0f',
        'Adaptive EQ Pro™.wav': 'b60ff166329ce343ea0864e5bd51d32b25039d8569100ef9b385b91321525d44',
        'ClearAudio+音效.irs': '43708f4c8e75057ee7fc2f145f46eddedb3cb40c85d05275e263b250e88863c1',
    }
    # 全部资源沿用正式目录的固定摘要，不把新读出的摘要当作期待值。
    library = (root / 'lib/video_app/ik/ik_impulse_library.dart').read_text(encoding='utf-8')
    for name, expected in fixtures.items():
        match = re.search(r"IkBundledImpulseAsset\(\s*'" + re.escape(name) + r"',\s*(?://[^\n]*\n\s*)?'([0-9a-f]{64})'", library)
        if not match:
            raise ValueError(f'不能定位正式资源固定摘要：{name}')
        if match.group(1) != expected:
            raise ValueError(f'正式资源摘要与已核验记录不一致：{name}')
        source = root / 'assets/audio-effects/android-presets' / name
        if hashlib.sha256(source.read_bytes()).hexdigest() != expected:
            raise ValueError(f'正式资源摘要不一致：{name}')
    output = root / 'build/ios' / folder
    output.mkdir(parents=True, exist_ok=True)
    for name in fixtures:
        shutil.copy2(root / 'assets/audio-effects/android-presets' / name, output / name)
    project.write_text(text, encoding='utf-8')
    podspec.write_text(pod, encoding='utf-8')
    print('独立音效门接入两组正式 XCTest 及五份真实资源；未改正式应用的 define。')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--project-root', type=Path, default=Path(__file__).resolve().parents[1])
    prepare(parser.parse_args().project_root.resolve())
