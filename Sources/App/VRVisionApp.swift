import AVFoundation
import MetalKit
import SwiftUI

@main
struct VRVisionApp: App {
    var body: some Scene {
        WindowGroup {
            StartView()
                .preferredColorScheme(.dark)
                .statusBarHidden()
                .persistentSystemOverlays(.hidden)
        }
    }
}

struct StartView: View {
    @AppStorage("lidar") private var choice = LidarChoice.auto
    @AppStorage("inRoom") private var inRoom = true
    @AppStorage("twoEyes") private var twoEyes = true
    @AppStorage("eyes") private var eyes = 63.0
    @AppStorage("voice") private var voice = true
    @AppStorage("report") private var report = ""
    @State private var mute = false
    @State private var running = false
    @State private var refused = false
    @State private var copied = false
    @State private var cover: Cover?
    @State private var site = Site.youtube

    private enum Cover: Int, Identifiable {
        case browser, accounts, friends, lumix
        var id: Int { rawValue }
    }

    private var hasLidar: Bool { Phone.lidar != nil }

    var body: some View {
        if running {
            Goggles(settings: Settings(choice: choice, twoEyes: twoEyes, inRoom: inRoom, eyes: Float(eyes))) { result in
                report = result
                copied = false
                running = false
            }
            .ignoresSafeArea()
        } else {
            start
                .background { CallHolder().frame(width: 1, height: 1).opacity(0.02) }
                .fullScreenCover(item: $cover) { what in
                    switch what {
                    case .browser: browser
                    case .accounts: AccountsView { wanted in Web.shared.go(wanted); cover = .browser }
                    case .friends: FriendsView()
                    case .lumix: LumixView()
                    }
                }
                #if targetEnvironment(simulator)
                .onAppear { if ProcessInfo.processInfo.environment["LOOK"] != nil { running = true } }
                #endif
        }
    }

    private var browser: some View {
        VStack(spacing: 0) {
            HStack(spacing: 24) {
                Button("Назад", systemImage: "chevron.backward") { Web.shared.run(.back) }
                Button("Главная", systemImage: "house") { Web.shared.run(.home) }
                Picker("Страница", selection: $site) {
                    ForEach(Site.allCases) { Text($0.title).tag($0) }
                }
                .onChange(of: site) { Web.shared.go(site) }
                Spacer()
                Button("Аккаунты") { cover = .accounts }
                Button("Готово") { cover = nil }.bold()
            }
            .padding(.horizontal, 24).padding(.vertical, 10)
            WebPage()
        }
        .onAppear { site = Web.shared.site }
        .onDisappear { Web.shared.pause() }
    }

