import Foundation
import Testing
@testable import LocalAI

struct SealedTests {
    /// Locked by push.py on Home Assistant with the bytes 0 to 31 as the secret.
    let text = "RvOaTSOBD/bX8HkmmWHWWtsfXvWU1Kk46S4EHf86FbTAMmDN+enk+6Dye5yejvGd9q55Sm39CXis5RYzjOticO5KuogHFBEg1HJdSmttoPL/65WR3N4aFFKMw7iV5vuJbHbgPA=="

    @Test func opensWhatHomeAssistantLocked() {
        #expect(Sealed.open(text, with: Data(0..<32)) == Sealed.Words(title: "Férias em Paraty", body: "Vá em março. • Leve casaco"))
    }

    @Test func staysLockedForOthers() {
        #expect(Sealed.open(text, with: Data(1...32)) == nil)
        #expect(Sealed.open("nonsense", with: Data(0..<32)) == nil)
    }
}
