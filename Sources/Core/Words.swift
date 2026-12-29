import Foundation

/// What can be opened by voice.
enum Thing: Equatable {
    case menu, youtube, tiktok, instagram, telegram, gmail, x, facebook, twitch, soundcloud, google
    case game, camera, binoculars, timer, settings, keyboard, call, chat, sites, paint, lumix, plan
    var isSite: Bool { [.youtube, .tiktok, .instagram, .telegram, .gmail, .x, .facebook, .twitch, .soundcloud, .google].contains(self) }
}

/// What Bayra can do.
enum Wish: Equatable {
    case open(Thing), shut(Thing?), shutAll, gather, wall, bigger, smaller, nearer, further
    case cinema(Bool), around(Int), night(Int)
    case play(Bool), skip(Int), scroll(down: Bool), back, find(String, Thing), pick(Int), write(String), volume
    case timer(Int), stopTimer, photo, film(Bool), shoot
    case phone([String]), snap([String]), pickUp, hangUp, reveal(Bool), read, send // calls and messages; whose name it is, only the list of friends knows
    case time, help, thanks, quiet
    case scan(Bool), forget // walk through the room in the light; forget what it looks like
    case tap(String), marks(Bool), enter, erase(Bool) // on the page: what to press, numbers on all that can be pressed; erase everything, or the last word
    case flow(Bool), like, mute(Bool)
    case power(Bool), fullPower // power(false) only tells how much is left, power(true) saves it
}

/// Understands spoken Russian orders: by the beginnings of words, so the endings do not matter.
enum Words {
    /// The phone may write the name in many ways.
    static let names: Set<String> = ["байра", "байры", "байре", "байру", "байро", "байрам", "байран", "байрат", "баира", "баера", "байера",
                                     "майра", "пайра", "вайра", "bayra", "baira",
                                     "байер", "байеру", "байере", "байеры", "баер", "баеру", "баере", "баэра", "баэр", "байэра", "байэр", "байр", "баир", "баиру",
                                     "бойра", "бойера", "буйра", "бейра", "бейера", "бэйра", "байора", "паера", "пайера", "маера", "ваера", "bayer", "byra"]
    /// These are words of their own: they count only when an order follows.
    static let almost: Set<String> = ["бара", "барра", "байка", "байрон", "байрак", "байта", "майора", "айра", "найра"]

    private static let sites: [(stem: String, thing: Thing)] = [
        ("ютуб", .youtube), ("ютюб", .youtube), ("ютьюб", .youtube), ("ютаб", .youtube), ("утуб", .youtube), ("youtube", .youtube),
        ("тикток", .tiktok), ("tiktok", .tiktok), ("инстаграм", .instagram), ("инста", .instagram), ("инсту", .instagram), ("инсте", .instagram), ("instagram", .instagram),
        ("телег", .telegram), ("telegram", .telegram), ("твитч", .twitch), ("твич", .twitch), ("twitch", .twitch), ("твит", .x), ("twitter", .x),
        ("фейсбук", .facebook), ("facebook", .facebook), ("джимейл", .gmail), ("gmail", .gmail), ("саундклауд", .soundcloud), ("soundcloud", .soundcloud),
        ("гугл", .google), ("google", .google),
    ]
    private static let others: [(stem: String, thing: Thing)] = [
        ("люмикс", .lumix), ("лумикс", .lumix), ("lumix", .lumix), ("фотоаппарат", .lumix), ("монитор", .lumix), ("камер", .camera), ("бинокл", .binoculars), ("таймер", .timer), ("настройк", .settings), ("меню", .menu), ("клавиатур", .keyboard),
        ("чат", .chat), ("сообщени", .chat), ("переписк", .chat), ("мессендж", .chat), ("звон", .call), ("сайт", .sites), ("рисова", .paint), ("порисова", .paint), ("рисун", .paint), ("рисовалк", .paint), ("краск", .paint),
        ("почта", .gmail), ("почту", .gmail), ("почте", .gmail),
    ]
    private static let things = sites + others
    private static let numbers: [String: Double] = [
        "ноль": 0, "один": 1, "одну": 1, "одна": 1, "два": 2, "две": 2, "три": 3, "четыре": 4, "пять": 5, "шесть": 6, "семь": 7, "восемь": 8,
        "девять": 9, "десять": 10, "одиннадцать": 11, "двенадцать": 12, "тринадцать": 13, "четырнадцать": 14, "пятнадцать": 15,
        "шестнадцать": 16, "семнадцать": 17, "восемнадцать": 18, "девятнадцать": 19, "двадцать": 20, "тридцать": 30, "сорок": 40,
        "пятьдесят": 50, "шестьдесят": 60, "семьдесят": 70, "восемьдесят": 80, "девяносто": 90, "сто": 100,
    ]
    /// Words that change nothing in an order.
    private static let filler: Set<String> = ["пожалуйста", "мне", "ну", "а", "давай", "теперь", "сейчас", "тогда", "там"]
    private static let press: Set<String> = ["нажми", "нажимай", "жми", "кликни", "тапни"]
    /// «Нажми на газ», «нажми сюда»: that is no button of a page.
    private static let vague: Set<String> = ["газ", "газу", "курок", "тормоз", "тормоза", "педаль", "спуск", "рану", "полную", "сюда", "туда", "отсюда", "здесь", "тут", "ко",
                                             "это", "эту", "этот", "него", "нее", "них", "его", "ее", "меня", "себя", "любую", "сильнее", "сильней", "крепче", "быстрее", "быстрей", "лайк"]

