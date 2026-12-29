import CryptoKit
import Foundation
import ImageIO

/// Somebody you talk to: over your own link, or over your Telegram bot.
struct Friend: Codable, Equatable, Identifiable {
    var id: String        // the secret in the link; for Telegram «tg» and the number of the chat
    var name: String
    var telegram: Int64? = nil
    var at: String? = nil // his @name in Telegram, for writing from your own account
}

/// A photo in a conversation: a file of its own.
struct Picture: Codable, Equatable {
    var name: String
    var width: Int, height: Int
}

/// Where the photos of the conversations lie.
enum Album {
    static let folder: URL = {
        let made = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("chat-photos")
        try? FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        return made
    }()
    static func file(_ picture: Picture) -> URL { folder.appendingPathComponent(picture.name) }

    /// Whatever arrives is made anew as a picture of a sensible size: nothing else gets in, and nothing huge.
    static func keep(_ data: Data, largest: Int = 1600) -> Picture? {
        let how: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: largest]
        guard data.count < 20_000_000, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, how as CFDictionary) else { return nil }
        let picture = Picture(name: Inbox.random() + ".jpg", width: image.width, height: image.height)
        guard let place = CGImageDestinationCreateWithURL(file(picture) as CFURL, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(place, image, [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary)
        return CGImageDestinationFinalize(place) ? picture : nil
    }

    static func remove(_ pictures: [Picture]) { for one in pictures { try? FileManager.default.removeItem(at: file(one)) } }
}

struct Message: Codable, Equatable, Identifiable {
    var id: String
    var friend: String
    var mine: Bool
    var text: String
    var t: Double         // seconds since 1970
    var arrived = false   // the other side has it
    var seen = false      // you have seen it
    var photo: Picture? = nil
}

/// All friends and what was written.
struct ChatBook: Codable, Equatable {
    private static let most = 300 // messages of one friend that are kept

    private(set) var friends: [Friend] = []
    private(set) var messages: [Message] = []

    func with(_ friend: String) -> [Message] { messages.filter { $0.friend == friend } }
    func unread(_ friend: String) -> Int { messages.reduce(0) { $0 + ($1.friend == friend && !$1.mine && !$1.seen ? 1 : 0) } }
    var allUnread: Int { messages.reduce(0) { $0 + (!$1.mine && !$1.seen ? 1 : 0) } }
    /// Written, but the other side does not have it yet.
    func waiting(_ friend: String) -> [Message] { messages.filter { $0.friend == friend && $0.mine && !$0.arrived } }
    func friend(_ id: String) -> Friend? { friends.first { $0.id == id } }
    func has(_ id: String, _ friend: String) -> Bool { messages.contains { $0.id == id && $0.friend == friend } }
    var photos: [Picture] { messages.compactMap(\.photo) }

    mutating func add(_ friend: Friend) {
        if !friends.contains(where: { $0.id == friend.id }) { friends.append(friend) } // the name you gave stays
    }

    mutating func change(_ friend: Friend) { if let index = friends.firstIndex(where: { $0.id == friend.id }) { friends[index] = friend } }

    /// Who wrote last comes first.
    var latestFirst: [Friend] {
        var last: [String: Double] = [:]
        for message in messages { last[message.friend] = max(last[message.friend] ?? 0, message.t) }
        return friends.enumerated().sorted { (last[$0.element.id] ?? 0, -$0.offset) > (last[$1.element.id] ?? 0, -$1.offset) }.map(\.element)
    }

    mutating func remove(_ id: String) {
        friends.removeAll { $0.id == id }
        messages.removeAll { $0.friend == id }
    }

    /// False: it is here already, sent a second time.
    @discardableResult
    mutating func add(_ message: Message) -> Bool {
        guard friend(message.friend) != nil, !messages.contains(where: { $0.id == message.id && $0.friend == message.friend }) else { return false }
        messages.append(message)
        let mine = messages.indices.filter { messages[$0].friend == message.friend }
        if mine.count > Self.most { messages.remove(at: mine[0]) }
        return true
    }

    /// The photo of a message that is here already.
    mutating func attach(_ picture: Picture, _ id: String, _ friend: String) { for index in messages.indices where messages[index].id == id && messages[index].friend == friend { messages[index].photo = picture } }
    mutating func arrived(_ id: String) { for index in messages.indices where messages[index].id == id && messages[index].mine { messages[index].arrived = true } }
    mutating func seen(_ friend: String) { for index in messages.indices where messages[index].friend == friend { messages[index].seen = true } }

    /// «Напиши Виталию привет»: whose name is it, in whatever case? The rest is the message.
    func addressed(_ words: [String]) -> (friend: Friend, rest: [String])? {
        for start in 0..<min(2, words.count) { // «другу Виталию»
            if start == 1, !["другу", "сообщение", "для", "к"].contains(words[0]) { break }
            let found = friends.compactMap { friend -> (friend: Friend, used: Int)? in
                let name = Words.split(friend.name)
                guard !name.isEmpty, Self.same(name[0], words[start]) else { return nil }
                var used = 1
                while used < name.count, start + used < words.count, Self.same(name[used], words[start + used]) { used += 1 }
                return (friend, used)
            }
            if let best = found.max(by: { $0.used < $1.used }) { return (best.friend, Array(words[(start + best.used)...])) }
        }
        return nil
    }

    /// Виталий, Виталию, Виталику: the beginning is the same, the end may change.
    static func same(_ name: String, _ word: String) -> Bool {
        if name == word { return true }
        let common = zip(name, word).prefix { $0 == $1 }.count
        return common >= 3 && common >= name.count - 2 && word.count <= name.count + 3
    }
}

