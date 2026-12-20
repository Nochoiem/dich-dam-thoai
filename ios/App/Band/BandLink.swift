import Combine
import CoreBluetooth
import Foundation
import Security

/// Phiên Bluetooth với vòng Xiaomi (dịch vụ FE95). Band 8 Pro nói kênh V1 (0051/0052/0053/0055);
/// kênh V2 (005E/005F) giữ cho đời mới hơn. Luồng xác thực phỏng theo Freeband (MIT).
/// Mọi thứ chạy trên hàng đợi chính.
final class BandLink: NSObject, ObservableObject {
    enum State: Equatable {
        case off, waitingBluetooth, searching, connecting, authenticating, ready
        case failed(String)

        var text: String {
            switch self {
            case .off: return "Chưa kết nối"
            case .waitingBluetooth: return "Đang chờ Bluetooth…"
            case .searching: return "Đang tìm vòng…"
            case .connecting: return "Đang nối…"
            case .authenticating: return "Đang xác thực…"
            case .ready: return "Đã kết nối"
            case .failed(let why): return why
            }
        }
    }

    enum LinkError: LocalizedError {
        case notReady, timeout, refused, lost, notEnoughSpace, rejected(Int), uploadRefused(Int), installFailed(Int)
        var errorDescription: String? {
            switch self {
            case .notReady: return "Vòng chưa kết nối."
            case .timeout: return "Vòng không trả lời."
            case .refused: return "Vòng từ chối gói dữ liệu."
            case .lost: return "Mất kết nối với vòng."
            case .notEnoughSpace: return "Bộ nhớ vòng gần đầy. Xoá bớt mặt đồng hồ trong Mi Fitness rồi thử lại."
            case .rejected(let code): return "Vòng không nhận app (mã \(code))."
            case .uploadRefused(let code): return "Vòng không nhận tệp (mã \(code))."
            case .installFailed(let code): return "Vòng cài app thất bại (mã \(code))."
            }
        }
    }

    @Published private(set) var state: State = .off
    @Published private(set) var battery: Int?
    @Published private(set) var deviceInfo: MiAuth.DeviceInfo?
    @Published private(set) var log: [String] = []

    /// Lệnh 20/x từ vòng (app hỏi trạng thái, app gửi tin).
    var onAppCommand: ((PBMessage) -> Void)?
    var onReady: (() -> Void)?

    private static let service = CBUUID(string: "FE95")
    private static let v2Read = CBUUID(string: "005E"), v2Write = CBUUID(string: "005F")
    private static let cmdRead = CBUUID(string: "0051"), cmdWrite = CBUUID(string: "0052")
    private static let activity = CBUUID(string: "0053"), upload = CBUUID(string: "0055")
    private static let v1Order = [cmdWrite, cmdRead, activity, upload]
    private static let savedPeripheral = "band.peripheral"
    private static let retryDelays: [TimeInterval] = [2, 5, 10, 20, 30]

    private enum Transport { case v1, v2 }

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var keys: [Data] = []
    private var macSuffix: String?
    private var wanted = false
    private var failures = 0
    /// Tăng mỗi lần nối; hẹn giờ của lần nối cũ tự bỏ qua.
    private var run = 0
    private var keyIndex = 0

    private var transport = Transport.v1
    private var characteristics: [CBUUID: CBCharacteristic] = [:]
    private var pendingNotify: Set<CBUUID> = []
    private var channels: [CBUUID: MiV1Channel] = [:]
    private var sliceTimer: [CBUUID: Int] = [:]
    private var sliceSerial = 0
    private var writeQueue: [(Data, CBCharacteristic)] = []
    private var buffer: [UInt8] = []
    private var seq: UInt8 = 0
    private var sentFrames: [UInt8: Data] = [:]
    private var unacked: Set<UInt8> = []
    private var phoneNonce = Data()
    private var sessionKeys: MiAuth.SessionKeys?

