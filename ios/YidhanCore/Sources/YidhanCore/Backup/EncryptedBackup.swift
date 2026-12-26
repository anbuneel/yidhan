import CryptoKit
import Foundation

/// The `.yidhan` encrypted backup (`src/utils/encryptedBackup.ts`): an account export
/// sealed under a key Argon2id derives from a backup passphrase the user chooses.
///
/// Nothing here touches the vault key. A backup under the vault key would stop opening
/// when the vault key changed; under its own passphrase it outlives a rotation.
///
/// Format `yidhan-backup` version 1. A fresh 16-byte salt and 12-byte IV per file. The
/// 32-byte Argon2id output is the AES-256-GCM key as it is. The AAD is
/// `yidhan-backup:<formatVersion>:<salt>`, with the salt as the text the file holds, so
/// a header cannot be relabelled or moved onto another file's ciphertext.
///
/// The payload is the bytes the caller gives: the web seals its version 2 account
/// export (`exportFullAccountData`). Reading that export is milestone 173's.
public enum EncryptedBackup {
    public static let format = "yidhan-backup"
    public static let formatVersion = 1
    public static let fileExtension = ".yidhan"

    /// The reader's limit, checked before parsing (`MAX_BACKUP_FILE_SIZE`). The web
    /// compares the text's UTF-16 length; this compares bytes, which is never less, so
    /// it refuses every file the web refuses. Note that the web's import screen refuses
    /// any file over 10 MiB before it looks for a backup (#175).
    public static let maxFileByteCount = 50 * 1024 * 1024

    static let saltByteCount = 16
    static let keyByteCount = 32

    /// What every backup is written with: the vault's cost, t = 3, m = 64 MiB, p = 1.
    static let writeParameters = KDFParameters(iterations: 3, memoryKiB: 65_536, parallelism: 1)

    /// The web's bounds on what a file may name (`KDF_PARAM_BOUNDS`). Memory is in KiB.
    static let memoryKiBBounds = 8 * 1024 ... 128 * 1024
    static let iterationBounds = 1...4
    static let parallelismBounds = 1...4

    /// Argon2id cost as a backup file names it.
    public struct KDFParameters: Equatable, Sendable {
        public let iterations: Int
        public let memoryKiB: Int
        public let parallelism: Int
    }

    /// A backup file's header, read and checked before any crypto
    /// (`parseBackupEnvelope`).
    public struct Envelope: Equatable, Sendable {
        public let formatVersion: Int
        /// As written. Not checked: the web does not check it either.
        public let createdAt: String?
        /// The salt exactly as the file holds it. The AAD uses this text, not the bytes.
        public let saltText: String
        public let kdf: KDFParameters
        let salt: Data
        let iv: Data
        let ciphertext: Data
    }

    /// Why a backup did not open. `message` is the web's text for each.
    public enum Failure: Error, Equatable, Sendable {
        /// Over `maxFileByteCount`. Nothing was parsed.
        case tooLarge
        /// Not JSON of the backup's shape, or another `format`.
        case notABackup
        /// `formatVersion` is above the one this build writes.
        case newerVersion
        /// A backup, damaged or incomplete. Nothing was derived.
        case damaged(Damage)
        /// Argon2id parallelism 2 to 4. No app has written one and every app refuses it;
        /// libsodium's `crypto_pwhash` derives with 1 only. Refused before any derivation.
        /// After this message the web also says that nothing was restored.
        case unsupportedParallelism(Int)
        /// No backup passphrase was given.
        case passphraseRequired
        /// A well-formed backup this passphrase does not open. No part of the payload
        /// is returned.
        case wrongPassphrase
        /// Argon2id did not run: libsodium could not start or could not allocate the
        /// memory the file asks for. The passphrase was never tried. The web lets this
        /// error through as it is; it never reports a wrong passphrase for it.
        case couldNotDeriveKey

        public var message: String {
            switch self {
            case .tooLarge: "This backup file is too large to open."
            case .notABackup: "This does not look like a Yidhan backup."
            case .newerVersion: "This backup was made by a newer version of Yidhan. Update the app, then try again."
            case .damaged(let damage): damage.message
            case .unsupportedParallelism: "This backup was made with settings this app cannot open."
            case .passphraseRequired: "A backup passphrase is required."
            case .wrongPassphrase: "That passphrase did not open this backup."
            case .couldNotDeriveKey: "This device could not open the backup just now. Close other apps and try again."
            }
        }
    }

    public enum Damage: Equatable, Sendable {
        case unreadable
        case unknownKeyDerivation
        case unknownCipher
        /// A base64 field is missing, empty or not base64: `salt`, `iv` or `contents`.
        case fieldUnreadable(String)
        case saltLength
        case nonceLength
        case contentsMissing
        case notANumber(String)
        case outOfRange(String)

        static let base = "This backup file looks incomplete or damaged."

