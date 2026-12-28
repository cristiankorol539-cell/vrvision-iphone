import SwiftUI

extension LumixLink {
    /// The one line to the big camera: the goggles and the first screen share it.
    static let app: LumixLink = {
        var name = UserDefaults.standard.string(forKey: "lumixName") ?? ""
        if name.isEmpty { // the camera only talks to somebody with an identity of this form
            name = "4D454930-0100-1000-8001-" + Inbox.random().prefix(12).uppercased()
            UserDefaults.standard.set(name, forKey: "lumixName")
        }
        #if targetEnvironment(simulator)
        if let test = ProcessInfo.processInfo.environment["LUMIX"]?.split(separator: ":"), test.count == 2 {
            return LumixLink(host: String(test[0]), port: UInt16(test[1]) ?? 80, identity: name)
        }
        #endif
        return LumixLink(identity: name)
    }()

    /// What to do so that the camera shows its picture.
    static func advice(_ state: LumixLink.State) -> (title: String, text: String) {
        if state.phase == .confirm { return ("Камера спрашивает", "Нажми «Да» на экране Lumix. Это нужно один раз.") }
        if state.phase == .live { return ("Жду картинку…", "Камера на связи. Если картинки долго нет, выключи и включи Wi-Fi на камере.") }
        switch state.trouble {
        case .wifi: return ("Подключись к Wi-Fi камеры", "На Lumix включи Wi-Fi → «Удалённая съёмка». Потом на iPhone: Настройки → Wi-Fi → сеть с именем G85. Интернет при этом идёт через мобильную связь.")
        case .permission: return ("iPhone не пускает к камере", "Настройки → VR Vision → «Локальная сеть»: включи.")
        case .silent: return ("Камера молчит", "Проверь, что она включена и на её экране открыта удалённая съёмка.")
        case .busy: return ("Камера занята", "К ней уже подключено другое приложение, например Lumix Sync. Закрой его.")
        case .refused: return ("Камера отказала", "Выключи и включи Wi-Fi на камере, потом открой это окно снова.")
        case .none: return ("Ищу камеру…", "Lumix G85 по Wi-Fi, без ноутбука.")
        }
    }
}

/// Try the camera before the phone goes into the goggles: the question about the local network can only be answered here.
struct LumixView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var now = LumixLink.State()
    @State private var image: UIImage?
    @State private var number = 0
    @State private var rate = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    screen
                    HStack(spacing: 14) {
                        Button(now.filming ? "Стоп" : "Запись", systemImage: now.filming ? "stop.fill" : "record.circle") { LumixLink.app.order(now.filming ? .stop : .film) }
                            .buttonStyle(.borderedProminent).tint(now.filming ? .red : .gray)
                        Button("Фото", systemImage: "camera.fill") { LumixLink.app.order(.photo) }.buttonStyle(.bordered).disabled(now.filming)
                        Spacer()
                        Text(facts).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .disabled(now.phase != .live)
                    if !now.note.isEmpty { Text(now.note).font(.footnote).foregroundStyle(.orange) }
                    Text("1. На камере: Wi-Fi → новое соединение → удалённая съёмка и просмотр. Она покажет имя сети и пароль.\n2. На iPhone: Настройки → Wi-Fi → эта сеть. Если iPhone скажет, что интернета в ней нет, оставь её.\n3. Вернись сюда. На вопрос про локальную сеть ответь «Разрешить», его задают один раз.\n4. Появилась картинка: закрой этот экран, надевай очки и открой плитку «Lumix».")
                        .font(.callout)
                }
                .padding(24)
            }
            .navigationTitle("Lumix")
            .toolbar { Button("Готово") { dismiss() }.bold() }
        }
        .task {
            LumixLink.app.begin()
            while !Task.isCancelled {
                look()
                try? await Task.sleep(nanoseconds: 60_000_000)
            }
        }
        .onDisappear { LumixLink.app.end() }
    }

    private var screen: some View {
        ZStack {
            Color.black
            if let image, now.phase == .live, !now.silent {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                VStack(spacing: 10) {
                    Text(LumixLink.advice(now).title).font(.title2.bold())
                    Text(LumixLink.advice(now).text).multilineTextAlignment(.center).foregroundStyle(.secondary)
                }
                .padding(24)
            }
        }
        .frame(height: 230)
        .clipShape(.rect(cornerRadius: 20))
    }

    private var facts: String {
        guard now.phase == .live else { return "" }
        return ["\(rate) к/с", now.battery.isEmpty ? "" : "батарея \(now.battery)", now.minutes.isEmpty ? "" : "осталось \(now.minutes) мин"].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func look() {
        now = LumixLink.app.state
        rate = LumixLink.app.rate
        guard let picture = LumixLink.app.picture, picture.number != number else { return }
        number = picture.number
        image = UIImage(data: picture.data)
    }
}