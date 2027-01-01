import Foundation
import Security

enum UUIDv7 {
    static func generate(now: Date = Date()) throws -> String {
        let milliseconds = Int64((now.timeIntervalSince1970 * 1_000).rounded(.down))
        guard milliseconds >= 0, milliseconds < (1 << 48) else {
            throw ULTRANSCContractError.invalid("UUIDv7 timestamp is outside its 48-bit range")
        }
        var bytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw ULTRANSCContractError.invalid("Secure random generation failed")
        }
        for index in 0 ..< 6 {
            bytes[index] = UInt8((milliseconds >> Int64((5 - index) * 8)) & 0xff)
        }
        bytes[6] = (bytes[6] & 0x0f) | 0x70
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        let uuid = UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
        return uuid.uuidString.lowercased()
    }
}