    private struct Waiter {
        let id: Int
        let match: (PBMessage) -> Bool
        let done: (Result<(PBMessage, Data), Error>) -> Void
    }
    private var waiters: [Waiter] = []
    private var waiterSerial = 0
    /// Mỗi tin gửi qua V1 được vòng xác nhận theo thứ tự; người gửi chờ ở đây.
    private var ackWaiters: [CBUUID: [(Bool) -> Void]] = [:]

    // MARK: điều khiển

    func start(keys: [Data], macSuffix: String?) {
        stop()
        // Khoá mới có thể là của vòng khác.
        if keys != self.keys, !self.keys.isEmpty { UserDefaults.standard.removeObject(forKey: Self.savedPeripheral) }
        guard !keys.isEmpty else { state = .failed("Chưa có khoá của vòng."); return }
        self.keys = keys
        self.macSuffix = macSuffix
        wanted = true
        failures = 0
        keyIndex = 0
        if central == nil {
            state = .waitingBluetooth
            central = CBCentralManager(delegate: self, queue: .main)
        } else {
            begin()
        }
    }

    func stop() {
        wanted = false
        run += 1
        release()
        state = .off
    }

    func reconnect(_ why: String) {
        guard wanted, state == .ready else { return }
        fail(why)
    }

    /// Không còn gói nào chờ gửi hoặc chờ xác nhận: lúc này mới nên gửi hình mới.
    var isIdle: Bool {
        guard state == .ready, writeQueue.isEmpty else { return false }
        switch transport {
        case .v1: return (ackWaiters[Self.cmdWrite] ?? []).isEmpty
        case .v2: return unacked.count < 2
        }
    }

    private func begin() {
        guard wanted, let central else { return }
        run += 1
        let thisRun = run
        switch central.state {
        case .poweredOn: break
        case .unauthorized: state = .failed("Chưa cho phép Bluetooth. Mở Cài đặt > Dẫn Đường để bật."); return
        case .unsupported: state = .failed("Máy này không có Bluetooth LE."); return
        case .poweredOff: state = .failed("Bluetooth đang tắt."); return
        default: state = .waitingBluetooth; return
        }
        state = .searching
        let connected = central.retrieveConnectedPeripherals(withServices: [Self.service])
        note("iOS đang giữ \(connected.count) vòng: \(connected.map { $0.name ?? "?" }.joined(separator: ", "))")
        if let match = connected.first(where: matches) ?? (macSuffix == nil ? connected.first : nil) {
            connect(match)
            return
        }
        // Vòng đã từng nối: để iOS chờ sẵn, vòng về gần là nối, kể cả khi khoá màn hình (quét thì không chạy nền).
        if let saved = UserDefaults.standard.string(forKey: Self.savedPeripheral).flatMap(UUID.init(uuidString:)),
           let known = central.retrievePeripherals(withIdentifiers: [saved]).first, macSuffix == nil || known.name == nil || matches(known) {
            connect(known, pending: true)
            return
        }
        central.scanForPeripherals(withServices: nil)
        after(15, thisRun) { [weak self] in
            guard let self, self.state == .searching else { return }
            self.central?.stopScan()
            self.fail("Không thấy vòng. Đeo vòng gần iPhone và kiểm tra vòng đã ghép Bluetooth.")
        }
    }

    private func matches(_ p: CBPeripheral) -> Bool {
        guard let macSuffix, let name = p.name else { return false }
        return name.uppercased().hasSuffix(macSuffix)
    }

    private func connect(_ p: CBPeripheral, pending: Bool = false) {
        central?.stopScan()
        resetSession()
        peripheral = p
        p.delegate = self
        state = .connecting
        note("nối \(p.name ?? "?")")
        central?.connect(p)
        if !pending { armHandshakeTimer() }
    }

    private func armHandshakeTimer() {
        after(20, run) { [weak self] in
            guard let self, self.state == .connecting || self.state == .authenticating else { return }
            self.fail("Vòng không trả lời. Đóng hẳn Mi Fitness rồi thử lại.")
        }
    }

