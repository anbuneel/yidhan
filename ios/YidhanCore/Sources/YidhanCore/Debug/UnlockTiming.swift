#if DEBUG
import Foundation

/// How long an unlock takes on this device, for milestone 165's "unlock timing on the
/// oldest supported iPhone". Debug builds only: a release build does not contain it.
///
/// It builds its own fake accounts in memory, so it needs no fixture files and runs the
/// same on a Mac, in the simulator and on a phone. `UnlockTimingTests` runs it; an app
/// debug screen can call it too. Each figure is the median of `runs` calls.
public enum UnlockTiming {
    public struct Report: Sendable {
        public let machine: String
        public let operatingSystem: String
        public let runs: Int
        /// One Argon2id derivation at the account parameters.
        public let oneDerivationMilliseconds: Int
        /// A migrated account: one derivation and the vault unwrap.
        public let vaultUnlockMilliseconds: Int
        /// An account that has not migrated: one derivation and the legacy key check.
        public let legacyUnlockMilliseconds: Int
        /// A migrated account and a wrong passphrase: the vault, then the legacy fields.
        /// Two derivations, the slowest unlock a user waits through.
        public let wrongPassphraseMilliseconds: Int

        /// One `UNLOCK-TIMING` line per figure, easy to find in a log.
        public var lines: [String] {
            let parameters = Argon2Parameters.account
            return [
                "UNLOCK-TIMING machine=\(machine) os=\"\(operatingSystem)\" argon2id t=\(parameters.iterations) m=\(parameters.memoryKiB)KiB p=1 runs=\(runs)",
                "UNLOCK-TIMING one-derivation-ms=\(oneDerivationMilliseconds)",
                "UNLOCK-TIMING vault-unlock-ms=\(vaultUnlockMilliseconds)",
                "UNLOCK-TIMING legacy-unlock-ms=\(legacyUnlockMilliseconds)",
                "UNLOCK-TIMING wrong-passphrase-ms=\(wrongPassphraseMilliseconds)",
            ]
        }
    }

    public enum Failure: Error {
        case unexpectedOutcome(String)
    }

    /// Runs every measurement. Takes about `runs` × 5 derivations; off the main thread.
    public static func measure(runs: Int = 5) throws -> Report {
        let userId = LowercaseUUID("0a0b0c0d-1111-4222-8333-444455556666")!
        let passphrase = "fake timing passphrase 01"
        let bytes = PassphraseBytes(passphrase)
        defer { bytes.wipe() }

        // A migrated account, as a new account is set up.
        let built = try VaultBuilder.newVault(passphrase: bytes, userId: userId, now: Date(), random: .system)
        var migrated = built.retiredLegacyKeyCheck.jsonFields
        migrated["encryption_salt"] = .string(Base64.encode(built.legacySalt))
        migrated["vault"] = .object(built.vault.jsonFields)
        let migratedAccount = AccountMetadata(userId: userId, metadata: migrated)

        // An account that has not migrated: K derived from the passphrase.
        let legacySalt = VaultRandom.system.bytes(KeyDerivation.saltByteCount)
        let legacyKeys = try KeyDerivation.legacyMasterKey(passphrase: bytes, salt: legacySalt)
        let legacyCheck = try KeyCheck.create(keys: legacyKeys, userId: userId)
        legacyKeys.wipe()
        var unmigrated = LegacyKeyCheckFields(keyCheck: legacyCheck.keyCheck, keyCheckIv: legacyCheck.keyCheckIv, format: legacyCheck.format).jsonFields
        unmigrated["encryption_salt"] = .string(Base64.encode(legacySalt))
        let unmigratedAccount = AccountMetadata(userId: userId, metadata: unmigrated)

        let derive = try median(runs) {
            try KeyDerivation.legacyMasterKey(passphrase: bytes, salt: legacySalt).wipe()
        }
        let vaultUnlock = try median(runs) {
            guard case .unlocked(let unlocked) = try PassphraseUnlock.unlock(passphrase: bytes, account: migratedAccount), unlocked.path == .vault else {
                throw Failure.unexpectedOutcome("the migrated account did not unlock through the vault")
            }
            unlocked.keys.wipe()
        }
        let legacyUnlock = try median(runs) {
            guard case .unlocked(let unlocked) = try PassphraseUnlock.unlock(passphrase: bytes, account: unmigratedAccount), unlocked.path == .legacy else {
                throw Failure.unexpectedOutcome("the unmigrated account did not unlock through the legacy path")
            }
            unlocked.keys.wipe()
            unlocked.followUp.wipe()
        }
        let wrong = PassphraseBytes("not the fake timing passphrase")
        defer { wrong.wipe() }
        let wrongPassphrase = try median(runs) {
            guard case .wrongPassphrase = try PassphraseUnlock.unlock(passphrase: wrong, account: migratedAccount) else {
                throw Failure.unexpectedOutcome("a wrong passphrase unlocked")
            }
        }

        return Report(
            machine: machine,
            operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString,
            runs: runs,
            oneDerivationMilliseconds: derive,
            vaultUnlockMilliseconds: vaultUnlock,
            legacyUnlockMilliseconds: legacyUnlock,
            wrongPassphraseMilliseconds: wrongPassphrase
        )
    }

    /// Median wall time in whole milliseconds.
    private static func median(_ runs: Int, _ body: () throws -> Void) throws -> Int {
        let clock = ContinuousClock()
        var times: [Duration] = []
        for _ in 0..<max(runs, 1) {
            times.append(try clock.measure(body))
        }
        let middle = times.sorted()[times.count / 2]
        let (seconds, attoseconds) = middle.components
        return Int(seconds) * 1000 + Int(attoseconds / 1_000_000_000_000_000)
    }

    /// `hw.machine`, and `hw.model` where there is one: `arm64/Mac17,16` on a Mac, a
    /// model code such as `iPhone12,1` on a phone.
    private static var machine: String {
        let machine = sysctlString("hw.machine") ?? "unknown"
        guard let model = sysctlString("hw.model"), !model.isEmpty, model != machine else { return machine }
        return "\(machine)/\(model)"
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return nil }
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
}
#endif
