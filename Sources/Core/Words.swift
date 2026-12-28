import Foundation

/// What can be opened by voice.
enum Thing: Equatable {
    case menu, youtube, tiktok, instagram, telegram, game, camera, binoculars, timer, settings
    var isSite: Bool { [.youtube, .tiktok, .instagram, .telegram].contains(self) }
}

/// What Bayra can do.
enum Wish: Equatable {
    case open(Thing), shut(Thing?), shutAll, gather, wall, bigger, smaller, nearer, further
    case cinema(Bool), around(Int), night(Int)
    case play(Bool), skip(Int), scroll(down: Bool), back, find(String, Thing), pick(Int), volume
    case timer(Int), stopTimer, photo, film(Bool), shoot
    case time, help, thanks, quiet
}

/// Understands spoken Russian orders: by the beginnings of words, so the endings do not matter.
enum Words {
    /// The phone may write the name in many ways.
    static let names: Set<String> = ["байра", "байры", "байре", "байру", "байро", "байрам", "байран", "байрат", "баира", "баера", "байера",
                                     "майра", "пайра", "вайра", "bayra", "baira"]
    /// These are words of their own: they count only when an order follows.
    static let almost: Set<String> = ["бара", "барра", "байка", "байрон", "бойра", "буйра", "байр", "байрак", "байта", "майора", "баера"]

    private static let sites: [(stem: String, thing: Thing)] = [
        ("ютуб", .youtube), ("ютюб", .youtube), ("ютьюб", .youtube), ("ютаб", .youtube), ("утуб", .youtube), ("youtube", .youtube),
        ("тикток", .tiktok), ("tiktok", .tiktok), ("инстаграм", .instagram), ("инст", .instagram), ("instagram", .instagram),
        ("телег", .telegram), ("telegram", .telegram),
    ]
    private static let others: [(stem: String, thing: Thing)] = [
        ("камер", .camera), ("бинокл", .binoculars), ("таймер", .timer), ("настройк", .settings), ("меню", .menu),
    ]
    private static let things = sites + others
    private static let numbers: [String: Double] = [
        "ноль": 0, "один": 1, "одну": 1, "одна": 1, "два": 2, "две": 2, "три": 3, "четыре": 4, "пять": 5, "шесть": 6, "семь": 7, "восемь": 8,
        "девять": 9, "десять": 10, "одиннадцать": 11, "двенадцать": 12, "тринадцать": 13, "четырнадцать": 14, "пятнадцать": 15,
        "шестнадцать": 16, "семнадцать": 17, "восемнадцать": 18, "девятнадцать": 19, "двадцать": 20, "тридцать": 30, "сорок": 40,
        "пятьдесят": 50, "шестьдесят": 60,
    ]

    /// Lower case, no signs, е for ё.
    static func split(_ text: String) -> [String] {
        let plain = text.precomposedStringWithCanonicalMapping.lowercased().replacingOccurrences(of: "ё", with: "е")
        let words = plain.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        var joined: [String] = []
        for word in words { // written apart
            if let last = joined.last, ["тик ток", "ю туб", "you tube", "tik tok", "бай ра", "бой ра", "май ра"].contains(last + " " + word) {
                joined[joined.count - 1] = word == "ра" ? "байра" : last + word
            } else { joined.append(word) }
        }
        return joined
    }

    /// What was said after the name. sure: it can hardly be another word.
    static func called(_ words: [String]) -> (rest: [String], sure: Bool)? {
        if let at = words.lastIndex(where: { names.contains($0) }) {
            let rest = Array(words[(at + 1)...])
            // «Открой ютуб, Байра»
            if rest.isEmpty, at > 0, at <= 5, !wishes(Array(words[..<at])).isEmpty { return (Array(words[..<at]), true) }
            return (rest, true)
        }
        return words.lastIndex { almost.contains($0) }.map { (Array(words[($0 + 1)...]), false) }
    }

    /// «Открой ютуб и включи кино» are two orders, «найди Рик и Морти» is one.
    static func wishes(_ words: [String]) -> [Wish] {
        let parts = words.split { ["и", "потом", "затем"].contains($0) }
        if parts.count > 1 {
            let each = parts.compactMap { wish(Array($0)) }
            if each.count == parts.count { return each }
        }
        return wish(words).map { [$0] } ?? []
    }

