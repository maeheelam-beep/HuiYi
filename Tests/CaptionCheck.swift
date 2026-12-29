import Foundation

@main enum CaptionCheck {
    static func main() {
        let examples = [
            ("明天见。你几点到？我在前台。","明天见。\n你几点到？\n我在前台。"),
            ("他说：“去吗？”好！","他说：“去吗？”\n好！"),
            ("Dr. Lee is here. Meet at 3:15 pm.", "Dr. Lee is here.\nMeet at 3:15 pm."),
            ("请付 3,600.50 元。谢谢！", "请付 3,600.50 元。\n谢谢！"),
            ("在一楼 lobby 见。 See you soon!", "在一楼 lobby 见。\nSee you soon!"),
            ("他在 U.S. 出差。周一回来。", "他在 U.S. 出差。\n周一回来。"),
            ("看看 https://a.test/a?q=7 发给我。", "看看 https://a.test/a?q=7 发给我。"),
            ("对啊， 就是， 哎， 我我真的，","对啊，就是，哎，我我真的，"),
            ("先在楼下等我一下我还要去取一件衣服然后我们再打车回家", "先在楼下等我一下我还要去取一件衣服\n然后我们再打车回家"),
            ("我把明天下午需要用的三份文件带过来， 我们一起核对。","我把明天下午需要用的三份文件带过来，\n我们一起核对。"),
            ("今天是 Monday，明天呢？","今天是 Monday，明天呢？"),
            ("没问题。您可以先去一楼等一下，咖啡好了我会送到前台。","没问题。\n您可以先去一楼等一下，\n咖啡好了我会送到前台。"),
            ("Meeting at 10:30. Room 3.5 is open.", "Meeting at 10:30.\nRoom 3.5 is open."),
            ("可以把价格改成 3,650.88 元吗？我来刷卡。", "可以把价格改成 3,650.88 元吗？\n我来刷卡。"),
            ("好！","好！"), ("","")
        ]
        for (raw,want) in examples {
            let got = CaptionLayout.format(raw)
            precondition(got == want, "wanted \(want), got \(got)")
            precondition(CaptionLayout.format(raw, enabled: false) == raw)
            precondition(got.filter { !$0.isWhitespace } == raw.filter { !$0.isWhitespace })
            precondition(CaptionLayout.format(got) == got)
        }
        let list = ["咖啡，少冰。","我姓陈，叫 Alex。","Please type it 🙂"]
        precondition(QuickReplies.decode(QuickReplies.encoded(list)) == list)
        precondition(QuickReplies.decode(QuickReplies.encoded([])).isEmpty)
        precondition(QuickReplies.decode(Data()) == QuickReplies.defaults)
        precondition(QuickReplies.clean("  请  再说\n 一遍 ") == "请 再说 一遍")
        print("Caption layout and quick-reply tests passed (\(examples.count) cases, raw text preserved).")
    }
}
