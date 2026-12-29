import Foundation

/// Standalone macOS check. Only stub credentials and an injected in-memory transport are used.
@main
struct DeepSeekCheck {
    static func envelope(_ json: String, finish: String = "stop") throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "choices": [["finish_reason": finish, "message": ["content": json]]]
        ])
    }

    static func fake(_ json: String, finish: String = "stop") -> DeepSeekClient {
        DeepSeekClient(key: { "test" }) { _ in
            (try envelope(json, finish: finish), 200)
        }
    }

    static func expect(_ expected: DeepSeekFailure, _ work: @Sendable () async throws -> Void) async throws {
        do {
            try await work()
            preconditionFailure("Expected \(expected)")
        } catch let issue as DeepSeekFailure {
            precondition(issue == expected)
        }
    }

    static func verifyBody(_ request: URLRequest) throws -> String {
        precondition(request.url?.absoluteString == "https://api.deepseek.com/chat/completions")
        precondition(request.httpMethod == "POST")
        precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer test")
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        precondition(body["model"] as? String == "deepseek-flash")
        precondition((body["thinking"] as? [String: String])?["type"] == "disabled")
        precondition((body["response_format"] as? [String: String])?["type"] == "json_object")
        precondition(body["stream"] as? Bool == false)
        precondition(body["tools"] == nil && body["metadata"] == nil)
        let messages = body["messages"] as! [[String: String]]
        precondition(messages.compactMap { $0["role"] } == ["system", "user"])
        return messages[1]["content"]!
    }

    static func testReview(noIO: DeepSeekClient) async throws {
        let first = TranscriptLine(kind: .speech, text: "先定 3 点，在 lobby 见？", time: 71.88, isMarked: true,
                                   speaker: 0, speakerEdited: true, groupMode: true)
        let mine = TranscriptLine(kind: .reply, text: "改到 3 点半。票款 ￥1,200.00 我来付。", time: 92)
        let last = TranscriptLine(kind: .speech, text: "好，3 点半见。", time: 113, speaker: 1, groupMode: true)
        let unknown = TranscriptLine(kind: .speech, text: "房间还没定。", time: 114)
        let gap = TranscriptLine(kind: .gap, text: "Hidden notes", time: 111)
        let blank = TranscriptLine(kind: .reply, text: " \n ", time: 122)
        let rows = [first, gap, mine, last, unknown, blank]

        let with = try DeepSeek.reviewPayload(for: rows, includeSpeakers: true)
        let without = try DeepSeek.reviewPayload(for: rows, includeSpeakers: false)
        let again = try DeepSeek.reviewPayload(for: rows, includeSpeakers: true)
        precondition(with == again && with != without)
        for value in [with, without] {
            precondition(!value.contains("Hidden notes") && !value.contains(first.id.uuidString) && !value.contains("71.88"))
        }
        let full = #"""
        {"items":[
          {"kind":"overview","text":"确认了见面时间。","sources":[1,2,3]},
          {"kind":"speaker","text":"提出见面时间。","sources":[1]},
          {"kind":"speaker","text":"确认改期。","sources":[3]},
          {"kind":"fact","text":"票款为 1200 元。","sources":[2]},
          {"kind":"agreement","text":"改到 03:30。","sources":[3,2,1,1]},
          {"kind":"action","text":"支付票款。","sources":[2]},
          {"kind":"question","text":"具体房间待确定。","sources":[4]}
        ]}
        """#
        let client = DeepSeekClient(key: { "test" }) { request in
            let content = try verifyBody(request)
            precondition(content == with)
            let sent = try JSONSerialization.jsonObject(with: Data(content.utf8)) as! [[String: Any]]
            precondition(sent.count == 4)
            for (i,row) in sent.enumerated() {
                precondition(row["id"] as? Int == i + 1 && Set(row.keys) == ["speaker","id","text"])
                precondition(row["speaker"] as? String == ["说话人 A","我","说话人 B","对方"][i])
                precondition(row["text"] as? String == [first,mine,last,unknown][i].text)
            }
            return (try envelope(full), 200)
        }
        let result = try await client.review(for: rows, includeSpeakers: true)
        precondition(result.count == 7 && result.map(\.kind) == [.overview,.speaker,.speaker,.fact,.agreement,.action,.question])
        precondition(result[4].sources == [first.id,mine.id,last.id])
        precondition(result[5].completed == false && result[6].completed == nil)

        let short = #"{"kind":"overview","text":"复盘结果","sources":[1]}"#
        for extra in [#"{"kind":"speaker","text":"混淆了两位发言者","sources":[1,3]}"#,
                      #"{"kind":"action","text":"未引用我的原句","sources":[1]}"#,
                      #"{"kind":"fact","text":"来源不合法","sources":[-1]}"#] {
            let invalid = fake(#"{"items":[\#(short),\#(extra)]}"#)
            try await expect(.sourceMismatch) { _ = try await invalid.review(for: rows, includeSpeakers: true) }
        }
        try await expect(.sourceMismatch) { _ = try await fake(full).review(for: rows, includeSpeakers: false) }
        let neutral = try await fake(#"{"items":[\#(short),{"kind":"action","text":"支付票款","sources":[2]}]}"#)
            .review(for: rows, includeSpeakers: false)
        precondition(neutral.last?.kind == .action)
        let numeric = try await fake(#"{"items":[\#(short),{"kind":"fact","text":"定在 3 点半。","sources":[1]},{"kind":"action","text":"支付 12000 元。","sources":[2]},{"kind":"agreement","text":"定在 3 点半。","sources":[2,3]}]}"#)
            .review(for: rows, includeSpeakers: true)
        precondition(numeric.map(\.kind) == [.overview,.question,.question,.agreement])
        precondition(!numeric[2].text.contains("12000") && numeric[2].completed == nil && numeric[2].sources == [mine.id])
        let invented = try await fake(#"{"items":[{"kind":"overview","text":"确认在 8 点见面","sources":[1]}]}"#)
            .review(for: rows, includeSpeakers: true)
        precondition(invented.count == 1 && invented[0].kind == .overview && !invented[0].text.contains("8"))

        let tooLong = TranscriptLine(kind: .speech, text: String(repeating: "a", count: DeepSeek.reviewMaxCharacters+1), time: 1)
        try await expect(.tooLong) { _ = try await noIO.review(for: [tooLong], includeSpeakers: true) }
        let tooMany = (0...DeepSeek.reviewMaxLines).map { TranscriptLine(kind: .reply, text: "x", time: Double($0)) }
        try await expect(.tooLong) { _ = try await noIO.review(for: tooMany, includeSpeakers: false) }
        for bad in [#"{"items":[\#(short),\#(short)]}"#,
                    #"{"items":[{"kind":"fact","text":"只有细节","sources":[1]}]}"#,
                    #"{"items":[{"kind":"overview","text":" ","sources":[1]}]}"#,
                    #"{"items":[{"kind":"overview","text":"文本","sources":["1"]}]}"#,
                    #"{"items":[{"kind":"other","text":"文本","sources":[1]}]}"#] {
            try await expect(.malformed) { _ = try await fake(bad).review(for: rows, includeSpeakers: true) }
        }
        try await expect(.malformed) {
            _ = try await fake(full, finish: "length").review(for: rows, includeSpeakers: true)
        }
        print("PASS: review preview, six categories, role boundaries, numeric safeguards, source validation and local size limits.")
    }

    static func testDailyFacts() async throws {
        @Sendable func check(_ texts: [String], _ body: String) async throws -> [SummaryItem] {
            let lines = texts.enumerated().map { TranscriptLine(kind: .speech, text: $1, time: Double($0)) }
            let preview = try DeepSeek.reviewPayload(for: lines, includeSpeakers: false)
            let client = DeepSeekClient(key: { "test" }) { request in
                let selected = try verifyBody(request)
                precondition(selected == preview && !selected.contains("speaker"))
                return (try envelope(body), 200)
            }
            return try await client.review(for: lines, includeSpeakers: false)
        }

        let proposal = "今天下午四点在北门碰个面吗？"
        let fixture = #"""
        {"items":[
          {"kind":"overview","text":"见面安排尚待确认。","sources":[1]},
          {"kind":"fact","field":"time","group":1,"text":"时间：今天下午四点","sources":[1]},
          {"kind":"fact","field":"place","text":"北门","sources":[1]},
          {"kind":"fact","field":"event","group":1,"text":"碰个面","sources":[1]},
          {"kind":"fact","field":"place","group":1,"text":"北门","sources":[1]},
          {"kind":"fact","field":"status","group":1,"text":"已确认","sources":[1]},
          {"kind":"fact","field":"time","group":2,"text":"明早","sources":[2]},
          {"kind":"fact","field":"event","group":2,"text":"取票","sources":[2]}
        ]}
        """#
        let facts = try await check([proposal, "明早我去取票。"], fixture)
        precondition(facts.map(\.field) == [nil, .time, .place, .event, .status, .time, .event])
        precondition(facts.map(\.group) == [nil, 1, 1, 1, 1, 2, 2])
        precondition(facts[1].text == "今天下午四点" && facts[4].text == "待确认")
        let encoded = try JSONEncoder().encode(facts)
        let roundTrip = try JSONDecoder().decode([SummaryItem].self, from: encoded)
        precondition(facts == roundTrip)
        let previous = try JSONDecoder().decode(SummaryItem.self, from: Data(#"{"id":"488F9D67-FFBF-4AC5-97C1-36700FAFCBA4","kind":"fact","text":"既有信息","sources":[]}"#.utf8))
        precondition(previous.kind == .fact && previous.field == nil && previous.group == nil)

        let medical = try await check(["甲药每次一片。", "每天两次。", "如果不舒服，暂停服用。", "乙药每次半片。"], #"""
        {"items":[
          {"kind":"overview","text":"用药事项","sources":[1,4]},
          {"kind":"fact","field":"medicine","group":1,"text":"甲药","sources":[1]},
          {"kind":"fact","field":"dose","group":1,"text":"每次一片","sources":[1]},
          {"kind":"fact","field":"frequency","group":1,"text":"每天两次","sources":[2]},
          {"kind":"fact","field":"caution","group":1,"text":"如果不舒服，暂停服用","sources":[3]},
          {"kind":"fact","field":"medicine","group":2,"text":"乙药","sources":[4]},
          {"kind":"fact","field":"dose","group":2,"text":"每次半片","sources":[4]}
        ]}
        """#)
        precondition(medical.map(\.field) == [nil,.medicine,.dose,.frequency,.caution,.medicine,.dose])
        precondition(medical[2].group != medical[6].group)
        let bank = try await check(["限额 2000 元，手续费 5 元。", "年利率 1.2%。", "周三前带身份证。"], #"""
        {"items":[
          {"kind":"overview","text":"办理事项","sources":[1,2]},
          {"kind":"fact","field":"amount","text":"限额 2000 元","sources":[1]},
          {"kind":"fact","field":"fee","text":"5 元","sources":[1]},
          {"kind":"fact","field":"rate","text":"年利率 1.2%","sources":[2]},
          {"kind":"fact","field":"materials","text":"身份证","sources":[3]},
          {"kind":"fact","field":"deadline","text":"周三前","sources":[3]}
        ]}
        """#)
        precondition(bank.map(\.field) == [nil, .amount, .fee, .rate, .materials, .deadline])

        let combined = try await check(["这次办理转账，金额是 2,000 元。通过手机银行办理，免收手续费。请准备身份证原件和银行卡。"], #"""
        {"items":[
          {"kind":"overview","text":"转账办理","sources":[1]},
          {"kind":"fact","field":"event","text":"办理转账","sources":[1]},
          {"kind":"fact","field":"amount","text":"2,000 元","sources":[1]},
          {"kind":"fact","field":"fee","text":"免收手续费","sources":[1]},
          {"kind":"fact","field":"materials","text":"身份证原件和银行卡","sources":[1]}
        ]}
        """#)
        precondition(combined.map(\.field) == [nil,.event,.amount,.fee,.materials])
        let mixed = try await check(["甲药每次一片，每天两次。如果不舒服，暂停服用。", "乙药每次半片。", "出现不适不要加量。"], #"""
        {"items":[
          {"kind":"overview","text":"核对叮嘱","sources":[1,2]},
          {"kind":"fact","field":"medicine","group":1,"text":"甲药","sources":[1,3]},
          {"kind":"fact","field":"dose","group":1,"text":"每次一片","sources":[1]},
          {"kind":"fact","field":"frequency","group":1,"text":"每天两次","sources":[1]},
          {"kind":"fact","field":"caution","group":1,"text":"暂停服用","sources":[1]},
          {"kind":"fact","field":"condition","group":1,"text":"如果不舒服","sources":[1]},
          {"kind":"fact","field":"dose","group":2,"text":"每次半片","sources":[2,3]},
          {"kind":"fact","field":"caution","group":2,"text":"暂停服用","sources":[1]}
        ]}
        """#)
        precondition(mixed.map(\.field) == [nil,.medicine,.dose,.frequency,.caution,.condition,.dose,.note])
        precondition(mixed.last?.text == "请核对原句")

        let valid = try await check(["每日一次，连续三天。", "金额 2,000.50 元。年利率 1.2%。"], #"""
        {"items":[
          {"kind":"overview","text":"原句要点","sources":[1,2]},
          {"kind":"fact","field":"frequency","group":1,"text":"每日一次","sources":[1]},
          {"kind":"fact","field":"duration","group":1,"text":"连续三天","sources":[1]},
          {"kind":"fact","field":"amount","group":2,"text":"2,000.50 元","sources":[2]},
          {"kind":"fact","field":"rate","group":2,"text":"年利率 1.2%","sources":[2]}
        ]}
        """#)
        precondition(valid.map(\.field) == [nil,.frequency,.duration,.amount,.rate])
        let overview = #"{"kind":"overview","text":"提到的事项","sources":[1]}"#
        for (original, field, incorrect) in [
            (proposal, "place", "南门"), (proposal, "time", "下午五点"), (proposal, "event", "用餐"),
            ("十二片", "dose", "二片"), ("每次 1 片", "dose", "1"), ("先不要服用甲药", "medicine", "甲药"),
            ("如果不舒服，暂停服用", "caution", "服用"), ("周三前", "deadline", "周三"),
            ("每天两次", "frequency", "每天三次"), ("每日下午一次", "frequency", "每日"),
            ("每天两次", "frequency", "每天"), ("2,000 元", "amount", "元"), ("连续三天", "duration", "天"), ("不超过 5 元", "fee", "5 元"),
            ("免收手续费", "fee", "收手续费"), ("收 50 元", "amount", "50"), ("年利率 1.2%", "rate", "2%")
        ] {
            let invalid = try await check([original], #"{"items":[\#(overview),{"kind":"fact","field":"\#(field)","text":"\#(incorrect)","sources":[1]}]}"#)
            precondition(invalid.count == 2 && invalid[1].text.contains("核对") && invalid[1].text != incorrect)
        }
        let secret = try await check(["验证码 5791", "卡号 0000 0000 0000 0000", "密码 test-only"], #"""
        {"items":[
            {"kind":"overview","text":"验证码 5791","sources":[1]},
            {"kind":"fact","field":"note","text":"0000 0000 0000 0000","sources":[2]},
            {"kind":"action","text":"test-only","sources":[3]}
        ]}
        """#)
        precondition(secret.allSatisfy { $0.text.contains("敏感") && $0.completed == nil })
        for extra in [#"{"kind":"fact","field":"else","text":"无效","sources":[1]}"#,
                      #"{"kind":"fact","group":0,"field":"event","text":"取票","sources":[1]}"#,
                      #"{"kind":"agreement","field":"time","text":"无效","sources":[1]}"#] {
            try await expect(.malformed) {
                _ = try await check(["明早我去取票。"], #"{"items":[\#(overview),\#(extra)]}"#)
            }
        }
        print("PASS: daily fact groups, status, legacy decoding, literal medical and banking details, sensitive values and malformed fields.")
    }

    /// Capture only simulated request bodies. A retry or a fourth call fails immediately.
    private actor SequenceLog {
        private(set) var bodies = [String]()
        func append(_ input: String) -> Int {
            bodies.append(input)
            return bodies.count - 1
        }
    }

    @MainActor static func testMinutes(noIO: DeepSeekClient) async throws {
        let start = TranscriptLine(kind: .speech, text: "现场原文，周三送样。", time: 41.12,
                                   isMarked: true, speaker: 0, groupMode: true)
        let me = TranscriptLine(kind: .reply, text: "现场原文，我周三送样。", time: 360)
        let end = TranscriptLine(kind: .speech, text: "现场原文，送样取消，周五改看图片。", time: 370,
                                 speaker: 1, groupMode: true)
        let gap = TranscriptLine(kind: .gap, text: "PRIVATE", time: 42)
        let filler = (0..<318).map { TranscriptLine(kind: .speech, text: "现场原文", time: 42 + Double($0)) }
        let lines = [start, gap] + filler + [me, end]
        // Reject an oversized selection before the first paid request. Do not
        // tear a single long utterance in half to make a batch fit.
        let edge = (0..<12).map {
            TranscriptLine(kind: .speech, text: String(repeating: "字", count: 12_001), time: Double($0))
        }
        let maxBatch = try DeepSeek.meetingPayloads(for: edge, includeSpeakers: false)
        precondition(maxBatch.count == 12 && !maxBatch[0].contains("speaker"))
        try await expect(.tooLong) {
            _ = try await noIO.minutes(for: edge + [end], includeSpeakers: false) { _, _ in }
        }
        let oversized = TranscriptLine(kind: .speech, text: String(repeating: "字", count: 24_001), time: 0)
        try await expect(.tooLong) {
            _ = try await noIO.minutes(for: [oversized], includeSpeakers: false) { _, _ in }
        }
        let preview = try DeepSeek.meetingPayloads(for: lines, includeSpeakers: true)
        precondition(preview.count == 2)
        for (index, content) in preview.enumerated() {
            let rows = try JSONSerialization.jsonObject(with: Data(content.utf8)) as! [[String: Any]]
            precondition(rows.count == (index == 0 ? 320 : 1))
            precondition(!content.contains("PRIVATE") && !content.contains("41.12") && !content.contains(start.id.uuidString))
            for (i, row) in rows.enumerated() {
                precondition(Set(row.keys) == ["id", "speaker", "text"] && row["id"] as? Int == i + 1)
            }
            precondition(rows.first?["speaker"] as? String == (index == 0 ? "说话人 A" : "说话人 B"))
        }
        let first = #"""
        {"items":[
          {"kind":"overview","text":"初定送样。","sources":[1,320]},
          {"kind":"topic","title":"送样","text":"讨论交付方式。","sources":[320,1]},
          {"kind":"action","text":"送样","owner":"我","deadline":"周三","sources":[320],"completed":true},
          {"kind":"speaker","text":"提出送样。","sources":[1]}
        ]}
        """#
        let second = #"""
        {"items":[
          {"kind":"overview","text":"改看图片。","sources":[1]},
          {"kind":"topic","title":"看图","text":"改用图片。","sources":[1]},
          {"kind":"change","text":"送样已取消。","sources":[1]}
        ]}
        """#
        let synthesis = #"""
        {"items":[
          {"kind":"overview","text":"改看图片。","sources":[5]},
          {"kind":"overview","text":"取消原安排。","sources":[7,1]},
          {"kind":"change","text":"周三送样已取消。","sources":[7,3,7]},
          {"kind":"decision","text":"周五看图片。","sources":[6]}
        ]}
        """#
        let log = SequenceLog()
        let client = DeepSeekClient(key: { "test" }) { request in
            let step = await log.append(try verifyBody(request))
            return (try envelope([first, second, synthesis][step]), 200)
        }
        var updates = [[Int]]()
        let result = try await client.minutes(for: lines, includeSpeakers: true) { n, total in
            updates.append([n, total])
        }
        let bodies = await log.bodies
        precondition(bodies.count == 3 && Array(bodies.prefix(2)) == preview)
        precondition(updates == [[1,3], [2,3], [3,3]])
        let merged = try JSONSerialization.jsonObject(with: Data(bodies[2].utf8)) as! [[String: Any]]
        precondition(!bodies[2].contains("现场原文") && !bodies[2].contains("PRIVATE"))
        precondition(merged.count == 7 && merged[3]["speaker"] as? String == "说话人 A")
        for (i, item) in merged.enumerated() {
            precondition(Set(item.keys).isSubset(of: ["id","kind","text","owner","deadline","speaker","title"]))
            precondition(item["id"] as? Int == i + 1)
        }
        precondition(result.filter { $0.kind == .overview }.map(\.sources) == [[end.id], [start.id,me.id,end.id]])
        precondition(result.first { $0.kind == .change }?.sources == [me.id,end.id])
        precondition(result.first { $0.kind == .decision }?.sources == [end.id])
        precondition(!result.contains { $0.kind == .action })
        let topics = result.filter { $0.kind == .topic }
        precondition(topics.map(\.title) == ["送样", "看图"] && topics.map(\.sources) == [[start.id,me.id],[end.id]])
        precondition(result.filter { $0.kind == .speaker }.map(\.sources) == [[start.id]])

        // Neither a failed second request nor user cancellation may trigger synthesis.
        let failed = SequenceLog()
        let interrupted = DeepSeekClient(key: { "test" }) { request in
            let index = await failed.append(try verifyBody(request))
            precondition(index <= 1)
            if index == 1 { return (Data(), 429) }
            return (try envelope(first), 200)
        }
        try await expect(.busy) {
            _ = try await interrupted.minutes(for: lines, includeSpeakers: true) { _, _ in }
        }
        let failedCalls = await failed.bodies
        precondition(failedCalls == preview)
        let stopped = SequenceLog()
        let cancellable = DeepSeekClient(key: { "test" }) { request in
            let index = await stopped.append(try verifyBody(request))
            precondition(index == 0)
            return (try envelope(first), 200)
        }
        let task = Task {
            try await cancellable.minutes(for: lines, includeSpeakers: true) { step, _ in
                if step == 2 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do {
            _ = try await task.value
            preconditionFailure("Cancelled chain should not succeed")
        } catch is CancellationError {}
        let sent = await stopped.bodies
        precondition(sent == [preview[0]])

        let short = [start,me,end]
        let base = #"{"kind":"overview","text":"复盘","sources":[1]},{"kind":"topic","text":"送样","sources":[1,2]}"#
        for (roles, extra) in [
            (true, #"{"kind":"decision","text":"越界","sources":[4]}"#),
            (true, #"{"kind":"speaker","text":"混合角色","sources":[1,3]}"#),
            (false, #"{"kind":"speaker","text":"未经许可","sources":[1]}"#),
            (false, #"{"kind":"personal","text":"未经许可","sources":[2]}"#)
        ] {
            let invalid = fake(#"{"items":[\#(base),\#(extra)]}"#)
            try await expect(.sourceMismatch) {
                _ = try await invalid.minutes(for: short, includeSpeakers: roles) { _, _ in }
            }
        }
        let single = fake(#"""
        {"items":[\#(base),
          {"kind":"action","text":"送样","owner":"我","deadline":"周三","sources":[2]},
          {"kind":"action","text":"送样","owner":"我","deadline":"周六","sources":[1]},
          {"kind":"action","text":"看图","owner":"说话人 A","sources":[3]},
          {"kind":"decision","text":"支付 999 元","sources":[1]}
        ]}
        """#)
        let safe = try await single.minutes(for: short, includeSpeakers: true) { n,total in
            precondition(n == 1 && total == 1)
        }
        precondition(safe[2].owner == "我" && safe[2].deadline == "周三" && safe[2].completed == false)
        precondition(safe[3].owner == nil && safe[3].deadline == nil && safe[4].owner == nil)
        precondition(safe[5].kind == .question && !safe[5].text.contains("999"))
        try await expect(.invalidSelection) {
            _ = try await noIO.minutes(for: lines + [start], includeSpeakers: false) { _, _ in }
        }
        print("PASS: meeting preview, progress, synthesis privacy, citation mapping, task changes, roles, errors and cancellation.")
    }

    static func testCatchUp(noIO: DeepSeekClient) async throws {
        let a = TranscriptLine(kind: .speech, text: "先发快递。", time: 15.4, isMarked: true, speaker: 1, groupMode: true)
        let b = TranscriptLine(kind: .reply, text: "我改为自提。", time: 18)
        let gap = TranscriptLine(kind: .gap, text: "PRIVATE", time: 17)
        let rows = [a,gap,b]
        let preview = try DeepSeek.reviewPayload(for: rows, includeSpeakers: false)
        let client = DeepSeekClient(key: { "test" }) { request in
            let user = try verifyBody(request)
            precondition(user == preview && !user.contains("speaker") && !user.contains("PRIVATE"))
            return (try envelope(#"{"items":[{"kind":"overview","text":"已改为自提。","sources":[2]},{"kind":"change","text":"快递改自提。","sources":[2,1]}]}"#), 200)
        }
        let result = try await client.catchUp(for: rows, includeSpeakers: false)
        precondition(result.map(\.kind) == [.overview,.change] && result.map(\.sources) == [[b.id], [a.id,b.id]])
        let related = fake(#"{"items":[{"kind":"overview","text":"自提。","sources":[2]},{"kind":"personal","text":"你提出自提。","sources":[2]}]}"#)
        let authorized = try await related.catchUp(for: rows, includeSpeakers: true)
        precondition(authorized.last?.kind == .personal && authorized.last?.sources == [b.id])
        try await expect(.sourceMismatch) { _ = try await related.catchUp(for: rows, includeSpeakers: false) }
        try await expect(.invalidSelection) { _ = try await noIO.catchUp(for: [gap], includeSpeakers: false) }
        let foreign = fake(#"{"items":[{"kind":"overview","text":"错误引用","sources":[3]}]}"#)
        try await expect(.sourceMismatch) { _ = try await foreign.catchUp(for: rows, includeSpeakers: true) }
        print("PASS: catch-up, approval preview, attribution opt-in and local references.")
    }

    static func main() async throws {
        let checked = try DeepSeekKeychain.normalized("  test-token\n")
        precondition(checked == "test-token")
        for value in ["", "  ", "incorrect key", "value\r\nheader: text", "密钥"] {
            try await expect(.invalidKey) { _ = try DeepSeekKeychain.normalized(value) }
        }

        let noIO = DeepSeekClient(key: { preconditionFailure("No credential access expected") }) { _ in
            preconditionFailure("No request expected")
        }
        try await testReview(noIO: noIO)
        try await testDailyFacts()
        try await testMinutes(noIO: noIO)
        try await testCatchUp(noIO: noIO)
        let a = TranscriptLine(kind: .speech, text: "明天 3 点，在 lobby 见？", time: 29, isMarked: true)
        let b = TranscriptLine(kind: .reply, text: "改到 3 点半。", time: 38)
        let gap = TranscriptLine(kind: .gap, text: "INTERNAL", time: 31)
        try await expect(.invalidSelection) { _ = try await noIO.suggestions(for: " ") }
        try await expect(.invalidSelection) { _ = try await noIO.review(for: [gap], includeSpeakers: false) }
        try await expect(.invalidSelection) { _ = try await noIO.review(for: [a,a], includeSpeakers: false) }

        let replies = DeepSeekClient(key: { "test" }) { request in
            let text = try verifyBody(request)
            precondition(text == a.text && request.timeoutInterval == 14)
            return (try envelope(#"{"replies":[" 好的 ","好的","  ","换行\n文本","几点？","稍等。","多余"]}"#), 200)
        }
        let options = try await replies.suggestions(for: a.text)
        precondition(options == ["好的", "几点？", "稍等。"])

        let summarizer = DeepSeekClient(key: { "test" }) { request in
            let text = try verifyBody(request)
            let lines = try JSONSerialization.jsonObject(with: Data(text.utf8)) as! [[String: Any]]
            precondition(lines.count == 2 && request.timeoutInterval == 60)
            for (index, line) in lines.enumerated() {
                precondition(Set(line.keys) == ["id", "text"])
                precondition(line["id"] as? Int == index+1 && line["text"] as? String == [a.text,b.text][index])
            }
            return (try envelope(#"{"items":[{"kind":"overview","text":"时间有调整","sources":[2,1,2]}]}"#), 200)
        }
        let result = try await summarizer.review(for: [a,gap,b], includeSpeakers: false)
        precondition(result.count == 1 && result.first?.sources == [a.id,b.id])
        for references in ["[]", "[0]", "[-1]", "[1,3]"] {
            let invalid = fake(#"{"items":[{"kind":"overview","text":"已通过","sources":[1]},{"kind":"fact","text":"未知","sources":\#(references)}]}"#)
            try await expect(.sourceMismatch) { _ = try await invalid.review(for: [a,b], includeSpeakers: false) }
        }
        for body in ["  ", "not json", #"{"items":[]}"#, #"{"items":[{"text":"错误","sources":["1"]}]}"#] {
            try await expect(.malformed) { _ = try await fake(body).review(for: [a], includeSpeakers: false) }
        }
        try await expect(.malformed) {
            _ = try await fake(#"{"replies":["完整"]}"#, finish: "length").suggestions(for: a.text)
        }

        let statuses: [Int: DeepSeekFailure] = [
            307: .service, 400: .rejected, 401: .invalidKey, 402: .balance, 403: .restricted, 413: .tooLong,
            422: .rejected, 429: .busy, 500: .service, 503: .service, 504: .timedOut
        ]
        for (status, expected) in statuses {
            let client = DeepSeekClient(key: { "test" }) { _ in (Data("SERVER_DETAIL".utf8), status) }
            try await expect(expected) { _ = try await client.suggestions(for: a.text) }
            precondition(!expected.localizedDescription.contains("SERVER_DETAIL"))
        }
        for (code, issue) in [(URLError.Code.notConnectedToInternet, DeepSeekFailure.offline),
                              (.timedOut, .timedOut), (.cannotFindHost, .network)] {
            let client = DeepSeekClient(key: { "test" }) { _ in throw URLError(code) }
            try await expect(issue) { _ = try await client.suggestions(for: a.text) }
        }
        let cancelled = DeepSeekClient(key: { "test" }) { _ in throw URLError(.cancelled) }
        do {
            _ = try await cancelled.review(for: [a], includeSpeakers: false)
            preconditionFailure("Unexpected cancellation response")
        } catch is CancellationError {}
        print("DeepSeek offline checks passed (no network, no Keychain access).")
    }
}
