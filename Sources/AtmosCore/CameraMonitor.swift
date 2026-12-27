import CoreMediaIO
import Synchronization

/// カメラの使用状況の窓口。どの役目も OS の返事を待つので、背景設定と同じ直列キューから呼ぶ。
protocol CameraMonitoring: Sendable {
    /// `onChange` はどのスレッドから呼ばれるか分からない。
    func start(onChange: @escaping @Sendable () -> Void)
    func stop()
    func isInUse() -> Bool
}

/// 監視中は OS がこのオブジェクトを指すポインタを持つので、`stop()` の前に解放しない。
final class CameraMonitor: CameraMonitoring, @unchecked Sendable {
    private static let system = CMIOObjectID(kCMIOObjectSystemObject)

    private let onChange = Mutex<(@Sendable () -> Void)?>(nil)
    /// 直列キューだけで読み書きする。
    private(set) var listening: Set<CMIOObjectID> = []

    // ブロックを渡す窓口は、Swift から登録すると解除しても通知が止まらない。
    private static let listener: CMIOObjectPropertyListenerProc = { _, _, _, monitor in
        if let monitor {
            Unmanaged<CameraMonitor>.fromOpaque(monitor).takeUnretainedValue().onChange.withLock { $0 }?()
        }
        return 0
    }

    func start(onChange: @escaping @Sendable () -> Void) {
        self.onChange.withLock { $0 = onChange }
        _ = listenToDevices()
    }

    func stop() {
        onChange.withLock { $0 = nil }
        for object in listening {
            var address = Self.address(of: object)
            CMIOObjectRemovePropertyListener(
                object, &address, Self.listener, Unmanaged.passUnretained(self).toOpaque())
        }
        listening = []
    }

    func isInUse() -> Bool {
        // 監視中は読んだ直後の変化も受け取れるよう、読む前に通知を登録する。
        let monitored = onChange.withLock { $0 != nil }
        let current = monitored ? listenToDevices() : (devices() ?? [])
        return current.contains { device in
            var address = Self.address(of: device)
            var running: UInt32 = 0
            var used: UInt32 = 0
            let status = CMIOObjectGetPropertyData(
                device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &running)
            return status == noErr && running == 1
        }
    }

    private func listenToDevices() -> [CMIOObjectID] {
        listen(to: Self.system)
        guard let devices = devices() else { return [] }
        listening.formIntersection(devices + [Self.system])
        for device in devices { listen(to: device) }
        return devices
    }

    private func listen(to object: CMIOObjectID) {
        guard !listening.contains(object) else { return }
        var address = Self.address(of: object)
        let status = CMIOObjectAddPropertyListener(
            object, &address, Self.listener, Unmanaged.passUnretained(self).toOpaque())
        if status == noErr { listening.insert(object) }
    }

    private func devices() -> [CMIOObjectID]? {
        var address = Self.address(of: Self.system)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(Self.system, &address, 0, nil, &size) == noErr else { return nil }
        let stride = MemoryLayout<CMIOObjectID>.stride
        var devices = [CMIOObjectID](repeating: 0, count: Int(size) / stride)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(Self.system, &address, 0, nil, size, &used, &devices) == noErr
        else { return nil }
        return Array(devices.prefix(Int(used) / stride))
    }

    /// 装置の一覧は system に、稼働状態は各装置に問い合わせる。
    private static func address(of object: CMIOObjectID) -> CMIOObjectPropertyAddress {
        .init(
            mSelector: CMIOObjectPropertySelector(
                object == system ? kCMIOHardwarePropertyDevices : kCMIODevicePropertyDeviceIsRunningSomewhere),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }
}