    private var start: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline) {
                    Text("VR Vision").font(.largeTitle.bold())
                    Spacer()
                    Text("\(Phone.name) · \(hasLidar ? "лидар есть" : "лидара нет")")
                        .foregroundStyle(hasLidar ? Color.green : Color.secondary)
                }
                Button(action: open) {
                    Text("Начать").font(.title2.bold()).frame(maxWidth: .infinity).padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                if refused {
                    Text("Нет доступа к камере. Включи его: Настройки → VR Vision → Камера.").foregroundStyle(.orange)
                }

                HStack(spacing: 14) {
                    Button { cover = .friends } label: { Label("Друзья: чат и звонки", systemImage: "bubble.left.and.bubble.right.fill").frame(maxWidth: .infinity) }
                    Button { cover = .accounts } label: { Label("Аккаунты", systemImage: "person.crop.circle").frame(maxWidth: .infinity) }
                    Button { cover = .lumix } label: { Label("Lumix", systemImage: "camera.fill").frame(maxWidth: .infinity) }
                }
                .buttonStyle(.bordered)
                Text("Добавь друга и отправь ему ссылку: он откроет её в браузере, и вы сможете писать и звонить. В очках это плитки «Чат» и «Звонок». Твою комнату друг видит, только если ты сам нажмёшь «Друг видит».")
                    .font(.footnote).foregroundStyle(.secondary)

                if Room.works {
                    Picker("Окна", selection: $inRoom) {
                        Text("Окна висят в комнате").tag(true)
                        Text("Широкая камера 0,5×").tag(false)
                    }
                    .pickerStyle(.segmented)
                    Text(inRoom ? "Повесил окно, ушёл на кухню, вернулся: оно на месте. Комната запоминается: окно найдётся и после перезапуска."
                                : "Видно шире, но окна помнят только повороты головы. Когда ходишь, они едут за тобой.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Picker("Лидар", selection: $choice) {
                    ForEach(LidarChoice.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Text(hint).font(.footnote).foregroundStyle(.secondary)

                Toggle("Байра: управление голосом", isOn: $voice)
                Text(voice ? "Скажи «Байра», услышишь «Да, я тут», и попроси: «открой ютуб», «поставь передо мной», «включи кино», «найди Кизару», «таймер на пять минут». Микрофон работает, только пока ты в очках. Речь распознаёт сам iPhone, никуда она не отправляется. Записывается звук только в видео, которое ты сам снимаешь."
                           : "Микрофон выключен.")
                    .font(.footnote).foregroundStyle(.secondary)
                if voice, mute {
                    Text("Байра не слышит: Настройки → VR Vision → включи «Микрофон» и «Распознавание речи».").font(.footnote).foregroundStyle(.orange)
                }
                Toggle("Два глаза (для очков)", isOn: $twoEyes)
                Stepper("Между глазами: \(eyes.formatted(.number.precision(.fractionLength(0...1)))) мм", value: $eyes, in: 54...74, step: 0.5)

                Text("Как нажимать: наведи указательный палец на кнопку и держи, пока она не заполнится синим. С лидаром быстрее: ткни в неё, как в настоящую.")
                    .font(.callout)
                Text("Как взять окно: сожми на нём большой и указательный пальцы и веди. Рука дальше: окно дальше, двумя руками: больше или меньше. У стены оно само прилипнет, разожми пальцы.")
                    .font(.callout)
                Text("Как листать: задержи палец на странице, пока точка не станет яркой, и быстро смахни. Медленное движение руки ничего не листает.")
                    .font(.callout)
                Text("Тир: целься указательным пальцем, а чтобы выстрелить, резко дёрни руку вверх, как от отдачи.")
                    .font(.callout)
                Text("Рисовать в воздухе: открой плитку «Рисовать», сожми пальцы и веди. Разожми, и линия останется висеть. «Падение» включает тяжесть.")
                    .font(.callout)
                Text("Выйти: подержи палец на экране одну секунду.").font(.footnote).foregroundStyle(.secondary)

                if !report.isEmpty {
                    Divider()
                    Text("Итог прошлой пробы").font(.headline)
                    Text(report).font(.callout.monospaced()).textSelection(.enabled)
                    Button(copied ? "Скопировано" : "Скопировать") {
                        UIPasteboard.general.string = report
                        copied = true
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(24)
        }
    }

    private var hint: String {
        switch choice {
        case .auto: return hasLidar ? "Лидар включится сам." : "Лидара в этом iPhone нет, всё работает и без него."
        case .on: return hasLidar ? "Лидар включится обязательно, даже если картинка станет уже." : "В этом iPhone лидара нет, приложение будет работать без него."
        case .off: return "Кнопки нажимаются только удержанием, окна на стену не вешаются."
        }
    }

    private func open() {
        AVCaptureDevice.requestAccess(for: .video) { allowed in
            // All questions now: inside the goggles nobody can press the answer.
            func begin() {
                refused = !allowed
                mute = voice && !Voice.allowed
                running = allowed
            }
            Recorder.ask { if voice { Voice.ask(begin) } else { begin() } }
        }
    }
}

struct Goggles: UIViewControllerRepresentable {
    let settings: Settings
    let onExit: (String) -> Void

    func makeUIViewController(context: Context) -> GogglesController { GogglesController(settings: settings, onExit: onExit) }
    func updateUIViewController(_ controller: GogglesController, context: Context) {}
}

final class GogglesController: UIViewController {
    private let world: World
    private let onExit: (String) -> Void
    private var renderer: Renderer?
    private let stage = WebStage(Web.shared.view), friend = WebStage(Caller.shared.view, awake: true)
    private var picture: MTKView?

    init(settings: Settings, onExit: @escaping (String) -> Void) {
        world = World(settings: settings)
        self.onExit = onExit
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var prefersStatusBarHidden: Bool { true }

    override func loadView() {
        let picture = MTKView(frame: UIScreen.main.bounds, device: MTLCreateSystemDefaultDevice())
        picture.colorPixelFormat = .bgra8Unorm
        picture.preferredFramesPerSecond = UIScreen.main.maximumFramesPerSecond
        picture.isOpaque = true
        picture.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        let all = UIView(frame: picture.frame)
        all.addSubview(picture)
        for one in [stage, friend] {
            one.frame = all.bounds
            one.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            all.addSubview(one)
        }
        self.picture = picture
        view = all
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(leave(_:)))
        hold.minimumPressDuration = 0.9
        all.addGestureRecognizer(hold)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard renderer == nil, let picture else { return }
        do {
            let made = try Renderer(view: picture, world: world, stage: stage, friend: friend)
            stage.takePage()
            friend.takePage()
            renderer = made
            picture.delegate = made
            UIApplication.shared.isIdleTimerDisabled = true
            world.start()
        } catch {
            onExit("Не запустилось: \(error.localizedDescription)")
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        world.stop()
        Web.shared.pause()
        picture?.isPaused = true
        UIApplication.shared.isIdleTimerDisabled = false
    }

    @objc private func leave(_ hold: UILongPressGestureRecognizer) {
        if hold.state == .began { onExit(world.report) }
    }
}
