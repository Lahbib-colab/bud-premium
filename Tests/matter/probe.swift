import Foundation
import Matter
import Security

// Sonde : Matter.framework d'Apple accepte-t-il qu'une app tierce, non
// signée par Apple, crée son propre réseau Matter et appaire un appareil
// par le réseau IP (code manuel) ?
setvbuf(stdout, nil, _IONBF, 0)

final class Store: NSObject, MTRStorage {
    var d: [String: Data] = [:]
    func storageData(forKey key: String) -> Data? { d[key] }
    func setStorageData(_ value: Data, forKey key: String) -> Bool { d[key] = value; return true }
    func removeStorageData(forKey key: String) -> Bool { d[key] = nil; return true }
}

final class Keys: NSObject, MTRKeypair {
    let priv: SecKey
    let pub: SecKey
    override init() {
        priv = SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
                                      kSecAttrKeySizeInBits: 256] as CFDictionary, nil)!
        pub = SecKeyCopyPublicKey(priv)!
    }
    func publicKey() -> Unmanaged<SecKey> { Unmanaged.passUnretained(pub) }
    func signMessageECDSA_DER(_ message: Data) -> Data {
        SecKeyCreateSignature(priv, .ecdsaSignatureMessageX962SHA256, message as CFData, nil)! as Data
    }
}

final class Delegate: NSObject, MTRDeviceControllerDelegate, MTRDeviceAttestationDelegate {
    var done = DispatchSemaphore(value: 0)
    var ok = false
    func controller(_ controller: MTRDeviceController, statusUpdate status: MTRCommissioningStatus) {
        print("statut", status.rawValue)
    }
    func controller(_ controller: MTRDeviceController, commissioningSessionEstablishmentDone error: Error?) {
        print("PASE :", error.map { "\($0)" } ?? "ok")
        if let e = error { print("échec PASE", e); done.signal(); return }
        let p = MTRCommissioningParameters()
        p.deviceAttestationDelegate = self
        do { try controller.commissionNode(withID: 1, commissioningParams: p) } catch { print("commissionNode", error); done.signal() }
    }
    func controller(_ controller: MTRDeviceController, commissioningComplete error: Error?) {
        print("commissioning :", error.map { "\($0)" } ?? "ok")
        ok = error == nil
        done.signal()
    }
    func deviceAttestationCompleted(for controller: MTRDeviceController, opaqueDeviceHandle: UnsafeMutableRawPointer,
                                    attestationDeviceInfo: MTRDeviceAttestationDeviceInfo, error: Error?) {
        print("attestation :", error.map { "\($0)" } ?? "ok")
        do { try controller.continueCommissioningDevice(opaqueDeviceHandle, ignoreAttestationFailure: true) } catch { print("continue", error) }
    }
}

let factory = MTRDeviceControllerFactory.sharedInstance()
do { try factory.start(MTRDeviceControllerFactoryParams(storage: Store())) } catch { print("✕ démarrage de la fabrique :", error); exit(1) }
print("✓ fabrique démarrée")
let keys = Keys()
let params = MTRDeviceControllerStartupParams(ipk: Data((0..<16).map { _ in UInt8.random(in: 0...255) }), fabricID: 1, nocSigner: keys)
params.vendorID = 0xFFF1
let controller: MTRDeviceController
do { controller = try factory.createController(onNewFabric: params) } catch { print("✕ contrôleur :", error); exit(1) }
print("✓ contrôleur créé, nœud", controller.controllerNodeID ?? -1)
let del = Delegate()
controller.setDeviceControllerDelegate(del, queue: DispatchQueue(label: "d"))
do {
    let payload = try MTRSetupPayload(onboardingPayload: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "34970112332")
    try controller.setupCommissioningSession(with: payload, newNodeID: 1)
} catch { print("✕ session :", error); exit(1) }
_ = del.done.wait(timeout: .now() + 120)
print(del.ok ? "✓ APPAIRÉ" : "✕ non appairé")
if del.ok {
    let dev = MTRBaseDevice(nodeID: 1, controller: controller)
    let onoff = MTRBaseClusterOnOff(device: dev, endpointID: 1, queue: .main)
    let s = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        onoff.toggle { e in print("toggle :", e.map { "\($0)" } ?? "ok"); s.signal() }
    }
    _ = s.wait(timeout: .now() + 30)
}
exit(0)
