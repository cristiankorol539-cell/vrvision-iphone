import UIKit

/// The windows you can open.
enum Kind: Int, CaseIterable {
    case menu, web, timer, binoculars, settings, phone, game, camera // the numbers are saved: new ones go to the end
    case voice // what Bayra hears and answers: a line that nobody can touch
    case keyboard
    case chat, call, sites
    case paint
    case lumix // the monitor of the big camera
    case plan  // the flat from above, and as a little model

    var size: CGSize {
        switch self {
        case .menu: return CGSize(width: 1280, height: 760)
        case .web: return CGSize(width: 1280, height: 1020)
        case .phone: return CGSize(width: 800, height: 1694)
        case .timer: return CGSize(width: 1000, height: 720)
        case .binoculars: return CGSize(width: 1000, height: 500)
        case .settings: return CGSize(width: 1280, height: 760)
        case .game: return CGSize(width: 1000, height: 560)
        case .camera: return CGSize(width: 1000, height: 500)
        case .voice: return CGSize(width: 1000, height: 130)
        case .keyboard: return Keyboard.size
        case .chat: return CGSize(width: 1280, height: 980)
        case .call: return CGSize(width: 1280, height: 1020)
        case .sites: return CGSize(width: 1280, height: 640)
        case .paint: return CGSize(width: 1000, height: 620)
        case .lumix: return CGSize(width: 1280, height: 1020)
        case .plan: return CGSize(width: 1280, height: 980)
        }
    }

    var aspect: Float { Float(size.width / size.height) }

    /// These show a web page: its size as the page sees it.
    var page: CGSize { self == .phone ? CGSize(width: 360, height: 640) : CGSize(width: 720, height: 405) }
    var isPage: Bool { self == .web || self == .phone }
    var hasPage: Bool { isPage || self == .call } // the friend's picture is a page, too, but nothing in it can be touched
    /// The part of the window with the page, from its top. A little frame stays around the page.
    var pageBox: CGRect { CGRect(x: 0, y: 0, width: size.width, height: (size.width * page.height / page.width).rounded()) }
    static let frame: CGFloat = 14
    /// Places on the page that can be touched.
    var cells: (columns: Int, rows: Int) { self == .phone ? (9, 16) : (16, 9) }

    /// From a place on the window to one on its page, 0...1.
    func onPage(_ place: Vec2) -> Vec2? {
        guard isPage else { return nil }
        let p = partOfPage(place)
        return p.x > -0.02 && p.x < 1.02 && p.y > -0.02 && p.y < 1.02 ? p : nil
    }

    /// The same, also beside the page.
    func partOfPage(_ place: Vec2) -> Vec2 {
        let box = pageBox.insetBy(dx: Self.frame, dy: Self.frame)
        let x = (CGFloat(place.x) * size.width - box.minX) / box.width, y = (CGFloat(place.y) * size.height - box.minY) / box.height
        return Vec2(Float(x), Float(y))
    }

    /// Where it appears: metres wide, metres away, degrees to the left, degrees up.
    var home: (width: Float, away: Float, left: Float, up: Float) {
        switch self {
        case .menu: return (0.72, 0.95, 0, -6)
        case .web: return (0.95, 1.15, 0, 4)
        case .phone: return (0.38, 1.0, 0, 2)
        case .timer: return (0.46, 0.95, 37, 0)
        case .binoculars: return (0.5, 0.95, 0, -24)
        case .settings: return (0.72, 0.95, 0, -4)
        case .game, .camera: return (0.5, 0.95, 0, -24)
        case .voice: return (0.42, 0.85, 0, -23)
        case .keyboard: return (0.76, 0.8, 0, -18)
        case .chat: return (0.86, 1.05, 0, 3)
        case .call: return (0.95, 1.15, 0, 4)
        case .sites: return (0.72, 0.95, 0, -2)
        case .paint: return (0.46, 0.85, 34, -14)
        case .lumix: return (0.95, 1.15, 0, 4)
        case .plan: return (0.78, 0.9, 0, -2)
        }
    }
}

enum WebAction: Hashable { case play, back10, on10, up, down, back, home }

