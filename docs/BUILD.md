# 构建和验证 · Build and test

[返回项目首页](../README.md) · [使用指南](GUIDE.zh-CN.md) · [English](../README.en.md)

## 准备资源

在仓库根目录使用 Python 3.9 或更高版本运行下列命令。脚本仅用标准库，无需登录或填写密钥。

```sh
python3 scripts/setup-assets.py
python3 scripts/setup-assets.py --verify-only
```

脚本从 GitHub Releases 和 Hugging Face 下载指定版本的语音识别模型、Core ML 多人区分模型和两个 iOS 框架。首次约下载 237 MB，展开后约 445 MB。请另留缓存和 Xcode 构建空间。

- 默认缓存为 `.asset-cache/`。脚本核对下载包及 55 个输出文件的 SHA-256。若出现文件冲突，它会停止并指出路径，请核对文件后再操作。
- 有完整缓存时可用 `python3 scripts/setup-assets.py --offline --cache /path/to/cache` 离线恢复。请把示例路径换成你的缓存目录。
- 不要提交下载缓存、ASR/Models、ASR/Frameworks、编译目录、签名或私人对话。组件出处见[版本与许可](../ASR/Notices/Sources.txt)。

## 编译

```sh
open Duologue.xcodeproj
```

使用支持目标设备系统的完整 Xcode，选择 **Duologue** Scheme。部署目标为 iOS 17.0，竖屏。真机安装时，在目标的 Signing & Capabilities 中选择自己的 Team，设置唯一的 Bundle Identifier。覆盖更新时保持相同的团队和应用标识。

## 本地检查

```sh
bash Tests/check.command
```

这个命令会检查会话、录音恢复、字幕断句、说话人、日常复盘和会议纪要，并运行无签名 iPhone 构建。文本与音频使用测试数据，DeepSeek 使用内存中的模拟响应。

建议另外在自己的 iPhone 验证实际麦克风、锁屏收音、来电中断、键盘布局和触感。模拟器不能证明真实环境下的识别准确率或续航表现。

## English

Run the two setup commands above from the repository root. With the entire cache available, use `--offline --cache /path/to/cache` to restore assets without a network connection. After setup, run `bash Tests/check.command` for offline regression checks and an unsigned iOS build. It does not use a real microphone, credentials, or a paid API. Test actual capture, interruptions and haptics separately on a device.
