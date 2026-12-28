import Foundation

/// How a Lumix G85 talks over its Wi-Fi: short questions to cam.cgi, and every live picture is one UDP packet with a JPEG in it.
enum Lumix {
    static let home = "192.168.54.1" // of a camera that is its own hotspot
    static let stream: UInt16 = 49199

    enum Order: Hashable {
        case film, stop, photo, nearer, further
        case focus(Int, Int) // where in the picture, 0...1000 each way

        var question: String {
            switch self {
            case .film: return "mode=camcmd&value=video_recstart"
            case .stop: return "mode=camcmd&value=video_recstop"
            case .photo: return "mode=camcmd&value=capture"
            case .nearer: return "mode=camctrl&type=focus&value=wide-normal"
            case .further: return "mode=camctrl&type=focus&value=tele-normal"
            case .focus(let x, let y): return "mode=camctrl&type=touch&value=\(x)/\(y)&value2=on"
            }
        }
    }

    /// The picture inside one packet. The head's length varies: it stands in bytes 30 and 31.
    static func jpeg(_ packet: Data) -> Data? {
        guard packet.count >= 200 else { return nil }
        let first = packet.startIndex
        var start = first + 32 + Int(packet[first + 30]) * 256 + Int(packet[first + 31])
        if start + 1 >= packet.endIndex || packet[start] != 0xFF || packet[start + 1] != 0xD8 {
            guard let found = packet.range(of: Data([0xFF, 0xD8])) else { return nil }
            start = found.lowerBound
        }
        guard let end = packet.range(of: Data([0xFF, 0xD9]), options: .backwards), end.lowerBound > start else { return nil }
        return packet.subdata(in: start..<end.upperBound)
    }

    static func tag(_ name: String, _ reply: String) -> String? {
        guard let from = reply.range(of: "<\(name)>") else { return nil }
        let rest = reply[from.upperBound...]
        guard let to = rest.firstIndex(of: "<") else { return nil }
        return rest[..<to].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// "ok", "err_busy"... from an XML reply or from the short form "ok,G85,remote".
    static func result(_ reply: String) -> String {
        if let found = tag("result", reply) { return found }
        let short = reply.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ",").first ?? ""
        return String(short.prefix(60))
    }
}

/// The line to the camera. Nothing here waits on the main thread.
final class LumixLink: @unchecked Sendable {
    enum Phase { case off, search, confirm, live }
    enum Trouble { case none, wifi, permission, silent, busy, refused }
    struct State: Equatable {
        var phase = Phase.off, trouble = Trouble.none
        var filming = false, battery = "", minutes = ""
        var silent = false // connected, but no picture comes
        var note = ""      // what became of the last order
    }
    struct Picture { let number: Int, data: Data }
    private struct Lost: Error { let code: Int32 }

    private let firstHost: String, port: UInt16, stream: UInt16
    private let identity: String
    private let guardian = NSLock(), oneByOne = NSLock() // the camera handles one question at a time
    private let orders = DispatchQueue(label: "lumix.orders", qos: .userInitiated)

    // Behind the guardian.
    private var now = State(), shown: Picture?, round = 0, frameAt = 0.0, startedAt = 0.0, arrivals: [Double] = []
    private var host: String, receiver: Int32 = -1

    init(host: String = Lumix.home, port: UInt16 = 80, stream: UInt16 = Lumix.stream, identity: String) {
        firstHost = host
        self.host = host
        self.port = port
        self.stream = stream
        self.identity = identity
    }

    private func guarded<T>(_ what: () -> T) -> T { guardian.lock(); defer { guardian.unlock() }; return what() }
    private static var clock: Double { ProcessInfo.processInfo.systemUptime }

    var state: State {
        guarded {
            var state = now
            state.silent = now.phase == .live && Self.clock - frameAt > 2
            return state
        }
    }
    /// Not an old one: it would stand still under the advice.
    var picture: Picture? { guarded { now.phase == .live && Self.clock - frameAt <= 2 ? shown : nil } }
    /// Pictures a second, over the last two.
    var rate: Int { guarded { arrivals.filter { Self.clock - $0 < 2 }.count / 2 } }

