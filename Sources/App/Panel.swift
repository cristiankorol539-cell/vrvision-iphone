import UIKit

/// What the test window shows. It is drawn again only when something here changes.
struct PanelState: Equatable {
    var finger = "Палец: не вижу"
    var wall = ""
    var details = ""
    var presses = 0
    var hasLidar = false
    var colours = false
    var over: Int?      // the button under the finger
    var pressed: Int?   // lights up for a moment
}

enum Panel {
    static let size = CGSize(width: 1280, height: 800)
    static let aspect = Float(size.width / size.height)

    enum Button: Int, CaseIterable { case press, wall, front, colours }

    private static func frame(_ button: Button) -> CGRect {
        CGRect(x: 40 + 610 * (button.rawValue % 2), y: 200 + 240 * (button.rawValue / 2), width: 590, height: 220)
    }

    static func button(at place: Vec2) -> Button? {
        let point = CGPoint(x: CGFloat(place.x) * size.width, y: CGFloat(place.y) * size.height)
        return Button.allCases.first { frame($0).contains(point) }
    }

    static func usable(_ button: Button, _ state: PanelState) -> Bool {
        state.hasLidar || button == .press || button == .front
    }

    private static func title(_ button: Button, _ state: PanelState) -> (String, String) {
        switch button {
        case .press: return ("Нажми меня", "Нажатий: \(state.presses)")
        case .wall: return ("На стену", state.hasLidar ? "Посмотри на стену" : "Нужен лидар")
        case .front: return ("Передо мной", "Вернуть окно")
        case .colours: return ("Цвета глубины", state.hasLidar ? (state.colours ? "Включены" : "Выключены") : "Нужен лидар")
        }
    }

    static func draw(_ state: PanelState) {
        let all = CGRect(origin: .zero, size: size)
        UIColor(white: 0.08, alpha: 0.78).setFill()
        UIBezierPath(roundedRect: all, cornerRadius: 56).fill()

        write("Проба лидара", in: CGRect(x: 60, y: 36, width: 700, height: 70), size: 54, weight: .bold)
        write(state.finger, in: CGRect(x: 60, y: 116, width: 620, height: 60), size: 42, weight: .semibold,
              colour: UIColor(red: 0.55, green: 0.85, blue: 1, alpha: 1))
        write(state.wall, in: CGRect(x: 690, y: 116, width: 530, height: 60), size: 42, weight: .semibold,
              colour: UIColor(red: 0.6, green: 1, blue: 0.7, alpha: 1), alignment: .right)

        for button in Button.allCases {
            let box = frame(button)
            let works = usable(button, state)
            let light: CGFloat = state.pressed == button.rawValue ? 0.75 : state.over == button.rawValue && works ? 0.34 : 0.15
            UIColor(white: 1, alpha: works ? light : 0.06).setFill()
            UIBezierPath(roundedRect: box, cornerRadius: 40).fill()
            let (name, note) = title(button, state)
            let ink = state.pressed == button.rawValue ? UIColor.black : UIColor(white: 1, alpha: works ? 1 : 0.4)
            write(name, in: CGRect(x: box.minX, y: box.minY + 52, width: box.width, height: 66), size: 50, weight: .bold, colour: ink, alignment: .center)
            write(note, in: CGRect(x: box.minX, y: box.minY + 122, width: box.width, height: 50), size: 36, weight: .regular,
                  colour: ink.withAlphaComponent(works ? 0.75 : 0.35), alignment: .center)
        }
        write(state.details, in: CGRect(x: 60, y: 684, width: 1160, height: 100), size: 28, weight: .regular, colour: UIColor(white: 1, alpha: 0.6))
    }

    private static func write(_ text: String, in box: CGRect, size: CGFloat, weight: UIFont.Weight,
                              colour: UIColor = .white, alignment: NSTextAlignment = .left) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        (text as NSString).draw(in: box, withAttributes: [
            .font: UIFont.systemFont(ofSize: size, weight: weight), .foregroundColor: colour, .paragraphStyle: style,
        ])
    }
}
