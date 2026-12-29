import Foundation

/// Bayra's talk with a free AI on the net: what is sent, and what its answer means.
/// Without a key of your own nothing is ever sent.
struct Mind {
    struct Turn: Equatable { var mine: Bool; var text: String }
    struct Service: Equatable { let name: String, address: String, models: [String] }

    static let groq = Service(name: "Groq", address: "https://api.groq.com/openai/v1/chat/completions",
                              models: ["openai/gpt-oss-120b", "openai/gpt-oss-20b", "llama-3.3-70b-versatile"])
    static let router = Service(name: "OpenRouter", address: "https://openrouter.ai/api/v1/chat/completions",
                                models: ["openai/gpt-oss-120b:free", "meta-llama/llama-3.3-70b-instruct:free"])

    /// The key tells whose it is.
    static func service(for key: String) -> Service? {
        key.hasPrefix("gsk_") ? groq : key.hasPrefix("sk-or-") ? router : nil
    }

    private(set) var turns: [Turn] = [] // she remembers the last few minutes of the talk
    private var lastAt = -Double.infinity

    static let character = """
    Ты Байра, живая помощница внутри самодельных VR-очков: человек видит свою комнату через камеру телефона, а в воздухе висят окна. \
    Говори по-русски, на «ты», тепло, просто, с лёгким юмором, как подруга. Тебя слушают ушами: отвечай одним-тремя короткими предложениями, \
    без списков, ссылок, смайликов и разметки. Числа пиши словами, если они короткие. Не выдумывай: свежих новостей, погоды и того, что вокруг человека, ты не знаешь, так и скажи.
    Ты умеешь управлять очками. Если человек этого хочет, последней строкой напиши >> и команду, одну или две через «и». Просто разговор: без команды. Команды:
    открой ютуб (тикток, инстаграм, телеграм, твитч, гугл, почту, меню, чат, камеру, бинокль, таймер, тир, рисование, люмикс, настройки); закрой ютуб; закрой всё; \
    найди на ютубе и что найти; включи кино; выключи кино; пауза; играй; следующее видео; листай; листай сама; хватит листать; без звука; включи звук; \
    ближе; дальше; больше; меньше; ко мне; на стену; озеро; полумрак; комната; ночной режим; таймер на пять минут; останови таймер; сделай фото; покажи макет квартиры; сколько заряда.
    Пример. Человек: «мне скучно». Ты: «Сейчас исправим, ищу смешное!» и новой строкой: >> найди на ютубе смешные видео
    """

    /// The letter to the service. open: which windows hang there, clock: the time in words.
    mutating func letter(_ question: String, model: String, open: String, clock: String, _ t: Double) -> Data? {
        if t - lastAt > 600 { turns = [] } // another talk
        lastAt = t
        if turns.last != Turn(mine: true, text: question) { turns.append(Turn(mine: true, text: question)) }
        turns = Array(turns.suffix(12))
        var talk = [["role": "system", "content": Self.character + "\nСейчас \(clock). Открыто: \(open.isEmpty ? "ничего" : open)."]]
        talk += turns.map { ["role": $0.mine ? "user" : "assistant", "content": $0.text] }
        var all: [String: Any] = ["model": model, "messages": talk, "temperature": 0.7, "max_completion_tokens": 600]
        if model.contains("gpt-oss") { all["reasoning_effort"] = "low" } // she shall answer at once
        return try? JSONSerialization.data(withJSONObject: all)
    }

    /// What she says, and the order to carry out.
    mutating func read(_ answer: Data) -> (says: String, order: String)? {
        guard let all = try? JSONSerialization.jsonObject(with: answer) as? [String: Any], let first = (all["choices"] as? [[String: Any]])?.first,
              let text = (first["message"] as? [String: Any])?["content"] as? String else { return nil }
        let found = Self.parts(text)
        guard !found.says.isEmpty || !found.order.isEmpty else { return nil }
        turns.append(Turn(mine: false, text: found.order.isEmpty ? found.says : found.says + "\n>> " + found.order))
        return found
    }

    /// The question had no answer: it must not be asked again with the next one.
    mutating func forgetLast() { if turns.last?.mine == true { turns.removeLast() } }

    static func parts(_ text: String) -> (says: String, order: String) {
        var says: [String] = [], order = ""
        for line in text.components(separatedBy: .newlines) {
            guard let at = line.range(of: ">>") else { says.append(line); continue }
            says.append(String(line[..<at.lowerBound]))
            if order.isEmpty { order = line[at.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " «».\"")) }
        }
        let marks = CharacterSet(charactersIn: "*#`_")
        let plain = says.joined(separator: " ").unicodeScalars.filter { !marks.contains($0) && !$0.properties.isEmojiPresentation }
        let words = String(String.UnicodeScalarView(plain)).split(separator: " ").joined(separator: " ")
        return (short(words), order)
    }

    /// Nobody wants to listen for a minute: whole sentences, up to about 400 letters.
    private static func short(_ text: String) -> String {
        guard text.count > 420 else { return text }
        let cut = String(text.prefix(420))
        guard let end = cut.lastIndex(where: { ".!?".contains($0) }) else { return cut + "…" }
        return String(cut[...end])
    }

    /// The AI only arranges windows. It never calls or writes to anybody, and presses nothing on a page: those are your own words only.
    static func allows(_ wish: Wish) -> Bool {
        switch wish {
        case .open, .shut, .shutAll, .gather, .wall, .bigger, .smaller, .nearer, .further, .cinema, .around, .night, .play, .skip, .scroll, .back, .find,
             .timer, .stopTimer, .photo, .flow, .mute, .power, .marks, .scan: return true
        default: return false
        }
    }
}