    func begin() {
        let mine: Int? = guarded {
            guard now.phase == .off else { return nil }
            now = State(phase: .search)
            round += 1
            host = firstHost
            return round
        }
        guard let mine else { return }
        let thread = Thread { [self] in run(mine) }
        thread.name = "lumix"
        thread.start()
    }

    func end() {
        let wasLive: Bool = guarded {
            let live = now.phase == .live
            now = State()
            shown = nil
            round += 1
            return live
        }
        hush()
        if wasLive { orders.async { [self] in _ = try? ask("mode=stopstream", limit: 1) } }
    }

    func order(_ order: Lumix.Order) {
        orders.async { [self] in
            guard guarded({ now.phase == .live }) else { return }
            var note = ""
            do {
                let result = Lumix.result(try ask(order.question))
                if order == .photo {
                    usleep(200_000)
                    _ = try ask("mode=camcmd&value=capture_cancel")
                }
                if result != "ok" { note = "Камера отказала: \(result)" }
                else if order == .film || order == .stop { guarded { now.filming = order == .film } }
            } catch { note = "Камера не ответила" }
            guarded { now.note = note }
        }
    }

    // MARK: The conversation

    private func stays(_ mine: Int) -> Bool { guarded { round == mine } }

    private func run(_ mine: Int) {
        while stays(mine) {
            do {
                try meet(mine)
                watch(mine)
                guarded { if round == mine { now.phase = .search; now.trouble = .silent } }
            } catch {
                let own = Self.address(towards: guarded { host }), code = (error as? Lost)?.code ?? 0
                let trouble: Trouble = own.isEmpty || (guarded { host } == Lumix.home && !own.hasPrefix("192.168.54.")) ? .wifi
                    : [EHOSTUNREACH, EPERM, EACCES].contains(code) ? .permission : .silent // "no route" is what iOS says when it is not allowed
                guarded { if round == mine { now.phase = .search; now.trouble = trouble } }
                // The camera may have joined the Wi-Fi at home.
                if trouble == .wifi, own.hasPrefix("192.168."), let found = neighbour(own, mine) { guarded { host = found }; continue }
                guarded { host = firstHost } // it may have another address by now, or be its own hotspot again
            }
            pause(1, mine)
        }
    }

    private func pause(_ seconds: Double, _ mine: Int) {
        let until = Self.clock + seconds
        while stays(mine), Self.clock < until { usleep(50_000) }
    }

    /// Introduces itself; a camera may want its owner to agree first.
    private func meet(_ mine: Int) throws {
        let names = [identity, "0"]
        var turn = 0
        while stays(mine) {
            let result = Lumix.result(try ask("mode=accctrl&type=req_acc&value=\(names[turn % 2])&value2=VR-Vision"))
            if result == "ok" { break }
            guarded {
                guard round == mine else { return }
                let waits = result.hasPrefix("ok")
                now.phase = waits ? .confirm : .search
                now.trouble = waits ? .none : result.contains("busy") || result.contains("already") ? .busy : .refused
                if !waits { turn += 1 } // some models want the other form
            }
            pause(1, mine)
        }
        guard stays(mine) else { return }
        _ = try ask("mode=setsetting&type=device_name&value=VR-Vision")
        _ = try ask("mode=camcmd&value=recmode")
        try listen(mine)
        try startStream()
        guarded { if round == mine { now.phase = .live; now.trouble = .none } }
    }

    private func startStream() throws {
        guarded { startedAt = Self.clock } // gives it time before the next attempt
        _ = try ask("mode=startstream&value=\(stream)")
    }

