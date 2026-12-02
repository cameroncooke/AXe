/*
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

import CoreGraphics
import Foundation

/// The application one selected or agent operation reads and acts on, and where it is on screen.
///
/// Such an operation is bound to one process: every read asks for the frontmost application and
/// requires that process, and every frame is taken to be a place on the display. In an iPhone Duo's
/// split view neither holds for the app in the right half. The frontmost application is the left
/// half's, and each app reports frames from its own half's corner (see `FBAXSplitView`). So an
/// operation carries this record for as long as it runs. A request for the frontmost application made
/// under it answers with the bound application when that one is on screen, in either half, and the
/// bound application's frames are moved to where its half is as they are read.
///
/// With no process given, the record binds the frontmost application at the first request.
public final class FBAXBoundApplication: @unchecked Sendable {
  /// The record of the operation that is running, set with `$current.withValue` around the whole of it.
  @TaskLocal public static var current: FBAXBoundApplication?

  /// One application on screen in split view.
  public struct OnScreen: Equatable, Sendable {
    public let pid: Int32
    /// The half's rectangle on the display, in interface coordinates.
    public let pane: CGRect
    public let isLeading: Bool
    /// The application's name, or nil when it gave none.
    public let name: String?
    /// True for a half that shows the home screen, whose process is SpringBoard.
    public let isHomeScreen: Bool
  }

  private let lock = NSLock()
  private var boundPID: Int32?
  private var origin: CGPoint = .zero
  private var display: CGSize = .zero
  private var resolved = false
  private var applications: [OnScreen] = []
  private var names: [Int32: String?] = [:]
  private var windowsChecked = false
  private var cards: [FBAXSplitView.WindowCard]?
  private var staleWindows: Set<FBSimulatorAXNativeIdentity> = []

  /// A record bound to `pid`, or with none to the application that is frontmost at the first read.
  public init(pid: Int32?) { boundPID = pid.flatMap { $0 > 0 ? $0 : nil } }

  var pid: Int32? { lock.withLock { boundPID } }
  var isResolved: Bool { lock.withLock { resolved } }
  /// The halves split view showed at the operation's last request for the frontmost application, the
  /// left one first; empty with no split view, and nil before any such request.
  public var splitView: [OnScreen]? { lock.withLock { resolved ? applications : nil } }

  /// An application's name, read once in an operation.
  func name(of pid: Int32, read: () -> String?) -> String? {
    if let known = lock.withLock({ names[pid] }) { return known }
    let name = read()
    lock.withLock { names[pid] = .some(name) }
    return name
  }

  /// SpringBoard's scene cards on an iPad, read once in an operation.
  func windowCards(read: () -> [FBAXSplitView.WindowCard]) -> [FBAXSplitView.WindowCard] {
    if let known = lock.withLock({ cards }) { return known }
    let found = read()
    lock.withLock { cards = found }
    return found
  }

  /// Binds the frontmost application when none was given. Returns the bound process.
  func bind(frontmost pid: Int32) -> Int32 {
    lock.withLock {
      if boundPID == nil, pid > 0 { boundPID = pid }
      return boundPID ?? pid
    }
  }

  /// What the last request for the frontmost application found.
  func place(at origin: CGPoint, display: CGSize, applications: [OnScreen]) {
    lock.withLock {
      self.origin = origin
      self.display = display
      self.applications = applications
      resolved = true
    }
  }

  /// True the first time it is asked: the bound application's windows are checked once in an operation.
  func beginWindowCheck() -> Bool {
    lock.withLock {
      defer { windowsChecked = true }
      return !windowsChecked
    }
  }

  /// Windows of the bound application that nothing on screen belongs to.
  func leaveOut(windows: Set<FBSimulatorAXNativeIdentity>) { lock.withLock { staleWindows = windows } }

  /// `children` without the bound application's windows that nothing on screen belongs to.
  static func live<Element>(_ children: [Element], identity: (Element) -> FBSimulatorAXNativeIdentity?) -> [Element] {
    guard let current else { return children }
    let stale = current.lock.withLock { current.staleWindows }
    guard !stale.isEmpty else { return children }
    return children.filter { child in identity(child).map { !stale.contains($0) } ?? true }
  }

  /// A frame an element of `pid` reported, as a place on the display (see `FBAXSplitView.placed`).
  func placed(_ frame: CGRect, pid: Int32) -> CGRect {
    lock.withLock {
      guard pid == boundPID else { return frame }
      return FBAXSplitView.placed(frame, inHalfAt: origin, display: display)
    }
  }

  /// A frame the bound application reported, as a place on the display: moved to the corner of its
  /// half of split view or of its window. Unchanged before a request has found the application.
  /// For a caller that reads the application's elements itself instead of through a snapshot.
  public func onDisplay(_ frame: CGRect) -> CGRect {
    lock.withLock {
      guard resolved else { return frame }
      return FBAXSplitView.placed(frame, inHalfAt: origin, display: display)
    }
  }

  /// A point the bound application reported, as a place on the display.
  public func onDisplay(_ point: CGPoint) -> CGPoint {
    lock.withLock { resolved ? CGPoint(x: point.x + origin.x, y: point.y + origin.y) : point }
  }

  /// Whether an element is one of the bound application's windows that nothing on screen belongs to
  /// (see `leaveOut`), which a caller walking the application's elements itself passes over.
  public func isLeftOut(_ identity: FBSimulatorAXNativeIdentity) -> Bool {
    lock.withLock { staleWindows.contains(identity) }
  }

  /// `frame` as the current operation's bound application has it on screen; unchanged with none.
  static func placed(_ frame: CGRect, pid: Int32) -> CGRect {
    guard let current else { return frame }
    return current.placed(frame, pid: pid)
  }
}
