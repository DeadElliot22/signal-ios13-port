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
            guard let derived = PortCompat.masterKey(fromAccountEntropyPool: aep) else {
                throw ProvisioningError.invalidProvisionMessage("invalid accountEntropyPool")
            }
            masterKey = derived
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

    static func parseNewerProvisionFields(_ data: Data) -> NewerProvisionFields {
        let fields = PortCompat.lengthDelimitedFields(data)
        return NewerProvisionFields(
            accountEntropyPool: fields[15].flatMap { String(data: $0, encoding: .utf8) },
            aciBinary: fields[17],
            pniBinary: fields[18]
        )
    }
}

/// PORT: helpers for reading what current Signal clients send to this 7.5 code base.
public enum PortCompat {

    /// Length-delimited fields (wire type 2) in raw protobuf bytes, by field number; the last
    /// occurrence wins. SwiftProtobuf keeps fields a proto doesn't declare as their raw encoding
    /// in `unknownFields`, which is where fields added after 7.5 end up. Malformed input just
    /// ends the walk.
    public static func lengthDelimitedFields(_ data: Data) -> [UInt64: Data] {
        var result = [UInt64: Data]()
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
            switch key & 7 {
            case 0:
                guard varint() != nil else { return result }
            case 1:
                i += 8
            case 5:
                i += 4
            case 2:
                guard let length = varint(), length <= UInt64(bytes.count - i) else { return result }
                result[key >> 3] = Data(bytes[i..<(i + Int(length))])
                i += Int(length)
            default:
                return result
            }
        }
        return result
    }

    /// A UUID from its 16-byte binary form (the *Binary service-id fields); nil for any other length.
    public static func uuid(fromBinary raw: Data) -> UUID? {
        guard raw.count == 16 else { return nil }
        let b = [UInt8](raw)
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                           b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    enum EnvelopeBinaryKind {
        /// Service ID binary (16-byte ACI, or 0x01 + 16-byte PNI) -> service ID string.
        case serviceId
        /// 16-byte UUID -> lowercase UUID string (server GUID).
        case uuid
        /// 16-byte UUID -> plain UUID string, as the old updated_pni field carried it.
        case pni
    }

    /// Current Signal-Server reserved the Envelope string fields source_service_id (11),
    /// destination_service_id (13), server_guid (9) and updated_pni (15) and sends binary
    /// fields 19, 20, 21 and 22 instead. 7.5's proto doesn't declare them, so they land in
    /// unknownFields; this returns them in the string form 7.5 expects.
    static func envelopeBinaryField(
        _ number: UInt64,
        of envelope: SignalServiceProtos_Envelope,
        as kind: EnvelopeBinaryKind
    ) -> String? {
        return binaryField(number, of: envelope, as: kind)
    }

    /// The same for any message: current clients also moved the string ACI / service-id fields
    /// of SyncMessage.Sent, Read, Viewed, Quote, Reaction, BodyRange and others to binary
    /// `*Binary` fields that 7.5 doesn't declare.
    static func binaryField<M: SwiftProtobuf.Message>(
        _ number: UInt64,
        of message: M,
        as kind: EnvelopeBinaryKind
    ) -> String? {
        guard
            !message.unknownFields.data.isEmpty,
            let raw = lengthDelimitedFields(message.unknownFields.data)[number],
            !raw.isEmpty
        else {
            return nil
        }
        switch kind {
        case .serviceId:
            return (try? ServiceId.parseFrom(serviceIdBinary: raw))?.serviceIdString
        case .uuid:
            return uuid(fromBinary: raw)?.uuidString.lowercased()
        case .pni:
            return uuid(fromBinary: raw)?.uuidString
        }
    }

    /// The master key ("SVR key") for an account entropy pool, exactly as libsignal's
    /// AccountEntropyPool::derive_svr_key: HKDF-SHA256 over the 64 ASCII characters, no salt,
    /// info "20240801_SIGNAL_SVR_MASTER_KEY", 32 bytes. Nil if the pool isn't 64 characters.
    public static func masterKey(fromAccountEntropyPool aep: String) -> Data? {
        let aepBytes = Array(aep.utf8)
        guard aepBytes.count == 64 else { return nil }
        return try? Data(hkdf(
            outputLength: 32,
            inputKeyMaterial: aepBytes,
            salt: [],
            info: Array("20240801_SIGNAL_SVR_MASTER_KEY".utf8)
        ))
    }

    /// Storage Service item key when the manifest carries a recordIkm (field 4 of
    /// ManifestRecord, added after 7.5): HKDF-SHA256(recordIkm, no salt,
    /// "20240801_SIGNAL_STORAGE_SERVICE_ITEM_" + raw item id, 32 bytes), as upstream does.
    public static func storageItemKey(recordIkm: Data, identifier: Data) -> Data? {
        return try? Data(hkdf(
            outputLength: 32,
            inputKeyMaterial: [UInt8](recordIkm),
            salt: [],
            info: Array("20240801_SIGNAL_STORAGE_SERVICE_ITEM_".utf8) + [UInt8](identifier)
        ))
    }
}
