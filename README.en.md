# HuiYi · 会意

[简体中文](README.md) · [Build and test](docs/BUILD.md) · [Screenshots](docs/screenshots)

**Live captions and typed replies for face-to-face conversations.** HuiYi is a native iPhone app for Deaf and hard-of-hearing people. The interface is in Simplified Chinese. The on-device recognizer handles Mandarin, English, and speech that switches between them.

<table>
<tr>
<td width="33%"><img src="docs/screenshots/invite.png" alt="A bilingual prompt invites the other person to speak into the phone"></td>
<td width="33%"><img src="docs/screenshots/conversation.png" alt="Live captions on the left and typed replies on the right"></td>
<td width="33%"><img src="docs/screenshots/reply.png" alt="A typed reply enlarged to fill the screen"></td>
</tr>
<tr><td>Show a bilingual prompt.</td><td>Read and type in one view.</td><td>Double-tap a reply to enlarge it.</td></tr>
</table>

Imagine making plans at a museum. You can read a suggestion as it comes in, type a different time, and show it across the table. When you turn the phone back, you can pick up where you left off.

- **Stay in the conversation.** Start capture in the foreground. It can continue when you switch apps or lock the screen. Calls and competing microphone use may interrupt it. The input is the microphone, not audio from other apps.
- **Catch up.** Revisit the last one, three, or five minutes. Live captions remain separate from the excerpt selected for AI review.
- **Keep what matters.** With permission, record a conversation and save the text alone or keep the audio too. Bookmark a line, search saved conversations, and jump to the source of a summary.
- **Review a meeting.** Expand topics, check decisions and changes, and tick off tasks. Speaker labels are experimental and editable. They do not identify people.

## Want help wording a reply?

After the other person speaks, tap **+ → 帮我回复**. Check the one line shown and confirm before it goes to DeepSeek. Choose a suggestion, edit it, then tap **展示** to show it. If you have already started typing, you can append the suggestion or replace your draft.

<table>
<tr>
<td width="50%"><img src="docs/screenshots/ai-reply-preview.png" width="308" alt="Only the question about when to meet is selected for DeepSeek"></td>
<td width="50%"><img src="docs/screenshots/ai-replies.png" width="308" alt="Three editable suggestions for when to meet"></td>
</tr>
</table>

For first-time setup, open **… → 设置 → DeepSeek**, enter your personal API key, and tap **保存到本机**. AI requests require a network connection and may cost money. Live captions and typing work without a key.

[Illustrated AI guide in Chinese](docs/screenshots/README.md#ai-怎么用) · [AI guide PDF in Chinese](docs/screenshots/HuiYi-AI.pdf)

## What stays on the phone

Captions, audio capture, and speaker separation run on the device. Basic use requires no account, API key, or runtime download. App-switcher previews can show captions and drafts.

Optional AI replies, catch-up, and reviews use your own DeepSeek key stored in Keychain. Review the text before confirming. Review requests use local sequence numbers and optional speaker labels. Long meetings can trigger multiple paid requests, including a final synthesis of generated notes. Audio and unshown drafts are excluded. Remove sensitive details before sending and check important facts against the original conversation.

## Build from source

Use a Mac with Xcode, Python 3.9+ and an iPhone running iOS 17 or later. The first setup downloads about 237 MB from the original publishers and verifies the assets. Select the **Duologue** scheme, set your own signing team and unique bundle identifier, and run on your iPhone.

```sh
git clone https://github.com/maeheelam-beep/HuiYi.git
cd HuiYi
python3 scripts/setup-assets.py
python3 scripts/setup-assets.py --verify-only
open Duologue.xcodeproj
```

See [dependency sources](ASR/Notices/Sources.txt) and [third-party notices](ASR/Notices). The screenshots use simulated conversations and AI responses. Please use fictional examples when [reporting issues](https://github.com/maeheelam-beep/HuiYi/issues).
