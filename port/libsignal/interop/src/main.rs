//! PORT: messages between patched libsignal 0.42 ("old", the iPhone) and current libsignal
//! ("new", current Android/iOS/Desktop) must decrypt in both directions, with SPQR.

use futures::executor::block_on;
use std::time::SystemTime;

const IPHONE: &str = "9d0652a3-dcc3-4d11-975f-74d61598733f";
const CONTACT: &str = "4f2b8c1e-0b7d-4c55-9a51-2d3c1e8f7a60";

struct Old {
    store: old::InMemSignalProtocolStore,
    addr: old::ProtocolAddress,
}
struct New {
    store: new::InMemSignalProtocolStore,
    addr: new::ProtocolAddress,
}

fn old_addr(name: &str, dev: u32) -> old::ProtocolAddress {
    old::ProtocolAddress::new(name.to_owned(), dev.into())
}
fn new_addr(name: &str, dev: u32) -> new::ProtocolAddress {
    new::ProtocolAddress::new(name.to_owned(), new::DeviceId::try_from(dev).unwrap())
}

/// Identity key pair shared or not: linked devices of one account share it.
fn identities(shared: bool) -> (old::IdentityKeyPair, new::IdentityKeyPair) {
    let o = old::IdentityKeyPair::generate(&mut rand08::rngs::OsRng);
    if shared {
        let n = new::IdentityKeyPair::try_from(&o.serialize()[..]).unwrap();
        (o, n)
    } else {
        let n = new::IdentityKeyPair::generate(&mut rand09::rng());
        (o, n)
    }
}

fn new_bundle(n: &mut New) -> new::PreKeyBundle {
    use new::*;
    let mut rng = rand09::rng();
    let store = &mut n.store;
    let ik = block_on(store.get_identity_key_pair()).unwrap();
    let pre = KeyPair::generate(&mut rng);
    let spk = KeyPair::generate(&mut rng);
    let kpk = kem::KeyPair::generate(kem::KeyType::Kyber1024, &mut rng);
    let spk_sig = ik.private_key().calculate_signature(&spk.public_key.serialize(), &mut rng).unwrap();
    let kpk_sig = ik.private_key().calculate_signature(&kpk.public_key.serialize(), &mut rng).unwrap();
    let bundle = PreKeyBundle::new(
        block_on(store.get_local_registration_id()).unwrap(),
        n.addr.device_id(),
        Some((11.into(), pre.public_key)),
        22.into(),
        spk.public_key,
        spk_sig.to_vec(),
        33.into(),
        kpk.public_key.clone(),
        kpk_sig.to_vec(),
        *ik.identity_key(),
    )
    .unwrap();
    block_on(store.save_pre_key(11.into(), &PreKeyRecord::new(11.into(), &pre))).unwrap();
    block_on(store.save_signed_pre_key(
        22.into(),
        &SignedPreKeyRecord::new(22.into(), Timestamp::from_epoch_millis(42), &spk, &spk_sig),
    ))
    .unwrap();
    block_on(store.save_kyber_pre_key(
        33.into(),
        &KyberPreKeyRecord::new(33.into(), Timestamp::from_epoch_millis(43), &kpk, &kpk_sig),
    ))
    .unwrap();
    bundle
}

fn old_bundle(o: &mut Old) -> old::PreKeyBundle {
    use old::*;
    let mut rng = rand08::rngs::OsRng;
    let store = &mut o.store;
    let ik = block_on(store.get_identity_key_pair()).unwrap();
    let pre = KeyPair::generate(&mut rng);
    let spk = KeyPair::generate(&mut rng);
    let kpk = kem::KeyPair::generate(kem::KeyType::Kyber1024);
    let spk_sig = ik.private_key().calculate_signature(&spk.public_key.serialize(), &mut rng).unwrap();
    let kpk_sig = ik.private_key().calculate_signature(&kpk.public_key.serialize(), &mut rng).unwrap();
    let bundle = PreKeyBundle::new(
        block_on(store.get_local_registration_id()).unwrap(),
        o.addr.device_id(),
        Some((11.into(), pre.public_key)),
        22.into(),
        spk.public_key,
        spk_sig.to_vec(),
        *ik.identity_key(),
    )
    .unwrap()
    .with_kyber_pre_key(33.into(), kpk.public_key.clone(), kpk_sig.to_vec());
    block_on(store.save_pre_key(11.into(), &PreKeyRecord::new(11.into(), &pre))).unwrap();
    block_on(store.save_signed_pre_key(22.into(), &SignedPreKeyRecord::new(22.into(), 42, &spk, &spk_sig))).unwrap();
    block_on(store.save_kyber_pre_key(33.into(), &KyberPreKeyRecord::new(33.into(), 43, &kpk, &kpk_sig))).unwrap();
    bundle
}

