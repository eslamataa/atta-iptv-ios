import Foundation
import CryptoKit

// Only a public recipient is provided to the runner. The private half stays on Windows.
enum BuildError: Error { case recipient, seal }
let env = ProcessInfo.processInfo.environment
guard let b64 = env["BUILD_RECIPIENT"], let recipient = Data(base64Encoded:b64),
      let commit = env["GITHUB_SHA"], commit.count == 40 else {throw BuildError.recipient}
let remote = try P256.KeyAgreement.PublicKey(x963Representation:recipient)
let source = URL(fileURLWithPath:"ios/BuildOutput/ATTA-iOS-unsigned-device.zip")
let message = try Data(contentsOf:source)
let ephemeral = P256.KeyAgreement.PrivateKey()
let header = ephemeral.publicKey.x963Representation
let salt = Data("ATTA build transfer v1".utf8)
let binding = Data(commit.utf8)
let agreement = try ephemeral.sharedSecretFromKeyAgreement(with:remote)
let key = agreement.hkdfDerivedSymmetricKey(using:SHA256.self,salt:salt,sharedInfo:binding,outputByteCount:32)
let sealed = try AES.GCM.seal(message,using:key,authenticating:binding)
guard let wire = sealed.combined,header.count==65 else {throw BuildError.seal}
try (header+wire).write(to:URL(fileURLWithPath:"ios/BuildOutput/ATTA-iOS.sealed"),options:.atomic)
print("Device build encrypted. SHA-256", SHA256.hash(data:message).map { String(format:"%02x",$0) }.joined())
