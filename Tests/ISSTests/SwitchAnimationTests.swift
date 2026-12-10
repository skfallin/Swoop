@testable import InstantSpaceSwitcher
import XCTest

final class SwitchAnimationTests: XCTestCase {
    func testParseUsesSavedStyleThenFallsBackToSavedSpeed() {
        XCTAssertEqual(SwitchAnimation.parse("zoom", savedSpeed: 40), .zoom)
        XCTAssertEqual(SwitchAnimation.parse(nil, savedSpeed: 40), .native)
        XCTAssertEqual(SwitchAnimation.parse(nil, savedSpeed: 2000), .instant)
        XCTAssertEqual(SwitchAnimation.parse("bogus", savedSpeed: 0), .instant)
    }

    func testSnapshotStylesFallBackToBlurWithoutPermission() {
        XCTAssertEqual(SwitchAnimation.slide.effective(captureGranted: false, reduceMotion: false), .blur)
        XCTAssertEqual(SwitchAnimation.fade.effective(captureGranted: true, reduceMotion: false), .fade)
        XCTAssertEqual(SwitchAnimation.blur.effective(captureGranted: false, reduceMotion: false), .blur)
    }

    func testReduceMotionTurnsSlideAndZoomIntoFade() {
        XCTAssertEqual(SwitchAnimation.slide.effective(captureGranted: true, reduceMotion: true), .fade)
        XCTAssertEqual(SwitchAnimation.zoom.effective(captureGranted: true, reduceMotion: true), .fade)
        XCTAssertEqual(SwitchAnimation.slide.effective(captureGranted: false, reduceMotion: true), .blur)
    }
}
