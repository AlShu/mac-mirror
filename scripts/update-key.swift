// Ed25519 key for signing ScreenPeek updates. Run with the Swift interpreter:
//
//   swift scripts/update-key.swift generate > update-public-key.txt   # once, by the maintainer
//   swift scripts/update-key.swift public                             # print the public key again
//   swift scripts/update-key.swift sign dist/ScreenPeek-1.1.0.zip     # base64 signature
//
// The private key lives OUTSIDE the repo, in ~/.config/screenpeek/update_ed25519.key
// (or $SCREENPEEK_UPDATE_KEY). Back it up: lose it and existing installs can no
// longer verify new releases. The public key (update-public-key.txt) is committed;
// a fork generates its own pair and commits its own public key.
import CryptoKit
import Foundation

let home = FileManager.default.homeDirectoryForCurrentUser.path
let keyPath = ProcessInfo.processInfo.environment["SCREENPEEK_UPDATE_KEY"]
    ?? "\(home)/.config/screenpeek/update_ed25519.key"

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func loadKey() -> Curve25519.Signing.PrivateKey {
    guard let text = try? String(contentsOfFile: keyPath, encoding: .utf8),
          let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else {
        fail("No usable private key at \(keyPath). Run: swift scripts/update-key.swift generate")
    }
    return key
}

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "generate":
    if FileManager.default.fileExists(atPath: keyPath) {
        fail("\(keyPath) already exists — refusing to overwrite it. Use `public` to print its public key.")
    }
    let key = Curve25519.Signing.PrivateKey()
    let dir = (keyPath as NSString).deletingLastPathComponent
    do {
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try key.rawRepresentation.base64EncodedString().write(toFile: keyPath, atomically: true, encoding: .utf8)
    } catch {
        fail("Cannot write \(keyPath): \(error)")
    }
    chmod(keyPath, 0o600)
    FileHandle.standardError.write(Data("Private key saved to \(keyPath) — back it up.\n".utf8))
    print(key.publicKey.rawRepresentation.base64EncodedString())

case "public":
    print(loadKey().publicKey.rawRepresentation.base64EncodedString())

case "sign":
    guard args.count == 2, let data = FileManager.default.contents(atPath: args[1]) else {
        fail("usage: swift scripts/update-key.swift sign <file>")
    }
    guard let signature = try? loadKey().signature(for: data) else { fail("Signing failed") }
    print(signature.base64EncodedString())

default:
    fail("usage: swift scripts/update-key.swift generate | public | sign <file>")
}
