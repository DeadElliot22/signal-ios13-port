//
// Copyright 2019 Signal Messenger, LLC
// SPDX-License-Identifier: AGPL-3.0-only
//

import CommonCrypto
import Foundation
import LibSignalClient
import SwiftProtobuf

public struct ProvisionMessage {
    public let aci: Aci?
    public let phoneNumber: String
    public let pni: Pni?
    public let aciIdentityKeyPair: ECKeyPair
    public let pniIdentityKeyPair: ECKeyPair
    public let profileKey: OWSAES256Key
    public let masterKey: Data
    public let areReadReceiptsEnabled: Bool?
    public let primaryUserAgent: String?
    public let provisioningCode: String
    public let provisioningVersion: UInt32?
}

public enum ProvisioningError: Error {
    case invalidProvisionMessage(_ description: String)
}

public class ProvisioningCipher {

    public var secondaryDevicePublicKey: PublicKey {
        return secondaryDeviceKeyPair.publicKey
    }

    let secondaryDeviceKeyPair: IdentityKeyPair
    init(secondaryDeviceKeyPair: IdentityKeyPair) {
        self.secondaryDeviceKeyPair = secondaryDeviceKeyPair
    }

    public class func generate() -> ProvisioningCipher {
        return ProvisioningCipher(secondaryDeviceKeyPair: IdentityKeyPair.generate())
    }

    internal class var messageInfo: String {
        return "TextSecure Provisioning Message"
    }

    // MARK: 

    public func decrypt(envelope: ProvisioningProtoProvisionEnvelope) throws -> ProvisionMessage {
        let primaryDeviceEphemeralPublicKey = try PublicKey(envelope.publicKey)
        let bytes = [UInt8](envelope.body)

        let versionLength = 1
        let ivLength = 16
        let macLength = 32
        let provisionMessageLength = bytes.count - versionLength - ivLength - macLength
        guard provisionMessageLength > 0 else {
            throw ProvisioningError.invalidProvisionMessage("provisioning message too short.")
        }

        let version = bytes[0]
        guard version == 1 else {
            throw ProvisioningError.invalidProvisionMessage("Unexpected version on provisioning message: \(bytes[0])")
        }

        let iv = Array(bytes[1..<17])
        let theirMac = bytes.suffix(32)
        let messageToAuthenticate = bytes[0..<(bytes.count - 32)]
        let ciphertext = Array(bytes[17..<(bytes.count - 32)])

        let agreement = secondaryDeviceKeyPair.privateKey.keyAgreement(
            with: primaryDeviceEphemeralPublicKey)

        let keyBytes = try Self.messageInfo.utf8.withContiguousStorageIfAvailable {
            try hkdf(outputLength: 64, inputKeyMaterial: agreement, salt: [], info: $0)
        }!

        let cipherKey = Array(keyBytes[0..<32])
        let macKey = keyBytes[32..<64]

        guard let ourHMAC = Cryptography.computeSHA256HMAC(Data(messageToAuthenticate), key: Data(macKey)) else {
            throw OWSAssertionError("ourHMAC was unexpectedly nil")
        }

        guard ourHMAC.ows_constantTimeIsEqual(to: Data(theirMac)) else {
            throw ProvisioningError.invalidProvisionMessage("mac mismatch")
        }

        var bytesDecrypted: size_t = 0
        var plaintextBuffer: [UInt8] = [UInt8].init(repeating: 0, count: ciphertext.count + kCCBlockSizeAES128)
        let cryptStatus = CCCrypt(CCOperation(kCCDecrypt),
                                  CCAlgorithm(kCCAlgorithmAES128),
                                  CCOptions(kCCOptionPKCS7Padding),
                                  cipherKey,
                                  cipherKey.count,
                                  iv,
                                  ciphertext,
                                  ciphertext.count,
                                  &plaintextBuffer,
                                  plaintextBuffer.count,
                                  &bytesDecrypted)

        guard cryptStatus == kCCSuccess else {
            throw OWSAssertionError("failure with cryptStatus: \(cryptStatus)")
        }

        let plaintext = Data(plaintextBuffer.prefix(upTo: bytesDecrypted))
        let proto = try ProvisioningProtoProvisionMessage(serializedData: plaintext)

        let aciIdentityKeyPair = try IdentityKeyPair(publicKey: PublicKey(proto.aciIdentityKeyPublic),
                                                     privateKey: PrivateKey(proto.aciIdentityKeyPrivate))
        let pniIdentityKeyPair = try IdentityKeyPair(publicKey: PublicKey(proto.pniIdentityKeyPublic),
                                                     privateKey: PrivateKey(proto.pniIdentityKeyPrivate))

        guard let profileKey = OWSAES256Key(data: proto.profileKey) else {
            throw ProvisioningError.invalidProvisionMessage("invalid profileKey - count: \(proto.profileKey.count)")
        }
        let areReadReceiptsEnabled = proto.hasReadReceipts ? proto.readReceipts : nil
        let primaryUserAgent = proto.hasUserAgent ? proto.userAgent : nil
        let provisioningCode = proto.provisioningCode
        let provisioningVersion = proto.hasProvisioningVersion ? proto.provisioningVersion : nil

        guard let phoneNumber = proto.number, phoneNumber.count > 1 else {
            throw ProvisioningError.invalidProvisionMessage("missing number from provisioning message")
        }

        // PORT: primaries from late 2024 on no longer send masterKey (13) or the string aci/pni
        // (8/10). They send accountEntropyPool (15, string) and aciBinary/pniBinary (17/18,
        // 16-byte UUIDs). This 7.5 proto doesn't know those fields, so they arrive as unknown
        // fields; read them from the raw wire bytes.
        let newerFields = ProvisioningCipher.parseNewerProvisionFields(proto.unknownFields?.data ?? Data())

        let aci: Aci? = try {
            if !proto.hasAci, let raw = newerFields.aciBinary {
                guard raw.count == 16 else {
                    throw ProvisioningError.invalidProvisionMessage("invalid aciBinary from provisioning message")
                }
                return Aci(fromUUID: ProvisioningCipher.uuid(raw))
            }
            guard proto.hasAci, let aciString = proto.aci else { return nil }
            guard let aci = Aci.parseFrom(aciString: aciString) else {
                throw ProvisioningError.invalidProvisionMessage("invalid ACI from provisioning message")
            }
            return aci
        }()

        let pni: Pni? = try {
            if !proto.hasPni, let raw = newerFields.pniBinary {
                guard raw.count == 16 else {
                    throw ProvisioningError.invalidProvisionMessage("invalid pniBinary from provisioning message")
                }
                return Pni(fromUUID: ProvisioningCipher.uuid(raw))
            }
            guard proto.hasPni, let pniString = proto.pni else { return nil }
            guard let pni = Pni.parseFrom(ambiguousString: pniString) else {
                throw ProvisioningError.invalidProvisionMessage("invalid PNI from provisioning message")
            }
            return pni
        }()

        let masterKey: Data
        if let legacyMasterKey = proto.masterKey {
            masterKey = legacyMasterKey
        } else if let aep = newerFields.accountEntropyPool {
            // Same derivation as libsignal AccountEntropyPool::derive_svr_key: HKDF-SHA256 over
            // the 64 ASCII characters, no salt, fixed info, 32 bytes. Clients call it the master key.
            let aepBytes = Array(aep.utf8)
            guard aepBytes.count == 64 else {
                throw ProvisioningError.invalidProvisionMessage("invalid accountEntropyPool length \(aepBytes.count)")
            }
            masterKey = Data(try hkdf(
                outputLength: 32,
                inputKeyMaterial: aepBytes,
                salt: [],
                info: Array("20240801_SIGNAL_SVR_MASTER_KEY".utf8)
            ))
        } else {
            throw ProvisioningError.invalidProvisionMessage("missing master key from provisioning message")
        }

        return ProvisionMessage(
            aci: aci,
            phoneNumber: phoneNumber,
            pni: pni,
            aciIdentityKeyPair: ECKeyPair(aciIdentityKeyPair),
            pniIdentityKeyPair: ECKeyPair(pniIdentityKeyPair),
            profileKey: profileKey,
            masterKey: masterKey,
            areReadReceiptsEnabled: areReadReceiptsEnabled,
            primaryUserAgent: primaryUserAgent,
            provisioningCode: provisioningCode,
            provisioningVersion: provisioningVersion
        )
    }