    private func fail(_ why: String, retry: Bool = true) {
        note("lỗi: \(why)")
        run += 1
        release()
        state = .failed(why)
        guard wanted, retry else { return }
        let delay = Self.retryDelays[min(failures, Self.retryDelays.count - 1)]
        failures += 1
        after(delay, run) { [weak self] in self?.begin() }
    }

    private func release() {
        central?.stopScan()
        if let p = peripheral {
            for c in characteristics.values where c.isNotifying { p.setNotifyValue(false, for: c) }
            central?.cancelPeripheralConnection(p)
        }
        peripheral = nil
        resetSession()
    }

    private func resetSession() {
        characteristics = [:]
        pendingNotify = []
        channels = [:]
        sliceTimer = [:]
        writeQueue = []
        buffer = []
        seq = 0
        sentFrames = [:]
        unacked = []
        phoneNonce = Data()
        sessionKeys = nil
        let oldWaiters = waiters, oldAcks = ackWaiters
        waiters = []
        ackWaiters = [:]
        oldWaiters.forEach { $0.done(.failure(LinkError.lost)) }
        oldAcks.values.joined().forEach { $0(false) }
    }

    // MARK: gửi lệnh

    func send(_ command: Data) {
        guard state == .ready else { return }
        sendCommand(command, encrypted: true)
    }

    /// Gửi rồi chờ trả lời khớp `match`.
    @MainActor
    func request(_ command: Data, timeout: TimeInterval = 15, match: @escaping (PBMessage) -> Bool) async throws -> (PBMessage, Data) {
        try await wait(timeout: timeout, sending: command, match: match)
    }

