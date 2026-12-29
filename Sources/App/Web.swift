import SwiftUI
import UIKit
import WebKit
import simd

/// The pages you can open in the goggles.
enum Site: Int, CaseIterable, Identifiable {
    case youtube, tiktok, instagram, telegram, gmail, x, facebook, twitch, soundcloud, google // the numbers are saved

    static let first: [Site] = [.youtube, .tiktok, .instagram, .telegram] // these are in the menu

    var id: Int { rawValue }
    var title: String { ["YouTube", "TikTok", "Instagram", "Telegram", "Gmail", "X", "Facebook", "Twitch", "SoundCloud", "Google"][rawValue] }
    var symbol: String {
        ["play.rectangle.fill", "music.note", "camera.fill", "paperplane.fill", "envelope.fill", "bird.fill", "person.2.fill", "gamecontroller.fill", "cloud.fill", "magnifyingglass"][rawValue]
    }
    var colour: UInt32 { [0xD9302C, 0x26262B, 0xC13584, 0x2A9BD8, 0xB5483A, 0x26262B, 0x1B63C6, 0x7B45D6, 0xD9601A, 0x3F6FB5][rawValue] }
    /// Films lie, everything else stands like a phone.
    var kind: Kind { self == .youtube || self == .twitch ? .web : .phone }
    var home: URL {
        URL(string: ["https://m.youtube.com/", "https://www.tiktok.com/foryou", "https://www.instagram.com/", "https://web.telegram.org/k/", "https://mail.google.com/mail/mu/",
                     "https://x.com/home", "https://m.facebook.com/", "https://m.twitch.tv/", "https://m.soundcloud.com/", "https://www.google.com/"][rawValue])!
    }

    /// Straight to where you sign in.
    fileprivate var door: URL? {
        switch self {
        case .youtube, .gmail, .google: return URL(string: "https://accounts.google.com/ServiceLogin?continue=" + (home.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))
        case .tiktok: return URL(string: "https://www.tiktok.com/login")
        case .instagram: return URL(string: "https://www.instagram.com/accounts/login/")
        case .telegram: return nil // it asks by itself
        case .x: return URL(string: "https://x.com/i/flow/login")
        case .facebook: return URL(string: "https://m.facebook.com/login/")
        case .twitch: return URL(string: "https://www.twitch.tv/login")
        case .soundcloud: return URL(string: "https://m.soundcloud.com/signin")
        }
    }

    /// The cookie that is only there when you are signed in: its name and whose it is.
    fileprivate var badge: (name: String, host: String)? {
        switch self {
        case .youtube, .gmail, .google: return ("SAPISID", "google.com") // one account for all three
        case .tiktok: return ("sessionid", "tiktok.com")
        case .instagram: return ("sessionid", "instagram.com")
        case .telegram: return nil // it keeps that elsewhere
        case .x: return ("auth_token", "x.com")
        case .facebook: return ("c_user", "facebook.com")
        case .twitch: return ("auth-token", "twitch.tv")
        case .soundcloud: return ("oauth_token", "soundcloud.com")
        }
    }
}

/// The text field on the page that is in use. Of a password only the length is known.
struct Field: Equatable {
    var text: String, hint: String
    var secret: Bool, search: Bool
    var count: Int

    var shown: String { secret ? String(repeating: "•", count: count) : text }

    /// answer: what PageScript.keys tells, as JSON.
    init?(_ answer: Any?) {
        guard let text = answer as? String, let all = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], all["field"] as? Bool == true else { return nil }
        let written = all["text"] as? String ?? ""
        self.text = written
        hint = all["hint"] as? String ?? ""
        secret = all["secret"] as? Bool ?? false
        search = all["search"] as? Bool ?? false
        count = all["count"] as? Int ?? written.count
    }
}

/// In the goggles nothing of the system's keyboard may appear: it would lie over both eyes.
final class PageView: WKWebView {
    var inGoggles = false
    var refuses = false // it came all the same

    override var inputAccessoryView: UIView? { inGoggles ? nil : super.inputAccessoryView }
    override func becomeFirstResponder() -> Bool { inGoggles && refuses ? false : super.becomeFirstResponder() }
}

/// The browser of the page window. There is one for the whole app, so what you opened and
/// where you signed in on the phone's screen is still there in the goggles.
final class Web: NSObject, WKNavigationDelegate, WKUIDelegate {
    static let shared = Web()