        public var message: String {
            switch self {
            case .unreadable: Damage.base
            case .unknownKeyDerivation: "\(Damage.base) (unknown key derivation)"
            case .unknownCipher: "\(Damage.base) (unknown cipher)"
            case .fieldUnreadable(let field): "\(Damage.base) (\(field) could not be read)"
            case .saltLength: "\(Damage.base) (salt is the wrong length)"
            case .nonceLength: "\(Damage.base) (nonce is the wrong length)"
            case .contentsMissing: "\(Damage.base) (its contents are missing)"
            case .notANumber(let field): "\(Damage.base) (\(field) is not a number)"
            case .outOfRange(let field): "\(Damage.base) (\(field) is out of range)"
            }
        }
    }

    // MARK: Writing

    /// Seals `payload` into a `.yidhan` file body, byte for byte what
    /// `createEncryptedBackup` writes. Runs Argon2id once; call it off the main thread.
    public static func create(payload: Data, passphrase: String) throws -> Data {
        try create(payload: payload, passphrase: passphrase, now: Date(), random: .system)
    }

    /// Random bytes in the web's order: salt, then IV.
    static func create(payload: Data, passphrase: String, now: Date, random: VaultRandom) throws -> Data {
        let bytes = PassphraseBytes(passphrase)
        defer { bytes.wipe() }
        guard bytes.storage != nil else { throw Failure.passphraseRequired }

        let salt = random.bytes(saltByteCount)
        let iv = random.bytes(AESGCM.ivByteCount)
        let saltText = Base64.encode(salt)
        let key = try deriveKey(passphrase: bytes, salt: salt, parameters: writeParameters)
        let sealed = try AESGCM.seal(payload, key: key, iv: iv, aad: aad(formatVersion: formatVersion, saltText: saltText))

        return Data(envelopeText(
            createdAt: VaultTime.isoString(now),
            saltText: saltText,
            kdf: writeParameters,
            ivText: Base64.encode(iv),
            ciphertextText: Base64.encode(sealed)
        ).utf8)
    }

    /// `JSON.stringify(envelope, null, 2)` for the web's object literal and key order.
    /// Every value is ASCII: base64, an ISO date and fixed names.
    static func envelopeText(createdAt: String, saltText: String, kdf: KDFParameters, ivText: String, ciphertextText: String) -> String {
        """
        {
          "format": "\(format)",
          "formatVersion": \(formatVersion),
          "createdAt": "\(createdAt)",
          "kdf": {
            "name": "argon2id",
            "salt": "\(saltText)",
            "iterations": \(kdf.iterations),
            "memorySize": \(kdf.memoryKiB),
            "parallelism": \(kdf.parallelism)
          },
          "cipher": {
            "name": "AES-256-GCM",
            "iv": "\(ivText)"
          },
          "ciphertext": "\(ciphertextText)"
        }
        """
    }

    // MARK: Reading

    /// Opens a `.yidhan` file body and returns the payload (`openEncryptedBackup`).
    /// The header is checked in full before Argon2id runs, so a damaged file and a wrong
    /// passphrase are told apart. Runs Argon2id once; call it off the main thread.
    public static func open(fileData: Data, passphrase: String) throws(Failure) -> Data {
        try open(fileData: fileData, passphrase: passphrase, derive: deriveKey)
    }

    /// `derive` is a seam for the test that a failed derivation is not reported as a
    /// wrong passphrase. Production code passes `deriveKey`.
    static func open(
        fileData: Data,
        passphrase: String,
        derive: (PassphraseBytes, Data, KDFParameters) throws -> SymmetricKey
    ) throws(Failure) -> Data {
        let envelope = try readEnvelope(fileData: fileData)
        let bytes = PassphraseBytes(passphrase)
        defer { bytes.wipe() }
        guard bytes.storage != nil else { throw .passphraseRequired }

        // The file's own parameters, so a backup written under other costs still opens.
        guard let key = try? derive(bytes, envelope.salt, envelope.kdf) else {
            // The parameters are inside the bounds and the salt is 16 bytes, so a
            // derivation that fails here could not start or allocate. Nothing opened.
            throw .couldNotDeriveKey
        }
        let aad = aad(formatVersion: envelope.formatVersion, saltText: envelope.saltText)
        guard let payload = try? AESGCM.open(envelope.ciphertext, key: key, iv: envelope.iv, aad: aad) else {
            // GCM does not tell a wrong key from changed bytes. The header checks have
            // ruled out a merely damaged file, so what is left is the passphrase.
            throw .wrongPassphrase
        }
        return payload
    }

