import Foundation
import QuartzCore
import UIKit
import WebKit

/// Calls and messages between you and your friends. The page in this little browser does the talking: the friend
/// has the same page open in his. It lives beside the pages you read, so a film and a friend fit together.
final class Caller: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
    enum Talk: String { case no, out, incoming = "in", on }
    /// What the friend sees of you. Nothing, until you say so.
    enum Show: Int, CaseIterable {
        case nothing, room, all
        var title: String { ["Ничего", "Комнату", "Всё"][rawValue] }
    }

    static let shared = Caller()
    static let page = URL(string: "https://cristiankorol539-cell.github.io/vrvision-iphone/call.html")!

    let view: PageView
    private(set) var online: Set<String> = []
    private(set) var talk = Talk.no
    private(set) var partner: String?
    private(set) var muted = false, broken = false, deaf = false
    private(set) var show = Show.nothing
    private(set) var talkingSince: Double?
    private(set) var stats = "" // for the report after a test

    // On the main thread.
    var onChange: (() -> Void)?
    var onText: ((_ friend: String, _ id: String, _ text: String, _ t: Double) -> Void)?
    var onPhoto: ((_ friend: String, _ id: String, _ data: Data, _ t: Double) -> Void)?
    var onArrived: ((String) -> Void)?
    var onOnline: ((String) -> Void)?
    var onNeed: (() -> Void)?       // a whole picture, please
    var onRate: ((Int) -> Void)?    // so many bits a second fit through the line

    private var friends: [String] = [], names: [String: String] = [:]
    private var loaded = false, asked = false
    private var tries = 0

    private override init() {
        let setup = WKWebViewConfiguration()
        setup.allowsInlineMediaPlayback = true
        setup.mediaTypesRequiringUserActionForPlayback = []
        view = PageView(frame: CGRect(origin: .zero, size: Kind.call.page), configuration: setup)
        super.init()
        view.configuration.userContentController.add(self, name: "call")
        view.navigationDelegate = self
        view.uiDelegate = self
        view.inGoggles = true
        view.isOpaque = false
        view.backgroundColor = .black
        view.isUserInteractionEnabled = false
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.scrollView.isScrollEnabled = false
    }

    /// Who may reach you. Nobody: then the page is not even opened.
    func welcome(_ list: [Friend]) {
        friends = list.filter { $0.telegram == nil }.map(\.id)
        names = Dictionary(list.map { ($0.id, $0.name) }, uniquingKeysWith: { $1 })
        if loaded { run("vr.friends(\(Self.json(friends)))"); curtain() }
        else if !friends.isEmpty, !asked { load() }
    }

    /// Your name has changed: the friends hear it the next time they come.
    func introduce() { run("vr.rename(\(Self.json([myName]))[0])") }
    private var myName: String {
        let name = UserDefaults.standard.string(forKey: "myName")?.trimmingCharacters(in: .whitespaces) ?? ""
        return name.isEmpty ? "VR Vision" : name
    }

    /// A relay server of your own, for networks that let no call through.
    static var relay: [String] {
        get { UserDefaults.standard.stringArray(forKey: "relay") ?? ["", "", ""] }
        set { UserDefaults.standard.set(newValue, forKey: "relay"); shared.lendRelay() }
    }
    private func lendRelay() {
        guard Self.relay.count == 3 else { return }
        run("vr.relay(...\(Self.json(Self.relay.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })))")
    }

    private func load() {
        asked = true
        view.load(URLRequest(url: URL(string: Self.page.absoluteString + "#app")!, cachePolicy: .reloadRevalidatingCacheData))
    }

    static func link(_ friend: Friend) -> URL { URL(string: "\(page.absoluteString)#\(Inbox.id(me))\(friend.id)")! }
    private static let me: String = {
        #if targetEnvironment(simulator)
        if let test = ProcessInfo.processInfo.environment["INBOX"] { return test }
        #endif
        if let old = UserDefaults.standard.string(forKey: "inbox") { return old }
        let new = Inbox.random()
        UserDefaults.standard.set(new, forKey: "inbox")
        return new
    }()

    // MARK: What you do

    func call(_ friend: String) { deaf = false; run("vr.call(\(Self.json([friend]))[0])") }
    func hang() { if talk != .no { run("vr.hang()") } }
    func mute(_ on: Bool) { muted = on; run("vr.mute(\(on))"); onChange?() }
    func reveal(_ what: Show) {
        show = what
        run("vr.see(\(what != .nothing))")
        onChange?()
    }
    private let line = DispatchQueue(label: "call.messages", qos: .userInitiated) // one after the other: a photo takes longer than words
    func text(_ message: Message) {
        guard loaded else { return }
        if let photo = message.photo {
            line.async {
                guard let data = try? Data(contentsOf: Album.file(photo)).base64EncodedString() else { return }
                let who = Self.json([message.friend, message.id, data])
                DispatchQueue.main.async { self.run("vr.photo(... \(who), \(Int(message.t * 1000)))") }
            }
            return
        }
        line.async { DispatchQueue.main.async { self.run("vr.text(\(Self.json([message.friend, message.id, message.text])).concat(\(Int(message.t * 1000))))", spread: true) } }
    }

    /// One packed picture of what you see.
    func config(_ text: String) { run("vr.config(\(Self.json([text]))[0])") }
    func frame(_ data: Data, whole: Bool, at time: Double) {
        view.evaluateJavaScript("vr.frame('\(data.base64EncodedString())',\(whole),\(Int(time * 1000) & 0x7FFF_FFFF))", completionHandler: nil)
    }

    private static func json(_ list: [String]) -> String {
        (try? JSONEncoder().encode(list)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    private func run(_ what: String, spread: Bool = false) {
        guard loaded else { return }
        // spread: a list becomes the arguments, one by one.
        let script = spread ? what.replacingOccurrences(of: "vr.text(", with: "vr.text(...", range: what.range(of: "vr.text(")) : what
        view.evaluateJavaScript(script, completionHandler: nil)
    }

    private func curtain() {
        let name = partner.flatMap { names[$0] } ?? "друг"
        var title = "", text = ""
        switch talk {
        case .no:
            title = "Звонок"
            text = friends.isEmpty ? "Добавь друга на первом экране приложения и отправь ему ссылку." : "Нажми «Позвонить». Друг увидит звонок на своей странице."
        case .out:
            title = "Звоню: \(name)"
            text = partner.map(online.contains) == true ? "Жду ответа…" : "Он ещё не открыл ссылку. Как только откроет, звонок дойдёт."
        case .incoming: title = "\(name) звонит"; text = "Нажми «Ответить». Твоя камера ему не видна."
        case .on: if broken { title = "Связь пропала"; text = "Соединяю заново…" }
        }
        run("vr.curtain(\(Self.json([title, text]))[0],\(Self.json([title, text]))[1])")
    }

    // MARK: What the page tells

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let news = message.body as? [String: Any], let kind = news["k"] as? String else { return }
        let friend = news["friend"] as? String
        switch kind {
        case "loaded":
            loaded = true
            tries = 0
            lendRelay()
            run("vr.start('\(Inbox.id(Self.me))','\(Inbox.token(Self.me))',\(Self.json(friends)),\(Self.json([myName]))[0])")
            curtain()
        case "online":
            guard let friend else { return }
            if news["on"] as? Bool == true {
                online.insert(friend)
                if friend == partner { broken = false }
                onOnline?(friend)
            } else { online.remove(friend) }
            curtain()
        case "text":
            guard let friend, let id = news["id"] as? String, let text = news["text"] as? String else { return }
            onText?(friend, id, text, ((news["t"] as? NSNumber)?.doubleValue ?? 0) / 1000)
        case "photo":
            guard let friend, let id = news["id"] as? String, let data = (news["data"] as? String).flatMap({ Data(base64Encoded: $0) }) else { return }
            onPhoto?(friend, id, data, ((news["t"] as? NSNumber)?.doubleValue ?? 0) / 1000)
        case "ack": if let id = news["id"] as? String { onArrived?(id) }
        case "talk":
            talk = Talk(rawValue: news["talk"] as? String ?? "") ?? .no
            partner = friend
            broken = false
            talkingSince = talk == .on ? CACurrentMediaTime() : nil
            if talk == .no { show = .nothing; muted = false; run("vr.mute(false)") }
            curtain()
        case "broken": broken = true; curtain()
        case "deaf": deaf = true
        case "need": onNeed?()
            return
        case "rate": if let bits = (news["rate"] as? NSNumber)?.intValue { onRate?(bits) }
            return
        case "stats":
            func number(_ name: String) -> Int { (news[name] as? NSNumber)?.intValue ?? 0 }
            stats = "картинка друга \(number("w"))×\(number("h")), \(number("fps")) к/с, замираний \(number("freezes")), задержка сети \(number("rtt")) мс"
                + (number("sent") > 0 ? "; твой экран: отправлено \(number("sent")), сбоев \(number("dropped")), \(number("rate") / 1000) кбит/с" : "")
            return
        default: return
        }
        onChange?()
    }

    /// Only this page, and only the microphone.
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType, decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        decisionHandler(origin.host == Self.page.host && type == .microphone ? .grant : .deny)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { again() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { again() }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { again() }

    /// No internet, or the page's process has died: from the beginning, less and less often.
    private func again() {
        loaded = false
        online = []
        talk = .no
        partner = nil
        show = .nothing
        muted = false // the new page knows nothing of it
        broken = false
        tries += 1
        onChange?()
        DispatchQueue.main.asyncAfter(deadline: .now() + min(60, 2 * Double(tries * tries))) { [weak self] in
            guard let self, !self.loaded else { return }
            if self.friends.isEmpty { self.asked = false } else { self.load() } // nobody left: the next friend opens it
        }
    }
}
