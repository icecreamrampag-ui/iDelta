"""Заполняет шаблон Xcode-проекта GameMaker LTS 2022.0.3 (iOS) для DELTARUNE.

Цель: iPhone 8 Plus (A11, arm64), iOS 16.5, установка через TrollStore без подписи Apple.
Данные игры (games/) в проект не входят — их кладут в .app уже после сборки.
"""
import os
import re
import shutil
import sys

SRC = "template"
DST = "proj"
NAME = "DELTARUNE"

ARCH_REF = "7AD0C0DE000000000000A001"
ARCH_BUILD = "7AD0C0DE000000000000A002"
SUPPORT_GROUP = "7AD0C0DE000000000000A0FF"

VALUES = {
    "YYXCodeProjName": NAME,
    # имя под иконкой личной сборки (com.nullfmc.deltarune); публичная (com.idelta.letoxin) переименовывается
    # в «iDelta» в build.yml. Внутреннее имя проекта/бинарника остаётся DELTARUNE
    "YYDisplayName": "iDelta debug",
    "YYBundleIdentifier": "com.nullfmc.deltarune",
    "YYBundleShortVersionString": "1.0",
    "YYBundleBuildNumber": "1",
    "YYiOSMinVersion": "12.0",
    "YYXCodeTeamIdentifier": '""',
    "YYPushEnabled": "0",
    "YYIAPEnabled": "0",
    "YYGameCenterEnabled": "0",
    "YYRunnerAppDelegateClass": "iPad_RunnerAppDelegate",
    "YYSupportingFilesGroupID": SUPPORT_GROUP,
    # Единственный исходник проекта — пустой Game/arch.mm, как у GameMaker
    "YYGameFileRefSection": f'{ARCH_REF} /* arch.mm */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.cpp.objcpp; path = Game/arch.mm; sourceTree = "<group>"; }};',
    "YYGameGroupSection": f"{ARCH_REF} /* arch.mm */,",
    "YYGameBuildSection": f"{ARCH_BUILD} /* arch.mm in Sources */ = {{isa = PBXBuildFile; fileRef = {ARCH_REF} /* arch.mm */; }};",
    "YYGameSourceSection": f"{ARCH_BUILD} /* arch.mm in Sources */,",
    # Вставляется внутрь списка OTHER_LDFLAGS шаблона (там уже -objC, -all_load, -fobjc-arc)
    "YYOTHER_LDFLAGS": '"-lc++", "-lsqlite3", "-framework", Metal, "-framework", MetalKit, "-framework", GameController, "-framework", CoreMotion, "-framework", StoreKit, "-framework", CoreHaptics, "-framework", MediaPlayer, "-framework", CoreText, "-framework", WebKit, "-framework", AuthenticationServices, "-framework", UserNotifications, "-framework", BackgroundTasks, "-lz",',
    "YYBuildSettings": "ENABLE_BITCODE = NO;",
    # Info.plist: только горизонтальная ориентация, доступ к файлам через «Файлы»/Finder
    "YYSupportedOrientations": "<string>UIInterfaceOrientationLandscapeRight</string>\n\t\t<string>UIInterfaceOrientationLandscapeLeft</string>",
    "YYInitialOrientation": "UIInterfaceOrientationLandscapeRight",
    "YYDeviceFamilyEntry": "<key>UIDeviceFamily</key>\n\t<array>\n\t\t<integer>1</integer>\n\t\t<integer>2</integer>\n\t</array>",
    # Микрофон: без NSMicrophoneUsageDescription iOS закрывает приложение при первом обращении к нему
    # (в главе 4 есть бой, где нужен микрофон: audio_start_recording)
    "YYAdditionalEntries": "<key>UIFileSharingEnabled</key>\n\t<true/>\n\t<key>LSSupportsOpeningDocumentsInPlace</key>\n\t<true/>"
                           "\n\t<key>NSMicrophoneUsageDescription</key>\n\t<string>Chapter 4 has a fight where the game listens to the microphone. / В главе 4 есть бой, где игра слушает микрофон.</string>"
                           # кнопка скриншота («Настройки порта» → «Ещё функции»): без описания iOS закроет приложение
                           "\n\t<key>UIBackgroundModes</key>\n\t<array>\n\t\t<string>fetch</string>\n\t</array>\n\t<key>BGTaskSchedulerPermittedIdentifiers</key>\n\t<array>\n\t\t<string>com.idelta.versioncheck</string>\n\t</array>\n\t<key>NSPhotoLibraryAddUsageDescription</key>\n\t<string>The screenshot button saves a game frame to Photos. / Кнопка скриншота сохраняет кадр игры в «Фото».</string>",
    # Экран запуска: чёрный, картинка вписана
    "YYLaunchScreenFill": "scaleAspectFit",
    "YYLaunchScreenBackgroundRed": "0",
    "YYLaunchScreenBackgroundGreen": "0",
    "YYLaunchScreenBackgroundBlue": "0",
}

TEXT_EXT = {".pbxproj", ".plist", ".xib", ".storyboard", ".m", ".mm", ".h", ".pch", ".entitlements",
            ".xcscheme", ".strings", ".json", ".xcprivacy"}

unknown = set()


def fill(text):
    def repl(m):
        key = m.group(1)
        if key in VALUES:
            return VALUES[key]
        unknown.add(key)
        return ""  # секции расширений, покупок, Game Center и т.п. не нужны
    return re.sub(r"\$\{(YY[A-Za-z0-9_]+)\}", repl, text)


if os.path.exists(DST):
    shutil.rmtree(DST)

for root, dirs, files in os.walk(SRC):
    rel = os.path.relpath(root, SRC)
    out_root = os.path.join(DST, fill(rel)) if rel != "." else DST
    os.makedirs(out_root, exist_ok=True)
    for f in files:
        src = os.path.join(root, f)
        dst = os.path.join(out_root, fill(f))
        if os.path.splitext(f)[1] in TEXT_EXT:
            with open(src, encoding="utf-8", errors="surrogateescape") as fh:
                data = fh.read()
            with open(dst, "w", encoding="utf-8", errors="surrogateescape") as fh:
                fh.write(fill(data))
        else:
            shutil.copy2(src, dst)

# Библиотеку для симулятора не храним (она > 100 МБ и не нужна) — убираем её из описания xcframework
xcf_plist = os.path.join(DST, NAME, "Supporting Files", "yoyo_ios_runner_interpreted.xcframework", "Info.plist")
with open(xcf_plist, encoding="utf-8") as fh:
    plist = fh.read()
plist = re.sub(r"\s*<dict>\s*<key>LibraryIdentifier</key>\s*<string>ios-arm64_x86_64-simulator</string>.*?</dict>",
               "", plist, flags=re.S)
with open(xcf_plist, "w", encoding="utf-8") as fh:
    fh.write(plist)

left = []
for root, _, files in os.walk(DST):
    for f in files:
        if os.path.splitext(f)[1] in TEXT_EXT:
            with open(os.path.join(root, f), encoding="utf-8", errors="surrogateescape") as fh:
                if "${YY" in fh.read():
                    left.append(os.path.join(root, f))

print("Пустыми оставлены:", ", ".join(sorted(unknown)))
if left:
    print("НЕ ЗАПОЛНЕНО:", left)
    sys.exit(1)
print("OK:", DST)
