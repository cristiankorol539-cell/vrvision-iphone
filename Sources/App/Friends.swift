import PhotosUI
import SwiftUI
import WebKit

/// Your friends: their links, their messages, and the bridge to Telegram.
struct FriendsView: View {
    @ObservedObject private var messenger = Messenger.shared
    @Environment(\.dismiss) private var dismiss
    @AppStorage("myName") private var myName = ""
    @State private var newName = ""
    @State private var key = ""
    @State private var connecting = false
    @State private var change: Friend?
    @State private var relay = Caller.relay

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Твоё имя, его увидят друзья", text: $myName)
                    HStack {
                        TextField("Имя друга", text: $newName).onSubmit(add)
                        Button("Добавить", action: add).buttonStyle(.borderedProminent).disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                } footer: { Text("Добавил друга, отправил ему его ссылку один раз. Он открывает её в браузере: там и сообщения, и звонок. У каждого своя ссылка, чужие по ней не войдут.") }

                Section("Друзья") {
                    if messenger.book.friends.isEmpty { Text("Пока никого").foregroundStyle(.secondary) }
                    ForEach(messenger.book.latestFirst) { friend in
                        HStack(spacing: 16) {
                            NavigationLink { ChatView(friend: friend) } label: {
                                VStack(alignment: .leading) {
                                    Text(friend.name).font(.headline)
                                    Text(messenger.book.with(friend.id).last?.text ?? (friend.telegram == nil ? "Отправь ссылку" : "Telegram"))
                                        .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                if messenger.book.unread(friend.id) > 0 { Text("\(messenger.book.unread(friend.id))").font(.footnote.bold()).padding(6).background(.blue, in: .circle) }
                            }
                            if friend.telegram == nil { ShareLink(item: Caller.link(friend)) { Label("Ссылка", systemImage: "square.and.arrow.up") }.buttonStyle(.bordered) }
                        }
                        .swipeActions {
                            Button("Удалить", role: .destructive) { messenger.remove(friend.id) }
                            Button("Изменить") { change = friend }
                        }
                    }
                }

                Section {
                    if let bot = messenger.bot {
                        LabeledContent("Бот", value: "@\(bot)")
                        if let link = messenger.botLink { ShareLink(item: link) { Label("Отправить другу ссылку на бота", systemImage: "paperplane.fill") } }
                        Button("Отключить бота", role: .destructive) { messenger.disconnect() }
                    } else {
                        SecureField("Ключ от @BotFather", text: $key)
                        Button(connecting ? "Подключаю…" : "Подключить") {
                            connecting = true
                            Task { await messenger.connect(key); connecting = false; if messenger.bot != nil { key = "" } }
                        }
                        .disabled(key.isEmpty || connecting)
                    }
                    if let trouble = messenger.botTrouble { Text(trouble).foregroundStyle(.orange) }
                } header: { Text("Telegram через своего бота") } footer: {
                    Text("Зачем: друг пишет тебе прямо из Telegram, а ты читаешь и отвечаешь в очках. Как: в Telegram открой @BotFather, отправь /newbot, придумай имя и вставь сюда ключ, который он пришлёт. Ключ остаётся в этом iPhone. Бот бесплатный. Друзья увидят, что пишет бот, а не твой аккаунт. Писать от своего имени можно в окне Telegram.")
                }

                Section {
                    TextField("turn:адрес:порт", text: $relay[0])
                    TextField("Имя", text: $relay[1])
                    SecureField("Пароль", text: $relay[2])
                } header: { Text("Запасной сервер для звонков (TURN)") } footer: {
                    Text("Нужен, только если звонок не соединяется через мобильный интернет. Дома по Wi-Fi обычно хватает и без него. Достаточно указать его у себя, другу ничего вводить не надо.")
                }
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            .navigationTitle("Друзья")
            .toolbar { Button("Готово") { dismiss() }.bold() }
            .sheet(item: $change) { ChangeFriend(friend: $0) }
        }
        .background { CallHolder().frame(width: 1, height: 1).opacity(0.02) }
        .onDisappear {
            Caller.shared.introduce()
            if relay != Caller.relay { Caller.relay = relay }
        }
    }

    private func add() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        messenger.add(name)
        newName = ""
    }
}

private struct ChangeFriend: View {
    @State var friend: Friend
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                TextField("Имя", text: $friend.name)
                Section {
                    TextField("@имя в Telegram", text: Binding(get: { friend.at ?? "" }, set: { friend.at = $0 })).textInputAutocapitalization(.never).autocorrectionDisabled()
                } footer: { Text("Если указать, в чате появится кнопка «В Telegram»: откроется ваш чат с готовым текстом, останется нажать «Отправить». Пишешь от своего аккаунта.") }
            }
            .toolbar {
                Button("Сохранить") {
                    let name = (friend.at ?? "").filter { $0.isLetter || $0.isNumber || $0 == "_" }
                    friend.at = name.isEmpty ? nil : name
                    if !friend.name.trimmingCharacters(in: .whitespaces).isEmpty { Messenger.shared.change(friend) }
                    dismiss()
                }.bold()
            }
        }
    }
}

