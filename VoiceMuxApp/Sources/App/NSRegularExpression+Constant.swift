import Foundation

extension NSRegularExpression {
    /// A regular expression whose pattern is written in the source. Compiling a pattern throws only when the
    /// pattern itself is invalid, and a compile-time constant can't change at run time: one that didn't compile
    /// would stop the first test that uses it, so a shipped one never fails here.
    static func constant(pattern: StaticString, options: Options = []) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: "\(pattern)", options: options)
        } catch {
            preconditionFailure("A constant regular expression doesn't compile: \(pattern)")
        }
    }
}
