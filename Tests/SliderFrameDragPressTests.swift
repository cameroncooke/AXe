import CoreGraphics
import Foundation
import Testing
@testable import AXe

/// The rule that decides whether a lookup at the press point found the slider. The lookup itself is a
/// live read on a simulator; the Sketch end-to-end case exercises it on PencilKit's opacity slider.
@Suite("Slider frame-drag press admission")
struct SliderFrameDragPressTests {
    @Test("A dragged slider's contact goes down only on the slider or a part of it")
    func pressLandsOnSlider() {
        // PencilKit's opacity slider and its knob on an iPad Air (iPadOS 27.3).
        let slider = CGRect(x: 196.5, y: 983.5, width: 238, height: 36)
        let knob = CGRect(x: 198, y: 985.5, width: 32.5, height: 32.5)
        let press = CGPoint(x: 214.5, y: 1001.5)
        func lands(_ hit: CGRect, isSlider: Bool = false, at point: CGPoint = press) -> Bool {
            SliderFrameDragOperation.pressLandsOnSlider(hitFrame: hit, hitIsSlider: isSlider, slider: slider, point: point)
        }
        #expect(lands(knob))
        #expect(lands(slider, isSlider: true))
        // A knob larger than its track, by less than half the slider's thickness each side.
        #expect(lands(CGRect(x: 190, y: 975, width: 50, height: 52)))
        // A row of the window that covers the slider, a sheet of the same app over it, and the page behind it.
        #expect(!lands(CGRect(x: 34, y: 970, width: 618, height: 88)))
        #expect(!lands(CGRect(x: 0, y: 600, width: 820, height: 580)))
        #expect(!lands(CGRect(x: 0, y: 0, width: 820, height: 1180)))
        // An element that only matches the slider's selector, somewhere else or at another size.
        #expect(!lands(CGRect(x: 196.5, y: 983.5, width: 400, height: 36), isSlider: true))
        // A part of the slider that the press point is not in, a point off the slider, and no frame at all.
        #expect(!lands(CGRect(x: 360, y: 985.5, width: 32.5, height: 32.5)))
        #expect(!lands(knob, at: CGPoint(x: 214.5, y: 960)))
        #expect(!lands(CGRect(x: 198, y: 985.5, width: 0, height: 32.5)))
        #expect(!lands(CGRect(x: CGFloat.nan, y: 985.5, width: 32.5, height: 32.5)))
        // A small button that sits on the knob is a control of its own, not a part of the slider.
        let button = CGRect(x: 202, y: 989, width: 24, height: 24)
        #expect(SliderFrameDragOperation.pressLandsOnSlider(hitFrame: button, hitIsSlider: false, hitType: "GenericElement",
                                                            slider: slider, point: press))
        for type in ["Button", "Link", "CheckBox", "TextField", "Slider"] {
            #expect(!SliderFrameDragOperation.pressLandsOnSlider(hitFrame: button, hitIsSlider: false, hitType: type,
                                                                 slider: slider, point: press))
        }
        // A 28 point knob on a track reported 4 points thick.
        let track = CGRect(x: 100, y: 300, width: 200, height: 4)
        #expect(SliderFrameDragOperation.pressLandsOnSlider(hitFrame: CGRect(x: 136, y: 288, width: 28, height: 28), hitIsSlider: false,
                                                            hitType: "Image", slider: track, point: CGPoint(x: 150, y: 302)))
    }
}