private struct ChatView: View {
    let friend: Friend
    @ObservedObject private var messenger = Messenger.shared
    @State private var text = ""
    @State private var chosen: PhotosPickerItem?

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(messenger.book.with(friend.id)) { message in
                            HStack {
                                if message.mine { Spacer(minLength: 80) }
                                VStack(alignment: .trailing, spacing: 2) {
                                    if let photo = message.photo, let image = Panel.image(photo) {
                                        Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: 340, maxHeight: 260).clipShape(.rect(cornerRadius: 12))
                                    } else { Text(message.text).textSelection(.enabled) }
                                    if message.mine { Image(systemName: message.arrived ? "checkmark" : "clock").font(.caption2).opacity(0.7) }
                                }
                                .padding(.horizontal, 14).padding(.vertical, 9)
                                .background(message.mine ? Color.blue : Color(white: 0.22), in: .rect(cornerRadius: 18))
                                if !message.mine { Spacer(minLength: 80) }
                            }
                            .id(message.id)
                        }
                    }
                    .padding()
                }
                .onChange(of: messenger.book.with(friend.id).last?.id, initial: true) {
                    messenger.seen(friend.id)
                    if let last = messenger.book.with(friend.id).last { reader.scrollTo(last.id, anchor: .bottom) }
                }
            }
            HStack {
                PhotosPicker(selection: $chosen, matching: .images) { Image(systemName: "photo") }.buttonStyle(.bordered)
                TextField("Сообщение", text: $text).textFieldStyle(.roundedBorder).onSubmit(send)
                Button(action: send) { Image(systemName: "paperplane.fill") }.buttonStyle(.borderedProminent)
            }
            .padding()
        }
        .navigationTitle(friend.name)
        .onChange(of: chosen) {
            guard let one = chosen else { return }
            chosen = nil
            Task { await show(one) }
        }
    }

    @MainActor
    private func show(_ one: PhotosPickerItem) async {
        guard let data = try? await one.loadTransferable(type: Data.self) else { return }
        messenger.send(photo: data, to: friend)
    }

    private func send() { messenger.send(text, to: friend); text = "" }
}

/// Where you are signed in, and what every site may do without asking again.
struct AccountsView: View {
    /// The site, and whether you are signed in there already.
    let open: (Site, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var inside: Set<Site> = []
    @State private var consent = Web.shared.consent
    @AppStorage("siteMicrophone") private var microphone = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Site.allCases) { site in
                        Button { open(site, inside.contains(site)) } label: {
                            HStack {
                                Label(site.title, systemImage: site.symbol)
                                Spacer()
                                Text(inside.contains(site) ? "Вход выполнен" : "Войти").foregroundStyle(inside.contains(site) ? Color.green : Color.blue)
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                } footer: { Text("Войти нужно один раз: в очках откроется та же страница, уже с твоим аккаунтом. YouTube, Gmail и Google используют один вход. Пароли приложение не видит и не хранит.") }
                Section {
                    Picker("Окна про cookie", selection: $consent) { ForEach(Consent.allCases) { Text($0.title).tag($0) } }
                        .onChange(of: consent) { Web.shared.consent = consent }
                    Toggle("Микрофон для сайтов", isOn: $microphone)
                } header: { Text("Разрешения для всех сайтов") } footer: {
                    Text("Приложение само ответит на окна «Принять все» так, как ты выбрал. Если какой-то сайт устроен необычно, ответь в нём один раз руками. Микрофон нужен только для голосовых сообщений и звонков на сайтах.")
                }
            }
            .navigationTitle("Аккаунты")
            .toolbar { Button("Готово") { dismiss() }.bold() }
        }
        .onAppear { Web.shared.signedIn { inside = $0 } }
    }
}

/// Keeps the page for calls and messages alive while the start screen is shown.
struct CallHolder: UIViewRepresentable {
    final class Holder: UIView {
        /// Whichever screen is shown has it: a page that is in no window falls asleep.
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            let page = Caller.shared.view
            page.layer.transform = CATransform3DIdentity
            page.frame = CGRect(origin: .zero, size: Kind.call.page)
            addSubview(page)
        }
    }

    func makeUIView(context: Context) -> Holder {
        let holder = Holder()
        holder.clipsToBounds = true
        Messenger.shared.start()
        return holder
    }

    func updateUIView(_ view: Holder, context: Context) {}
}