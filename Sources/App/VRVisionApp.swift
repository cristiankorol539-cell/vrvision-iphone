import AVFoundation
import MetalKit
import SwiftUI

/// In the goggles the phone lies. To sign in it stands: then the keyboard leaves half of the page free.
final class Turning: NSObject, UIApplicationDelegate {
    private static var ways: UIInterfaceOrientationMask = .landscapeRight

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask { Self.ways }

    static func stand(_ on: Bool, again: Bool = false) {
        let wanted: UIInterfaceOrientationMask = on ? .portrait : .landscapeRight
        guard again || wanted != ways else { return }
        ways = wanted
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                var next = window.rootViewController
                while let one = next {
                    one.setNeedsUpdateOfSupportedInterfaceOrientations()
                    next = one.presentedViewController
                }
            }
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: wanted)) { _ in }
        }
    }
}

@main
struct VRVisionApp: App {
    @UIApplicationDelegateAdaptor(Turning.self) private var turning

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
            Goggles(settings: Settings(choice: choice, twoEyes: twoEyes, inRoom: inRoom, eyes: Float(eyes)), onRoom: {
                running = false // the camera and the microphone must be free first
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { running = true }
            }) { result in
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
                    case .accounts: AccountsView { wanted, inside in if inside { Web.shared.go(wanted) } else { Web.shared.signIn(wanted) }; cover = .browser }
                    case .friends: FriendsView()
                    case .lumix: LumixView()
                    }
                }
                .onChange(of: cover) { Turning.stand(cover == .accounts || cover == .browser) }
                #if targetEnvironment(simulator)
                .onAppear {
                    guard let look = ProcessInfo.processInfo.environment["LOOK"] else { return }
                    guard ["accounts", "login", "back"].contains(look) else { running = true; return }
                    // The phone stands to sign in, and lies again for the goggles.
                    if look != "accounts" { Web.shared.signIn(.tiktok) }
                    cover = look == "accounts" ? .accounts : .browser
                    guard look == "back" else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { cover = nil }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) { running = true }
                }
                #endif
        }
    }

    private var browser: some View {
        VStack(spacing: 0) {
            HStack(spacing: 18) {
                Button("Назад", systemImage: "chevron.backward") { Web.shared.run(.back) }.labelStyle(.iconOnly)
                Button("Главная", systemImage: "house") { Web.shared.run(.home) }.labelStyle(.iconOnly)
                Picker("Страница", selection: $site) {
                    ForEach(Site.allCases) { Text($0.title).tag($0) }
                }
                .onChange(of: site) { if site != Web.shared.site { Web.shared.go(site) } }
                Spacer(minLength: 0)
                Button("Аккаунты", systemImage: "person.crop.circle") { cover = .accounts }.labelStyle(.iconOnly)
                Button("Готово") { cover = nil }.bold()
            }
            .font(.title3)
            .padding(.horizontal, 18).padding(.vertical, 10)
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
                                : "Видно шире, но окна помнят только повороты головы. Когда ходишь, они едут за тобой. Скан и память комнаты здесь не работают.")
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
                if voice {
                    TalkerView()
                    Text("Голос Байры живее, если скачать улучшенный: Настройки → Универсальный доступ → Устный контент → Голоса → Русский.").font(.footnote).foregroundStyle(.secondary)
                }
                Toggle("Два глаза (для очков)", isOn: $twoEyes)
                Stepper("Между глазами: \(eyes.formatted(.number.precision(.fractionLength(0...1)))) мм", value: $eyes, in: 54...74, step: 0.5)

                Text("Как нажимать: наведи указательный палец на кнопку и держи, пока она не заполнится синим. С лидаром быстрее: ткни в неё, как в настоящую.")
                    .font(.callout)
                Text("Как взять окно: сожми большой и указательный пальцы у точек сбоку и веди. Рука дальше: окно дальше, двумя руками: больше или меньше. Разожми пальцы, и окно останется там, даже если уйдёшь. У стены оно само прилипнет.")
                    .font(.callout)
                Text("Как листать: сожми пальцы на самой странице и тяни вверх или вниз, как лист бумаги. TikTok и Shorts сами встанут на следующее видео.")
                    .font(.callout)
                Text("Как войти в аккаунт: кнопка «Аккаунты» выше. Телефон держи вертикально, вводи на обычной клавиатуре.")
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
    let onRoom: () -> Void
    let onExit: (String) -> Void

    func makeUIViewController(context: Context) -> GogglesController { GogglesController(settings: settings, onRoom: onRoom, onExit: onExit) }
    func updateUIViewController(_ controller: GogglesController, context: Context) {}
}

final class GogglesController: UIViewController {
    private let world: World
    private let onExit: (String) -> Void
    private var renderer: Renderer?
    private let stage = WebStage(Web.shared.view), friend = WebStage(Caller.shared.view, awake: true)
    private var picture: MTKView?

    init(settings: Settings, onRoom: @escaping () -> Void, onExit: @escaping (String) -> Void) {
        world = World(settings: settings)
        world.onRoom = onRoom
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
        Turning.stand(false, again: view.window?.windowScene?.interfaceOrientation != .landscapeRight)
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
