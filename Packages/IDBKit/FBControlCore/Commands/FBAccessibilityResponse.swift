/*
 * Copyright (c) Meta Platforms, Inc. and affiliates.
 *
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

import Foundation

/// The serialized result of an accessibility read.
public struct FBAccessibilityElementsResponse {

  /// The accessibility elements. An NSArray (flat/nested) or NSDictionary (single element).
  public let elements: Any

  public init(elements: Any) {
    self.elements = elements
  }
}

extension FBAccessibilityElementsResponse: CustomStringConvertible {
  public var description: String {
    "<FBAccessibilityElementsResponse: elements=\(Swift.type(of: elements))>"
  }
}
