import XCTest
@testable import BandNav

final class ProtocolTests: XCTestCase {
    private func hex(_ s: String) -> Data { BandKeyHex.data(s) }

    /// Giá trị đúng tính bằng thư viện Python `cryptography`.
    func testCCMMatchesIndependentLibrary() {
        let key = hex("000102030405060708090a0b0c0d0e0f"), nonce = hex("a0a1a2a30000000001000000")
        let plain = Data("chi duong len vong tay".utf8)
        XCTAssertEqual(MiCrypto.ccmEncrypt(key: key, nonce: nonce, plaintext: plain), hex("6e941711da2016c13410cdd28aad71cea7d7034532b798cf75c4"))
        XCTAssertEqual(MiCrypto.ccmDecrypt(key: key, nonce: nonce, ciphertextAndTag: hex("6e941711da2016c13410cdd28aad71cea7d7034532b798cf75c4")), plain)
    }

    private func keys() -> MiAuth.SessionKeys {
        .init(decryptionKey: Data(repeating: 1, count: 16), encryptionKey: Data(repeating: 2, count: 16),
              decryptionNonce: Data([1, 2, 3, 4]), encryptionNonce: Data([5, 6, 7, 8]))
    }

    /// Vòng giả: nhận mọi gói của điện thoại, ghép lại và giải mã như phía vòng.
    private struct FakeBand {
        let keys: MiAuth.SessionKeys
        let fixedCounter: Bool
        var expected = 0
        var slices: [Int: Data] = [:]
        var messages: [Data] = []
        var counters: [UInt16] = []

        mutating func receive(_ value: Data) -> [Data] {
            let b = [UInt8](value), chunk = Int(b[0]) | Int(b[1]) << 8
            if chunk > 0 {
                slices[chunk] = Data(b[2...])
                guard slices.count == expected else { return [] }
                var all = (1...expected).reduce(Data()) { $0 + slices[$1]! }
                var counter: UInt16 = 0
                if !fixedCounter { counter = UInt16(all[0]) | UInt16(all[1]) << 8; all = Data(all.dropFirst(2)) }
                open(all, counter)
                return [Data([0, 0, 1, 0])]
            }
            if b[2] == 0 { expected = Int(b[4]) | Int(b[5]) << 8; slices = [:]; return [Data([0, 0, 1, 1])] }
            if b[2] == 2 { open(Data(b[6...]), UInt16(b[4]) | UInt16(b[5]) << 8); return [Data([0, 0, 3, 0])] }
            return []
        }

        private mutating func open(_ body: Data, _ counter: UInt16) {
            counters.append(counter)
            if let plain = MiCrypto.ccmDecrypt(key: keys.encryptionKey, nonce: MiV1Cipher.nonce(keys.encryptionNonce, counter: UInt32(counter)), ciphertextAndTag: body) { messages.append(plain) }
        }
    }

    private func run(_ channel: inout MiV1Channel, _ band: inout FakeBand, _ messages: [Data]) -> Int {
        var acks = 0
        var queue: [Data] = []
        for m in messages { queue += channel.send(m).writes }
        while !queue.isEmpty {
            for reply in band.receive(queue.removeFirst()) {
                let out = channel.receive(reply)
                queue += out.writes
                acks += out.events.filter { $0 == .acknowledged(true) }.count
            }
        }
        return acks
    }

    func testV1ChannelDeliversShortAndLongMessages() {
        var channel = MiV1Channel(maxWrite: 182)
        channel.cipher = MiV1Cipher(keys: keys())
        channel.authenticated()
        var band = FakeBand(keys: keys(), fixedCounter: false)
        let messages = [Data("a".utf8), Data((0..<900).map { UInt8($0 % 251) }), Data("cuối".utf8)]
        XCTAssertEqual(run(&channel, &band, messages), 3)
        XCTAssertEqual(band.messages, messages)
        XCTAssertEqual(band.counters, [1, 2, 3])
    }

    func testUploadArrivesIntact() throws {
        let file = try XCTUnwrap(Bundle(for: BandLink.self).url(forResource: "bandapp", withExtension: "rpk").flatMap { try? Data(contentsOf: $0) })
        XCTAssertEqual(file.prefix(2), Data("PK".utf8))
        let parts = BandCommands.uploadParts(kind: 64, file: file, sliceSize: 2044)
        var channel = MiV1Channel(maxWrite: 182)
        channel.usesFixedCounter = true
        channel.cipher = MiV1Cipher(keys: keys())
        channel.authenticated()
        var band = FakeBand(keys: keys(), fixedCounter: true)
        XCTAssertEqual(run(&channel, &band, parts), parts.count)
        XCTAssertEqual(Set(band.counters), [0])
        let joined = band.messages.reduce(Data()) { $0 + $1.dropFirst(4) }
        XCTAssertEqual(joined.prefix(2), Data([0, 64]))
        XCTAssertEqual(Data(joined[2..<18]), BandCommands.md5(file))
        XCTAssertEqual(Data(joined[22..<(joined.count - 4)]), file)
        let last = band.messages.last!
        XCTAssertEqual(Int(last[0]) | Int(last[1]) << 8, Int(last[2]) | Int(last[3]) << 8)
    }

    func testChecksums() {
        XCTAssertEqual(BandCommands.crc32(Data("123456789".utf8)), 0xCBF4_3926)
        XCTAssertEqual(MiFrame.crc16arc(Data("123456789".utf8)), 0xBB3D)
        XCTAssertEqual(BandCommands.md5(Data("abc".utf8)), hex("900150983cd24fb0d6963f7d28e17f72"))
    }

    func testAppListAndMessages() {
        var a = PBWriter(); a.string(1, "com.x"); a.bytes(2, Data([1, 2])); a.varint(3, 7); a.string(5, "X")
        var b = PBWriter(); b.string(1, "com.y"); b.bytes(2, Data([3]))
        var list = PBWriter(); list.message(1, a); list.message(1, b)
        var rpk = PBWriter(); rpk.message(1, list)
        var command = PBWriter(); command.varint(1, 20); command.varint(2, 0); command.message(22, rpk)
        let apps = BandCommands.apps(command.data)
        XCTAssertEqual(apps.map(\.package), ["com.x", "com.y"])
        XCTAssertEqual(apps[0].version, 7)
        let sent = PBMessage(BandCommands.message(apps[0], Data("hi".utf8)))!
        XCTAssertEqual(sent.varints[2], 8)
        XCTAssertEqual(BandCommands.appMessage(sent)?.content, Data("hi".utf8))
        XCTAssertEqual(PBMessage(BandCommands.launchApp(apps[0]))?.message(22)?.message(6)?.message(1)?.blobs[2], Data([1, 2]))
    }

    func testBandTextIsPlainASCII() {
        XCTAssertEqual(BandText.ascii("Đường Nguyễn Đình Chiểu"), "Duong Nguyen Dinh Chieu")
        let romaji = BandText.ascii("国道2号 尼崎")
        XCTAssertTrue(romaji.allSatisfy(\.isASCII))
        XCTAssertTrue(romaji.lowercased().contains("amagasaki"), romaji)
    }
}

enum BandKeyHex {
    static func data(_ s: String) -> Data {
        let chars = Array(s)
        return Data(stride(from: 0, to: chars.count - 1, by: 2).map { UInt8(String(chars[$0...($0 + 1)]), radix: 16)! })
    }
}
