// Sparkle の EdDSA の秘密鍵（generate_keys -x で書き出したもの、base64）を標準入力から読み、その公開鍵を base64 で出す。
// scripts/package-app.sh が、secret の秘密鍵とアプリに入れる公開鍵が対になっているかを確かめるのに使う。
//   printf '%s' "$AMONHEN_SPARKLE_KEY" | swift scripts/sparkle-public-key.swift
import CryptoKit
import Foundation

let text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
    .trimmingCharacters(in: .whitespacesAndNewlines)
// 新しい鍵は 32 バイトの種、古い鍵は種と公開鍵を並べた 64 バイト。
guard let key = Data(base64Encoded: text), key.count == 32 || key.count == 64,
      let privateKey = try? Curve25519.Signing.PrivateKey(rawRepresentation: key.prefix(32)) else {
    FileHandle.standardError.write(Data("not a Sparkle EdDSA private key\n".utf8))
    exit(1)
}
print(privateKey.publicKey.rawRepresentation.base64EncodedString())