    @MainActor
    func wait(timeout: TimeInterval, sending command: Data? = nil, match: @escaping (PBMessage) -> Bool) async throws -> (PBMessage, Data) {
        guard state == .ready else { throw LinkError.notReady }
        return try await withCheckedThrowingContinuation { continuation in
            waiterSerial += 1
            let id = waiterSerial
            waiters.append(Waiter(id: id, match: match) { continuation.resume(with: $0) })
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self, let index = self.waiters.firstIndex(where: { $0.id == id }) else { return }
                self.waiters.remove(at: index).done(.failure(LinkError.timeout))
            }
            // Đăng ký chờ xong mới gửi, để trả lời nhanh không bị lỡ.
            if let command { send(command) }
        }
    }

    @MainActor
    func uploadFile(kind: UInt8, file: Data, progress: @escaping (Double) -> Void) async throws {
        let (reply, _) = try await request(BandCommands.startUpload(kind: kind, file: file)) {
            $0.varints[1] == BandCommands.uploadType && BandCommands.uploadReply($0) != nil
        }
        guard let info = BandCommands.uploadReply(reply) else { throw LinkError.timeout }
        guard info.error == 0 else { throw LinkError.uploadRefused(info.error) }
        // V2 tính cả 2 byte kênh và mã lệnh vào cỡ gói. Luôn gửi lại từ đầu: các nguồn mô tả gửi tiếp khác nhau.
        let overhead = transport == .v1 ? 4 : 6
        let parts = BandCommands.uploadParts(kind: kind, file: file, sliceSize: info.chunk - overhead)
        note("gửi tệp \(file.count) byte, \(parts.count) phần")
        for (index, part) in parts.enumerated() {
            try await sendUploadPart(part)
            progress(Double(index + 1) / Double(parts.count))
        }
    }

    @MainActor
    private func sendUploadPart(_ part: Data) async throws {
        guard state == .ready else { throw LinkError.lost }
        switch transport {
        case .v1:
            guard characteristics[Self.upload] != nil else { throw LinkError.refused }
            let thisRun = run
            let accepted: Bool = await withCheckedContinuation { continuation in
                var finished = false
                let finish: (Bool) -> Void = { ok in
                    guard !finished else { return }
                    finished = true
                    continuation.resume(returning: ok)
                }
                ackWaiters[Self.upload, default: []].append(finish)
                step(Self.upload) { $0.send(part) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 20) { finish(false) }
            }
            guard run == thisRun else { throw LinkError.lost }
            guard accepted else { throw LinkError.refused }
        case .v2:
            sendFrame(Data([0x02, 0x01]) + part)
            for _ in 0..<400 where unacked.count >= 8 { try await Task.sleep(nanoseconds: 50_000_000) }
            guard unacked.count < 8 else { throw LinkError.timeout }
        }
    }

    private func sendCommand(_ protobuf: Data, encrypted: Bool) {
        switch transport {
        case .v1:
            ackWaiters[Self.cmdWrite, default: []].append { _ in }
            step(Self.cmdWrite) { $0.send(protobuf) }
        case .v2:
            var body = protobuf
            if encrypted, let sessionKeys { body = MiCrypto.ctr(key: sessionKeys.encryptionKey, protobuf) }
            sendFrame(Data([0x01, encrypted ? 0x02 : 0x01]) + body)
        }
    }

    private func sendFrame(_ payload: Data) {
        let frame = MiFrame.encode(kind: MiFrame.kindData, seq: seq, payload: payload)
        sentFrames[seq] = frame
        unacked.insert(seq)
        seq &+= 1
        writeV2(frame)
    }

    private func writeV2(_ frame: Data) {
        guard let p = peripheral, let tx = characteristics[Self.v2Write] else { return }
        let size = max(20, p.maximumWriteValueLength(for: .withoutResponse))
        for start in stride(from: 0, to: frame.count, by: size) {
            writeQueue.append((frame.subdata(in: start..<min(start + size, frame.count)), tx))
        }
        pump()
    }

    private func pump() {
        guard let p = peripheral else { return }
        while !writeQueue.isEmpty, p.canSendWriteWithoutResponse {
            let (value, characteristic) = writeQueue.removeFirst()
            p.writeValue(value, for: characteristic, type: .withoutResponse)
        }
    }

    // MARK: kênh V1

    private func step(_ uuid: CBUUID, _ body: (inout MiV1Channel) -> MiV1Channel.Output) {
        guard var channel = channels[uuid], let characteristic = characteristics[uuid], let p = peripheral else { return }
        channel.maxWrite = p.maximumWriteValueLength(for: .withoutResponse)
        let out = body(&channel)
        channels[uuid] = channel
        for value in out.writes { writeQueue.append((value, characteristic)) }
        pump()
        armSliceTimer(uuid)
        let thisRun = run
        for event in out.events where run == thisRun { handle(event, from: uuid) }
    }

    private func handle(_ event: MiV1Channel.Event, from uuid: CBUUID) {
        switch event {
        case .message(let body):
            if uuid == Self.cmdRead || uuid == Self.cmdWrite { receiveCommand(body) }
        case .acknowledged(let accepted):
            if var queue = ackWaiters[uuid], !queue.isEmpty {
                let waiter = queue.removeFirst()
                ackWaiters[uuid] = queue
                waiter(accepted)
            }
            if !accepted { note("vòng từ chối một gói trên \(uuid.uuidString)") }
        case .undecryptable(let count):
            note("\(count) byte không giải mã được trên \(uuid.uuidString)")
        case .unexpected(let what):
            note("\(uuid.uuidString): \(what)")
        }
    }

    private func armSliceTimer(_ uuid: CBUUID) {
        guard channels[uuid]?.isReceiving == true else { sliceTimer[uuid] = nil; return }
        sliceSerial += 1
        let serial = sliceSerial
        sliceTimer[uuid] = serial
        after(5, run) { [weak self] in
            guard let self, self.sliceTimer[uuid] == serial else { return }
            self.step(uuid) { $0.requestMissing() }
        }
    }

    // MARK: kênh V2

    private func receiveV2(_ chunk: Data) {
        buffer.append(contentsOf: chunk)
        for packet in MiFrame.drain(&buffer) {
            switch packet.kind {
            case MiFrame.kindSessionConfig:
                if phoneNonce.isEmpty { startAuth() }
            case MiFrame.kindData:
                writeV2(MiFrame.encode(kind: MiFrame.kindAck, seq: packet.seq, payload: Data()))
                guard packet.payload.count >= 2, packet.payload[0] & 0x0F == 1 else { continue }
                var body = Data(packet.payload.dropFirst(2))
                if packet.payload[1] == 2 {
                    guard let sessionKeys else { continue }
                    body = MiCrypto.ctr(key: sessionKeys.decryptionKey, body)
                }
                receiveCommand(body)
            case MiFrame.kindAck:
                // Xác nhận cộng dồn: mọi gói tới số này đều đã tới nơi.
                unacked = unacked.filter { (packet.seq &- $0) > 127 }
            case MiFrame.kindNack:
                for s in MiFrame.resendSeqs(next: seq, nack: packet.seq) { if let frame = sentFrames[s] { writeV2(frame) } }
            default: break
            }
        }
    }

    // MARK: xác thực

    private func startAuth() {
        var nonce = Data(count: 16)
        let status = nonce.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        guard status == errSecSuccess else { fail("Không tạo được số ngẫu nhiên."); return }
        phoneNonce = nonce
        state = .authenticating
        note("xác thực bước 1")
        sendCommand(MiAuth.nonceCommand(phoneNonce: nonce), encrypted: false)
    }

    private func receiveCommand(_ body: Data) {
        guard let command = PBMessage(body) else { note("gói lạ \(body.count) byte"); return }
        let type = command.varints[1] ?? 0, subtype = command.varints[2] ?? 0
        if type == MiAuth.commandTypeAuth { receiveAuth(command, subtype); return }
        guard state == .ready else { return }
        if type == 2 {
            if let level = MiAuth.batteryLevel(command) { battery = Int(level) }
            if let info = MiAuth.deviceInfo(command) {
                deviceInfo = info
                note("vòng \(info.model), phần mềm \(info.firmware)")
            }
        }
        if type == BandCommands.appType || type == BandCommands.uploadType { note("← \(type)/\(subtype) \(body.count) byte") }
        if let index = waiters.firstIndex(where: { $0.match(command) }) { waiters.remove(at: index).done(.success((command, body))) }
        if type == BandCommands.appType { onAppCommand?(command) }
    }

    private func receiveAuth(_ command: PBMessage, _ subtype: UInt64) {
        let account = command.message(3)
        if subtype == MiAuth.subtypeNonce {
            guard let verify = account?.message(31), let nonce = verify.blobs[1], let hmac = verify.blobs[2] else {
                note("vòng từ chối bước 1, mã \(account?.varints[3] ?? 0)")
                fail("Vòng từ chối kết nối. Đóng hẳn Mi Fitness rồi thử lại.")
                return
            }
            guard keyIndex < keys.count else { return }
            guard let result = MiAuth.confirmCommand(authKey: keys[keyIndex], phoneNonce: phoneNonce, watchNonce: nonce,
                                                     watchHmac: hmac, deviceName: "iPhone") else {
                if keyIndex + 1 < keys.count {
                    keyIndex += 1
                    note("khoá không khớp, thử khoá kế tiếp")
                    failures = 0
                    fail("Đang thử khoá khác…")
                } else {
                    fail("Khoá không khớp vòng này. Đồng bộ vòng trong Mi Fitness rồi đọc lại khoá.", retry: false)
                }
                return
            }
            sessionKeys = result.keys
            for uuid in Array(channels.keys) { channels[uuid]?.cipher = MiV1Cipher(keys: result.keys) }
            note("xác thực bước 2")
            sendCommand(result.command, encrypted: false)
        } else if subtype == MiAuth.subtypeAuth {
            // Chỉ coi là xong khi vòng xác nhận (trường 33); trường 3 là mã lỗi.
            guard let confirm = account?.message(33), confirm.varints[1] != 0 else {
                note("vòng từ chối bước 2, mã \(account?.varints[3] ?? 0)")
                fail("Vòng không chấp nhận xác thực. Đóng hẳn Mi Fitness rồi thử lại.")
                return
            }
            for uuid in Array(channels.keys) { channels[uuid]?.authenticated() }
            ackWaiters = [:]
            failures = 0
            state = .ready
            if let id = peripheral?.identifier { UserDefaults.standard.set(id.uuidString, forKey: Self.savedPeripheral) }
            note("đã xác thực, kênh \(transport == .v1 ? "V1" : "V2")")
            send(MiAuth.clockCommand(is24Hour: MiAuth.phoneUses24Hour))
            send(MiAuth.systemGet(2))
            send(MiAuth.batteryCommand())
            onReady?()
        }
    }

    // MARK: phụ

    private func after(_ seconds: TimeInterval, _ thisRun: Int, _ work: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.run == thisRun else { return }
            work()
        }
    }

    /// Nhật ký không bao giờ chứa khoá.
    func note(_ text: String) {
        let time = Date().formatted(date: .omitted, time: .standard)
        log.append("\(time)  \(text)")
        if log.count > 300 { log.removeFirst(log.count - 300) }
    }
}

