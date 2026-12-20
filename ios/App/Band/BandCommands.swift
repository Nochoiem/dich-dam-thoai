import CryptoKit
import Foundation

// Lệnh quản lý app trên vòng (type 20) và gửi tệp (type 22). Số trường protobuf theo tài liệu
// docs/CAPABILITIES.md mục 13 và 16.2 của Freeband.

struct BandAppInfo: Equatable {
    let package: String
    let fingerprint: Data
    let version: Int
    let name: String
}

enum BandCommands {
    static let appType: UInt64 = 20
    static let uploadType: UInt64 = 22
    static let uploadKindApp: UInt8 = 64

    private static func command(_ type: UInt64, _ subtype: UInt64, field: Int? = nil, _ payload: PBWriter? = nil) -> Data {
        var out = PBWriter()
        out.varint(1, type)
        out.varint(2, subtype)
        if let field, let payload { out.message(field, payload) }
        return out.data
    }

    private static func basicInfo(_ app: BandAppInfo) -> PBWriter {
        var info = PBWriter()
        info.string(1, app.package)
        info.bytes(2, app.fingerprint)
        return info
    }

    static func listApps() -> Data { command(appType, 0) }

    static func installApp(package: String, version: Int, size: Int) -> Data {
        var info = PBWriter()
        info.string(1, package)
        info.varint(2, UInt64(version))
        info.varint(3, UInt64(size))
        var body = PBWriter()
        body.message(2, info)
        return command(appType, 1, field: 22, body)
    }

    static func launchApp(_ app: BandAppInfo) -> Data {
        var launch = PBWriter()
        launch.message(1, basicInfo(app))
        launch.string(2, "")
        var body = PBWriter()
        body.message(6, launch)
        return command(appType, 4, field: 22, body)
    }

    /// Trả lời "app trên iPhone có đang chạy không": 1 là đã nối.
    static func phoneAppConnected(_ app: BandAppInfo) -> Data {
        var status = PBWriter()
        status.message(1, basicInfo(app))
        status.varint(2, 1)
        var body = PBWriter()
        body.message(8, status)
        return command(appType, 7, field: 22, body)
    }

    static func message(_ app: BandAppInfo, _ content: Data) -> Data {
        var message = PBWriter()
        message.message(1, basicInfo(app))
        message.bytes(2, content)
        var body = PBWriter()
        body.message(9, message)
        return command(appType, 8, field: 22, body)
    }

    static func storage() -> Data { command(2, 62) }

    static func startUpload(kind: UInt8, file: Data) -> Data {
        var request = PBWriter()
        request.varint(1, UInt64(kind))
        request.bytes(2, md5(file))
        request.varint(3, UInt64(file.count))
        var body = PBWriter()
        body.message(1, request)
        return command(uploadType, 0, field: 24, body)
    }

    // MARK: đọc trả lời

    static func apps(_ body: Data) -> [BandAppInfo] {
        guard let list = PBMessage(body)?.message(22)?.blobs[1], let fields = PBFields(list) else { return [] }
        return fields.fields.compactMap { field in
            guard field.number == 1, field.wire == 2, let app = PBMessage(field.bytes),
                  let package = app.blobs[1].map({ String(decoding: $0, as: UTF8.self) }) else { return nil }
            return BandAppInfo(package: package, fingerprint: app.blobs[2] ?? Data(), version: Int(app.varints[3] ?? 0),
                               name: app.blobs[5].map { String(decoding: $0, as: UTF8.self) } ?? package)
        }
    }

    /// {package 1, fingerprint 2} trong câu hỏi 20/6.
    static func askingApp(_ command: PBMessage) -> (package: String, fingerprint: Data)? {
        guard let info = command.message(22)?.message(5), let name = info.blobs[1] else { return nil }
        return (String(decoding: name, as: UTF8.self), info.blobs[2] ?? Data())
    }

    static func appMessage(_ command: PBMessage) -> (package: String, content: Data)? {
        guard let message = command.message(22)?.message(9), let info = message.message(1), let name = info.blobs[1] else { return nil }
        return (String(decoding: name, as: UTF8.self), message.blobs[2] ?? Data())
    }

    static func storageUsage(_ command: PBMessage) -> (used: Int, total: Int)? {
        guard let info = command.message(4)?.message(44), let total = info.varints[2], total > 0 else { return nil }
        return (Int(info.varints[1] ?? 0), Int(total))
    }

    struct UploadReply { let error: Int; let resume: Int; let chunk: Int }

    static func uploadReply(_ command: PBMessage) -> UploadReply? {
        guard let ack = command.message(24)?.message(2) else { return nil }
        let chunk = Int(ack.varints[5] ?? 0)
        return UploadReply(error: Int(ack.varints[2] ?? 0), resume: Int(ack.varints[4] ?? 0), chunk: chunk > 0 ? chunk : 2048)
    }

    // MARK: cắt tệp

    /// 00 | loại | md5 | độ dài u32 | tệp | crc32, rồi cắt thành [tổng u16 | số thứ tự u16 | lát].
    static func uploadParts(kind: UInt8, file: Data, sliceSize: Int) -> [Data] {
        var payload = Data([0, kind])
        payload.append(md5(file))
        payload.append(u32(UInt32(file.count)))
        payload.append(file)
        payload.append(u32(crc32(payload)))
        let size = max(sliceSize, 16)
        let total = (payload.count + size - 1) / size
        return (0..<total).map { index in
            let start = index * size
            return u16(UInt16(total)) + u16(UInt16(index + 1)) + payload.subdata(in: start..<min(start + size, payload.count))
        }
    }

    static func md5(_ data: Data) -> Data { Data(Insecure.MD5.hash(data: data)) }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1 }
        }
        return ~crc
    }

    private static func u16(_ v: UInt16) -> Data { Data([UInt8(v & 0xFF), UInt8(v >> 8)]) }
    private static func u32(_ v: UInt32) -> Data {
        Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8(v >> 24)])
    }
}
