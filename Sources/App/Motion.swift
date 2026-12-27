import CoreMotion
import simd

/// The motion sensor: where the head is looking, now or a moment ago.
final class Motion {
    private let manager = CMMotionManager()
    private let queue = OperationQueue()
    private let lock = NSLock()
    private var track = HeadTrack()
    private var attitude = Attitude()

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
            self.lock.lock()
            self.track.add(motion.timestamp, self.attitude.head(turn, gravity: gravity))
            self.lock.unlock()
        }
    }

    func stop() { manager.stopDeviceMotionUpdates() }

    var works: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !track.isEmpty
    }

    func head(at time: Double) -> simd_quatf {
        lock.lock()
        defer { lock.unlock() }
        return track.at(time)
    }
}