extension BandLink: CBCentralManagerDelegate, CBPeripheralDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard wanted else { return }
        if central.state != .poweredOn { run += 1; peripheral = nil; resetSession() }
        begin()
    }

    func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        guard state == .searching else { return }
        let name = p.name ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? ""
        let isMatch = macSuffix.map { name.uppercased().hasSuffix($0) } ?? (name.contains("Band") && name.contains("8 Pro"))
        if isMatch { connect(p) }
    }

    func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        guard p === peripheral else { return }
        armHandshakeTimer()
        p.discoverServices([Self.service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        guard p === peripheral else { return }
        fail("Không nối được với vòng.")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        guard p === peripheral else { return }
        fail("Mất kết nối với vòng, đang nối lại…")
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard p === peripheral else { return }
        guard let service = p.services?.first(where: { $0.uuid == Self.service }) else {
            fail("Vòng này không có kênh dữ liệu Xiaomi.")
            return
        }
        p.discoverCharacteristics(nil, for: service)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard p === peripheral, service.uuid == Self.service else { return }
        for c in service.characteristics ?? [] { characteristics[c.uuid] = c }
        note("kênh: \(characteristics.keys.map(\.uuidString).sorted().joined(separator: " "))")
        let wantedChannels: [CBUUID]
        if characteristics[Self.cmdRead] != nil, characteristics[Self.cmdWrite] != nil {
            transport = .v1
            wantedChannels = Self.v1Order.filter { characteristics[$0] != nil }
            for uuid in wantedChannels {
                var channel = MiV1Channel()
                channel.usesFixedCounter = uuid == Self.upload
                channels[uuid] = channel
            }
        } else if characteristics[Self.v2Read] != nil, characteristics[Self.v2Write] != nil {
            transport = .v2
            wantedChannels = [Self.v2Read]
        } else {
            fail("Vòng này không có kênh dữ liệu phù hợp.", retry: false)
            return
        }
        pendingNotify = Set(wantedChannels)
        for uuid in wantedChannels { if let c = characteristics[uuid] { p.setNotifyValue(true, for: c) } }
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        guard p === peripheral, pendingNotify.contains(c.uuid) else { return }
        if let error {
            fail("Vòng không mở kênh dữ liệu: \(error.localizedDescription)")
            return
        }
        pendingNotify.remove(c.uuid)
        guard pendingNotify.isEmpty, phoneNonce.isEmpty else { return }
        if transport == .v1 {
            startAuth()
        } else {
            writeV2(MiFrame.encode(kind: MiFrame.kindSessionConfig, seq: 0, payload: MiFrame.startSessionPayload))
        }
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard p === peripheral, let value = c.value else { return }
        if c.uuid == Self.v2Read { receiveV2(value) } else if channels[c.uuid] != nil { step(c.uuid) { $0.receive(value) } }
    }

    func peripheralIsReady(toSendWriteWithoutResponse p: CBPeripheral) {
        if p === peripheral { pump() }
    }
}
