import Foundation
import Testing
@testable import YidhanCore

// The letters and backups parts of web-vectors.json (scripts/crypto-vectors.mjs,
// `letterVectors` and `backupVectors`). Every key, passphrase, token and file is fake.

struct LetterVectors: Decodable {
    struct Tag: Decodable {
        let name: String
        let color: String
    }

    struct Letter: Decodable {
        let name: String
        let title: String
        let content: String
        let tags: [Tag]
        let sharedAt: String
        let randomHex: [String]
        let keyHex: String
        let keyFragment: String
        let token: String
        let encryptedPayload: String
        let iv: String
        let encryptionVersion: Int
        let payloadUtf8Hex: String
        let linkWithSlug: String
        let linkWithoutSlug: String
    }

    struct Link: Decodable {
        struct Result: Decodable {
            let token: String
            /// Empty when the web found no key in the fragment.
            let keyHex: String
        }

        let name: String
        let pathname: String
        let hash: String
        let result: Result?
    }

    struct Slug: Decodable {
        let title: String
        let slug: String
    }

    let origin: String
    let encryptionVersion: Int
    let letters: [Letter]
    let links: [Link]
    let slugs: [Slug]

    func letter(_ name: String) -> Letter {
        guard let letter = letters.first(where: { $0.name == name }) else { fatalError("no letter vector named \(name)") }
        return letter
    }

    func link(_ name: String) -> Link {
        guard let link = links.first(where: { $0.name == name }) else { fatalError("no link vector named \(name)") }
        return link
    }
}

extension LetterVectors.Letter {
    var payload: LetterPayload {
        LetterPayload(title: title, content: content, tags: tags.map { LetterTag(name: $0.name, color: $0.color) }, sharedAtText: sharedAt)
    }

    var key: LetterKey { LetterKey(storage: SecureBytes(copying: unhex(keyHex))) }

    var letterToken: LetterToken {
        guard let token = LetterToken(token) else { fatalError("bad token vector") }
        return token
    }

    var encrypted: EncryptedLetter {
        EncryptedLetter(ciphertext: encryptedPayload, iv: iv, version: encryptionVersion)
    }
}

extension LetterVectors.Link {
    /// What follows `#`, as `URLComponents` gives it. Nil when there is no fragment.
    var fragment: String? { hash.isEmpty ? nil : String(hash.dropFirst()) }
}

struct BackupVectors: Decodable {
    struct File: Decodable {
        let name: String
        let passphrase: String
        let passphraseUtf8Hex: String
        let createdAt: String
        let randomHex: [String]
        let payloadUtf8Hex: String
        let fileText: String
    }

    struct WebOutcome: Decodable {
        let opened: Bool
        let payloadUtf8Hex: String?
        let error: String?
        let message: String?
    }

    struct Decomposed: Decodable {
        let passphrase: String
        let file: String
        let web: WebOutcome
    }

    struct ParallelismTwo: Decodable {
        let fileText: String
        let passphrase: String
        let web: WebOutcome
    }

    struct Changed: Decodable {
        let name: String
        let fileText: String
        let passphrase: String
        let web: WebOutcome
    }

    struct SizeLimit: Decodable {
        let maxLength: Int
        let over: WebOutcome
        let at: WebOutcome
    }

    let format: String
    let formatVersion: Int
    let files: [File]
    let decomposedPassphrase: Decomposed
    let parallelismTwo: ParallelismTwo
    let changed: [Changed]
    let sizeLimit: SizeLimit

    func file(_ name: String) -> File {
        guard let file = files.first(where: { $0.name == name }) else { fatalError("no backup vector named \(name)") }
        return file
    }

    func changed(_ name: String) -> Changed {
        guard let entry = changed.first(where: { $0.name == name }) else { fatalError("no changed-backup vector named \(name)") }
        return entry
    }
}

extension BackupVectors.File {
    var fileData: Data { Data(fileText.utf8) }
}

/// Opens a backup and gives the failure, or nil if it opened.
func backupFailure(_ fileData: Data, passphrase: String) -> EncryptedBackup.Failure? {
    do {
        _ = try EncryptedBackup.open(fileData: fileData, passphrase: passphrase)
        return nil
    } catch {
        return error
    }
}
