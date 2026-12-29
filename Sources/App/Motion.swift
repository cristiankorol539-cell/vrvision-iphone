import CoreMotion
import simd

/// The motion sensor: where the head is looking, now or a moment ago.
final class Motion {
    private let manager = CMMotionManager()
    private let queue = OperationQueue()
    private let lock = NSLock()
    private var track = HeadTrack()
    private var attitude = Attitude()
    private var movedAt = 0.0, sampledAt = 0.0 // when the phone was last not quite still, and the sensor's last word

    func start() {
        guard manager.isDeviceMotionAvailable else { return }
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInteractive
        manager.deviceMotionUpdateInterval = 1.0 / 100
        manager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: queue) { [weak self] motion, _ in
            guard let self, let motion else { return }
            let q = motion.attitude.quaternion
            let turn = simd_quatf(ix: Float(q.x), iy: Float(q.y), iz: Float(q.z), r: Float(q.w))
            let gravity = Vec3(Float(motion.gravity.x), Float(motion.gravity.y), Float(motion.gravity.z))
            let spin = motion.rotationRate, push = motion.userAcceleration
            let turns: Double = abs(spin.x) + abs(spin.y) + abs(spin.z)
            let shakes: Double = abs(push.x) + abs(push.y) + abs(push.z)
            self.lock.lock()
            self.sampledAt = motion.timestamp
            if self.movedAt == 0 || turns > 0.015 || shakes > 0.06 { self.movedAt = motion.timestamp }
            let head = self.attitude.head(turn, gravity: gravity)
            let rate = head.act(Attitude.viewToPhone.inverse.act(Vec3(Float(spin.x), Float(spin.y), Float(spin.z))))
            self.track.add(motion.timestamp, head, rate: rate)
            self.lock.unlock()
        }
    }

    func stop() { manager.stopDeviceMotionUpdates() }

    var works: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !track.isEmpty
    }

    /// How many seconds the phone has not moved at all, as on a table. 0 also when the sensor is silent.
    func still(_ now: Double) -> Double {
        lock.lock()
        defer { lock.unlock() }
        return now - sampledAt < 0.5 ? now - movedAt : 0
    }

    func head(at time: Double) -> simd_quatf {
        lock.lock()
        defer { lock.unlock() }
        return track.at(time)
    }
}