enum Action: Hashable {
    case open(Kind), site(Site), close, move, wall, smaller, bigger, gather
    case addMinute(Int), resetTimer, runTimer
    case zoom(Int)
    case speed, colours, larger, around, night, cinema, voice, scan
    case model, spin // the little model instead of the plan; it turns by itself
    case shoot, photo, film
    case web(WebAction), touch(Int), key(Key)
    case friend(Int), quick(Int), compose, dictate, send, snap, older, newer, telegram
    case phone, hang, mute, reveal, other
    case tool(Int), ink(Int), thick, falling, undo, wipe
    case lumix(Lumix.Order)

    var repeats: Bool {
        switch self {
        case .smaller, .bigger, .addMinute, .zoom, .web(.up), .web(.down), .web(.back10), .web(.on10), .key(.erase), .key(.space), .key(.text), .older, .newer: return true
        case .lumix(.nearer), .lumix(.further): return true
        default: return false
        }
    }
}

struct Element: Equatable {
    var action: Action
    var box: CGRect
    var title = ""
    var note = ""
    var symbol = ""
    var works = true
    var on = false
    var colour: UInt32 = 0 // 0 = plain glass
    var hidden = false     // only a place that can be touched
    var letter = false     // a key: its sign fills it
}

struct Line: Equatable {
    var text: String
    var box: CGRect
    var size: CGFloat
    var bold = false
    var alpha: CGFloat = 1
    var centred = false
}

/// One message.
struct Bubble: Equatable {
    var text: String, note: String
    var box: CGRect
    var mine: Bool
    var photo: Picture? = nil
}

/// Everything a window shows. It is drawn again only when something here changes; the light under
/// the finger moves all the time, so the shader does that.
struct Look: Equatable {
    var kind: Kind
    var elements: [Element] = []
    var lines: [Line] = []
    var bubbles: [Bubble] = []
    var alarm = false
    var held = false   // in your hand
    var locked = false // hangs on the wall
    var live: Live?    // a picture that changes all the time
    var chart: Chart?
}

/// The flat from above, and where you are in it.
struct Chart: Equatable {
    static let box = CGRect(x: 36, y: 130, width: 1208, height: 560)
    let number: Int, plan: Plan
    var at: Vec2?, way = Vec2(0, -1)
    static func == (a: Chart, b: Chart) -> Bool { a.number == b.number && a.at == b.at && a.way == b.way }
}

/// One picture of the big camera.
struct Live: Equatable {
    let number: Int, data: Data
    static func == (a: Live, b: Live) -> Bool { a.number == b.number }
}

enum Panel {
    static func roundness(_ box: CGRect) -> CGFloat { min(44, box.height / 2.4) }

    /// kept: the button the finger was on. At its edge a trembling finger must not jump to the next one.
    static func element(at place: Vec2, in look: Look, kept: Int?) -> Int? {
        let point = CGPoint(x: CGFloat(place.x) * look.kind.size.width, y: CGFloat(place.y) * look.kind.size.height)
        if let kept, look.elements.indices.contains(kept), look.elements[kept].works, gap(look.elements[kept].box) < (look.kind == .keyboard ? 8 : 20) { return kept }
        // A little beside the button still counts: nobody points to the millimetre.
        func gap(_ box: CGRect) -> CGFloat {
            hypot(max(box.minX - point.x, 0, point.x - box.maxX), max(box.minY - point.y, 0, point.y - box.maxY))
        }
        let near = look.elements.indices.filter { look.elements[$0].works && gap(look.elements[$0].box) < 26 }
        return near.min { gap(look.elements[$0].box) < gap(look.elements[$1].box) }
    }

    /// The same row under every window except the menu.
    static func bar(_ kind: Kind, hasWall: Bool, moving: Bool) -> [Element] {
        let size = kind.size, height: CGFloat = 104, gap: CGFloat = 14, left: CGFloat = 36
        let narrow = kind == .phone // only signs, no words
        let widths: [CGFloat] = narrow ? [0.24, 0.19, 0.19, 0.19, 0.19] : [0.27, 0.25, 0.12, 0.12, 0.24]
        let space = size.width - 2 * left - 4 * gap
        var x = left
        let items: [(Action, String, String, Bool, Bool)] = [
            (.move, moving ? "Замри" : "Двигать", "arrow.up.and.down.and.arrow.left.and.right", true, moving),
            (.wall, "На стену", "square.on.square.dashed", hasWall, false),
            (.smaller, "", "minus", true, false), (.bigger, "", "plus", true, false),
            (.close, "Закрыть", "xmark", true, false),
        ]
        return zip(items, widths).map { item, part in
            let box = CGRect(x: x, y: size.height - height - 28, width: space * part, height: height)
            x += space * part + gap
            return Element(action: item.0, box: box, title: narrow ? "" : item.1, symbol: item.2, works: item.3, on: item.4)
        }
    }

