#!/bin/bash
# Offline tests only. No real microphone, credentials or network calls.
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/DuologueTest.XXXXXX")"
flags=(-swift-version 5 -module-cache-path "$scratch/modules")
echo "测试对话、录音和历史…"
xcrun swiftc "${flags[@]}" Core/*.swift Audio/PCMRecording.swift Tests/ArchiveCheck.swift -o "$scratch/archive"
"$scratch/archive"
echo "测试多人判定、说话人纠正和兼容性…"
xcrun swiftc "${flags[@]}" Core/SpeakerAttribution.swift Tests/SpeakerAttributionCheck.swift -o "$scratch/speaker"
"$scratch/speaker"
xcrun swiftc "${flags[@]}" Core/*.swift Audio/PCMRecording.swift Tests/SpeakerTurnCheck.swift -o "$scratch/turns"
"$scratch/turns"
echo "测试中英文断句和快捷回复…"
xcrun swiftc "${flags[@]}" Core/CaptionLayout.swift Tests/CaptionCheck.swift -o "$scratch/captions"
"$scratch/captions"
echo "测试 DeepSeek 请求与模拟响应…"
xcrun swiftc "${flags[@]}" Core/Models.swift Core/SpeakerTurns.swift Core/SpeakerAttribution.swift Services/DeepSeek*.swift Tests/DeepSeekCheck.swift -o "$scratch/deepseek"
"$scratch/deepseek"
plutil -lint Duologue.xcodeproj/project.pbxproj Resources/Info.plist Resources/PrivacyInfo.xcprivacy
for asset in ASR/Models/{decoder.onnx,encoder.int8.onnx,joiner.int8.onnx,tokens.txt,MeetingDIH2.mlmodelc/weights/weight.bin,MeetingDIH2.mlmodelc/model.mil,MeetingDIH2.mlmodelc/coremldata.bin}; do
  if [[ ! -s "$asset" ]]; then echo "缺少离线模型 $asset"; exit 1; fi
done
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
if ! xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1; then
  echo "以上离线测试通过。未发现 iOS SDK，尚未构建 iPhone 版本。请安装完整 Xcode 后再运行。"
  exit 2
fi
echo "正在检查 iOS 真机目标（不签名、不安装）…"
xcodebuild -project Duologue.xcodeproj -scheme Duologue -configuration Debug -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath "$scratch/DerivedData" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
echo "iOS 编译通过。临时产物位于 $scratch"
