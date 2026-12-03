#!/usr/bin/env swift
import CryptoKit
import Foundation
import Darwin

// Local Ed25519 tooling using Apple's CryptoKit. Private bytes never enter stdout.
// Raw Ed25519 archive signatures are compatible with Sparkle's EdDSA verifier.
enum SigningError: Error { case usage, invalidKey, cannotCreateKey, signatureMismatch }
func archiveData(_ path: String) throws -> Data { try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) }
let args = CommandLine.arguments

do {
    switch args.dropFirst().first {
    case "generate" where args.count == 3:
        let key = Curve25519.Signing.PrivateKey()
        let fd = open(args[2], O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw SigningError.cannotCreateKey }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try file.write(contentsOf: key.rawRepresentation)
        try file.synchronize()
        try file.close()
        print(key.publicKey.rawRepresentation.base64EncodedString())
    case "sign" where args.count == 4:
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(contentsOf: URL(fileURLWithPath: args[2])))
        let archive = try archiveData(args[3])
        let signature = try key.signature(for: archive)
        let result: [String: Any] = ["edSignature": signature.base64EncodedString(), "length": archive.count,
                                     "publicKey": key.publicKey.rawRepresentation.base64EncodedString()]
        let json = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
        print(String(decoding: json, as: UTF8.self))
    case "verify" where args.count == 5:
        guard let keyBytes = Data(base64Encoded: args[2]), let signature = Data(base64Encoded: args[3]) else { throw SigningError.invalidKey }
        let key = try Curve25519.Signing.PublicKey(rawRepresentation: keyBytes)
        guard key.isValidSignature(signature, for: try archiveData(args[4])) else { throw SigningError.signatureMismatch }
        print("Archive Ed25519 signature verified")
    default:
        throw SigningError.usage
    }
} catch {
    // No error descriptions containing input data or private key material.
    fputs("Update signing failed. Usage: generate <new-key-file> | sign <key-file> <archive> | verify <public-key> <signature> <archive>\n", stderr)
    exit(1)
}
