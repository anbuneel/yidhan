import Clibsodium
import Foundation

/// Argon2id cost parameters, named as the web names them (`ARGON2_PARAMS` in
/// `src/lib/encryption.ts`).
///
/// Memory is in KiB here because that is the unit the web and the backup file use.
/// libsodium takes bytes. The conversion happens in one place, `Argon2id.derive`, so no
/// caller can pass 65536 to libsodium and get a 64 KiB derivation.
///
/// Parallelism is always 1: the web uses 1, and libsodium's `crypto_pwhash` has no
/// parameter for it.
public struct Argon2Parameters: Equatable, Sendable {
    public let iterations: Int
    public let memoryKiB: Int

    public init(iterations: Int, memoryKiB: Int) {
        self.iterations = iterations
        self.memoryKiB = memoryKiB
    }

    /// The parameters every account key uses: t = 3, m = 64 MiB, p = 1. Changing them
    /// makes every stored key underivable.
    public static let account = Argon2Parameters(iterations: 3, memoryKiB: 65_536)
}

public enum Argon2Error: Error, Equatable {
    /// The web's hash-wasm refuses an empty password, so this does too.
    case emptyPassphrase
    /// libsodium's Argon2id takes a 16-byte salt and nothing else.
    case invalidSaltLength
    case invalidOutputLength
    case invalidParameters
    /// libsodium failed to start, or could not allocate the memory.
    case derivationFailed
}

enum Argon2id {
    static let saltByteCount = 16

    /// libsodium must be initialised once per process. A negative result means it could
    /// not start.
    private static let sodiumReady: Bool = sodium_init() >= 0

    /// Argon2id version 1.3 over the passphrase's UTF-8 bytes, exactly as typed: no trim
    /// and no Unicode normalisation, because hash-wasm does neither. A composed and a
    /// decomposed spelling of the same text are different passphrases.
    ///
    /// The output is written straight into key memory this library zeroes; there is no
    /// `Data` copy of it.
    static func derive(
        passphrase: PassphraseBytes,
        salt: Data,
        outputByteCount: Int,
        parameters: Argon2Parameters = .account
    ) throws -> SecureBytes {
        guard let storage = passphrase.storage else { throw Argon2Error.emptyPassphrase }
        return try storage.withBytes { (bytes: UnsafeRawBufferPointer) throws(Argon2Error) -> SecureBytes in
            try derive(passphraseUTF8: bytes, salt: salt, outputByteCount: outputByteCount, parameters: parameters)
        }
    }

    static func derive(
        passphraseUTF8: UnsafeRawBufferPointer,
        salt: Data,
        outputByteCount: Int,
        parameters: Argon2Parameters = .account
    ) throws(Argon2Error) -> SecureBytes {
        guard sodiumReady else { throw .derivationFailed }
        guard passphraseUTF8.count > 0, let passphraseStart = passphraseUTF8.baseAddress else { throw .emptyPassphrase }
        guard salt.count == saltByteCount, saltByteCount == Int(crypto_pwhash_saltbytes()) else {
            throw .invalidSaltLength
        }
        guard outputByteCount >= Int(crypto_pwhash_bytes_min()) else { throw .invalidOutputLength }

        // KiB to bytes, checked: 65536 KiB is 67_108_864 bytes.
        let (memoryBytes, overflow) = parameters.memoryKiB.multipliedReportingOverflow(by: 1024)
        guard
            !overflow,
            parameters.iterations >= 1,
            parameters.iterations <= Int(UInt32.max),
            memoryBytes >= Int(crypto_pwhash_memlimit_min())
        else {
            throw .invalidParameters
        }

        let saltBytes = [UInt8](salt)
        return try SecureBytes(count: outputByteCount) { (output: UnsafeMutableRawBufferPointer) throws(Argon2Error) in
            let status = crypto_pwhash(
                output.baseAddress!.assumingMemoryBound(to: UInt8.self),
                UInt64(outputByteCount),
                passphraseStart.assumingMemoryBound(to: CChar.self),
                UInt64(passphraseUTF8.count),
                saltBytes,
                UInt64(parameters.iterations),
                memoryBytes,
                crypto_pwhash_alg_argon2id13()
            )
            guard status == 0 else { throw .derivationFailed }
        }
    }
}