    // MARK: Drawing

    static let textSize: CGFloat = 34

    /// How big a bubble with this text is.
    static func bubble(_ text: String, widest: CGFloat) -> CGSize {
        let style = NSMutableParagraphStyle()
        style.alignment = .left
        let size = (text as NSString).boundingRect(with: CGSize(width: widest - 48, height: 2000), options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                   attributes: [.font: UIFont.monospacedDigitSystemFont(ofSize: textSize, weight: .medium), .paragraphStyle: style], context: nil)
        return CGSize(width: max(150, size.width.rounded(.up) + 50), height: size.height.rounded(.up) + 28 + 26)
    }

    /// How big a photo is shown, with a line of words below it if there are any.
    static func bubble(_ photo: Picture, words: Bool) -> CGSize {
        let wide = CGFloat(max(1, photo.width)), tall = CGFloat(max(1, photo.height))
        let part = min(600 / wide, 440 / tall)
        return CGSize(width: max(220, wide * part), height: max(140, tall * part) + (words ? 54 : 0))
    }

    private static let photos: NSCache<NSString, UIImage> = {
        let made = NSCache<NSString, UIImage>()
        made.countLimit = 12
        return made
    }()
    static func image(_ photo: Picture) -> UIImage? {
        if let old = photos.object(forKey: photo.name as NSString) { return old }
        guard let found = UIImage(contentsOfFile: Album.file(photo).path) else { return nil }
        let ready = found.preparingForDisplay() ?? found
        photos.setObject(ready, forKey: photo.name as NSString)
        return ready
    }

