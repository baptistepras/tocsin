// Test files get Foundation through this module, with `@testable import
// TocsinTestSupport`, instead of `import Foundation`. With the Command Line
// Tools alone, a direct import of Foundation (or a plain import of a module
// that re-exports it) next to `import Testing` loads the `_Testing_Foundation`
// overlay, whose module files the CLT do not ship, and compilation fails.
// A `@testable` import does not trigger that overlay.
@_exported import Foundation