    // MARK: - PORT: fields this 7.5 proto predates

    struct NewerProvisionFields {
        var accountEntropyPool: String?
        var aciBinary: Data?
        var pniBinary: Data?
    }

    static func uuid(_ raw: Data) -> UUID {
        let b = [UInt8](raw)
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                           b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    /// Walks protobuf wire data (SwiftProtobuf keeps unknown fields as their raw encoding) and
    /// picks out fields 15, 17 and 18. Anything malformed just ends the walk.
    static func parseNewerProvisionFields(_ data: Data) -> NewerProvisionFields {
        var result = NewerProvisionFields()
        let bytes = [UInt8](data)
        var i = 0

        func varint() -> UInt64? {
            var value: UInt64 = 0
            var shift: UInt64 = 0
            while i < bytes.count, shift < 64 {
                let byte = bytes[i]
                i += 1
                value |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { return value }
                shift += 7
            }
            return nil
        }

        while i < bytes.count {
            guard let key = varint() else { break }
            let field = key >> 3
            switch key & 7 {
            case 0:
                guard varint() != nil else { return result }
            case 1:
                i += 8
            case 5:
                i += 4
            case 2:
                guard let length = varint(), length <= UInt64(bytes.count - i) else { return result }
                let value = Data(bytes[i..<(i + Int(length))])
                i += Int(length)
                switch field {
                case 15: result.accountEntropyPool = String(data: value, encoding: .utf8)
                case 17: result.aciBinary = value
                case 18: result.pniBinary = value
                default: break
                }
            default:
                return result
            }
        }
        return result
    }
}
