import CoreGraphics
import FBSimulatorControl
import Foundation
import Testing
@testable import AXe

@Suite("Slider pixel grid")
struct SliderPixelGridTests {
    @Test("A frame placed from a pane's corner is put back on the pixel boundary it is a rounding error from")
    func snapsRoundingErrors() {
        // The right half of an iPhone Duo's split view: the app's 24 plus a pane corner of 482.33333333333337.
        let placed: CGFloat = 482.33333333333337 + 24
        let boundary: CGFloat = 1519.0 / 3
        #expect(placed != boundary)
        #expect(SliderPixelGrid.snapped(placed, scale: 3) == boundary)
        // A coordinate between two pixels is left where it is.
        #expect(SliderPixelGrid.snapped(100.2, scale: 3) == 100.2)
        #expect(SliderPixelGrid.snapped(24, scale: 2) == 24)

        let frame = SliderPixelGrid.snapped(CGRect(x: placed, y: 436, width: 337, height: 34), scale: 3)
        #expect(frame.minX == boundary && frame.minY == 436)
        #expect(abs(frame.maxX - 2530.0 / 3) < 1e-9 && frame.height == 34)
        // The first pixel of the frame is inside it, which it was not before.
        #expect(frame.contains(CGPoint(x: boundary, y: 453)))
        #expect(!CGRect(x: placed, y: 436, width: 337, height: 34).contains(CGPoint(x: boundary, y: 453)))
    }

    @Test("The first pixel boundary at or after a coordinate ignores a rounding error")
    func boundaries() {
        #expect(SliderPixelGrid.boundary(atOrAfter: 482.33333333333337 + 24, scale: 3) == 1519)
        #expect(SliderPixelGrid.boundary(atOrAfter: 1519.0 / 3, scale: 3) == 1519)
        #expect(SliderPixelGrid.boundary(atOrAfter: 506.4, scale: 3) == 1520)
        #expect(SliderPixelGrid.boundary(atOrAfter: 24, scale: 2) == 48)
    }

    @Test("The tolerance is 0.07 % of the range, or half a pixel's worth of value on a short slider")
    func tolerance() throws {
        let domain = try FBSimulatorSliderDomain(minimum: 0, maximum: 100)
        // The Playground's slider on an iPhone Duo: 334 points at 3 pixels to a point.
        #expect(SliderPixelGrid.tolerance(domain: domain, width: 334, scale: 3) == domain.tolerance)
        // In a tiled iPad window: 357 points at 2, so values are 100/714 apart and 75 is 0.07003 from each neighbour.
        let short = SliderPixelGrid.tolerance(domain: domain, width: 357, scale: 2)
        #expect(short > 0.07003 && short < 0.072)
        #expect(abs(74.92997 - 75) <= short && abs(75.07003 - 75) <= short)
        // Never more than a pixel: the value two pixels away is not accepted.
        #expect(abs(74.7899 - 75) > short)
        let unit = try FBSimulatorSliderDomain(minimum: 0, maximum: 1)
        #expect(abs(SliderPixelGrid.tolerance(domain: unit, width: 100, scale: 2) - 0.51 / 200) < 1e-12)
        #expect(SliderPixelGrid.tolerance(domain: domain, width: 0, scale: 3) == domain.tolerance)
    }

    @Test("A slider's value in the tree is read as a fraction of its range")
    func treeValues() {
        #expect(SliderFrameDragOperation.fraction(of: .string("80%")) == 0.8)
        #expect(SliderFrameDragOperation.fraction(of: .number(0.25)) == 0.25)
        #expect(SliderFrameDragOperation.fraction(of: .number(62)) == 0.62)
        #expect(SliderFrameDragOperation.fraction(of: .string("Loud")) == nil)
        #expect(SliderFrameDragOperation.fraction(of: .null) == nil)
        #expect(SliderFrameDragOperation.fraction(of: nil) == nil)
    }

    @Test("The slider receipt keeps the route that set the value across the broker's reply")
    func receiptKeepsItsRoute() throws {
        let receipt = SelectedSliderValueResult(phase: "frameDrag", outcome: "reached", reason: nil,
            delivery: "enqueuedAndDrained", requestedPercent: 40, initialValue: 80, finalValue: 40, nativeTarget: 40,
            domainMinimum: 0, domainMaximum: 100, tolerance: 0.5, moves: 20, pickupReadPhases: 0, elapsedSeconds: 3,
            nativeReadDiagnostic: nil)
        let decoded = try JSONDecoder().decode(SelectedSliderValueResult.self, from: JSONEncoder().encode(receipt))
        #expect(decoded.phase == "frameDrag" && decoded.finalValue == 40 && decoded.tolerance == 0.5 && !decoded.replayed)
        // A reply that names no route is the native one.
        let unnamed = Data(#"{"outcome":"reached","delivery":"enqueuedAndDrained","requestedPercent":25,"moves":3,"pickupReadPhases":6,"elapsedSeconds":9,"replayed":false}"#.utf8)
        let native = try JSONDecoder().decode(SelectedSliderValueResult.self, from: unnamed)
        #expect(native.phase == "physicalOwnedValue" && native.reason == nil && native.initialValue == nil)
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(native)) as? [String: Any])
        #expect(object["phase"] as? String == "physicalOwnedValue" && object["replayed"] as? Bool == false && object["reason"] == nil)
    }
}