    static func wish(_ words: [String]) -> Wish? {
        func has(_ stems: String...) -> Bool { words.contains { word in stems.contains { word.hasPrefix($0) } } }
        func says(_ exact: String...) -> Bool { words.contains { exact.contains($0) } }
        guard !words.isEmpty else { return nil }
        let text = words.joined(separator: " ")
        let shut = has("закр", "убер", "убра", "выключ", "выруб", "отключ", "спряч")
        let stop = shut || has("останов", "сброс", "прекрат", "законч") || says("стоп", "хватит")

        if has("спасиб"), words.count <= 3 { return .thanks }
        if has("отдыха", "замолч", "помолч") || says("спи") || (says("не") && has("слуша")) { return .quiet }
        if has("умее", "помощ", "помоги", "команды") { return .help }

        if let at = words.firstIndex(where: { word in ["найд", "найт", "поищ", "отыщ"].contains { word.hasPrefix($0) } || word == "ищи" }) {
            let site = words.compactMap(site).first ?? .youtube, query = clean(Array(words[(at + 1)...]))
            return query.isEmpty ? .open(site) : .find(query, site)
        }
        if (has("врем") && (has("скольк", "како") || words.count <= 2)) || (has("час") && has("котор")) { return .time }
        if has("фото", "сфот", "снимок", "щелкн"), !shut { return has("откр") ? .open(.camera) : .photo }
        if has("запиш", "запис", "сними", "снима", "съемк") { return .film(!stop) }
        if has("таймер", "засек", "засеч", "будильник", "разбуд", "напомн") {
            if stop { return shut && !has("таймер") ? nil : .stopTimer }
            if let seconds = seconds(words, alone: 60), seconds > 0 { return .timer(seconds) }
            return .open(.timer)
        }
        if has("кино") { return .cinema(!stop) }
        if has("озер") { return .around(shut ? 0 : 2) }
        if has("полумрак", "затемн", "приглуш") { return .around(shut ? 0 : 1) }
        if has("комнат", "реальн") { return .around(0) }
        if has("лидар") { return .night(shut ? 0 : 2) }
        if has("ночн", "ночь") { return .night(shut ? 0 : 1) }
        if has("светлее", "посветл", "темно") || says("ярче") { return .night(1) }
        if has("темнее") { return .night(0) }
        if has("стрел") || (says("тир", "тира") && has("нач", "игра", "сыгр")) { return stop ? .shut(.game) : .shoot }
        if says("тир", "игра", "игру", "игры") { return shut ? .shut(.game) : .open(.game) }
        if has("стен") { return .wall }

        if has("перемот", "промот") || says("вперед") {
            let much = seconds(words, alone: 1) ?? 10
            return .skip(has("назад") ? -much : much)
        }
        if has("листа", "пролист") { return .scroll(down: !(has("назад") || says("вверх", "выше"))) }
        // «Сделай ютуб побольше» is about its size, «открой ютуб» is not.
        if !shut, !has("откр", "включ", "запус", "вруб"), let change = change(words) { return change }
        if let at = words.firstIndex(where: { word in things.contains { word.hasPrefix($0.stem) } }),
           let thing = things.first(where: { words[at].hasPrefix($0.stem) })?.thing {
            if shut { return .shut(thing) }
            if thing.isSite, at > 0, ["на", "в", "во"].contains(words[at - 1]) { // «включи на ютубе Кизару»
                let query = clean(words)
                if !query.isEmpty { return .find(query, thing) }
            }
            return .open(thing)
        }
        let count = [("перв", 1), ("втор", 2), ("трет", 3), ("четверт", 4), ("пятое", 5), ("пятый", 5)].first { has($0.0) }?.1
        if let count, !shut { return .pick(count) }

        if has("пауз", "останов") || says("стоп", "хватит") || (shut && has("видео", "ролик", "музык")) { return .play(false) }
        if has("играй", "продолж", "воспроизв", "плей") { return .play(true) }
        if has("громч", "тише", "звук", "громкост") { return .volume }
        if shut { return says("все", "окна") ? .shutAll : .shut(nil) }
        if has("предыдущ") || says("вверх", "выше") { return .scroll(down: false) }
        if has("следующ") || says("вниз", "ниже") { return .scroll(down: true) }
        if let change = change(words) { return change }
        if says("сюда") || has("собер", "верни") || ["ко мне", "передо мной", "перед мной"].contains(where: { text.contains($0) }) { return .gather }
        if says("назад") { return .back }
        if has("окн", "окош") { return .open(.menu) }
        if let first = words.first, ["включи", "вруби", "поставь", "запусти", "покажи"].contains(first) { // «включи Кизару»
            let query = clean(words)
            if !query.isEmpty { return .find(query, .youtube) }
        }
        return nil
    }

    /// Perhaps more is coming: «поставь таймер на…», «найди…».
    static func unfinished(_ words: [String], _ wishes: [Wish]) -> Bool {
        let hanging: Set<String> = ["на", "и", "в", "во", "по", "к", "про", "с", "за", "для", "через", "мне"]
        return words.last.map(hanging.contains) == true || wishes.contains { wish in
            if case .find = wish { return true }
            return wish == .open(.timer)
        }
    }

    /// 90 -> «1 минуту 30 секунд»
    static func spoken(_ seconds: Int) -> String {
        func count(_ n: Int, _ one: String, _ few: String, _ many: String) -> String? {
            if n == 0 { return nil }
            let last = n % 10, teen = (11...14).contains(n % 100)
            return "\(n) " + (last == 1 && !teen ? one : (2...4).contains(last) && !teen ? few : many)
        }
        return [count(seconds / 3600, "час", "часа", "часов"), count(seconds / 60 % 60, "минуту", "минуты", "минут"),
                count(seconds % 60, "секунду", "секунды", "секунд")].compactMap { $0 }.joined(separator: " ")
    }

