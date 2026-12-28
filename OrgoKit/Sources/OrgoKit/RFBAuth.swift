import CommonCrypto
import CryptoKit
import Foundation
import Security

/// RFB sign-in: none, the classic VNC password, and Apple's Diffie-Hellman account login.
enum RFBAuth {
    /// VNC's DES key is the first eight characters, each with its bits reversed.
    static func vncResponse(challenge: [UInt8], password: String) -> [UInt8] {
        var key = Array(password.utf8.prefix(8)).map { byte in (0..<8).reduce(UInt8(0)) { $0 | (byte >> $1 & 1) << (7 - $1) } }
        key += Array(repeating: 0, count: 8 - key.count)
        var output = [UInt8](repeating: 0, count: 16)
        var moved = 0
        CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmDES), CCOptions(kCCOptionECBMode), key, 8, nil, challenge, 16, &output, 16, &moved)
        return output
    }

    /// Apple security type 30: Diffie-Hellman, then AES-128-ECB of the username and password.
    static func appleResponse(
        generator: Int, keySize: Int, prime: [UInt8], serverPublic: [UInt8], username: String, password: String, random: (Int) -> [UInt8] = randomBytes
    ) throws -> [UInt8] {
        guard (64...1024).contains(keySize), prime.count == keySize, serverPublic.count == keySize else {
            throw StreamError.refused("This Mac sent a sign-in this app can't use.")
        }
        let p = BigUInt(bytes: prime)
        let g = BigUInt(UInt32(generator))
        let peer = BigUInt(bytes: serverPublic)
        guard p > BigUInt(3), g > BigUInt(1), peer > BigUInt(1), peer < p - BigUInt(1) else {
            throw StreamError.refused("This Mac sent a sign-in this app can't use.")
        }

        var privateBytes = random(keySize + 8)
        var secret = BigUInt(bytes: privateBytes)
        privateBytes = []
        let span = p - BigUInt(3)
        secret = secret.modulo(span) + BigUInt(2)

        let clientPublic = g.power(secret, modulo: p).bytes(paddedTo: keySize)
        let shared = peer.power(secret, modulo: p).bytes(paddedTo: keySize)
        let key = Array(Insecure.MD5.hash(data: Data(shared)))

        var block = random(128)
        pack(username, into: &block, at: 0)
        pack(password, into: &block, at: 64)
        let encrypted = aesECB(block, key: key)
        return encrypted + clientPublic
    }

    static func randomBytes(_ count: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        if status != errSecSuccess {
            for i in 0..<count { bytes[i] = UInt8.random(in: 0...255) }
        }
        return bytes
    }

    private static func pack(_ text: String, into block: inout [UInt8], at offset: Int) {
        let utf8 = Array(text.utf8.prefix(63))
        for (i, byte) in utf8.enumerated() { block[offset + i] = byte }
        block[offset + utf8.count] = 0
    }

    private static func aesECB(_ input: [UInt8], key: [UInt8]) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: input.count)
        var moved = 0
        CCCrypt(
            CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode), key, kCCKeySizeAES128, nil, input, input.count, &output,
            output.count, &moved)
        return output
    }
}