    /// Without questions the camera switches its Wi-Fi off.
    private func watch(_ mine: Int) {
        var fails = 0
        while stays(mine), fails < 3 {
            do {
                let reply = try ask("mode=getstate"), result = Lumix.result(reply)
                // Switched off and on, it does not know us any more: after three such answers we introduce ourselves again.
                if result.hasPrefix("err"), !result.contains("busy") { throw Lost(code: EPROTO) }
                let filming = Lumix.tag("rec", reply), battery = Lumix.tag("batt", reply) ?? "", seconds = Int(Lumix.tag("video_remaincapacity", reply) ?? "")
                let quiet: Bool = guarded {
                    guard round == mine else { return false }
                    if let filming { now.filming = filming == "on" }
                    now.battery = battery
                    now.minutes = seconds.map { "\($0 / 60)" } ?? ""
                    return Self.clock - max(frameAt, startedAt) > 3
                }
                if quiet {
                    if guarded({ receiver < 0 }) { try listen(mine) } // it was closed while the app slept
                    if let mode = Lumix.tag("cammode", reply), mode != "rec" { _ = try ask("mode=camcmd&value=recmode") } // no live picture while it plays
                    try startStream()
                }
                fails = 0
            } catch { fails += 1 }
            pause(2, mine)
        }
        if stays(mine) { hush() }
    }

    // MARK: The pictures

    private func hush() {
        let old: Int32 = guarded { let old = receiver; receiver = -1; return old }
        if old >= 0 { shutdown(old, SHUT_RDWR) } // its thread wakes up and closes it
    }