fn new_to_old_bundle(b: &new::PreKeyBundle) -> old::PreKeyBundle {
    old::PreKeyBundle::new(
        b.registration_id().unwrap(),
        u32::from(b.device_id().unwrap()).into(),
        b.pre_key_id().unwrap().map(|id| {
            (u32::from(id).into(), old::PublicKey::deserialize(&b.pre_key_public().unwrap().unwrap().serialize()).unwrap())
        }),
        u32::from(b.signed_pre_key_id().unwrap()).into(),
        old::PublicKey::deserialize(&b.signed_pre_key_public().unwrap().serialize()).unwrap(),
        b.signed_pre_key_signature().unwrap().to_vec(),
        old::IdentityKey::decode(&b.identity_key().unwrap().serialize()).unwrap(),
    )
    .unwrap()
    .with_kyber_pre_key(
        u32::from(b.kyber_pre_key_id().unwrap()).into(),
        old::kem::PublicKey::deserialize(&b.kyber_pre_key_public().unwrap().serialize()).unwrap(),
        b.kyber_pre_key_signature().unwrap().to_vec(),
    )
}

fn old_to_new_bundle(b: &old::PreKeyBundle) -> new::PreKeyBundle {
    new::PreKeyBundle::new(
        b.registration_id().unwrap(),
        new::DeviceId::try_from(u32::from(b.device_id().unwrap())).unwrap(),
        b.pre_key_id().unwrap().map(|id| {
            (u32::from(id).into(), new::PublicKey::deserialize(&b.pre_key_public().unwrap().unwrap().serialize()).unwrap())
        }),
        u32::from(b.signed_pre_key_id().unwrap()).into(),
        new::PublicKey::deserialize(&b.signed_pre_key_public().unwrap().serialize()).unwrap(),
        b.signed_pre_key_signature().unwrap().to_vec(),
        u32::from(b.kyber_pre_key_id().unwrap().unwrap()).into(),
        new::kem::PublicKey::deserialize(&b.kyber_pre_key_public().unwrap().unwrap().serialize()).unwrap(),
        b.kyber_pre_key_signature().unwrap().unwrap().to_vec(),
        new::IdentityKey::decode(&b.identity_key().unwrap().serialize()).unwrap(),
    )
    .unwrap()
}

/// (is_prekey_message, bytes)
type Wire = (bool, Vec<u8>);

fn old_send(o: &mut Old, to: &old::ProtocolAddress, text: &str) -> Wire {
    let ct = block_on(old::message_encrypt(
        text.as_bytes(), to, &mut o.store.session_store, &mut o.store.identity_store, SystemTime::now(),
    ))
    .unwrap();
    (ct.message_type() == old::CiphertextMessageType::PreKey, ct.serialize().to_vec())
}

fn new_send(n: &mut New, to: &new::ProtocolAddress, text: &str) -> Wire {
    let ct = block_on(new::message_encrypt(
        text.as_bytes(), to, &n.addr, &mut n.store.session_store, &mut n.store.identity_store,
        SystemTime::now(), &mut rand09::rng(),
    ))
    .unwrap();
    (ct.message_type() == new::CiphertextMessageType::PreKey, ct.serialize().to_vec())
}

fn old_recv(o: &mut Old, from: &old::ProtocolAddress, w: &Wire) -> String {
    let ct = if w.0 {
        old::CiphertextMessage::PreKeySignalMessage(old::PreKeySignalMessage::try_from(&w.1[..]).unwrap())
    } else {
        old::CiphertextMessage::SignalMessage(old::SignalMessage::try_from(&w.1[..]).unwrap())
    };
    let s = &mut o.store;
    let pt = block_on(old::message_decrypt(
        &ct, from, &mut s.session_store, &mut s.identity_store, &mut s.pre_key_store,
        &s.signed_pre_key_store, &mut s.kyber_pre_key_store, &mut rand08::rngs::OsRng,
    ))
    .unwrap_or_else(|e| panic!("old (iPhone) failed to decrypt from new: {e}"));
    String::from_utf8(pt).unwrap()
}

