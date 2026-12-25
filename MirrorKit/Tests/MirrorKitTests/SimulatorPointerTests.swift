import CoreGraphics
import MirrorCore
import MirrorSession
import Testing

/// The pointer is what a trackpad on an iPhone Duo moves, and what a Mac's will: every platform
/// sends the Mac the same touches through it.
@MainActor
@Suite("MirrorKit: the simulator's pointer")
struct SimulatorPointerTests {
    private final class Sent {
        var touches: [(kind: UInt8, at: CGPoint)] = []
        var shown: [(at: CGPoint?, pressed: Bool)] = []
    }

    private func pointer(picture: CGSize = CGSize(width: 340, height: 680)) -> (SimulatorPointer, Sent) {
        let pointer = SimulatorPointer()
        let sent = Sent()
        pointer.pictureSize = { picture }
        pointer.send = { kind, point, _ in sent.touches.append((kind, point)) }
        pointer.onChange = { point, pressed in sent.shown.append((point, pressed)) }
        return (pointer, sent)
    }

    @Test("A hidden pointer appears in the middle and travels further than the finger")
    func appearsAndMoves() {
        let (pointer, sent) = pointer()
        pointer.move(by: CGPoint(x: 20, y: 0))
        // 20 points of finger are 34 of pointer, a tenth of a picture 340 wide.
        #expect(abs((pointer.position?.x ?? 0) - 0.6) < 0.0001)
        #expect(pointer.position?.y == 0.5)
        #expect(sent.touches.isEmpty, "Moving alone touches nothing")
    }

    @Test("The pointer stops at the picture's edges")
    func staysOnThePicture() {
        let (pointer, _) = pointer()
        pointer.move(by: CGPoint(x: 5000, y: -5000))
        #expect(pointer.position == CGPoint(x: 1, y: 0))
    }

    @Test("A press is a touch that moves with the pointer until it is released")
    func drags() {
        let (pointer, sent) = pointer()
        pointer.press()
        pointer.move(by: CGPoint(x: 20, y: 0))
        pointer.release()
        #expect(sent.touches.map(\.kind) == [1, 4, 2])
        #expect(sent.touches.first?.at == CGPoint(x: 0.5, y: 0.5))
        #expect(sent.touches.last?.at == pointer.position)
        #expect(sent.shown.last?.pressed == false)
    }

    @Test("A scroll is a swipe from the pointer, which stays where it was")
    func scrolls() {
        let (pointer, sent) = pointer()
        pointer.move(by: .zero)
        pointer.scrollBegan()
        pointer.scroll(by: CGPoint(x: 0, y: -68))
        pointer.scrollEnded()
        #expect(sent.touches.map(\.kind) == [1, 4, 2])
        #expect(abs(sent.touches[1].at.y - 0.4) < 0.0001, "The fingers' travel is the content's, with no gain")
        #expect(pointer.position == CGPoint(x: 0.5, y: 0.5))
    }

    @Test("Hiding the pointer lifts a touch it has down")
    func hidingLifts() {
        let (pointer, sent) = pointer()
        pointer.press()
        pointer.hide()
        #expect(sent.touches.map(\.kind) == [1, 2])
        #expect(pointer.position == nil)
    }

    @Test("A click while a touch is down does nothing")
    func noClickWhilePressed() {
        let (pointer, sent) = pointer()
        pointer.press()
        pointer.click()
        #expect(sent.touches.map(\.kind) == [1])
    }

    @Test("A half-open iPhone Duo rests closed or open, never between")
    func foldRests() {
        #expect(DuoFold.usable(0) == 0)
        #expect(DuoFold.usable(30) == 0)
        #expect(DuoFold.usable(60) == DuoFold.lowestOpen)
        #expect(DuoFold.usable(120) == 120)
        #expect(DuoFold.usable(180) == 180)
    }
}
