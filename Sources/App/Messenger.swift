import Combine
import Foundation
import Security

/// All your conversations in one place: friends with your link, and people who write to your Telegram bot.
final class Messenger: ObservableObject {
    static let shared = Messenger()

    @Published private(set) var book: ChatBook
    @Published private(set) var online: Set<String> = []
    @Published private(set) var bot: String? = UserDefaults.standard.string(forKey: "botName") // its name in Telegram
    @Published private(set) var botTrouble: String?

    /// Somebody has written, just now.
    var onMessage: ((Message, Friend) -> Void)?

    private let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("chat.json")
    private let disk = DispatchQueue(label: "chat.disk", qos: .utility)
    private var listening: Task<Void, Never>?
    private var lane: Task<Void, Never>? // to Telegram one after the other, or they arrive in another order
    /// For Telegram, and certainly still here. Kept on the phone: the app may be closed before the internet is back.
    private var unsent: [String] {
        get { UserDefaults.standard.stringArray(forKey: "botUnsent") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "botUnsent") }
    }
    private var started = false

    private init() {
        book = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(ChatBook.self, from: $0) } ?? ChatBook()
        guard !book.friends.isEmpty else { return }
        let known = Set(book.photos.map(\.name)) // photos that never got into a message, or came twice
        for name in (try? FileManager.default.contentsOfDirectory(atPath: Album.folder.path)) ?? [] where !known.contains(name) {
            try? FileManager.default.removeItem(at: Album.folder.appendingPathComponent(name))
        }
    }

    func start() {
        guard !started else { return }
        started = true
        let caller = Caller.shared
        caller.onText = { [weak self] friend, id, text, t in
            guard let self else { return }
            let message = Message(id: id, friend: friend, mine: false, text: text, t: t > 0 ? t : Date().timeIntervalSince1970)
            self.disk.async { DispatchQueue.main.async { self.take(message) } } // behind the photo that came before it
        }
        caller.onPhoto = { [weak self] friend, id, data, t in self?.take(data, id, friend, t) }
        caller.onArrived = { [weak self] id in self?.change { $0.arrived(id) } }
        caller.onOnline = { [weak self] friend in self?.book.waiting(friend).forEach { caller.text($0) } } // what was written meanwhile
        caller.welcome(book.friends)
        listen()
    }

    /// For whoever shows who is there.
    func refresh() { if online != Caller.shared.online { online = Caller.shared.online } }

    private func change(_ what: (inout ChatBook) -> Void) {
        var next = book
        what(&next)
        guard next != book else { return }
        let kept = Set(next.photos.map(\.name)), gone = book.photos.filter { !kept.contains($0.name) }
        book = next
        disk.async { [file] in
            Album.remove(gone) // the photos go together with their messages
            if let data = try? JSONEncoder().encode(next) { try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
        }
    }

    private func take(_ message: Message) {
        guard let friend = book.friend(message.friend) else { return }
        var fresh = false
        change { fresh = $0.add(message) }
        if fresh { onMessage?(message, friend) }
    }

    /// A photo from a friend's page.
    private func take(_ data: Data, _ id: String, _ friend: String, _ t: Double) {
        guard book.friend(friend) != nil, !book.has(id, friend) else { return }
        disk.async {
            guard let picture = Album.keep(data) else { return }
            DispatchQueue.main.async { self.take(Message(id: id, friend: friend, mine: false, text: "Фото", t: t > 0 ? t : Date().timeIntervalSince1970, photo: picture)) }
        }
    }

    /// A photo to a friend, wherever he is.
    func send(photo data: Data, to friend: Friend) {
        disk.async {
            guard let picture = Album.keep(data) else { return }
            DispatchQueue.main.async { self.post(Message(id: Inbox.random(), friend: friend.id, mine: true, text: "Фото", t: Date().timeIntervalSince1970, seen: true, photo: picture), friend) }
        }
    }

    #if targetEnvironment(simulator)
    /// For the tests on the build machine.
    func pretend(_ id: String, _ name: String, _ texts: [(mine: Bool, text: String)] = []) {
        change {
            $0.add(Friend(id: id, name: name))
            for (number, one) in texts.enumerated() { $0.add(Message(id: "\(id)\(number)", friend: id, mine: one.mine, text: one.text, t: Date().timeIntervalSince1970 - Double(60 * (texts.count - number)), arrived: one.mine)) }
        }
        Caller.shared.welcome(book.friends)
    }
    #endif

    // MARK: Friends

    @discardableResult
    func add(_ name: String) -> Friend {
        let friend = Friend(id: Inbox.random(), name: name)
        change { $0.add(friend) }
        Caller.shared.welcome(book.friends)
        return friend
    }
    func change(_ friend: Friend) { change { $0.change(friend) }; Caller.shared.welcome(book.friends) }
    /// His link opens nothing any more.
    func remove(_ id: String) { change { $0.remove(id) }; Caller.shared.welcome(book.friends) }
    func seen(_ id: String) { change { $0.seen(id) } }

    func send(_ text: String, to friend: Friend) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        for part in TelegramNews.parts(words) { post(Message(id: Inbox.random(), friend: friend.id, mine: true, text: part, t: Date().timeIntervalSince1970, seen: true), friend) }
    }

    private func post(_ message: Message, _ friend: Friend) {
        change { $0.add(message) }
        if friend.telegram == nil { Caller.shared.text(message) } else { unsent.append(message.id); flush() }
    }

    /// Everything that waits for Telegram. Twice in the lane does no harm: whoever comes first takes it.
    private func flush() {
        for id in unsent {
            let before = lane
            lane = Task { await before?.value; await toTelegram(id) }
        }
    }

    // MARK: Telegram, over a bot of your own. Its key lies in the phone's keychain.

    private static let host = "https://api.telegram.org"
    private static let web = URLSession(configuration: .ephemeral) // the addresses hold the key: none of them may stay on the disk
    private static var account: [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrAccount: "telegram-bot"] }
    private static var key: String? {
        get {
            var found: CFTypeRef?
            let ask = account.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 }
            guard SecItemCopyMatching(ask as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        }
        set {
            SecItemDelete(account as CFDictionary)
            guard let data = newValue?.data(using: .utf8) else { return }
            SecItemAdd(account.merging([kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlock]) { $1 } as CFDictionary, nil)
        }
    }

    /// Only who has this link gets into your messages: strangers find bots, too.
    var botLink: URL? { bot.flatMap { URL(string: "https://t.me/\($0)?start=\(Self.code)") } }
    private static let code: String = {
        if let old = UserDefaults.standard.string(forKey: "botCode") { return old }
        let new = String(Inbox.random().prefix(12))
        UserDefaults.standard.set(new, forKey: "botCode")
        return new
    }()

    private static func ask(_ key: String, _ method: String, _ what: [String: Any] = [:], wait: Double = 15) async throws -> Data {
        guard let url = URL(string: "\(host)/bot\(key)/\(method)") else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: wait)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: what)
        return try await web.data(for: request).0
    }

    @MainActor
    func connect(_ text: String) async {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.range(of: "^[0-9]+:[A-Za-z0-9_-]{30,}$", options: .regularExpression) != nil else { botTrouble = "Это не похоже на ключ. Он выглядит так: 123456789:AAH…"; return }
        botTrouble = nil
        do {
            let data = try await Self.ask(key, "getMe")
            if let trouble = TelegramNews.trouble(data) { botTrouble = trouble; return }
            let all = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            guard let name = (all?["result"] as? [String: Any])?["username"] as? String else { botTrouble = "Telegram ответил непонятно"; return }
            Self.key = key
            bot = name
            UserDefaults.standard.set(name, forKey: "botName")
            listen()
        } catch { botTrouble = error.localizedDescription }
    }

    func disconnect() {
        listening?.cancel()
        listening = nil
        Self.key = nil
        bot = nil
        UserDefaults.standard.removeObject(forKey: "botName")
    }

    private func listen() {
        listening?.cancel()
        guard bot != nil, let key = Self.key else { return }
        listening = Task { [weak self] in
            // It starts from whatever Telegram still has: after a quiet week the numbers begin anew, maybe lower.
            // What comes twice is known by its number.
            var pause = 1.0, offset = 0, wait = 0
            while !Task.isCancelled {
                do {
                    let data = try await Self.ask(key, "getUpdates", ["timeout": wait, "offset": offset, "allowed_updates": ["message"]], wait: 40)
                    guard let news = TelegramNews.read(data) else {
                        await MainActor.run { [weak self] in self?.botTrouble = TelegramNews.trouble(data) }
                        pause = min(60, pause * 2)
                        try await Task.sleep(nanoseconds: UInt64(pause * 1e9))
                        continue
                    }
                    pause = 1
                    wait = 25
                    if let last = news.last { offset = last.update + 1 }
                    await MainActor.run { [weak self] in self?.take(news) }
                } catch {
                    if Task.isCancelled { return }
                    wait = 0 // the first answer comes at once, and what waits here can go
                    pause = min(60, pause * 2) // no internet
                    try? await Task.sleep(nanoseconds: UInt64(pause * 1e9))
                }
            }
        }
    }

    private func take(_ news: [TelegramNews.One]) {
        if botTrouble != nil { botTrouble = nil }
        flush() // the internet is back
        for one in news {
            let id = "tg\(one.chat)"
            if one.code == Self.code, one.chat != 0 {
                change { $0.add(Friend(id: id, name: one.name, telegram: one.chat)) }
                take(Message(id: "tg\(one.update)", friend: id, mine: false, text: "Теперь мы на связи в Telegram", t: one.t))
            } else if !one.text.isEmpty, book.friend(id) != nil { // strangers are not in the book
                take(Message(id: "tg\(one.update)", friend: id, mine: false, text: one.text, t: one.t))
                if let photo = one.photo { Task { await fetch(photo, "tg\(one.update)", id) } }
            }
        }
    }

    /// The words are there already, the photo follows.
    private func fetch(_ photo: String, _ id: String, _ friend: String) async {
        guard let key = Self.key, let answer = try? await Self.ask(key, "getFile", ["file_id": photo]), let path = TelegramNews.path(answer),
              let url = URL(string: "\(Self.host)/file/bot\(key)/\(path)"), let data = try? await Self.web.data(from: url).0, let picture = Album.keep(data) else { return }
        await MainActor.run { self.change { $0.attach(picture, id, friend) } }
    }

    private static func send(_ key: String, _ photo: Data, _ chat: Int64) async throws -> Data {
        guard let url = URL(string: "\(host)/bot\(key)/sendPhoto") else { throw URLError(.badURL) }
        let edge = "vrvision-\(Inbox.random())", line = "\r\n"
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(edge)", forHTTPHeaderField: "Content-Type")
        let head: [String] = ["--\(edge)", "Content-Disposition: form-data; name=\"chat_id\"", "", "\(chat)",
                              "--\(edge)", "Content-Disposition: form-data; name=\"photo\"; filename=\"photo.jpg\"", "Content-Type: image/jpeg", "", ""]
        var body = Data(head.joined(separator: line).utf8)
        body.append(photo)
        body.append(Data("\(line)--\(edge)--\(line)".utf8))
        return try await web.upload(for: request, from: body).0
    }

    @MainActor
    private func toTelegram(_ id: String) async {
        guard unsent.contains(id) else { return }
        guard let message = book.messages.first(where: { $0.id == id }), let chat = book.friend(message.friend)?.telegram else { unsent.removeAll { $0 == id }; return }
        guard let key = Self.key else { botTrouble = "Бот отключён"; return }
        unsent.removeAll { $0 == id } // from now on it may have left the phone
        do {
            let data: Data
            if let photo = message.photo { data = try await Self.send(key, Data(contentsOf: Album.file(photo)), chat) }
            else { data = try await Self.ask(key, "sendMessage", ["chat_id": chat, "text": message.text]) }
            if let trouble = TelegramNews.trouble(data) { botTrouble = trouble } else { change { $0.arrived(message.id) } }
            if let seconds = TelegramNews.pause(data) {
                unsent.append(id)
                try? await Task.sleep(nanoseconds: UInt64(max(1, seconds) * 1e9))
                await toTelegram(id)
            }
        } catch {
            // Only what has certainly not left the phone is sent once more: nobody should get it twice.
            let never: [URLError.Code] = [.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff]
            if let code = (error as? URLError)?.code, never.contains(code) { unsent.append(id) }
            botTrouble = error.localizedDescription
        }
    }
}
