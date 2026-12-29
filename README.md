![会意 · 对方说，你看字幕。打字，就能回应。](docs/banner.png)

# 会意 · HuiYi

[English](README.en.md)　·　[使用指南](docs/GUIDE.zh-CN.md)　·　[自己构建](#自己构建)　·　[分享海报](docs/poster.png)

**一款为聋人和听障人士设计的原生 iPhone 对话工具。** 对方说话时，会意把普通话和英语实时转成字幕。你可以边看边打字，把回复放大给对方看，整个过程只用一个界面。

iOS 17+　/　SwiftUI　/　中英混合转写　/　本机识别　/　简体中文界面

## 从一句「请对着手机说话」开始

<table>
  <tr>
    <td width="33%"><img src="docs/screenshots/invite.png" alt="黑底大字提示对方朝手机说话，附有英文说明"></td>
    <td width="33%"><img src="docs/screenshots/conversation.png" alt="对方的语音在左边转成中英字幕，我的打字回复显示在右边"></td>
    <td width="33%"><img src="docs/screenshots/reply.png" alt="双击回复后，全屏展示下午两点可以吗"></td>
  </tr>
  <tr>
    <td><strong>01　给对方看提示</strong><br>把屏幕转过去，解释你会看字幕、打字回应。</td>
    <td><strong>02　在同一屏交谈</strong><br>看音波确认收音。对方说的话在左边，自己的回复在右边。</td>
    <td><strong>03　放大刚才的回复</strong><br>双击「我」的气泡，全屏给对方看。再双击，回到对话。</td>
  </tr>
</table>

走到窗口办事时，点「只转写」即可看字幕。两个人隔桌坐着，也可以切换到桌面展示，让对方从另一侧读到你的回复。

## 没跟上的那几句，可以回来再看

<table>
  <tr>
    <td width="33%"><img src="docs/screenshots/catch-up.png" alt="现场最新字幕和刚才三分钟的重点分开显示"></td>
    <td width="33%"><img src="docs/screenshots/plan.png" alt="看展的时间地点事件与确认状态分行列出，可跳回原句"></td>
    <td width="33%"><img src="docs/screenshots/minutes.png" alt="会议纪要含结论、可展开的议题、与我有关的事项和待办"></td>
  </tr>
  <tr>
    <td><strong>补看刚才</strong><br>回看最近 1、3 或 5 分钟的字幕。需要时再请 AI 整理重点。</td>
    <td><strong>日常复盘</strong><br>把时间、地点、事件和状态分开。点「原句」核对细节。</td>
    <td><strong>会议纪要</strong><br>展开议题查看讨论经过，核对决定和变更，勾选待办。</td>
  </tr>
</table>

图片取自 iPhone 13 Pro 模拟器。对话、音量和 AI 结果为演示数据，未使用真实录音。[查看全部截图](docs/screenshots) · [获取分享素材](docs/SHARE.md)

- **后台转写**　先在前台启动麦克风。切换应用或锁屏时可以继续转写，回来时优先从错过的第一句接着读。电话、麦克风被占用或系统结束进程可能中断收音。
- **多人模式（实验）**　在本机尝试按说话人分段。点标签可手动更正。抢话和短句仍可能分错，标签不代表真实身份。
- **录音与原句**　征得同意后可录音。支持仅保存文字、保留原声、标记重点和搜索。点原句定位，点播放才会出声。
- **可读性**　支持调整字幕大小、减少动态效果和关闭触感。收音状态同时有文字和视觉提示。

## 隐私和使用边界

| 功能 | 数据怎么处理 |
| --- | --- |
| 实时字幕、说话人区分、打字和录音 | 在 iPhone 上处理。模型随构建打包，日常转写无需联网或 API 密钥。「只转写」不保存原声。 |
| 已保存的记录 | 存在本机，排除在应用的 iCloud 云备份之外。卸载前请留意本机记录。多任务预览可能显示字幕和草稿。 |
| 可选的 DeepSeek 功能 | 需要自己的 API Key，保存在钥匙串。确认后发送预览的文字。复盘和补看会带编号，说话人标签默认关闭。长会议会多次请求，并另发分段要点进行合并。请求可能计费。 |

应用不会把录音或未展示的草稿发给 DeepSeek。请在确认前排除验证码、卡号、病历号等敏感内容。识别和 AI 都可能出错，尤其是姓名、数字、否定词和责任归属。重要事项请核对原话。

## 自己构建

这是 **1.7.1（17）源码版**，需要 Mac 和支持目标设备的 Xcode。首次准备资源需要 Python 3.9+ 和网络，脚本只用标准库。

```sh
git clone https://github.com/maeheelam-beep/HuiYi.git
cd HuiYi
python3 scripts/setup-assets.py
python3 scripts/setup-assets.py --verify-only
open Duologue.xcodeproj
```

1. 资源脚本从上游获取固定版本的模型和框架，首次约下载 237 MB，展开约 445 MB。脚本核对 SHA-256，校验失败会停止。预留额外的缓存和构建空间。
2. 选择 **Duologue** Scheme。可以先在模拟器查看界面。要装到 iPhone，请在 **Signing & Capabilities** 选择自己的 Team 和唯一的 Bundle Identifier，再运行。
3. 第一次启动转写时允许麦克风访问。建议先试「只转写」，无需配置 AI。

准备好资源后，可运行 `bash Tests/check.command` 执行本地回归检查和无签名 iPhone 编译。测试使用合成数据与模拟响应。详细说明见[构建和验证](docs/BUILD.md)。

## 组件和来源

- [X-ASR](https://github.com/Gilgamesh-J/X-ASR) 和 [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) 提供中英流式识别。[ONNX Runtime](https://github.com/microsoft/onnxruntime) 在本地运行模型。
- [LS-EEND](https://github.com/Audio-WestlakeU/FS-EEND) 与 [FluidInference 的 Core ML 转换版本](https://huggingface.co/FluidInference/ls-eend-coreml) 用于实验性多人区分。
- [依赖版本与校验值](ASR/Notices/Sources.txt)　·　[第三方许可](ASR/Notices)

如果你试过会意，欢迎在 [Issues](https://github.com/maeheelam-beep/HuiYi/issues) 说说哪一步不顺手。写明设备、系统和复现步骤即可。请用虚构对白替代私人记录。