    /// Lower case, no signs, е for ё.
    static func split(_ text: String) -> [String] {
        let plain = text.precomposedStringWithCanonicalMapping.lowercased().replacingOccurrences(of: "ё", with: "е")
        let words = plain.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        var joined: [String] = []
        for word in words { // written apart
            if let last = joined.last, ["тик ток", "ю туб", "you tube", "tik tok", "бай ра", "бой ра", "май ра", "бай ера", "бай эра", "бай ер", "бой ера"].contains(last + " " + word) || (last == "тик" && word.hasPrefix("ток")) {
                joined[joined.count - 1] = ["ра", "ера", "эра", "ер"].contains(word) ? "байра" : last + word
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
        guard let at = words.lastIndex(where: { almost.contains($0) }), words.count - at <= 6 else { return nil } // a film goes on talking
        return (Array(words[(at + 1)...]), false)
    }

    /// «Открой ютуб и включи кино» are two orders, «найди Рик и Морти» is one.
    static func wishes(_ words: [String]) -> [Wish] {
        let whole = wish(words)
        if let whole, case .write = whole { return [whole] }
        let parts = words.split { ["и", "потом", "затем"].contains($0) }.map { Array($0) }
        if parts.count > 1 {
            // «Нажми принять и закрыть» is one button.
            if let whole, case .tap = whole, parts.dropFirst().contains(where: { $0[0].hasSuffix("ть") || $0[0].hasSuffix("ться") }) { return [whole] }
            // «Таймер на час и десять»: a number alone is an order only when nothing else is said.
            let each = parts.compactMap { part -> Wish? in number(part) == nil ? wish(part) : nil }
            if each.count == parts.count { return each }
        }
        return whole.map { [$0] } ?? []
    }

    /// «Двадцать три», «14»: from 1 to 99, and nothing else is said.
    private static func number(_ words: [String]) -> Int? {
        var each: [Int] = []
        for word in words {
            if let value = Int(word) { each.append(value); continue }
            guard let value = numbers[word] else { return nil }
            each.append(Int(value))
        }
        if each.count == 2, (20...90).contains(each[0]), each[0] % 10 == 0, (1...9).contains(each[1]) { each = [each[0] + each[1]] }
        guard each.count == 1, (1...99).contains(each[0]) else { return nil }
        return each[0]
    }

    static func wish(_ words: [String]) -> Wish? {
        func has(_ stems: String...) -> Bool { words.contains { word in stems.contains { word.hasPrefix($0) } } }
        func says(_ exact: String...) -> Bool { words.contains { exact.contains($0) } }
        guard !words.isEmpty else { return nil }
        let text = words.joined(separator: " ")
        let shut = has("закро", "закры", "убер", "убир", "убра", "выключ", "выруб", "отключ", "спряч")
        let stop = shut || has("останов", "сброс", "прекрат", "законч") || says("стоп", "хватит")

        // First of all: the text itself may contain any other order.
        if let at = words.firstIndex(where: { word in ["напиш", "напеч", "набер", "введи"].contains { word.hasPrefix($0) } }), at < 2 {
            let text = words[(at + 1)...].joined(separator: " ")
            return text.isEmpty ? .open(.keyboard) : .write(text)
        }
        let count = [("перв", 1), ("втор", 2), ("трет", 3), ("четверт", 4), ("пятое", 5), ("пятый", 5)].first { has($0.0) }?.1

        // Something on the page, by its words or by its number: «нажми войти», «нажми на 14».
        let asked = words.filter { $0 != "пожалуйста" }
        if let verb = asked.first(where: { !filler.contains($0) }), press.contains(verb) {
            let rest = target(asked, verb)
            let one = rest.count == 1 ? rest[0] : ""
            if ["ввод", "энтер", "ентер", "enter"].contains(one) { return .enter }
            if ["лайк", "нравится"].contains(one) { return .like }
            if let number = number(rest) { return .pick(number) }
            if let count, one != "вторник", !one.isEmpty || has("видео", "ролик") { return .pick(count) }
            // «Нажми на паузу» is an order of its own, see below.
            let own = has("пауз", "воспроизв") || ["плей", "стоп", "назад", "отправить"].contains(one)
            if !own { return isButton(rest) ? .tap(rest.joined(separator: " ")) : nil }
        }
        // The rest of the orders about the page: only when nothing else is said.
        func only(_ allowed: String...) -> Bool { words.allSatisfy { allowed.contains($0) || filler.contains($0) || site($0) != nil } }
        let bare = words.filter { !filler.contains($0) }
        let one = bare.count == 1 ? bare[0] : ""
        if let number = number(words) { return .pick(number) }
        if let first = bare.first, ["открой", "выбери"].contains(first), let number = number(Array(bare.dropFirst())) { return .pick(number) }
        if says("номер", "номером", "цифра", "цифру") {
            let around: Set<String> = ["номер", "номером", "цифра", "цифру", "на", "под", "видео", "ролик", "кнопка", "кнопку", "ссылка", "ссылку", "открой", "включи", "выбери", "запусти", "поставь", "покажи"]
            if let number = number(bare.filter { !around.contains($0) }) { return .pick(number) }
        }
        if says("номера", "номерки", "цифры", "циферки") || has("пронумер") {
            let away = shut || says("скрой", "не")
            if only("номера", "номерки", "цифры", "циферки", "покажи", "показывай", "включи", "дай", "поставь", "верни", "пронумеруй", "все", "кнопки", "кнопок", "ссылки", "ссылок", "страницу", "на", "странице", "экране",
                    "не", "убери", "спрячь", "скрой", "выключи", "отключи", "закрой"), !says("не") || says("показывай") { return .marks(!away) }
        }
        if ["ввод", "энтер", "ентер", "enter", "искать"].contains(one) { return .enter }
        if text == "нравится" { return .like }
        if says("лайк", "лайкни"), only("лайк", "лайкни", "поставь", "ставь", "это", "этот", "этому", "ему", "видео", "ролик", "ролику", "на", "в", "под") { return .like }
        if says("сотри", "стереть", "удали", "очисти"), only("сотри", "стереть", "удали", "очисти", "последнее", "это", "слово", "все", "весь", "текст", "поле", "строку", "ввода") {
            if says("слово", "последнее") { return .erase(false) }
            if says("все", "весь", "текст", "поле", "строку") { return .erase(true) }
            if ["сотри", "стереть"].contains(one) { return .erase(false) }
        }
        let enough = has("перестан", "останов", "прекрат", "выключ", "отключ") || says("не", "хватит", "стоп")
        if has("листа", "автолист", "автопрокр", "прокрутк", "прокручив") || says("ленту", "лента") {
            let fits = only("листай", "листать", "листание", "автолистание", "автопрокрутка", "автопрокрутку", "прокрутка", "прокрутку", "прокручивай", "прокручивать", "крути", "крутить", "ленту", "лента",
                            "сама", "сам", "само", "авто", "автоматически", "дальше", "вниз", "вверх", "назад", "видео", "страницу", "включи", "больше", "не", "надо", "нужно",
                            "хватит", "стоп", "перестань", "останови", "прекрати", "выключи", "отключи")
            if fits, enough { return .flow(false) }
            if fits, !says("вверх", "назад"), has("авто") || says("сама", "сам", "само") { return .flow(true) }
        }
        if says("звук", "звука", "заглуши"), only("звук", "звука", "заглуши", "без", "выключи", "отключи", "убери", "выруби", "включи", "верни", "вруби", "сделай", "видео", "ролик", "на", "в") {
            if says("без", "заглуши", "выключи", "отключи", "убери", "выруби") { return .mute(true) }
            if says("включи", "верни", "вруби") { return .mute(false) }
        }
        let saves = has("эконом", "энергосбер"), battery = has("заряд", "батаре")
        if saves || (battery && says("береги", "побереги")) {
            let fits = only("экономь", "экономить", "экономия", "экономию", "экономии", "энергосбережение", "энергосбережения", "береги", "побереги", "режим", "заряд", "заряда", "батарею", "батареи", "батарейку",
                            "включи", "выключи", "отключи", "убери", "не", "надо", "нужно", "хватит")
            if fits { return shut || says("не", "хватит") ? .fullPower : .power(true) }
        }
        if battery, only("сколько", "какой", "какая", "заряд", "заряда", "зарядка", "зарядки", "батарея", "батареи", "батарейки", "осталось", "процентов", "процент", "у", "меня", "телефона", "телефоне", "в", "на", "хватит", "покажи", "скажи") { return .power(false) }

        if has("спасиб"), words.count <= 3 { return .thanks }
        if has("отдыха", "замолч", "помолч", "молч", "выключис", "отключис") || says("спи", "отмена") || (says("не") && (has("слуша") || says("надо", "нужно"))) { return .quiet }
        if has("умее", "помощ", "помоги", "команды") { return .help }

        if let at = words.firstIndex(where: { word in ["найд", "найт", "поищ", "отыщ"].contains { word.hasPrefix($0) } || word == "ищи" }) {
            let site = words.compactMap(site).first ?? .youtube, query = clean(Array(words[(at + 1)...]))
            return query.isEmpty ? .open(site) : .find(query, site)
        }
        // «Не закрывай» and «всё, кроме…»: better nothing than the opposite.
        if says("кроме") { return nil }
        if let at = words.firstIndex(of: "не"), at + 1 < words.count, ["закр", "убир", "выкл", "откл", "откр", "вкл", "сним", "останав", "наж", "жми", "клик", "став", "стир", "удал"].contains(where: { words[at + 1].hasPrefix($0) }) { return nil }
        // «Сними лайк» is no film.
        if has("лайк"), has("сними", "снять") { return nil }
        if let at = words.firstIndex(where: { word in word.hasPrefix("позвон") || word == "звони" }) { return .phone(Array(words[(at + 1)...])) }
        if has("трубк", "звон", "вызов") {
            if shut || has("полож", "сброс", "сбрас", "заверш", "законч", "отклон", "прекрат") || (has("трубк") && has("повес")) { return .hangUp }
            if has("возьм", "подним", "подня", "прими", "ответ") { return .pickUp }
        }
        if says("ответь", "ответить"), words.count <= 2 { return .pickUp }
        if has("поделис", "трансл") || (has("экран", "картинк") && has("покаж", "показ") && !has("вес")) { return .reveal(!stop && !says("не")) }
        if has("прочит", "прочт") { return .read }
        if has("отправ", "скинь", "пошл"), has("фото", "снимок") { return .snap(whom(words)) }
        if has("отправ"), words.count <= 3 { return .send }
        if has("пауз"), !has("таймер") { return .play(shut || has("сними", "снять", "отмен")) }
        if text.contains("со стены") { return .gather }
        if (has("врем") && (has("скольк", "како") || (words.count <= 2 && !has("засек", "засеч")))) || (has("час") && has("котор")) { return .time }
        if has("люмикс", "лумикс", "lumix", "фотоаппарат"), has("откр", "включ", "покаж", "закр", "убер", "выключ") { return shut ? .shut(.lumix) : .open(.lumix) }
        if has("забуд", "забыть", "сотри", "удали"), has("комнат", "кварт", "скан") { return .forget }
        // Nothing else may be said: «план побега» and «дом два» are films.
        let flat = only("план", "макет", "макета", "квартира", "квартиру", "квартиры", "дом", "дома", "сверху", "покажи", "показать", "открой", "включи", "закрой", "убери", "спрячь", "выключи", "отключи", "мой", "мою", "моей", "моего", "весь", "всю", "всей")
        let house = says("план", "макет", "макета") || (says("квартира", "квартиру", "квартиры", "дом") && has("покаж", "сверху"))
        if flat, house { return shut ? .shut(.plan) : .open(.plan) }
        if has("скан", "отскан", "просканир") || (has("запомн") && has("комнат", "кварт")) { return .scan(!stop && !has("готов")) }
        if says("готово"), words.count <= 2 { return .scan(false) }
        if has("памят") && (shut || words.count == 1 || has("включ", "вруб", "покаж", "откр", "ноч")) { return .night(shut ? 0 : 4) }
        if has("фото", "сфот", "снимок", "щелкн"), !shut { return has("откр", "включ") ? .open(.camera) : .photo }
        if has("запиш", "запис", "сними", "снима", "съемк") { return .film(!stop) }
        if has("таймер", "засек", "засеч", "будильник", "разбуд", "напомн") {
            if has("закро", "закры", "спряч"), has("таймер") { return .shut(.timer) }
            if stop { return shut && !has("таймер", "будильник") ? nil : .stopTimer }
            if let seconds = seconds(words, alone: has("будильник", "разбуд") ? 0 : 60), seconds > 0 { return .timer(seconds) }
            return .open(.timer)
        }
        if has("кино") { return .cinema(!stop && !has("выйд", "выйт")) }
        if has("озер") { return .around(shut ? 0 : 2) }
        if has("полумрак", "затемн", "приглуш") { return .around(shut ? 0 : 1) }
        if has("комнат", "реальн") { return .around(0) }
        if has("лидар"), has("зелен") { return .night(shut ? 0 : 2) }
        if has("лидар", "тепловиз") { return .night(shut ? 0 : 3) }
        if has("ночн", "ночь") { return .night(shut ? 0 : 1) }
        if has("светлее", "посветл", "темно") || says("ярче") { return .night(1) }
        if has("темнее") { return .night(0) }
        if has("стрел") || (says("тир", "тира") && has("нач", "игра", "сыгр")) { return stop ? .shut(.game) : .shoot }
        // Not «включи игру престолов».
        if says("тир") || (says("игра", "игру", "игры") && words.count <= 2) { return shut ? .shut(.game) : .open(.game) }
        if has("стен") { return .wall }

        if has("перемот", "перемат", "промот", "отмот", "мотай") || (says("вперед") && !has("листа")) || (says("назад") && has("секунд", "минут")) {
            let much = seconds(words, alone: 1) ?? 10
            return .skip(has("назад", "отмот") ? -much : much)
        }
        if has("листа", "пролист"), enough { return nil }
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
        if let count, !shut { return .pick(count) }

        if has("пауз", "останов") || says("стоп", "хватит") || (shut && has("видео", "ролик", "музык")) { return .play(false) }
        if has("играй", "продолж", "воспроизв", "плей") || (has("включ") && (says("дальше", "снова", "опять", "обратно") || (words.count == 2 && has("видео", "ролик")))) { return .play(true) }
        if has("громч", "погромч", "громк", "тише", "потише", "звук", "убав", "прибав") { return .volume }
        if shut {
            if says("все", "окна") { return .shutAll }
            let window = ["закро", "закры", "убер", "убир", "убра", "выключ", "выруб", "отключ", "спряч", "окн", "окош", "эт", "его", "ее", "вкладк", "страниц", "экран", "мне", "пожалуйста"]
            return words.allSatisfy { word in window.contains { word.hasPrefix($0) } } ? .shut(nil) : nil
        }
        if has("предыдущ") || says("вверх", "выше") { return .scroll(down: false) }
        if has("следующ") || says("вниз", "ниже") { return .scroll(down: true) }
        if let change = change(words) { return change }
        if says("сюда") || (has("постав", "повес") && says("здесь", "тут", "перед")) || has("собер") || says("верни") || ["ко мне", "передо мной", "перед мной"].contains(where: { text.contains($0) }) { return .gather }
        if says("назад", "вернись") { return .back }
        if has("окн", "окош") { return .open(.menu) }
        if let at = words.firstIndex(where: { ["включи", "включай", "включить", "вруби", "поставь", "запусти", "покажи"].contains($0) }), at < 3 { // «включи Кизару»
            let query = clean(Array(words[(at + 1)...]))
            if !query.isEmpty, !["лайк", "свет", "субтитры", "микрофон", "сначала", "заново", "справа", "слева"].contains(query) { return .find(query, .youtube) }
        }
        return nil
    }

    /// Perhaps more is coming: «поставь таймер на…», «найди…».
    static func unfinished(_ words: [String], _ wishes: [Wish]) -> Bool {
        let hanging: Set<String> = ["на", "и", "в", "во", "по", "к", "про", "с", "за", "для", "через", "мне", "нажми", "жми", "кликни", "кнопку", "ссылку", "номер", "цифру"]
        return words.last.map(hanging.contains) == true || wishes.contains { wish in
            if case .find = wish { return true }
            if case .write = wish { return true }
            if case .pick(let number) = wish { return number >= 20 && number % 10 == 0 } // «двадцать…»
            return wish == .open(.timer) || wish == .shut(nil)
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

    /// What to press: «нажми на кнопку подписаться на канал» -> «подписаться на канал».
    private static func target(_ words: [String], _ verb: String) -> [String] {
        let after = words.drop { $0 != verb }.dropFirst()
        var rest = after.filter { word in !["кнопк", "кнопоч", "ссылк"].contains { word.hasPrefix($0) } }
        while let word = rest.first, ["на", "по", "мне", "там", "давай", "надпись", "слово"].contains(word) { rest.removeFirst() }
        if rest.count > 1, ["номер", "цифру", "цифра"].contains(rest[0]), number(Array(rest.dropFirst())) != nil { rest.removeFirst() }
        return Array(rest)
    }

    /// Not «на курок», not «пять раз» and not a whole speech.
    private static func isButton(_ rest: [String]) -> Bool {
        if rest.count > 5 || rest.contains(where: { vague.contains($0) }) { return false }
        if rest.count <= 2, rest.last == "раз" { return false }
        return !rest.allSatisfy { $0 == "и" || Int($0) != nil || numbers[$0] != nil } // no words at all
    }

    private static func site(_ word: String) -> Thing? { sites.first { word.hasPrefix($0.stem) }?.thing }

    /// «Отправь фото Виталию»: only the name is left.
    private static func whom(_ words: [String]) -> [String] {
        words.filter { word in !["отправ", "скинь", "пошл", "фото", "снимок"].contains { word.hasPrefix($0) } }
    }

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
        var all = 0.0, now: Double?, found = false, last = 0.0
        for word in words {
            if let number = Double(word) ?? numbers[word] { now = (now ?? 0) + number; continue }
            if word.hasPrefix("полтор") { now = 1.5; continue }
            if word == "полчаса" { all += 1800; found = true; continue }
            if word == "полминуты" { all += 30; found = true; continue }
            let unit: Double = word.hasPrefix("секунд") ? 1 : word.hasPrefix("минут") ? 60 : ["час", "часа", "часов", "часик"].contains(word) ? 3600 : 0
            guard unit > 0 else { continue }
            all += unit * (now ?? 1)
            now = nil
            last = unit
            found = true
        }
        if let now { all += now * (last > 1 ? last / 60 : alone); found = true }
        return found ? Int(min(all, 86_400)) : nil
    }
}

/// Waits for the name, and for the end of the sentence after it.
struct Ear {
    enum Event: Equatable { case called, wishes([Wish]), puzzled }
    static let pause = 0.7     // so long a silence ends an order that is understood...
    static let patience = 1.6  // ...and one that is not: perhaps more is coming
    static let longest = 6.0   // somebody else goes on talking: do not wait for silence
    static let message = 30.0  // but what she writes down may be long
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
        namedAt = name == nil && t >= awakeUntil ? nil : judged ? t : namedAt ?? t
        at = t
        judged = false
    }

    /// writing: whatever is said now is a message.
    mutating func wait(_ t: Double, writing: Bool = false) -> Event? {
        guard !words.isEmpty, !judged else { return nil }
        let quiet = t - at, over = namedAt.map { t - $0 } ?? 0, late = over > Self.longest
        guard quiet > Self.pause || late else { return nil }
        let awake = at < awakeUntil
        // «Найди майора Грома» without her name: that is no name either.
        let after = name.flatMap { $0.sure || !awake || !Words.wishes($0.rest).isEmpty ? $0.rest : nil }
        guard let said = after ?? (awake ? words : nil) else { judged = true; return nil }
        let sure = name?.sure == true || awake, done = quiet > Self.patience || late
        if said.isEmpty {
            judged = true
            guard sure else { return nil }
            clear()
            return .called
        }
        let wishes = Words.wishes(said)
        let writes = writing || wishes.contains { if case .write = $0 { return true }; return false }
        if writes, quiet <= Self.patience, over <= Self.message { return nil } // or the end of it would be lost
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