import CoreGraphics
import Foundation
import Testing
@testable import FBSimulatorControl

/// With no DTUHID service (Xcode 26, #101), only input Indigo can address takes the Indigo fallback.
struct FBSimulatorIndigoFallbackTests {
  private func observation(screenID: UInt32 = FBSimulatorLegacyDisplay.screenID,
                           rotation: FBSimulatorHIDDisplayRotation = .rot0) throws -> FBSimulatorHIDSessionObservation {
    let context = try FBSimulatorHIDDisplayContext(hidTarget: UInt64(screenID),
      nativePixelSize: CGSize(width: 1206, height: 2622), scale: 3, rotation: rotation)
    return try FBSimulatorHIDSessionObservation(simulatorUDID: "indigo-fallback", bootIdentity: "boot",
      screenID: screenID, screenUniqueID: FBSimulatorLegacyDisplay.uuid.uuidString, axDisplayID: screenID,
      displayContext: context, poseRevision: "rigid")
  }

  @Test func singleScreenRuntimeBeforeIOS27TakesIndigo() throws {
    for rotation in FBSimulatorHIDDisplayRotation.allCases {
      #expect(FBSimulatorHIDSession.indigoFallbackApplies(runtimeMajorVersion: 26,
        observation: try observation(rotation: rotation), nativeEdge: .none))
    }
  }

  /// Indigo takes portrait points; a point of a turned interface is turned back as the plain commands
  /// turn it (`OrientationCoordinateMath.translateToPhysical`).
  @Test func turnedPointsReachIndigoInPortraitPoints() throws {
    func context(_ rotation: FBSimulatorHIDDisplayRotation) throws -> FBSimulatorHIDDisplayContext {
      try FBSimulatorHIDDisplayContext(hidTarget: 1, nativePixelSize: CGSize(width: 2064, height: 2752), scale: 2,
                                       rotation: rotation)
    }
    let point = CGPoint(x: 100, y: 50)
    #expect(try FBSimulatorIndigoHIDTransport.portraitPoint(point, context: nil) == point)
    #expect(try FBSimulatorIndigoHIDTransport.portraitPoint(point, context: context(.rot0)) == point)
    #expect(try FBSimulatorIndigoHIDTransport.portraitPoint(point, context: context(.rot90)) == CGPoint(x: 50, y: 1276))
    #expect(try FBSimulatorIndigoHIDTransport.portraitPoint(point, context: context(.rot180)) == CGPoint(x: 932, y: 1326))
    #expect(try FBSimulatorIndigoHIDTransport.portraitPoint(point, context: context(.rot270)) == CGPoint(x: 982, y: 100))
    #expect(throws: FBSimulatorHIDDisplayContextError.self) {
      _ = try FBSimulatorIndigoHIDTransport.portraitPoint(CGPoint(x: 1300, y: 50), context: context(.rot0))
    }
  }

  /// Indigo before any DTUHID attempt: everywhere it applies on Xcode 26, and with DTUHID only on a
  /// single-screen iOS 27 simulator before dtuhidd runs.
  @Test func indigoComesFirstOnlyWhereDTUHIDIsNotThere() throws {
    func first(ships: Bool = true, major: Int = 27, running: Bool = false, rigid: Bool = true,
               edge: FBSimulatorHIDNativeEdge = .none) throws -> Bool {
      FBSimulatorHIDSession.opensIndigoFirst(shipsDTUHID: ships, runtimeMajorVersion: major, isDTUHIDRunning: running,
        isRigid: rigid, observation: try observation(), nativeEdge: edge)
    }
    #expect(try first())
    #expect(try !first(running: true))
    #expect(try !first(rigid: false))
    #expect(try !first(edge: .bottom))
    // iOS 26.5 with Xcode 27 opens DTUHID, which starts dtuhidd, as before.
    #expect(try !first(major: 26))
    #expect(try first(ships: false, major: 26) && !first(ships: false, major: 26, edge: .bottom))
  }

  @Test func anythingIndigoCannotAddressStaysOnDTUHID() throws {
    #expect(!FBSimulatorHIDSession.indigoFallbackApplies(runtimeMajorVersion: 27,
      observation: try observation(), nativeEdge: .none))
    #expect(!FBSimulatorHIDSession.indigoFallbackApplies(runtimeMajorVersion: 26,
      observation: try observation(screenID: 3), nativeEdge: .none))
    #expect(!FBSimulatorHIDSession.indigoFallbackApplies(runtimeMajorVersion: 26,
      observation: try observation(), nativeEdge: .bottom))
  }
}
