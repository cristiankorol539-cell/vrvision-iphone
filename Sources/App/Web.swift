import SwiftUI
import UIKit
import WebKit
import simd

/// The pages you can open in the goggles.
enum Site: Int, CaseIterable, Identifiable {
    case youtube, tiktok, instagram, telegram

    var id: Int { rawValue }
    var title: String { ["YouTube", "TikTok", "Instagram", "Telegram"][rawValue] }
    var symbol: String { ["play.rectangle.fill", "music.note", "camera.fill", "paperplane.fill"][rawValue] }
    var colour: UInt32 { [0xD9302C, 0x26262B, 0xC13584, 0x2A9BD8][rawValue] }
    /// Films lie, everything else stands like a phone.
    var kind: Kind { self == .youtube ? .web : .phone }
    var home: URL {
        URL(string: ["https://m.youtube.com/", "https://www.tiktok.com/foryou", "https://www.instagram.com/", "https://web.telegram.org/k/"][rawValue])!
    }
}

/// The browser of the page window. There is one for the whole app, so what you opened and
/// where you signed in on the phone's screen is still there in the goggles.
final class Web: NSObject, WKNavigationDelegate, WKUIDelegate {
    static let shared = Web()

    let view: WKWebView
    private(set) var site = Site(rawValue: UserDefaults.standard.integer(forKey: "site")) ?? .youtube
    private var left: [Site: URL] = [:] // where you were
    private var diedAt = -Double.infinity

    private override init() {
        let setup = WKWebViewConfiguration()
        setup.allowsInlineMediaPlayback = true
        setup.mediaTypesRequiringUserActionForPlayback = []
        setup.applicationNameForUserAgent = "Version/18.5 Mobile/15E148 Safari/604.1"
        // A film that takes the whole phone screen would be useless in the goggles.
        let stay = "HTMLVideoElement.prototype.webkitEnterFullscreen = function() {}; HTMLVideoElement.prototype.webkitEnterFullScreen = function() {};"
        setup.userContentController.addUserScript(WKUserScript(source: stay, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        view = WKWebView(frame: CGRect(origin: .zero, size: Kind.web.page), configuration: setup)
        super.init()
        view.navigationDelegate = self
        view.uiDelegate = self
        view.isOpaque = false
        view.backgroundColor = .black
        view.scrollView.contentInsetAdjustmentBehavior = .never
    }

    func wake() {
        resume()
        if view.url == nil { view.load(URLRequest(url: left[site] ?? site.home)) }
    }

    private func resume() { view.setAllMediaPlaybackSuspended(false, completionHandler: nil) }

    func go(_ wanted: Site) {
        guard wanted != site else { wake(); return }
        if let now = view.url, now.host?.hasSuffix(site.host) == true { left[site] = now }
        site = wanted
        UserDefaults.standard.set(wanted.rawValue, forKey: "site")
        resume()
        view.load(URLRequest(url: left[wanted] ?? wanted.home))
    }

    /// Also a film that would only begin after this moment.
    func pause() { view.setAllMediaPlaybackSuspended(true, completionHandler: nil) }

    // MARK: By voice

    func play(_ on: Bool) { script("(function(){var v=\(PageScript.film); if(v){ \(on ? "v.muted=false; v.play()" : "v.pause()") }})()") }
    func skip(_ seconds: Int) { script("(function(){var v=\(PageScript.film); if(v) v.currentTime+=\(seconds)})()") }

    /// No sound while somebody talks to Bayra: she would hear the film too.
    func hush(_ on: Bool) {
        script("document.querySelectorAll('video').forEach(v => { if (\(on)) { if (!v.muted && !v.paused) { v.muted = true; v.__hushed = true } } else if (v.__hushed) { v.muted = false; v.__hushed = false } })")
    }

    /// False: this site cannot be searched from outside.
    func find(_ text: String, in wanted: Site) -> Bool {
        let start = ["https://m.youtube.com/results?search_query=", "https://www.tiktok.com/search?q=", "https://www.instagram.com/explore/search/keyword/?q=", ""][wanted.rawValue]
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
        script("""
        (function(x,y){
          var e=document.elementFromPoint(x,y); if(!e) return;
          var o={bubbles:true,cancelable:true,composed:true,clientX:x,clientY:y,view:window};
          ['pointerdown','mousedown','pointerup','mouseup','click'].forEach(function(n){
            e.dispatchEvent(n[0]=='p' ? new PointerEvent(n,o) : new MouseEvent(n,o)); });
        })(\(at.x),\(at.y))
        """)
    }

    private func spot(_ place: Vec2) -> (x: Double, y: Double) {
        let x = Double(min(0.98, max(0.02, place.x))), y = Double(min(0.98, max(0.02, place.y)))
        return (x * Double(view.bounds.width), y * Double(view.bounds.height))
    }

    private func script(_ text: String) { view.evaluateJavaScript(text, completionHandler: nil) }

    /// Links that want a new window open in the same one.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if ["http", "https"].contains(navigationAction.request.url?.scheme ?? "") { webView.load(navigationAction.request) }
        return nil
    }

    /// Pages like to call their own app: stay here.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        let scheme = navigationAction.request.url?.scheme ?? ""
        // This value is not in Apple's papers: allowed, but only here and not in the site's own app.
        let stay = WKNavigationActionPolicy(rawValue: WKNavigationActionPolicy.allow.rawValue + 2) ?? .allow
        return ["http", "https", "about", "blob", "data"].contains(scheme) ? stay : .cancel
    }

    /// The page's own process has died: a black window would stay.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let now = CACurrentMediaTime(), again = now - diedAt < 20
        diedAt = now
        if again { webView.load(URLRequest(url: site.home)) } else { webView.reload() }
    }
}

private extension Site {
    var host: String { ["youtube.com", "tiktok.com", "instagram.com", "telegram.org"][rawValue] }
}

/// The page on the phone's own screen: to sign in and to search with the keyboard.
struct WebPage: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let holder = UIView()
        let page = Web.shared.view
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

    override init(frame: CGRect) {
        super.init(frame: frame)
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
        let web = Web.shared.view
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
        Web.shared.view.frame = CGRect(origin: .zero, size: size)
    }

    /// corners: of the page, in view space (top left, then clockwise). finger: where it points and how full its ring is.
    func show(_ corners: [Vec3]?, of size: CGSize?, _ map: EyeMap, opacity: Float, finger tip: Vec3?, progress: Float, ready: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if let size { fit(size) }
        let places = corners?.compactMap { map.place($0) } ?? []
        guard places.count == 4,
              let m = stretch(width: Float(page.width), height: Float(page.height), to: places) else { isHidden = true; return }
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
        if let tip, let at = map.place(tip) {
            finger.isHidden = false
            finger.position = CGPoint(x: CGFloat(at.x), y: CGFloat(at.y))
            let size = 1 + CGFloat(progress) * 0.7
            finger.transform = CATransform3DMakeScale(size, size, 1)
            // Fuller: a flick would scroll now.
            finger.fillColor = UIColor(red: 0.25, green: 0.7, blue: 1, alpha: ready ? 0.75 : 0.3).cgColor
        } else { finger.isHidden = true }
    }
}