    /// Reads and checks a file's header, in the web's order, without any crypto.
    public static func readEnvelope(fileData: Data) throws(Failure) -> Envelope {
        guard fileData.count <= maxFileByteCount else { throw .tooLarge }

        // The web reads the file as UTF-8 text first. A file that is not UTF-8 is not
        // JSON the web can parse; Foundation would also accept UTF-16 and UTF-32.
        guard
            String(data: fileData, encoding: .utf8) != nil,
            let parsed = try? JSONSerialization.jsonObject(with: fileData, options: [.fragmentsAllowed])
        else {
            // A file cut off partway through is not valid JSON, so this is where
            // truncation usually lands.
            throw .damaged(.unreadable)
        }
        guard let object = parsed as? [String: Any] else { throw .notABackup }
        guard let formatValue = object["format"] as? String, formatValue.utf8.elementsEqual(format.utf8) else {
            throw .notABackup
        }

        // Zero, negatives, fractions and booleans are damage, not an older format.
        guard let version = safeInteger(object["formatVersion"]), version >= 1 else { throw .damaged(.unreadable) }
        guard version <= formatVersion else { throw .newerVersion }

        let kdf = object["kdf"] as? [String: Any]
        guard let kdf, let kdfName = kdf["name"] as? String, kdfName.utf8.elementsEqual("argon2id".utf8) else {
            throw .damaged(.unknownKeyDerivation)
        }
        let cipher = object["cipher"] as? [String: Any]
        guard let cipher, let cipherName = cipher["name"] as? String, cipherName.utf8.elementsEqual("AES-256-GCM".utf8) else {
            throw .damaged(.unknownCipher)
        }

        let (saltText, salt) = try decodeField(kdf["salt"], named: "salt")
        guard salt.count == saltByteCount else { throw .damaged(.saltLength) }
        let (_, iv) = try decodeField(cipher["iv"], named: "iv")
        guard iv.count == AESGCM.ivByteCount else { throw .damaged(.nonceLength) }
        let (_, ciphertext) = try decodeField(object["ciphertext"], named: "contents")
        guard ciphertext.count > AESGCM.tagByteCount else { throw .damaged(.contentsMissing) }

        // Fail closed: a value outside its bounds refuses the file. There is no fallback
        // to the default parameters, which would derive the wrong key and only look like
        // a wrong passphrase.
        let iterations = try boundedParameter(kdf["iterations"], named: "iterations", bounds: iterationBounds)
        let memoryKiB = try boundedParameter(kdf["memorySize"], named: "memorySize", bounds: memoryKiBBounds)
        let parallelism = try boundedParameter(kdf["parallelism"], named: "parallelism", bounds: parallelismBounds)
        guard parallelism == 1 else { throw .unsupportedParallelism(parallelism) }

        return Envelope(
            formatVersion: version,
            createdAt: object["createdAt"] as? String,
            saltText: saltText,
            kdf: KDFParameters(iterations: iterations, memoryKiB: memoryKiB, parallelism: parallelism),
            salt: salt,
            iv: iv,
            ciphertext: ciphertext
        )
    }

    // MARK: Pieces

    /// The 32-byte Argon2id output as the AES key. The output is wiped once CryptoKit
    /// holds its copy.
    static func deriveKey(passphrase: PassphraseBytes, salt: Data, parameters: KDFParameters) throws -> SymmetricKey {
        // libsodium's Argon2id has no parallelism parameter; it is always 1.
        guard parameters.parallelism == 1 else { throw Failure.unsupportedParallelism(parameters.parallelism) }
        let output = try Argon2id.derive(
            passphrase: passphrase,
            salt: salt,
            outputByteCount: keyByteCount,
            parameters: Argon2Parameters(iterations: parameters.iterations, memoryKiB: parameters.memoryKiB)
        )
        defer { output.wipe() }
        return try output.withBytes { SymmetricKey(data: $0) }
    }

    static func aad(formatVersion: Int, saltText: String) -> Data {
        Data("\(format):\(formatVersion):\(saltText)".utf8)
    }

    /// `decodeOrThrow`: a non-empty string that `atob` reads.
    private static func decodeField(_ value: Any?, named field: String) throws(Failure) -> (text: String, bytes: Data) {
        guard let text = value as? String, !text.isEmpty else { throw .damaged(.unreadable) }
        guard let bytes = Base64.decode(text) else { throw .damaged(.fieldUnreadable(field)) }
        return (text, bytes)
    }

    /// A number that is a safe integer inside `bounds`, as the web's loop checks it.
    private static func boundedParameter(_ value: Any?, named field: String, bounds: ClosedRange<Int>) throws(Failure) -> Int {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite else {
            throw .damaged(.notANumber(field))
        }
        guard let integer = safeInteger(number), bounds.contains(integer) else { throw .damaged(.outOfRange(field)) }
        return integer
    }

    /// `typeof value === 'number' && Number.isSafeInteger(value)`. A JSON boolean is not
    /// a number on the web, though Foundation reads it as one.
    private static func safeInteger(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        let maxSafe = 9_007_199_254_740_991.0
        guard double.isFinite, double == double.rounded(.towardZero), abs(double) <= maxSafe else { return nil }
        return Int(double)
    }
}