fn new_recv(n: &mut New, from: &new::ProtocolAddress, w: &Wire) -> String {
    let ct = if w.0 {
        new::CiphertextMessage::PreKeySignalMessage(new::PreKeySignalMessage::try_from(&w.1[..]).unwrap())
    } else {
        new::CiphertextMessage::SignalMessage(new::SignalMessage::try_from(&w.1[..]).unwrap())
    };
    let s = &mut n.store;
    let pt = block_on(new::message_decrypt(
        &ct, from, &n.addr, &mut s.session_store, &mut s.identity_store, &mut s.pre_key_store,
        &s.signed_pre_key_store, &mut s.kyber_pre_key_store, &mut rand09::rng(),
    ))
    .unwrap_or_else(|e| panic!("new (current Signal) failed to decrypt from old: {e}"));
    String::from_utf8(pt).unwrap()
}

fn setup(same_account: bool) -> (Old, New) {
    let (oik, nik) = identities(same_account);
    let new_name = if same_account { IPHONE } else { CONTACT };
    let o = Old {
        store: old::InMemSignalProtocolStore::new(oik, 1234).unwrap(),
        addr: old_addr(IPHONE, 5),
    };
    let n = New {
        store: new::InMemSignalProtocolStore::new(nik, 5678).unwrap(),
        addr: new_addr(new_name, 1),
    };
    (o, n)
}

/// Long conversation with bursts and out-of-order delivery in both directions.
fn converse(o: &mut Old, n: &mut New, label: &str) {
    let o_to_n = old_addr(&n.addr.name().to_owned(), u32::from(n.addr.device_id()));
    let n_to_o = new_addr(o.addr.name(), u32::from(o.addr.device_id()));
    for round in 0..120 {
        // old sends a burst of 1..4, delivered out of order (last first).
        let k = 1 + round % 4;
        let burst: Vec<(String, Wire)> = (0..k)
            .map(|i| { let t = format!("{label} old->new r{round} m{i}"); let w = old_send(o, &o_to_n, &t); (t, w) })
            .collect();
        for (t, w) in burst.iter().rev() {
            assert_eq!(&new_recv(n, &n_to_o, w), t);
        }
        // new replies with a burst, delivered in order except the first is held back.
        let k = 1 + (round * 7) % 3;
        let burst: Vec<(String, Wire)> = (0..k)
            .map(|i| { let t = format!("{label} new->old r{round} m{i}"); let w = new_send(n, &n_to_o, &t); (t, w) })
            .collect();
        for (t, w) in burst.iter().skip(1).chain(burst.iter().take(1)) {
            assert_eq!(&old_recv(o, &o_to_n, w), t);
        }
    }
    println!("{label}: 120 rounds OK");
}

fn main() {
    for same_account in [true, false] {
        let who = if same_account { "own-account device" } else { "contact" };

        // Current Signal publishes keys; the iPhone starts the session (sending to someone).
        let (mut o, mut n) = setup(same_account);
        let b = new_to_old_bundle(&new_bundle(&mut n));
        let n_addr_for_old = old_addr(&n.addr.name().to_owned(), u32::from(n.addr.device_id()));
        block_on(old::process_prekey_bundle(
            &n_addr_for_old, &mut o.store.session_store, &mut o.store.identity_store, &b,
            SystemTime::now(), &mut rand08::rngs::OsRng,
        ))
        .unwrap();
        converse(&mut o, &mut n, &format!("iPhone initiates to {who}"));

        // The iPhone publishes keys; current Signal starts the session (someone messages it).
        let (mut o, mut n) = setup(same_account);
        let b = old_to_new_bundle(&old_bundle(&mut o));
        let o_addr_for_new = new_addr(o.addr.name(), u32::from(o.addr.device_id()));
        block_on(new::process_prekey_bundle(
            &o_addr_for_new, &n.addr, &mut n.store.session_store, &mut n.store.identity_store, &b,
            SystemTime::now(), &mut rand09::rng(),
        ))
        .unwrap();
        // new speaks first here.
        let o_to_n = old_addr(&n.addr.name().to_owned(), u32::from(n.addr.device_id()));
        let w = new_send(&mut n, &o_addr_for_new, "hello iPhone");
        assert_eq!(old_recv(&mut o, &o_to_n, &w), "hello iPhone");
        converse(&mut o, &mut n, &format!("{who} initiates to iPhone"));
    }
    println!("SPQR interop: all scenarios passed");
}