    private static func change(_ words: [String]) -> Wish? {
        func has(_ stems: String...) -> Bool { words.contains { word in stems.contains { word.hasPrefix($0) } } }
        if has("больш", "побольш", "увелич", "крупн", "расшир", "растян") { return .bigger }
        if has("меньш", "поменьш", "уменьш", "сузь", "мельч") { return .smaller }
        if has("ближе", "поближ", "приблиз", "придвин") { return .nearer }
        if has("дальше", "подальш", "отодвин", "отдали") { return .further }
        return nil
    }

    private static func site(_ word: String) -> Thing? { sites.first { word.hasPrefix($0.stem) }?.thing }

    /// Only what is looked for: without the site and the polite words.
    private static func clean(_ words: [String]) -> String {
        var left: [String] = []
        for word in words {
            if site(word) != nil { if let last = left.last, ["на", "в", "во"].contains(last) { left.removeLast() }; continue }
            left.append(word)
        }
        let polite: Set<String> = ["мне", "пожалуйста", "давай", "ну", "там", "передо", "мной"]
        left.removeAll { polite.contains($0) }
        let first: Set<String> = ["включи", "открой", "поставь", "запусти", "покажи", "вруби", "видео", "ролик", "ролики", "видос", "про", "что", "нибудь"]
        while let word = left.first, first.contains(word) { left.removeFirst() }
        return left.joined(separator: " ")
    }

    /// «Двадцать пять минут», «полчаса», «30 секунд». alone: how many seconds a number without a unit means.
    static func seconds(_ words: [String], alone: Double) -> Int? {
        var all = 0.0, now: Double?, found = false
        for word in words {
            if let number = Double(word) ?? numbers[word] { now = (now ?? 0) + number; continue }
            if word.hasPrefix("полтор") { now = 1.5; continue }
            if word == "полчаса" { all += 1800; found = true; continue }
            if word == "полминуты" { all += 30; found = true; continue }
            let unit: Double = word.hasPrefix("секунд") ? 1 : word.hasPrefix("минут") ? 60 : ["час", "часа", "часов", "часик"].contains(word) ? 3600 : 0
            guard unit > 0 else { continue }
            all += unit * (now ?? 1)
            now = nil
            found = true
        }
        if let now { all += now * alone; found = true }
        return found ? Int(min(all, 86_400)) : nil
    }
}

/// Waits for the name, and for the end of the sentence after it.
struct Ear {
    enum Event: Equatable { case called, wishes([Wish]), puzzled }
    static let pause = 0.7     // so long a silence ends an order that is understood...
    static let patience = 1.6  // ...and one that is not: perhaps more is coming
    static let longest = 6.0   // somebody else goes on talking: do not wait for silence
    static let stays = 8.0     // after an answer you need not say the name again

    private var words: [String] = []
    private var name: (rest: [String], sure: Bool)?
    private var namedAt: Double?
    private var awakeUntil = -Double.infinity
    private var at = 0.0, judged = false
    private(set) var lastSaid = "" // what the last event was about

    var isLong: Bool { words.count > 40 }
    /// What was said to her so far.
    var said: String { (name?.rest ?? words).joined(separator: " ") }

    /// She has been called, and waits for the rest.
    func attentive(_ t: Double) -> Bool { t < awakeUntil || (name?.sure == true && !judged) }

    /// The sentence so far, as the phone understands it now: it may still change its mind.
    mutating func hear(_ text: String, _ t: Double) {
        let next = Words.split(text)
        guard next != words else { return }
        if t < awakeUntil { awakeUntil = max(awakeUntil, t + 3) }
        words = next
        name = Words.called(next)
        namedAt = name == nil ? nil : namedAt ?? t
        at = t
        judged = false
    }

    mutating func wait(_ t: Double) -> Event? {
        guard !words.isEmpty, !judged else { return nil }
        let quiet = t - at, late = namedAt.map { t - $0 > Self.longest } ?? false
        guard quiet > Self.pause || late else { return nil }
        let awake = at < awakeUntil
        guard let said = name?.rest ?? (awake ? words : nil) else { judged = true; return nil }
        let sure = name?.sure == true || awake, done = quiet > Self.patience || late
        if said.isEmpty {
            judged = true
            guard sure else { return nil }
            clear()
            return .called
        }
        let wishes = Words.wishes(said)
        if !wishes.isEmpty, done || !Words.unfinished(said, wishes) {
            sleep()
            return .wishes(wishes)
        }
        guard done else { return nil }
        judged = true
        guard sure else { return nil }
        clear()
        return .puzzled
    }

    mutating func wake(_ t: Double) { awakeUntil = t + Self.stays }
    mutating func sleep() { awakeUntil = -.infinity; clear() }
    mutating func clear() { lastSaid = said; words = []; name = nil; namedAt = nil; judged = false }
}