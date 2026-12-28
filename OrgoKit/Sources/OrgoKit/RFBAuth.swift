import CommonCrypto
import CryptoKit
import Foundation
import Security

/// RFB sign-in: none, the classic VNC password, and Apple's Diffie-Hellman account login.
enum RFBAuth {
    /// VNC's DES key is the first eight characters, each with its bits reversed.
    static func vncResponse(challenge: [UInt8], password: String) throws -> [UInt8] {
        guard challenge.count == 16 else { throw StreamError.malformed("Bad VNC challenge") }
        var key = Array(password.utf8.prefix(8)).map { byte in (0..<8).reduce(UInt8(0)) { $0 | (byte >> $1 & 1) << (7 - $1) } }
        key += Array(repeating: 0, count: 8 - key.count)
        var output = [UInt8](repeating: 0, count: 16)
        var moved = 0
        let status = challenge.withUnsafeBytes { challengeBytes in
            CCCrypt(
                CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmDES), CCOptions(kCCOptionECBMode), key, 8, nil, challengeBytes.baseAddress, 16, &output,
                16, &moved)
        }
        guard status == kCCSuccess, moved == 16 else { throw StreamError.refused("Could not answer the VNC password challenge.") }
        return output
    }

    /// Apple security type 30: Diffie-Hellman, then AES-128-ECB of the username and password.
    static func appleResponse(
        generator: Int, keySize: Int, prime: [UInt8], serverPublic: [UInt8], username: String, password: String,
        random: (Int) throws -> [UInt8] = randomBytes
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

        var privateBytes = try random(keySize + 8)
        var secret = BigUInt(bytes: privateBytes)
        privateBytes = []
        let span = p - BigUInt(3)
        secret = secret.modulo(span) + BigUInt(2)

        let clientPublic = g.power(secret, modulo: p).bytes(paddedTo: keySize)
        let shared = peer.power(secret, modulo: p).bytes(paddedTo: keySize)
        let key = Array(Insecure.MD5.hash(data: Data(shared)))

        var block = try random(128)
        pack(username, into: &block, at: 0)
        pack(password, into: &block, at: 64)
        let encrypted = try aesECB(block, key: key)
        return encrypted + clientPublic
    }

    static func randomBytes(_ count: Int) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = bytes.withUnsafeMutableBytes { buffer -> OSStatus in
            guard let base = buffer.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, count, base)
        }
        guard status == errSecSuccess else { throw StreamError.refused("Could not make a sign-in key.") }
        return bytes
    }

    private static func pack(_ text: String, into block: inout [UInt8], at offset: Int) {
        let utf8 = Array(text.utf8.prefix(63))
        for (i, byte) in utf8.enumerated() { block[offset + i] = byte }
        block[offset + utf8.count] = 0
    }

    private static func aesECB(_ input: [UInt8], key: [UInt8]) throws -> [UInt8] {
        var output = [UInt8](repeating: 0, count: input.count)
        var moved = 0
        let status = input.withUnsafeBytes { inputBytes in
            CCCrypt(
                CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode), key, kCCKeySizeAES128, nil, inputBytes.baseAddress,
                input.count, &output, output.count, &moved)
        }
        guard status == kCCSuccess, moved == input.count else { throw StreamError.refused("Could not finish the Mac sign-in.") }
        return output
    }
}
