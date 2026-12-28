import AVFoundation
import QuartzCore
import Speech

/// Bayra's ears and voice. She listens all the time, but only here: the phone itself turns speech into
/// words, nothing is sent anywhere and nothing is kept.
final class Voice: NSObject, AVSpeechSynthesizerDelegate {
    static var allowed: Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized && AVAudioApplication.shared.recordPermission == .granted
    }

    /// Ask before the phone goes into the goggles: there nobody can press the answer.
    static func ask(_ then: @escaping () -> Void) {
        SFSpeechRecognizer.requestAuthorization { _ in
            AVAudioApplication.requestRecordPermission { _ in DispatchQueue.main.async(execute: then) }
        }
    }

    // On the main thread.
    var onWords: ((String) -> Void)?   // the sentence so far
    var onSpoken: (() -> Void)?        // she has finished speaking
    var onNews: ((String) -> Void)?    // something you should know
    /// The sound itself, on the microphone's thread, with the moment it began. Set it before the start.
    var onSound: ((AVAudioPCMBuffer, Double) -> Void)?
    private(set) var runs = false
    private var saying: AVSpeechUtterance?
    private var sayingUntil = 0.0
    private var openedAt = 0.0

    private let queue = DispatchQueue(label: "voice", qos: .userInitiated)
    private let speaker = AVSpeechSynthesizer()

    // Behind the lock.
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var latest: [AVAudioPCMBuffer] = [] // the last second: the name must not lose its beginning
    private var round = 0                       // results of an earlier round are old news
    private var deaf = false                    // she speaks herself
    private var beginning = false
    private var soundAt = 0.0, loudAt = 0.0, notBefore = 0.0
    private var newsAt = 0.0                    // the last word, or the beginning of this round
    private var quiet: Float = -50, loudest: Float = -90
    private var text = "выключена"

    // Only on the queue.
    private var engine: AVAudioEngine?
    private var recogniser: SFSpeechRecognizer?
    private var task: SFSpeechRecognitionTask?
    private var taskRound = 0
    private var failures = 0
    private var fetching = false, installed = false
    private var tries = 0

    var state: String { lock.lock(); defer { lock.unlock() }; return text }
    /// For the report after a test.
    var levels: String {
        lock.lock()
        defer { lock.unlock() }
        return String(format: "тишина %.0f дБ, громче всего %.0f дБ", quiet, loudest)
    }

    override init() {
        super.init()
        speaker.delegate = self
    }

    func start() {
        guard !runs, Self.allowed else { return }
        runs = true
        openedAt = CACurrentMediaTime()
        note("включается")
        queue.async {
            self.open()
            _ = Self.tongue // looking for the best voice takes a moment
            _ = self.prepare()
        }
    }

    func stop() {
        guard runs else { return }
        runs = false
        speaker.stopSpeaking(at: .immediate)
        saying = nil
        lock.lock()
        deaf = false // stopped in the middle of a word
        lock.unlock()
        renew()
        note("выключена")
        queue.async {
            self.close()
            Self.onlySound()
        }
    }

    /// Without the microphone. Also with the ring switch on silent: a press must be heard.
    static func onlySound() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: .mixWithOthers)
        try? session.setActive(true)
    }

    /// A call needs the microphone for itself.
    func call() {
        queue.async {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
            try? session.setActive(true)
        }
    }

    /// Called for every picture: after a phone call or with other headphones the microphone starts anew.
    func check(_ now: Double) {
        guard runs else { return }
        if saying != nil, now > sayingUntil + (speaker.isSpeaking ? 20 : 0) { spoken() } // numbers and links take long
        lock.lock()
        let silent = now - soundAt > 4
        lock.unlock()
        if silent, now - openedAt > 6 {
            openedAt = now
            queue.async { self.open() }
        }
    }

    /// The words so far are dealt with: from now on only new ones. keep: the last second may hold the beginning of her name.
    func renew(keep: Bool = false) {
        lock.lock()
        let ended = round, old = request
        round += 1
        request = nil
        beginning = false
        if !keep { latest.removeAll() }
        lock.unlock()
        old?.endAudio()
        queue.async {
            guard self.taskRound <= ended else { return }
            self.task?.cancel()
            self.task = nil
        }
    }

    // MARK: Speaking

    private static let tongue: AVSpeechSynthesisVoice? = {
        let usual = AVSpeechSynthesisVoice(language: "ru-RU")
        let all = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == "ru-RU" }
        if let best = all.max(by: { $0.quality.rawValue < $1.quality.rawValue }), best.quality.rawValue > (usual?.quality.rawValue ?? 0) { return best }
        return usual
    }()

    func say(_ words: String) {
        guard runs else { return }
        let next = AVSpeechUtterance(string: words)
        next.voice = Self.tongue
        lock.lock()
        deaf = true // or she would hear herself
        lock.unlock()
        saying = next
        sayingUntil = CACurrentMediaTime() + 2.5 + Double(words.count) * 0.12
        if speaker.isSpeaking { speaker.stopSpeaking(at: .immediate) }
        speaker.speak(next)
    }

    private func spoken() {
        guard saying != nil else { return }
        saying = nil
        // The room still sounds for a moment.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [self] in
            guard saying == nil else { return }
            lock.lock()
            deaf = false
            lock.unlock()
            onSpoken?()
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { if utterance === self.saying { self.spoken() } }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { if utterance === self.saying { self.spoken() } }
    }

    // MARK: The microphone, on the queue

    private func note(_ now: String) {
        lock.lock()
        text = now
        lock.unlock()
    }

    private func news(_ now: String) {
        note(now)
        DispatchQueue.main.async { self.onNews?(now) }
    }

    private func open() {
        close()
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
            try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
            try session.setActive(true)
            let engine = AVAudioEngine(), input = engine.inputNode, format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { note("микрофон занят"); return }
            input.installTap(onBus: 0, bufferSize: 2048, format: nil) { [weak self] sound, when in
                self?.onSound?(sound, when.isHostTimeValid ? AVAudioTime.seconds(forHostTime: when.hostTime) : CACurrentMediaTime())
                self?.take(sound)
            }
            engine.prepare()
            try engine.start()
            self.engine = engine
            note("слушает")
        } catch { note("микрофон: \(error.localizedDescription)") }
    }

    private func close() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        task?.cancel()
        task = nil
        // The next microphone may speak another format.
        lock.lock()
        round += 1
        request = nil
        beginning = false
        latest.removeAll()
        lock.unlock()
    }

    /// Every bit of sound, on the microphone's own thread.
    private func take(_ sound: AVAudioPCMBuffer) {
        let level = Self.level(sound), now = CACurrentMediaTime()
        lock.lock()
        defer { lock.unlock() }
        soundAt = now
        guard !deaf else { latest.removeAll(); return }
        loudest = max(loudest, level)
        quiet += (level - quiet) * (level < quiet ? 0.2 : 0.002)
        // In a quiet room there is nothing to recognise: the phone stays cooler.
        if level > min(-45, max(-60, quiet + 8)) { loudAt = now }
        if let copy = Self.copy(sound) { latest.append(copy) }
        let long = Double(sound.format.sampleRate)
        var frames = latest.reduce(0) { $0 + Int($1.frameLength) }
        while frames > Int(long), latest.count > 1 { frames -= Int(latest.removeFirst().frameLength) }
        if let request {
            // Sound all the time and not one word: perhaps the recogniser has fallen silent, so begin anew.
            if now - loudAt < 2.5, now - newsAt < 40 { request.append(sound) }
            else { request.endAudio(); self.request = nil }
        } else if now - loudAt < 0.1, !beginning, now > notBefore {
            beginning = true
            queue.async { self.begin() }
        }
    }

    private static func level(_ sound: AVAudioPCMBuffer) -> Float {
        guard let wave = sound.floatChannelData?[0], sound.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<Int(sound.frameLength) { sum += wave[i] * wave[i] }
        return 10 * log10(max(1e-10, sum / Float(sound.frameLength)))
    }

    /// The microphone may use its buffer again.
    private static func copy(_ sound: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let from = sound.floatChannelData, let made = AVAudioPCMBuffer(pcmFormat: sound.format, frameCapacity: sound.frameLength),
              let to = made.floatChannelData else { return nil }
        made.frameLength = sound.frameLength
        let channels = sound.format.isInterleaved ? 1 : Int(sound.format.channelCount)
        let count = Int(sound.frameLength) * (sound.format.isInterleaved ? Int(sound.format.channelCount) : 1)
        for channel in 0..<channels { to[channel].update(from: from[channel], count: count) }
        return made
    }

    // MARK: Words, on the queue

    /// True when the phone understands Russian by itself.
    private func prepare() -> Bool {
        if recogniser == nil {
            recogniser = SFSpeechRecognizer(locale: Locale(identifier: "ru-RU"))
            let results = OperationQueue()
            results.underlyingQueue = queue
            recogniser?.queue = results
        }
        guard let recogniser else { note("этот iPhone не понимает русскую речь"); return false }
        // Only then nothing leaves the phone.
        if recogniser.supportsOnDeviceRecognition { return true }
        if installed { // it is there, the recogniser has not noticed yet
            tries += 1
            if tries % 4 == 0 { self.recogniser = nil }
            // Apple's language for apps is there, but not the one of the dictation: only the owner can switch that on.
            if tries % 20 == 4 { news("нужна русская диктовка: Настройки → Основные → Клавиатура → Диктовка") } else if tries < 4 { note("готовлю русский язык") }
        } else { fetch() }
        return false
    }

    /// Gets Apple's Russian for this phone, once, for all apps.
    private func fetch() {
        guard !fetching else { return }
        fetching = true
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            Task {
                do {
                    let usual = Locale(identifier: "ru-RU")
                    let locale = await DictationTranscriber.supportedLocale(equivalentTo: usual) ?? usual
                    let russian = DictationTranscriber(locale: locale, preset: .progressiveShortDictation)
                    let wanted = try await AssetInventory.assetInstallationRequest(supporting: [russian])
                    if let wanted {
                        self.news("скачиваю русский язык, нужен интернет")
                        try await wanted.downloadAndInstall()
                        self.news("русский язык готов, зови")
                    }
                    self.queue.async { self.installed = true; self.recogniser = nil; if !self.prepare() { self.note("готовлю русский язык") } }
                } catch { self.news("русский язык не скачался: \(error.localizedDescription)") }
                self.queue.asyncAfter(deadline: .now() + 15) { self.fetching = false }
            }
            return
        }
        #endif
        news("включи русскую диктовку: Настройки → Основные → Клавиатура")
        queue.asyncAfter(deadline: .now() + 60) { self.fetching = false }
    }

    private func begin() {
        guard engine != nil, prepare(), let recogniser else { wait(3); return }
        guard recogniser.isAvailable else {
            failures += 1
            if failures == 4 { news("распознавание речи недоступно") } else { note("распознавание речи недоступно") }
            if failures % 5 == 0 { self.recogniser = nil } // a new one needs a moment too: not every time
            wait(3)
            return
        }
        let made = SFSpeechAudioBufferRecognitionRequest()
        made.requiresOnDeviceRecognition = true
        made.shouldReportPartialResults = true
        made.contextualStrings = ["Байра", "Байра, открой ютуб", "Байра, включи кино", "тикток", "инстаграм", "телеграм", "бинокль", "тир", "на стену", "ко мне",
                                   "Байра, ответь", "Байра, позвони", "Байра, напиши", "Байра, прочитай сообщения"]
        lock.lock()
        guard beginning else { lock.unlock(); return } // meanwhile nobody wants it any more
        round += 1
        let mine = round
        latest.forEach { made.append($0) }
        request = made
        newsAt = CACurrentMediaTime()
        beginning = false
        lock.unlock()
        task?.cancel()
        taskRound = mine
        task = recogniser.recognitionTask(with: made) { [weak self] result, error in self?.got(mine, result, error) }
    }

    private func isCurrent(_ mine: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return mine == round }

    private func got(_ mine: Int, _ result: SFSpeechRecognitionResult?, _ error: Error?) {
        guard isCurrent(mine) else { return }
        if let words = result?.bestTranscription.formattedString, !words.isEmpty {
            failures = 0
            lock.lock()
            newsAt = CACurrentMediaTime()
            lock.unlock()
            note("слушает")
            DispatchQueue.main.async { if self.isCurrent(mine) { self.onWords?(words) } }
        }
        guard error != nil || result?.isFinal == true else { return }
        lock.lock()
        request = nil
        lock.unlock()
        task = nil
        guard let error = error as NSError? else { return }
        if error.domain == "kLSRErrorDomain", error.code == 201 {
            news("включи диктовку: Настройки → Основные → Клавиатура")
            wait(20)
        } else if [203, 1110].contains(error.code) { wait(0.2) // no words in that sound
        } else {
            failures += 1
            if failures % 5 == 0 { recogniser = nil } // it does not recover by itself: take a new one
            note("\(error.localizedDescription) (\(error.domain) \(error.code))")
            wait(min(5, 0.4 * Double(failures)))
        }
    }

    private func wait(_ seconds: Double) {
        lock.lock()
        notBefore = CACurrentMediaTime() + seconds
        beginning = false
        lock.unlock()
    }
}
