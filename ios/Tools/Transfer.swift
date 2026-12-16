import Foundation
import CryptoKit

// Only a public recipient is provided to the runner. The private half stays on Windows.
enum BuildError: Error { case recipient, seal }
let env = ProcessInfo.processInfo.environment
guard let b64 = env["BUILD_RECIPIENT"], let recipient = Data(base64Encoded:b64),
      let commit = env["GITHUB_SHA"], commit.count == 40 else {throw BuildError.recipient}
let remote = try P256.KeyAgreement.PublicKey(x963Representation:recipient)
func encrypt(_ input: String, _ output: String, purpose: String) throws {
    let root = URL(fileURLWithPath:"ios/BuildOutput", isDirectory:true)
    let message = try Data(contentsOf:root.appendingPathComponent(input))
    let ephemeral = P256.KeyAgreement.PrivateKey()
    let header = ephemeral.publicKey.x963Representation
    let salt = Data(purpose.utf8)
    let binding = Data(commit.utf8)
    let agreement = try ephemeral.sharedSecretFromKeyAgreement(with:remote)
    let key = agreement.hkdfDerivedSymmetricKey(using:SHA256.self,salt:salt,sharedInfo:binding,outputByteCount:32)
    let sealed = try AES.GCM.seal(message,using:key,authenticating:binding)
    guard let wire = sealed.combined,header.count==65 else {throw BuildError.seal}
    try (header+wire).write(to:root.appendingPathComponent(output),options:.atomic)
    print("Encrypted",input,"SHA-256",SHA256.hash(data:message).map { String(format:"%02x",$0) }.joined())
}
try encrypt("ATTA-iOS-unsigned-device.zip","ATTA-iOS.sealed",purpose:"ATTA build transfer v1")
if env["ATTA_GUEST_FRAMES"] == "1" {
    try encrypt("Guest-frames.zip","Guest-frames.sealed",purpose:"ATTA guest frames v1")
}