    private func listen(_ mine: Int) throws {
        hush()
        let ear = socket(AF_INET, SOCK_DGRAM, 0)
        guard ear >= 0 else { throw Lost(code: errno) }
        var yes: Int32 = 1, room: Int32 = 1 << 20, limit = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(ear, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(ear, SOL_SOCKET, SO_RCVBUF, &room, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(ear, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        var place = Self.place("0.0.0.0", stream)
        let bound = withUnsafePointer(to: &place) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(ear, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0 else { let code = errno; close(ear); throw Lost(code: code) }
        let camera = guarded { () -> in_addr_t in receiver = ear; return inet_addr(host) }
        let thread = Thread { [self] in
            var bytes = [UInt8](repeating: 0, count: 65_536)
            while stays(mine), guarded({ receiver == ear }) {
                var from = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
                let count = withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(ear, &bytes, bytes.count, 0, $0, &size) } }
                if count < 0 {
                    if [EAGAIN, EWOULDBLOCK, EINTR].contains(errno) { continue }
                    break
                }
                guard from.sin_addr.s_addr == camera, let data = Lumix.jpeg(Data(bytes[0..<count])) else { continue }
                guarded {
                    guard round == mine else { return }
                    shown = Picture(number: (shown?.number ?? 0) + 1, data: data)
                    frameAt = Self.clock
                    arrivals.append(frameAt)
                    if arrivals.count > 200 { arrivals.removeFirst(100) }
                }
            }
            guarded { if receiver == ear { receiver = -1 } }
            close(ear)
        }
        thread.name = "lumix.pictures"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    // MARK: One question

    private static func place(_ host: String, _ port: UInt16) -> sockaddr_in {
        var place = sockaddr_in()
        place.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        place.sin_family = sa_family_t(AF_INET)
        place.sin_port = port.bigEndian
        place.sin_addr.s_addr = inet_addr(host)
        return place
    }

    private static func reach(_ socket: Int32, _ host: String, _ port: UInt16) -> Int32 {
        var to = place(host, port)
        return withUnsafePointer(to: &to) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    }

    /// This phone's own address on the way to the camera, "" without a network.
    static func address(towards host: String) -> String {
        let probe = socket(AF_INET, SOCK_DGRAM, 0)
        guard probe >= 0 else { return "" }
        defer { close(probe) }
        guard reach(probe, host, 9) == 0 else { return "" }
        var own = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let known = withUnsafeMutablePointer(to: &own) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(probe, $0, &size) } }
        guard known == 0, let text = inet_ntoa(own.sin_addr) else { return "" }
        return String(cString: text)
    }

    /// A camera in the same network as this phone.
    private func neighbour(_ own: String, _ mine: Int) -> String? {
        guard let dot = own.lastIndex(of: ".") else { return nil }
        let net = own[...dot]
        for from in stride(from: 1, to: 255, by: 64) {
            guard stays(mine) else { return nil }
            var tried: [(host: String, socket: Int32)] = []
            for number in from..<min(255, from + 64) where "\(net)\(number)" != own {
                let s = socket(AF_INET, SOCK_STREAM, 0)
                guard s >= 0 else { continue }
                _ = fcntl(s, F_SETFL, O_NONBLOCK)
                _ = Self.reach(s, "\(net)\(number)", port)
                tried.append(("\(net)\(number)", s))
            }
            usleep(500_000)
            var polls = tried.map { pollfd(fd: $0.socket, events: Int16(POLLOUT), revents: 0) }
            poll(&polls, nfds_t(polls.count), 0)
            for one in tried { close(one.socket) }
            for (index, one) in polls.enumerated() where Int32(one.revents) & POLLOUT != 0 && Int32(one.revents) & (POLLERR | POLLHUP) == 0 {
                if let reply = try? ask("mode=getstate", at: tried[index].host, limit: 1), reply.contains("camrply") { return tried[index].host }
            }
        }
        return nil
    }

    private func ask(_ question: String, at other: String? = nil, limit: Int = 4) throws -> String {
        oneByOne.lock()
        defer { oneByOne.unlock() }
        let host = other ?? guarded { self.host }
        let line = socket(AF_INET, SOCK_STREAM, 0)
        guard line >= 0 else { throw Lost(code: errno) }
        defer { close(line) }
        var yes: Int32 = 1, wait = timeval(tv_sec: limit, tv_usec: 0)
        setsockopt(line, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(line, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(line, SOL_SOCKET, SO_SNDTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        _ = fcntl(line, F_SETFL, O_NONBLOCK)
        if Self.reach(line, host, port) != 0 {
            guard errno == EINPROGRESS else { throw Lost(code: errno) }
            var ready = pollfd(fd: line, events: Int16(POLLOUT), revents: 0)
            guard poll(&ready, 1, Int32(limit) * 1000) == 1 else { throw Lost(code: ETIMEDOUT) }
            var code: Int32 = 0, size = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(line, SOL_SOCKET, SO_ERROR, &code, &size)
            guard code == 0 else { throw Lost(code: code) }
        }
        _ = fcntl(line, F_SETFL, 0)
        let letter = Array("GET /cam.cgi?\(question) HTTP/1.1\r\nHost: \(host)\r\nConnection: close\r\n\r\n".utf8)
        guard send(line, letter, letter.count, 0) == letter.count else { throw Lost(code: errno) }
        var all = Data(), part = [UInt8](repeating: 0, count: 4096)
        while all.count < 20_000 {
            let count = recv(line, &part, part.count, 0)
            if count < 0, all.isEmpty { throw Lost(code: errno) }
            if count <= 0 { break }
            all.append(contentsOf: part[0..<count])
            if Self.complete(all) { break }
        }
        let text = String(decoding: all, as: UTF8.self)
        guard let head = text.range(of: "\r\n\r\n") else { throw Lost(code: EPROTO) }
        return String(text[head.upperBound...])
    }

    /// Some cameras leave the line open: the length says when the reply is over.
    static func complete(_ reply: Data) -> Bool {
        guard let head = reply.range(of: Data("\r\n\r\n".utf8)) else { return false }
        if reply.range(of: Data("</camrply>".utf8)) != nil { return true }
        let lines = String(decoding: reply[..<head.lowerBound], as: UTF8.self).lowercased().components(separatedBy: "\r\n")
        guard let line = lines.first(where: { $0.hasPrefix("content-length:") }), let length = Int(line.dropFirst(15).trimmingCharacters(in: .whitespaces)) else { return false }
        return reply.distance(from: head.upperBound, to: reply.endIndex) >= length
    }
}
