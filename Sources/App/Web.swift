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
    private var popup: WKWebView? // a login with another provider, only on the phone's own screen
    /// touched: the finger has just chosen it.
    var onField: ((_ field: Field?, _ touched: Bool) -> Void)?

    private override init() {
        let setup = WKWebViewConfiguration()
        setup.allowsInlineMediaPlayback = true
        setup.mediaTypesRequiringUserActionForPlayback = []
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
    }

    @objc private func systemKeyboard(_ note: Notification) {
        guard view.inGoggles, !view.refuses, let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue, frame.height > 20 else { return }
        view.refuses = true
        view.endEditing(true)
    }

    /// What every page gets from us, before it begins.
    private func prepare() {
        let scripts = view.configuration.userContentController
        scripts.removeAllUserScripts()
        // A film that takes the whole phone screen would be useless in the goggles.
        let stay = "HTMLVideoElement.prototype.webkitEnterFullscreen = function() {}; HTMLVideoElement.prototype.webkitEnterFullScreen = function() {};"
        scripts.addUserScript(WKUserScript(source: stay, injectionTime: .atDocumentStart, forMainFrameOnly: false))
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

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { trips += 1 }

    /// No network for a moment: the window would stay empty.
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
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
        if view.url == nil { view.load(URLRequest(url: left[site] ?? site.home)) }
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
        view.load(URLRequest(url: left[wanted] ?? wanted.home))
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

    /// The first, second, third film in the list.
    func pick(_ number: Int) {
        script("""
        (function(n){
          var seen={}, list=[];
          document.querySelectorAll('a[href*="/watch?"],a[href*="/shorts/"],a[href*="/video/"]').forEach(function(a){
            var b=a.getBoundingClientRect(), id=a.href.split('&')[0];
            if(b.width>40&&b.height>20&&b.bottom>0&&!seen[id]){ seen[id]=1; list.push(a); }
          });
          if(list[n-1]) list[n-1].click();
        })(\(number))
        """)
    }

    func run(_ action: WebAction) {
        let middle = Vec2(0.5, 0.5)
        if popup != nil {
            closePopup()
            if case .back = action { return }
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

    /// place: 0...1 in the page.
    func touch(_ place: Vec2) {
        let at = spot(place)
        keys("touch(\(at.x),\(at.y))") { [weak self] field in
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
        view.evaluateJavaScript("\(PageScript.keys).\(what)") { answer, _ in done(Field(answer)) }
    }
    private func spot(_ place: Vec2) -> (x: Double, y: Double) {
        let x = Double(min(0.98, max(0.02, place.x))), y = Double(min(0.98, max(0.02, place.y)))
        return (x * Double(view.bounds.width), y * Double(view.bounds.height))
    }

    private func script(_ text: String) { view.evaluateJavaScript(text, completionHandler: nil) }

    /// Links that want a new window open in the same one.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let page = ["http", "https"].contains(navigationAction.request.url?.scheme ?? "")
        // "Sign in with Google" and the like: that window must be able to tell the page behind it who you are.
        if !view.inGoggles, webView === view, let holder = view.superview, windowFeatures.width != nil || !page {
            closePopup()
            let window = WKWebView(frame: view.frame, configuration: configuration)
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
    }

    /// Lying for films, standing for everything else.
    private func fit(_ size: CGSize) {
        guard size != page else { return }
        page = size
        holder.bounds = CGRect(origin: .zero, size: size)
        web.frame = CGRect(origin: .zero, size: size)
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