/// Who you are for the friends' pages. The link holds only what a friend needs.
enum Inbox {
    static func hex(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined() }
    static func id(_ secret: String) -> String { hex("vrvision-id:" + secret) }
    static func token(_ secret: String) -> String { hex("vrvision-token:" + secret) }
    static func random() -> String { UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }
}

/// Reads what Telegram's bot interface answers.
enum TelegramNews {
    struct One: Equatable {
        var update: Int
        var chat: Int64
        var name: String
        var text: String
        var t: Double
        var code: String? // from the link t.me/bot?start=code
        var photo: String? = nil // by this name Telegram gives it out
    }

    static func read(_ data: Data) -> [One]? {
        guard let all = try? JSONSerialization.jsonObject(with: data) as? [String: Any], all["ok"] as? Bool == true, let list = all["result"] as? [[String: Any]] else { return nil }
        return list.compactMap { one in
            guard let update = (one["update_id"] as? NSNumber)?.intValue else { return nil }
            let message = one["message"] as? [String: Any], chat = message?["chat"] as? [String: Any]
            let name = [chat?["first_name"], chat?["last_name"]].compactMap { $0 as? String }.joined(separator: " ")
            let text = message.map(words) ?? ""
            var code: String?
            if text.hasPrefix("/start ") { code = String(text.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            return One(update: update, chat: (chat?["id"] as? NSNumber)?.int64Value ?? 0, name: name.isEmpty ? chat?["title"] as? String ?? "Telegram" : name,
                       text: text, t: (message?["date"] as? NSNumber)?.doubleValue ?? 0, code: code, photo: message.flatMap(photo))
        }
    }

    /// Telegram offers every photo in several sizes, the biggest one is the last.
    private static func photo(_ message: [String: Any]) -> String? {
        let sizes = message["photo"] as? [[String: Any]] ?? []
        let fits = sizes.last { size in ((size["file_size"] as? NSNumber)?.intValue ?? 0) < 10_000_000 }
        return fits?["file_id"] as? String
    }

    /// Where the file lies that has this name.
    static func path(_ data: Data) -> String? {
        let all = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (all?["result"] as? [String: Any])?["file_path"] as? String
    }

    /// What a message says. Voices and films are only named: they wait in Telegram.
    private static func words(_ message: [String: Any]) -> String {
        if let text = message["text"] as? String { return text }
        func seconds(_ name: String) -> String { ((message[name] as? [String: Any])?["duration"] as? NSNumber).map { ", \($0.intValue) с" } ?? "" }
        var what = "[сообщение, которое видно только в Telegram]"
        if let sticker = message["sticker"] as? [String: Any] { what = sticker["emoji"] as? String ?? "[стикер]" }
        else if message["voice"] != nil { what = "[голосовое\(seconds("voice"))]" }
        else if message["video_note"] != nil { what = "[кружок\(seconds("video_note"))]" }
        else if message["photo"] != nil { what = "[фото]" }
        else if message["animation"] != nil { what = "[гифка]" }
        else if message["video"] != nil { what = "[видео\(seconds("video"))]" }
        else if message["audio"] != nil { what = "[музыка\(seconds("audio"))]" }
        else if message["document"] != nil { what = "[файл]" }
        else if message["location"] != nil { what = "[место на карте]" }
        guard let caption = message["caption"] as? String, !caption.isEmpty else { return what }
        return "\(what) \(caption)"
    }

    /// What went wrong, in Telegram's own words.
    static func trouble(_ data: Data) -> String? {
        guard let all = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "Telegram не отвечает" } // an error page of some server
        return all["ok"] as? Bool == true ? nil : all["description"] as? String ?? "Telegram не отвечает"
    }

    /// Too much at once: so many seconds Telegram wants to be left alone. Nothing has been sent then.
    static func pause(_ data: Data) -> Double? {
        let all = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        return ((all?["parameters"] as? [String: Any])?["retry_after"] as? NSNumber)?.doubleValue
    }

    /// A long text in parts: neither Telegram nor the friend's page takes more at once.
    static func parts(_ text: String, most: Int = 4000) -> [String] {
        var all = [""], used = 0
        for letter in text {
            let size = letter.utf16.count
            if used + size > most, used > 0 { all.append(""); used = 0 }
            all[all.count - 1].append(letter)
            used += size
        }
        return all
    }
}

/// Whether it is dark, told by the camera's own numbers and not by the picture: the picture gets lighter as
/// soon as the camera is helped, so a decision made from it would turn the help on and off without end.
struct DarkSense {
    private(set) var dark = false
    /// The camera sees nothing at all any more: only the LiDAR still does.
    private(set) var black = false
    private var since: Double?, blackSince: Double?

    /// picture: how light it is, 0...1. seconds, sensitivity: how the camera takes it. Returns true when the answer changed.
    mutating func update(_ t: Double, picture: Float, seconds: Double, sensitivity: Float) -> Bool {
        guard seconds > 0, sensitivity > 0 else { return false }
        let light = Self.scene(picture: picture, seconds: seconds, sensitivity: sensitivity)
        let nothing = black ? light < -0.6 : light < -2.6
        if nothing == black { blackSince = nil } else if let from = blackSince { if t - from > (nothing ? 1.2 : 0.4) { black = nothing; blackSince = nil } } else { blackSince = t }
        let next = dark ? light < 3.2 : light < 1.2 // a wide gap: a cloud must change nothing
        guard next != dark else { since = nil; return false }
        guard let from = since else { since = t; return false }
        guard t - from > 2.5 else { return false }
        dark = next
        since = nil
        return true
    }

    /// In steps of double light. Around 0 in a dark room, 5 in a lit one, 12 outside.
    static func scene(picture: Float, seconds: Double, sensitivity: Float) -> Float {
        log2(max(0.004, picture) / (Float(seconds) * sensitivity) * 100)
    }
}