    let view: PageView
    private(set) var site = Site(rawValue: UserDefaults.standard.integer(forKey: "site")) ?? .youtube
    private var left: [Site: URL] = [:] // where you were
    private var diedAt = -Double.infinity
    private var trips = 0
    private var popup: PageView? // a login with another provider: it lies over the page and closes by itself
    /// What you touch and pull now.
    private var front: WKWebView { popup ?? view }
    private var deaths = 0, refused = 0, windows = 0, lastError = ""
    private var sent = false, waiting: Vec2? // the page moves on when it has done the last step
    private var hovering = false, hoveredAt = 0.0
    private var markedUntil = 0.0
    /// touched: the finger has just chosen it.
    var onField: ((_ field: Field?, _ touched: Bool) -> Void)?

    private override init() {
        let setup = WKWebViewConfiguration()
        setup.allowsInlineMediaPlayback = true
        setup.mediaTypesRequiringUserActionForPlayback = []
        // Films without "playsinline" shall stay in the page too. Not in Apple's papers, so only if this iOS has it.
        if setup.responds(to: NSSelectorFromString("_setInlineMediaPlaybackRequiresPlaysInlineAttribute:")) {
            setup.setValue(false, forKey: "inlineMediaPlaybackRequiresPlaysInlineAttribute")
        }
        let version = UIDevice.current.systemVersion.split(separator: ".").prefix(2).joined(separator: ".")
        setup.applicationNameForUserAgent = "Version/\(version) Mobile/15E148 Safari/604.1"
        view = PageView(frame: CGRect(origin: .zero, size: Kind.web.page), configuration: setup)
        super.init()
        prepare()
        view.navigationDelegate = self
        view.uiDelegate = self
        view.isOpaque = false
        view.backgroundColor = .black
        view.scrollView.contentInsetAdjustmentBehavior = .never
        NotificationCenter.default.addObserver(self, selector: #selector(systemKeyboard(_:)), name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(windowCame(_:)), name: UIWindow.didBecomeVisibleNotification, object: nil)
    }

    /// The system's own player opens in a window of its own, over both eyes: send the film back into the page.
    @objc private func windowCame(_ note: Notification) {
        guard view.inGoggles, let came = note.object as? UIWindow, came !== view.window else { return }
        for one in [view, popup] { one?.closeAllMediaPresentations(completionHandler: {}) }
    }

    @objc private func systemKeyboard(_ note: Notification) {
        guard view.inGoggles, !view.refuses || popup?.refuses == false, let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue, frame.height > 20 else { return }
        for one in [view, popup] { one?.refuses = true; one?.endEditing(true) }
    }

    /// What every page gets from us, before it begins.
    private func prepare() {
        let scripts = view.configuration.userContentController
        scripts.removeAllUserScripts()
        scripts.addUserScript(WKUserScript(source: PageScript.stay, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        // iOS lets only real browsers use passkeys. A site that believes in them would offer a way in that always fails: it shall ask for the password.
        let noKeys = """
        (function(){
          try{ delete window.PublicKeyCredential; }catch(e){}
          var all=navigator.credentials; if(!all||!all.get) return;
          var get=all.get.bind(all);
          try{ all.get=function(o){ return o&&o.publicKey?Promise.reject(new DOMException('No passkeys here','NotAllowedError')):get(o); }; }catch(e){}
        })()
        """
        scripts.addUserScript(WKUserScript(source: noKeys, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        // See dress().
        let mac = """
        if(/Macintosh/.test(navigator.userAgent)) [['maxTouchPoints',0],['platform','MacIntel']].forEach(function(one){
          try{ Object.defineProperty(Navigator.prototype,one[0],{get:function(){ return one[1]; },configurable:true}); }catch(e){}
        })
        """
        scripts.addUserScript(WKUserScript(source: mac, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        scripts.addUserScript(WKUserScript(source: PageScript.tidy, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        if let answer = consent.script { scripts.addUserScript(WKUserScript(source: answer, injectionTime: .atDocumentEnd, forMainFrameOnly: false)) }
    }

    /// What to answer when a site asks about cookies. Asked once, for all sites.
    var consent: Consent {
        get { UserDefaults.standard.string(forKey: "consent").flatMap { Consent(rawValue: $0) } ?? .needed }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "consent"); prepare() }
    }

    /// Whether you are signed in, as far as it can be seen from outside.
    func signedIn(_ then: @escaping (Set<Site>) -> Void) {
        count(then)
        askTelegram { [weak self] in self?.count(then) }
    }

    private func count(_ then: @escaping (Set<Site>) -> Void) {
        view.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
            let now = Date()
            var found = Set(Site.allCases.filter { site in
                guard let badge = site.badge else { return false }
                return cookies.contains { $0.name == badge.name && $0.domain.hasSuffix(badge.host) && !$0.value.isEmpty && ($0.expiresDate ?? .distantFuture) > now }
            })
            if UserDefaults.standard.bool(forKey: "inTelegram") { found.insert(.telegram) }
            then(found)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { askTelegram {} }

    /// Signing in there loads no new page, so it is asked at other moments too.
    private func askTelegram(_ then: @escaping () -> Void) {
        guard view.url?.host == "web.telegram.org" else { return }
        view.evaluateJavaScript("!!(localStorage.user_auth || localStorage.account1 && JSON.parse(localStorage.account1).userId)") { answer, _ in
            guard let there = answer as? Bool else { return }
            UserDefaults.standard.set(there, forKey: "inTelegram")
            then()
        }
    }

    // MARK: The page for phones or for computers

    /// TikTok's page for phones shows two films and then wants its app. The one for computers goes on without end.
    private var wide: Bool { site == .tiktok && view.inGoggles }

    /// How big the page in this window is, as the page sees it.
    func size(in kind: Kind) -> CGSize { kind == .phone && wide ? CGSize(width: 540, height: 960) : kind.page }

    /// True: from now on the site gets another name of the browser, so the page has to be loaded again.
    private func dress() -> Bool {
        let version = UIDevice.current.systemVersion.split(separator: ".").first.map(String.init) ?? "26"
        let name = wide ? "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(version).0 Safari/605.1.15" : ""
        guard (view.customUserAgent ?? "") != name else { return false }
        view.customUserAgent = name.isEmpty ? nil : name
        return true
    }

    /// The page has come into the goggles, or back onto the phone's own screen.
    func arrived() {
        guard dress(), let now = view.url else { return }
        let door = now.path.contains("login") || now.path.contains("signup")
        view.load(URLRequest(url: view.inGoggles && door ? site.home : now))
    }

    /// For the start screen, after a test: what went wrong with the pages.
    var troubles: String {
        var all: [String] = []
        if deaths > 0 { all.append("упала: \(deaths)") }
        if refused > 0 { all.append("звала в своё приложение: \(refused)") }
        if windows > 0 { all.append("окон входа: \(windows)") }
        if !lastError.isEmpty { all.append(lastError) }
        return all.joined(separator: ", ")
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { note(error) }

    private func note(_ error: Error) {
        let one = error as NSError
        if one.code != NSURLErrorCancelled, one.code != 102 { lastError = "\(site.title): \(one.localizedDescription) (\(one.code))" } // 102: we have refused it ourselves
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { trips += 1 }

    /// No network for a moment: the window would stay empty.
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        note(error)
        let offline: Set<URLError.Code> = [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed]
        guard webView === view, let lost = error as? URLError, offline.contains(lost.code), let url = lost.failingURL else { return }
        let mine = trips
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.trips == mine, !self.view.isLoading else { return }
            self.view.load(URLRequest(url: url))
        }
    }

    /// Opens the chat with somebody in Telegram, with the text already in it. You press "send" yourself.
    func message(_ name: String, _ text: String) {
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        func safe(_ some: String) -> String { some.addingPercentEncoding(withAllowedCharacters: plain) ?? "" }
        let inner = "tg://resolve?domain=\(safe(name))&text=\(safe(text))"
        guard let url = URL(string: "https://web.telegram.org/k/#?tgaddr=\(safe(inner))") else { return }
        guard site == .telegram, view.url?.host == "web.telegram.org" else { left[.telegram] = url; return }
        // The same page with another ending would not start anew.
        view.evaluateJavaScript("location.hash='#?tgaddr=\(safe(inner))'", completionHandler: nil)
    }

    func wake() {
        resume()
        if view.url == nil { _ = dress(); view.load(URLRequest(url: left[site] ?? site.home)) }
    }

    private func resume() { view.setAllMediaPlaybackSuspended(false, completionHandler: nil) }

    func go(_ wanted: Site) {
        guard wanted != site else { wake(); return }
        closePopup()
        askTelegram {}
        if let now = view.url, now.host?.hasSuffix(site.host) == true { left[site] = now }
        site = wanted
        UserDefaults.standard.set(wanted.rawValue, forKey: "site")
        resume()
        _ = dress()
        view.load(URLRequest(url: left[wanted] ?? wanted.home))
    }

    /// Opens the page where you type your name and password.
    func signIn(_ wanted: Site) {
        guard let door = wanted.door else { go(wanted); return }
        let same = wanted == site
        left[wanted] = door
        go(wanted)
        if same { view.load(URLRequest(url: door)) }
        left[wanted] = nil
    }

    /// Also a film that would only begin after this moment.
    func pause() {
        closePopup()
        askTelegram {}
        view.setAllMediaPlaybackSuspended(true, completionHandler: nil)
    }

    private func closePopup() {
        popup?.removeFromSuperview()
        popup = nil
    }

    // MARK: By voice

    func play(_ on: Bool) { script("(function(){var v=\(PageScript.film); if(v){ \(on ? "v.muted=false; v.play()" : "v.pause()") }})()") }
    func skip(_ seconds: Int) { script("(function(){var v=\(PageScript.film); if(v) v.currentTime+=\(seconds)})()") }

    /// No sound while somebody talks to Bayra: she would hear the film too.
    func hush(_ on: Bool) {
        script("document.querySelectorAll('video').forEach(v => { if (\(on)) { if (!v.muted && !v.paused) { v.muted = true; v.__hushed = true } } else if (v.__hushed) { v.muted = false; v.__hushed = false } })")
    }

    /// False: this site cannot be searched from outside.
    func find(_ text: String, in wanted: Site) -> Bool {
        let start = ["https://m.youtube.com/results?search_query=", "https://www.tiktok.com/search?q=", "https://www.instagram.com/explore/search/keyword/?q=", "", "",
                     "https://x.com/search?q=", "https://m.facebook.com/search/top/?q=", "https://m.twitch.tv/search?term=", "https://m.soundcloud.com/search?q=", "https://www.google.com/search?q="][wanted.rawValue]
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        guard !start.isEmpty, let words = text.addingPercentEncoding(withAllowedCharacters: plain), let url = URL(string: start + words) else { return false }
        if wanted != site { go(wanted) }
        resume()
        view.load(URLRequest(url: url))
        return true
    }

    /// She has put numbers on the page: a number means one of those.
    var marked: Bool { CACurrentMediaTime() < markedUntil }

    /// Numbers on everything that can be pressed. done: how many there are.
    func marks(_ on: Bool, done: @escaping (Int) -> Void = { _ in }) {
        markedUntil = on ? CACurrentMediaTime() + 40 : 0
        guard on else { script("window.__vrMarks&&__vrMarks.hide()"); return }
        front.evaluateJavaScript("\(PageScript.marks);__vrMarks.show()") { answer, _ in done(answer as? Int ?? 0) }
    }

    /// done: what was pressed, nil when there is no such thing.
    func press(number: Int, done: @escaping (String?) -> Void) { press("\(PageScript.marks);__vrMarks.place(\(number))", done) }

    /// Presses what has these words on it.
    func press(words: String, done: @escaping (String?) -> Void) {
        guard let data = try? JSONEncoder().encode([words]), let safe = String(data: data, encoding: .utf8) else { done(nil); return }
        press("\(PageScript.marks);__vrMarks.find(\(safe)[0])", done)
    }

    func like(done: @escaping (String?) -> Void) { press(PageScript.like, done) }

    /// find: a script that tells a place, 0...1 in the page, as JSON.
    private func press(_ find: String, _ done: @escaping (String?) -> Void) {
        front.evaluateJavaScript(find) { [weak self] answer, _ in
            guard let self, let text = answer as? String, let all = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  let x = all["x"] as? Double, let y = all["y"] as? Double else { done(nil); return }
            self.marks(false)
            self.tap("touch(\(x * Double(self.front.bounds.width)),\(y * Double(self.front.bounds.height)))")
            done(all["what"] as? String ?? "")
        }
    }

    /// The page goes on by itself. done: "films", "page", or nothing when it cannot.
    func flow(_ on: Bool, done: @escaping (String) -> Void = { _ in }) {
        guard on else { script("window.__vrFlow&&__vrFlow.stop()"); return }
        front.evaluateJavaScript("\(PageScript.flow);__vrFlow.start()") { answer, _ in done(answer as? String ?? "") }
    }

    func mute(_ on: Bool) { script("document.querySelectorAll('video,audio').forEach(v => { v.muted = \(on); v.__hushed = false })") }

    /// The first, second, third film in the list.
    func pick(_ number: Int, done: @escaping (Bool) -> Void) {
        front.evaluateJavaScript("""
        (function(n){
          var seen={}, list=[];
          document.querySelectorAll('a[href*="/watch?"],a[href*="/shorts/"],a[href*="/video/"]').forEach(function(a){
            var b=a.getBoundingClientRect(), id=a.href.split('&')[0];
            if(b.width>40&&b.height>20&&b.bottom>0&&!seen[id]){ seen[id]=1; list.push(a); }
          });
          if(list[n-1]) list[n-1].click();
          return !!list[n-1];
        })(\(number))
        """) { answer, _ in done(answer as? Bool ?? false) }
    }

    func run(_ action: WebAction) {
        let middle = Vec2(0.5, 0.5)
        if popup != nil {
            switch action {
            case .back: closePopup(); return
            case .home: closePopup()
            default: break
            }
        }
        switch action {
        case .play: script("(function(){var v=\(PageScript.film); if(v){ if(v.paused){v.muted=false; v.play()} else v.pause() }})()")
        case .back10: script("(function(){var v=\(PageScript.film); if(v) v.currentTime-=10})()")
        case .on10: script("(function(){var v=\(PageScript.film); if(v) v.currentTime+=10})()")
        case .up: swipe(.down, at: middle)
        case .down: swipe(.up, at: middle)
        case .back: if view.backForwardList.backItem?.url.host?.hasSuffix(site.host) == true { view.goBack() } // not into another site
        case .home: view.load(URLRequest(url: site.home))
        }
    }

    /// The finger flicked over the page. at: 0...1 in the page.
    func swipe(_ way: Swipe.Way, at place: Vec2) {
        var dx = 0, dy = 0
        switch way { // the content follows the finger, so you see what was on the other side
        case .up: dy = 1
        case .down: dy = -1
        case .left: dx = 1
        case .right: dx = -1
        }
        let at = spot(place)
        script("\(PageScript.swipe)(\(at.x),\(at.y),\(dx),\(dy))")
    }

    // MARK: Pulling

    /// The fingers have closed on the page here, and the hand begins to move. 0...1 in the page.
    func grab(_ place: Vec2) {
        let at = spot(place)
        waiting = nil
        script("\(PageScript.pull).grab(\(at.x),\(at.y))")
    }

    /// The hand is this far from there now, in parts of the page.
    func pull(_ by: Vec2) {
        waiting = by
        if !sent { send() }
    }

    private func send() {
        guard let by = waiting else { return }
        waiting = nil
        sent = true
        front.evaluateJavaScript("window.__vrPull&&__vrPull.pull(\(across(by.x)),\(along(by.y)))") { [weak self] _, _ in
            self?.sent = false
            self?.send()
        }
    }

    /// The fingers have opened. speed: in parts of the page a second.
    func drop(_ speed: Vec2) {
        let last = waiting.map { "__vrPull.pull(\(across($0.x)),\(along($0.y)));" } ?? ""
        waiting = nil
        script("if(window.__vrPull){\(last)__vrPull.drop(\(across(speed.x)),\(along(speed.y)))}")
    }

    private func across(_ part: Float) -> Double { Double(part) * Double(front.bounds.width) }
    private func along(_ part: Float) -> Double { Double(part) * Double(front.bounds.height) }

    /// The finger is over the page: what it would press lights up. place: 0...1 in the page.
    func hover(_ place: Vec2) {
        let now = CACurrentMediaTime()
        guard now - hoveredAt > (hovering ? 1 : 0.08) else { return }
        hovering = true
        hoveredAt = now
        let at = spot(place)
        front.evaluateJavaScript("window.__vrHover?__vrHover.at(\(at.x),\(at.y)):0") { [weak self] answer, _ in
            self?.hovering = false
            if answer as? Int == 0 { self?.script("\(PageScript.hover);0") } // a new page does not know it yet
        }
    }

    /// Presses what has lit up there, also when the finger is a little beside it. place: 0...1 in the page.
    func touch(_ place: Vec2) {
        let at = spot(place)
        tap("touch.apply(null,window.__vrHover?__vrHover.spot(\(at.x),\(at.y)):[\(at.x),\(at.y)])")
    }

    private func tap(_ what: String) {
        keys(what) { [weak self] field in
            if field != nil { self?.onField?(field, true); return }
            for wait in [0.35, 1.0] { // a sign may open the search a moment later
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
                    self?.keys("opened()") { if $0 != nil { self?.onField?($0, true) } }
                }
            }
        }
    }

    // MARK: Writing

    func askField() { keys("field()") { [weak self] in self?.onField?($0, false) } }
    func erase() { keys("erase()") { [weak self] in self?.onField?($0, false) } }

    /// The last word, or everything. done: false when there is no field.
    func wipe(all: Bool, done: @escaping (Bool) -> Void) {
        keys("field()") { [weak self] found in
            guard let self, let found else { done(false); return }
            done(true)
            // One letter after the other, as the page expects it.
            let times = all || found.secret ? 1 : found.text.lastWord, what = all || found.secret ? "true" : ""
            self.front.evaluateJavaScript("(function(k){var r; for(var i=0;i<\(times);i++) r=k.erase(\(what)); return r})(\(PageScript.keys))") { [weak self] answer, _ in
                self?.onField?(Field(answer), false)
            }
        }
    }
    func enter() { keys("enter()") { [weak self] in self?.onField?($0, false) } }

    /// done: nil when there is no field to write in.
    func write(_ text: String, done: ((Field?) -> Void)? = nil) {
        guard let data = try? JSONEncoder().encode([text]), let safe = String(data: data, encoding: .utf8) else { return }
        keys("type(\(safe)[0])") { [weak self] in
            self?.onField?($0, false)
            done?($0)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { self?.askField() } // some pages take a moment
        }
    }

    private func keys(_ what: String, _ done: @escaping (Field?) -> Void) {
        front.evaluateJavaScript("\(PageScript.keys).\(what)") { answer, _ in done(Field(answer)) }
    }
    private func spot(_ place: Vec2) -> (x: Double, y: Double) {
        let x = Double(min(0.98, max(0.02, place.x))), y = Double(min(0.98, max(0.02, place.y)))
        return (x * Double(front.bounds.width), y * Double(front.bounds.height))
    }

    private func script(_ text: String) { front.evaluateJavaScript(text, completionHandler: nil) }

    /// Such links lead out of here, into the App Store or the site's own app.
    private static func leadsAway(_ url: URL?) -> Bool {
        guard let url, let host = url.host?.lowercased() else { return false }
        if ["apps.apple.com", "itunes.apple.com", "appstore.com", "play.google.com"].contains(host) { return true }
        return ["onelink.me", "app.link", "smart.link", "page.link", "adj.st", "adjust.com", "branch.io"].contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// Links that want a new window open in the same one.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if Self.leadsAway(navigationAction.request.url) { refused += 1; return nil }
        let page = ["http", "https"].contains(navigationAction.request.url?.scheme ?? "")
        // "Sign in with Google" and the like: that window must be able to tell the page behind it who you are.
        if webView === view, let holder = view.superview, windowFeatures.width != nil || !page {
            closePopup()
            windows += 1
            let window = PageView(frame: view.frame, configuration: configuration)
            window.inGoggles = view.inGoggles
            window.refuses = view.refuses
            window.scrollView.contentInsetAdjustmentBehavior = .never
            window.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            window.navigationDelegate = self
            window.uiDelegate = self
            holder.addSubview(window)
            popup = window
            return window
        }
        if page { webView.load(navigationAction.request) }
        return nil
    }

    func webViewDidClose(_ webView: WKWebView) { if webView === popup { closePopup() } }

    /// Pages like to call their own app: stay here.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        let scheme = navigationAction.request.url?.scheme ?? ""
        if Self.leadsAway(navigationAction.request.url), navigationAction.targetFrame?.isMainFrame != false { refused += 1; return .cancel }
        // This value is not in Apple's papers: allowed, but only here and not in the site's own app.
        let stay = WKNavigationActionPolicy(rawValue: WKNavigationActionPolicy.allow.rawValue + 2) ?? .allow
        return ["http", "https", "about", "blob", "data"].contains(scheme) ? stay : .cancel
    }

    /// In the goggles nobody can answer a question: what you allowed on the start screen counts there.
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType, decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        if type == .microphone, UserDefaults.standard.bool(forKey: "siteMicrophone") { decisionHandler(.grant) }
        else { decisionHandler(view.inGoggles ? .deny : .prompt) }
    }

    /// The page's own process has died: a black window would stay.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === view else { closePopup(); return }
        deaths += 1
        let now = CACurrentMediaTime(), again = now - diedAt < 20
        diedAt = now
        if again || webView.url == nil { webView.load(URLRequest(url: site.home)) } else { webView.reload() }
    }
}

private extension Site {
    var host: String { ["youtube.com", "tiktok.com", "instagram.com", "telegram.org", "google.com", "x.com", "facebook.com", "twitch.tv", "soundcloud.com", ""][rawValue] }
}

/// The page on the phone's own screen: to sign in and to search with the keyboard.
struct WebPage: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let holder = UIView()
        let page = Web.shared.view
        page.inGoggles = false
        page.refuses = false
        page.layer.transform = CATransform3DIdentity
        page.frame = holder.bounds
        page.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        holder.addSubview(page)
        Web.shared.arrived()
        Web.shared.wake()
        return holder
    }

    func updateUIView(_ view: UIView, context: Context) {}
}

/// Puts the page over the picture, once for every eye, exactly into its window. The page is an
/// ordinary view: this way films play smoothly, which a page copied into a texture would not.
final class WebStage: UIView {
    override class var layerClass: AnyClass { CAReplicatorLayer.self }

    private let eye = UIView()
    private let holder = UIView()
    private let finger = CAShapeLayer()
    private var page = Kind.web.page
    private let web: PageView
    private let awake: Bool
    private var askedAt = 0.0, filmAt = CACurrentMediaTime()

    /// awake: the page goes on working while its window is closed. A hidden page may be put to sleep.
    init(_ web: PageView, awake: Bool = false) {
        self.web = web
        self.awake = awake
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        eye.clipsToBounds = true
        holder.clipsToBounds = true
        holder.layer.cornerRadius = 16
        holder.layer.anchorPoint = .zero
        holder.bounds = CGRect(origin: .zero, size: page)
        holder.layer.position = .zero
        addSubview(eye)
        eye.addSubview(holder)
        finger.fillColor = UIColor(red: 0.25, green: 0.7, blue: 1, alpha: 0.35).cgColor
        finger.strokeColor = UIColor.white.cgColor
        finger.lineWidth = 2
        finger.path = UIBezierPath(ovalIn: CGRect(x: -9, y: -9, width: 18, height: 18)).cgPath
        eye.layer.addSublayer(finger)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func takePage() {
        web.endEditing(true)
        web.inGoggles = true
        web.autoresizingMask = []
        web.layer.transform = CATransform3DIdentity
        web.frame = CGRect(origin: .zero, size: page)
        holder.addSubview(web)
        if web === Web.shared.view { Web.shared.arrived() }
    }

    /// Lying for films, standing for everything else.
    private func fit(_ size: CGSize) {
        guard size != page else { return }
        page = size
        holder.bounds = CGRect(origin: .zero, size: size)
        web.frame = CGRect(origin: .zero, size: size)
    }

    /// Three or four dots of the page fall on one dot of the screen here: letters would lose their thin lines and glitter when the
    /// head turns. So the page is drawn at half its size first, two by two dots become one. A running film is left alone.
    private func soften(_ places: [Vec2]) {
        let now = CACurrentMediaTime()
        if now - askedAt > 0.5 {
            if now - askedAt > 1 { filmAt = now } // it was out of sight: ask first
            askedAt = now
            web.requestMediaPlaybackState { [weak self] state in
                guard let self, state != .none else { return }
                guard state != .playing else { self.filmAt = CACurrentMediaTime(); return }
                // One film stands still, but another one may be running: pages like TikTok hold several.
                self.web.evaluateJavaScript("[].some.call(document.querySelectorAll('video'), v => !v.paused && !v.ended)") { [weak self] runs, _ in
                    if runs as? Bool != false { self?.filmAt = CACurrentMediaTime() }
                }
            }
        }
        let across: Float = max(length(places[1] - places[0]), length(places[2] - places[3]))
        let down: Float = max(length(places[3] - places[0]), length(places[2] - places[1]))
        let screen = UIScreen.main.scale, on = holder.layer.shouldRasterize, limit: Float = on ? 1.35 : 1.2
        let dots: Float = max(across / Float(page.width), down / Float(page.height)) * Float(screen)
        let half = now - filmAt > 1.5 && dots < limit
        guard half != on else { return }
        holder.layer.rasterizationScale = screen / 2
        holder.layer.shouldRasterize = half
        #if targetEnvironment(simulator)
        NSLog("soften: %d, dots %.2f, %@", half ? 1 : 0, dots, web.url?.absoluteString ?? "no address")
        #endif
    }

    private static func inside(_ p: Vec2, _ corners: [Vec2]) -> Bool {
        corners.indices.allSatisfy { index in
            let a = corners[index], side = corners[(index + 1) % corners.count] - a, way = p - a
            return side.x * way.y - side.y * way.x >= 0
        }
    }

    /// corners: of the page, in view space (top left, then clockwise). finger: where it points and how full its ring is.
    func show(_ corners: [Vec3]?, of size: CGSize?, _ map: EyeMap, opacity: Float, finger tip: Vec3?, progress: Float, ready: Bool, inFront: Bool = false) {
        CATransaction.begin()
        layer.zPosition = inFront ? 1 : 0
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if let size { fit(size) }
        let places = corners?.compactMap { map.place($0) } ?? []
        guard places.count == 4,
              let m = stretch(width: Float(page.width), height: Float(page.height), to: places) else {
            isHidden = !awake
            guard awake else { return }
            eye.frame = CGRect(x: 0, y: 0, width: 2, height: 2) // a speck in the dark corner
            eye.bounds = eye.frame
            holder.alpha = 0.02
            holder.layer.transform = CATransform3DMakeScale(0.02, 0.02, 1)
            finger.isHidden = true
            return
        }
        isHidden = false
        var way = CATransform3DIdentity
        way.m11 = CGFloat(m.columns.0.x); way.m12 = CGFloat(m.columns.0.y); way.m14 = CGFloat(m.columns.0.z)
        way.m21 = CGFloat(m.columns.1.x); way.m22 = CGFloat(m.columns.1.y); way.m24 = CGFloat(m.columns.1.z)
        way.m41 = CGFloat(m.columns.2.x); way.m42 = CGFloat(m.columns.2.y); way.m44 = CGFloat(m.columns.2.z)
        holder.layer.transform = way
        holder.alpha = CGFloat(opacity)
        soften(places)

        // The part for one eye, cut so that nothing of it reaches the other eye's half.
        let width = CGFloat(map.size.x), height = CGFloat(map.size.y), other = CGFloat(map.otherEye)
        let edge = map.layout.stereo ? max(0, width / 2 - other) : 0
        let part = CGRect(x: edge, y: 0, width: (map.layout.stereo ? width / 2 : width) - edge, height: height)
        eye.frame = part
        eye.bounds = part
        if let copies = layer as? CAReplicatorLayer {
            copies.instanceCount = map.layout.stereo ? 2 : 1
            copies.instanceTransform = CATransform3DMakeTranslation(other, 0, 0)
        }
        if let tip, let at = map.place(tip), Self.inside(at, places) { // elsewhere the picture under the page has its own
            finger.isHidden = false
            finger.position = CGPoint(x: CGFloat(at.x), y: CGFloat(at.y))
            let size = 1 + CGFloat(progress) * 0.7
            finger.transform = CATransform3DMakeScale(size, size, 1)
            // Fuller: a flick would scroll now.
            finger.fillColor = UIColor(red: 0.25, green: 0.7, blue: 1, alpha: ready ? 0.75 : 0.3).cgColor
        } else { finger.isHidden = true }
    }
}
