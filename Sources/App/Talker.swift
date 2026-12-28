import Security
import SwiftUI

/// Asks the free AI over your own key. The key lies in the phone's keychain.
final class Talker {
    static let shared = Talker()

    private var mind = Mind()
    private var asked = 0 // an answer to an older question is old news
    private(set) var questions = 0, lastTrouble = ""
    private static var account: [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrAccount: "ai-key"] }

    lazy var key: String = Self.load() ?? "" {
        didSet {
            SecItemDelete(Self.account as CFDictionary)
            guard !key.isEmpty else { return }
            SecItemAdd(Self.account.merging([kSecValueData: Data(key.utf8), kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlock]) { $1 } as CFDictionary, nil)
        }
    }
    var works: Bool { Mind.service(for: key) != nil }

    private static func load() -> String? {
        var found: CFTypeRef?
        let ask = account.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 }
        guard SecItemCopyMatching(ask as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func hush() { asked += 1 }

    /// done, on the main thread: what she says and the order in it, or what went wrong.
    func ask(_ question: String, open: String, clock: String, done: @escaping (_ says: String, _ order: String, _ worked: Bool) -> Void) {
        guard let service = Mind.service(for: key), let url = URL(string: service.address) else { done("Мне нужен ключ", "", false); return }
        asked += 1
        questions += 1
        let mine = asked
        func attempt(_ at: Int) {
            guard let letter = mind.letter(question, model: service.models[at], open: open, clock: clock, ProcessInfo.processInfo.systemUptime) else { return }
            var request = URLRequest(url: url, timeoutInterval: 12)
            request.httpMethod = "POST"
            request.httpBody = letter
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            URLSession.shared.dataTask(with: request) { data, answer, error in
                DispatchQueue.main.async { [self] in
                    guard mine == asked else { return }
                    let code = (answer as? HTTPURLResponse)?.statusCode ?? 0
                    if code == 200, let data, let found = mind.read(data) { lastTrouble = ""; done(found.says, found.order, true); return }
                    lastTrouble = error?.localizedDescription ?? "\(service.name) \(code)"
                    // This model is gone, busy, or has had enough for today: another one may answer.
                    if error == nil, ![401, 403].contains(code), at + 1 < service.models.count { attempt(at + 1); return }
                    mind.forgetLast()
                    done(error != nil ? "Нет связи с интернетом" : code == 401 || code == 403 ? "Ключ не подошёл, проверь его на первом экране"
                         : code == 429 ? "Бесплатные вопросы кончились, спроси попозже" : "Не могу ответить, попробуй ещё раз", "", false)
                }
            }.resume()
        }
        attempt(0)
    }
}

/// On the start screen: the key for free talk, and a way to try it.
struct TalkerView: View {
    @State private var key = Talker.shared.key
    @State private var answer = ""
    @State private var waits = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Поболтать с Байрой").font(.headline)
            Text("Команды работают и так. Чтобы с ней можно было просто разговаривать, нужен бесплатный ключ: войди на сайт Groq, нажми Create API Key, скопируй и вставь сюда. Карта не нужна.")
                .font(.footnote).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                SecureField("Ключ, начинается с gsk_", text: $key).textFieldStyle(.roundedBorder).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Вставить") { key = (UIPasteboard.general.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
            }
            .buttonStyle(.bordered)
            HStack(spacing: 12) {
                if let page = URL(string: "https://console.groq.com/keys") { Link("Получить ключ", destination: page) }
                Spacer()
                Button(waits ? "Думает…" : "Проверить") {
                    waits = true
                    Talker.shared.ask("Привет! Как у тебя дела?", open: "", clock: "вечер") { says, _, _ in answer = says; waits = false }
                }
                .disabled(waits || !Talker.shared.works || key != Talker.shared.key)
            }
            if !answer.isEmpty { Text(answer).font(.callout) }
            Text("С ключом то, что ты сказал Байре после её имени и что не было командой, уходит текстом в Groq (США). Звук и картинка остаются в телефоне.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .onChange(of: key) { Talker.shared.key = key.trimmingCharacters(in: .whitespacesAndNewlines); answer = "" }
    }
}
