import CoreGraphics
import Foundation

enum Key: Hashable {
    case text(String), space, erase, enter, shift, language, signs, hide
}

/// The keyboard for the pages: Russian, Latin, numbers and signs.
struct Keyboard: Equatable {
    enum Page { case russian, latin, signs }

    static let size = CGSize(width: 1280, height: 556)
    private static let top: CGFloat = 118  // above the keys: what is written so far
    private static let side: CGFloat = 26
    private static let gap: CGFloat = 10
    private static let height: CGFloat = 106 // of a row, with its gap
    private static let columns: CGFloat = 11
    private static let column = (size.width - 2 * side) / columns

    private(set) var page: Page
    private(set) var capital = false // only for the next letter
    private var alphabet: Page

    init(latin: Bool) {
        alphabet = latin ? .latin : .russian
        page = alphabet
    }

    var isLatin: Bool { alphabet == .latin }

    private var lines: [String] {
        switch page {
        case .russian: return ["йцукенгшщзх", "фывапролджэ", "ячсмитьбюъ"]
        case .latin: return ["qwertyuiop", "asdfghjkl", ".zxcvbnm"]
        case .signs: return ["1234567890", "@#&-_+=()/", (isLatin ? "%" : "ё") + ".,?!:;'"]
        }
    }

    /// Every key and its place. The keys that change the letters keep their numbers: the finger still
    /// rests on them afterwards, and must not press them a second time.
    var keys: [(key: Key, box: CGRect)] {
        var all: [(key: Key, box: CGRect)] = []
        /// at, width: in columns.
        func add(_ key: Key, _ row: Int, at: CGFloat, width: CGFloat) {
            all.append((key, CGRect(x: Self.side + at * Self.column + Self.gap / 2, y: Self.top + CGFloat(row) * Self.height,
                                    width: width * Self.column - Self.gap, height: Self.height - Self.gap)))
        }
        add(.signs, 3, at: 0, width: 1.5)
        add(.language, 3, at: 1.5, width: 1.3)
        add(.shift, 3, at: 2.8, width: 1.3)
        add(.space, 3, at: 4.1, width: 3.1)
        add(.enter, 3, at: 7.2, width: 2.4)
        add(.hide, 3, at: 9.6, width: 1.4)

        let letters = lines, wide = Self.columns / CGFloat(letters[0].count), last = wide * CGFloat(letters[2].count)
        add(.erase, 2, at: last, width: Self.columns - last)
        for (row, line) in letters.enumerated() {
            var at = row == 2 ? 0 : (Self.columns - wide * CGFloat(line.count)) / 2
            for letter in line {
                add(.text(capital ? letter.uppercased() : String(letter)), row, at: at, width: wide)
                at += wide
            }
        }
        return all
    }

    /// Returns what gets written, if anything.
    mutating func press(_ key: Key) -> String? {
        switch key {
        case .text(let text):
            capital = false
            return text
        case .space:
            page = alphabet // after a number or a sign the letters come back, like on the phone
            return " "
        case .shift:
            capital.toggle()
            page = alphabet
        case .language:
            alphabet = isLatin ? .russian : .latin
            page = alphabet
        case .signs: page = page == .signs ? alphabet : .signs
        case .erase, .enter, .hide: break
        }
        return nil
    }
}

extension String {
    /// So many letters go with the last word, with the spaces after it.
    var lastWord: Int {
        let back = reversed(), word = back.drop { $0 == " " }
        return count - word.drop { $0 != " " }.count
    }
}