    private static func draw(_ photo: Picture, in box: CGRect) {
        guard let canvas = UIGraphicsGetCurrentContext(), let image = image(photo), image.size.width > 0, image.size.height > 0 else { return }
        let part = max(box.width / image.size.width, box.height / image.size.height)
        let size = CGSize(width: image.size.width * part, height: image.size.height * part)
        canvas.saveGState()
        UIBezierPath(roundedRect: box, cornerRadius: 26).addClip()
        canvas.interpolationQuality = .high
        image.draw(in: CGRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height))
        canvas.restoreGState()
    }

    static func draw(_ look: Look) {
        let all = CGRect(origin: .zero, size: look.kind.size)
        (look.alarm ? UIColor(red: 0.75, green: 0.25, blue: 0.05, alpha: 0.92) : UIColor(white: 0.1, alpha: 0.65)).setFill() // readable in front of a white wall, too
        let shape = UIBezierPath(roundedRect: all.insetBy(dx: 2, dy: 2), cornerRadius: 54)
        shape.fill()
        (look.held ? (look.locked ? UIColor.systemGreen : UIColor(red: 0.3, green: 0.72, blue: 1, alpha: 1)) : UIColor(white: 1, alpha: 0.22)).setStroke()
        shape.lineWidth = look.held ? 18 : 3
        shape.stroke()
        if look.kind.hasPage || look.kind == .lumix {
            UIColor.black.setFill()
            UIBezierPath(roundedRect: look.kind.pageBox.insetBy(dx: 2, dy: 2), byRoundingCorners: [.topLeft, .topRight], cornerRadii: CGSize(width: 54, height: 54)).fill()
        }
        if let live = look.live { draw(live, in: look.kind) }
        if let chart = look.chart { draw(chart) }

        for bubble in look.bubbles {
            (bubble.mine ? colour(0x1F6FEB) : UIColor(white: 0.28, alpha: 0.95)).setFill()
            UIBezierPath(roundedRect: bubble.box, cornerRadius: 30).fill()
            if let photo = bubble.photo {
                var place = bubble.box.insetBy(dx: 5, dy: 5)
                if !bubble.text.isEmpty {
                    place.size.height -= 54
                    write(bubble.text, in: CGRect(x: place.minX + 18, y: place.maxY + 4, width: place.width - 36, height: 44), size: textSize, weight: .medium)
                }
                draw(photo, in: place)
                let note = CGRect(x: place.maxX - 124, y: place.maxY - 46, width: 112, height: 34)
                UIColor(white: 0, alpha: 0.55).setFill()
                UIBezierPath(roundedRect: note, cornerRadius: 17).fill()
                write(bubble.note, in: note.offsetBy(dx: 0, dy: 3), size: 23, weight: .medium, alignment: .center)
                continue
            }
            let inside = bubble.box.insetBy(dx: 24, dy: 14)
            write(bubble.text, in: inside, size: textSize, weight: .medium)
            write(bubble.note, in: CGRect(x: inside.minX, y: inside.maxY - 24, width: inside.width, height: 30), size: 23, weight: .medium, colour: UIColor(white: 1, alpha: 0.7), alignment: .right)
        }
        for line in look.lines {
            write(line.text, in: line.box, size: line.size, weight: line.bold ? .bold : .medium,
                  colour: UIColor(white: 1, alpha: line.alpha), alignment: line.centred ? .center : .left)
        }
        if look.locked { symbol("lock.fill", at: CGPoint(x: all.maxX - 44, y: all.maxY - 18), size: 22, colour: UIColor(white: 1, alpha: 0.8)) }
        for element in look.elements where !element.hidden { draw(element) }
    }

    /// Only the picture: the rest of the window stays as it is.
    static func draw(_ live: Live, in kind: Kind) {
        guard let image = UIImage(data: live.data), image.size.width > 0, image.size.height > 0, let canvas = UIGraphicsGetCurrentContext() else { return }
        let box = kind.pageBox.insetBy(dx: Kind.frame, dy: Kind.frame)
        let part = min(box.width / image.size.width, box.height / image.size.height)
        let size = CGSize(width: image.size.width * part, height: image.size.height * part)
        canvas.saveGState()
        UIBezierPath(roundedRect: box, cornerRadius: 40).addClip()
        UIColor.black.setFill()
        canvas.fill(box)
        canvas.interpolationQuality = .medium
        image.draw(in: CGRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height), blendMode: .copy, alpha: 1)
        canvas.restoreGState()
    }

    private static func draw(_ chart: Chart) {
        let plan = chart.plan, box = Chart.box
        guard plan.wide > 0, plan.high > 0, let canvas = UIGraphicsGetCurrentContext(),
              let data = CGDataProvider(data: Data(plan.picture) as CFData),
              let made = CGImage(width: plan.wide, height: plan.high, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: plan.wide * 4, space: CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: data, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return }
        // The longer side lies across: then it is as big as it can be.
        let upright = plan.high > plan.wide, across = CGFloat(upright ? plan.high : plan.wide), along = CGFloat(upright ? plan.wide : plan.high)
        let part = min(box.width / across, box.height / along)
        canvas.saveGState()
        canvas.translateBy(x: box.midX, y: box.midY)
        if upright { canvas.rotate(by: -.pi / 2) }
        canvas.interpolationQuality = .low
        let size = CGSize(width: CGFloat(plan.wide) * part, height: CGFloat(plan.high) * part)
        UIImage(cgImage: made).draw(in: CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height))
        if let at = chart.at {
            canvas.translateBy(x: (CGFloat(at.x) - 0.5) * size.width, y: (CGFloat(at.y) - 0.5) * size.height)
            canvas.rotate(by: CGFloat(atan2(chart.way.x, -chart.way.y)))
            let arrow = UIBezierPath()
            arrow.move(to: CGPoint(x: 0, y: -34))
            arrow.addLine(to: CGPoint(x: 22, y: 22))
            arrow.addLine(to: CGPoint(x: 0, y: 11))
            arrow.addLine(to: CGPoint(x: -22, y: 22))
            arrow.close()
            colour(0xFF7A1A).setFill()
            UIColor.white.setStroke()
            arrow.lineWidth = 5
            arrow.stroke()
            arrow.fill()
        }
        canvas.restoreGState()
    }

    private static func colour(_ code: UInt32) -> UIColor {
        UIColor(red: CGFloat(code >> 16 & 255) / 255, green: CGFloat(code >> 8 & 255) / 255, blue: CGFloat(code & 255) / 255, alpha: 1)
    }

    private static func draw(_ element: Element) {
        let box = element.box
        let shape = UIBezierPath(roundedRect: box, cornerRadius: roundness(box))
        let base = element.colour == 0 ? UIColor(white: 1, alpha: element.on ? 0.42 : 0.17) : colour(element.colour)
        (element.works ? base : UIColor(white: 1, alpha: 0.06)).setFill()
        shape.fill()

        let ink = UIColor(white: 1, alpha: element.works ? 1 : 0.35)
        if box.height > 140 { // a tile: a sign, its name, and what is going on
            let height = box.height, tall = height > 170, low = element.note.isEmpty ? height * 0.08 : 0
            symbol(element.symbol, at: CGPoint(x: box.midX, y: box.minY + height * 0.27 + low), size: height * 0.28, colour: ink)
            let most: CGFloat = tall ? 40 : 34, long = (element.title as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: most, weight: .bold)]).width
            write(element.title, in: CGRect(x: box.minX, y: box.minY + height * 0.43 + low, width: box.width, height: 54), size: min(most, most * (box.width - 16) / max(1, long)), weight: .bold, colour: ink, alignment: .center)
            if !element.note.isEmpty {
                let usual: CGFloat = tall ? 32 : 30, wide = (element.note as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: usual, weight: .medium)]).width
                write(element.note, in: CGRect(x: box.minX, y: box.minY + height * 0.71, width: box.width, height: 42), size: min(usual, usual * (box.width - 16) / max(1, wide)), weight: .medium, colour: ink, alignment: .center)
            }
            return
        }
        var textSize = element.letter ? box.height * 0.62 : min(40, box.height * 0.4)
        let title = element.title as NSString
        var width = title.length == 0 ? 0 : title.size(withAttributes: [.font: UIFont.systemFont(ofSize: textSize, weight: .bold)]).width
        var gap: CGFloat = width > 0 && !element.symbol.isEmpty ? 14 : 0
        // In a narrow button everything becomes a little smaller.
        let fits = min(1, (box.width - 22) / max(1, width + gap + (element.symbol.isEmpty ? 0 : textSize)))
        textSize *= fits; width *= fits; gap *= fits
        let picture: CGFloat = element.symbol.isEmpty ? 0 : width == 0 ? min(58, box.height * 0.5) : textSize
        var x = box.midX - (width + picture + gap) / 2
        let lift: CGFloat = element.note.isEmpty ? 0 : 16
        if picture > 0 {
            symbol(element.symbol, at: CGPoint(x: x + picture / 2, y: box.midY - lift), size: picture, colour: ink)
            x += picture + gap
        }
        if width > 0 {
            write(element.title, in: CGRect(x: x, y: box.midY - textSize * 0.62 - lift, width: width + 20, height: textSize * 1.4), size: textSize, weight: .bold, colour: ink)
        }
        if !element.note.isEmpty {
            write(element.note, in: CGRect(x: box.minX, y: box.midY + 14, width: box.width, height: 40), size: 27, weight: .medium, colour: ink.withAlphaComponent(0.75), alignment: .center)
        }
    }

    private static func symbol(_ name: String, at middle: CGPoint, size: CGFloat, colour: UIColor) {
        let way = UIImage.SymbolConfiguration(pointSize: size, weight: .semibold)
        guard let image = UIImage(systemName: name, withConfiguration: way)?.withTintColor(colour, renderingMode: .alwaysOriginal) else { return }
        image.draw(in: CGRect(x: middle.x - image.size.width / 2, y: middle.y - image.size.height / 2, width: image.size.width, height: image.size.height))
    }

    private static func write(_ text: String, in box: CGRect, size: CGFloat, weight: UIFont.Weight,
                              colour: UIColor = .white, alignment: NSTextAlignment = .left) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        (text as NSString).draw(in: box, withAttributes: [
            .font: UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight), .foregroundColor: colour, .paragraphStyle: style,
        ])
    }
}
