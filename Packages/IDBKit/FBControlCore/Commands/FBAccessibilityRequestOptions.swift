/*
 * Copyright (c) Meta Platforms, Inc. and affiliates.
 *
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

import Foundation

/// Request options for accessibility operations. Consolidates all parameters
/// needed for an accessibility query.
public struct FBAccessibilityRequestOptions: Sendable {

  /// If `true`, data is returned in nested format with children; otherwise flat. Default: `false`.
  public var nestedFormat: Bool

  /// Set of keys to filter which properties are returned.
  /// Defaults to `FBAXKeys.defaultSet` (the standard keys).
  public var keys: Set<FBAXKeys>?

  /// In split view, add the application in the other pane to a nested frontmost read and move each
  /// application's frames, and a point read's, to where its pane is on screen. Default: `false`.
  public var includeSplitViewApplications: Bool

  public init(
    nestedFormat: Bool = false,
    keys: Set<FBAXKeys>? = FBAXKeys.defaultSet,
    includeSplitViewApplications: Bool = false
  ) {
    self.nestedFormat = nestedFormat
    self.keys = keys
    self.includeSplitViewApplications = includeSplitViewApplications
  }
}

extension FBAccessibilityRequestOptions: CustomStringConvertible {
  public var description: String {
    "<FBAccessibilityRequestOptions: nested=\(nestedFormat), keys=\(String(describing: keys)), splitView=\(includeSplitViewApplications)>"
  }
}
