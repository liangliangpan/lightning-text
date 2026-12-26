import Foundation

/// Additional language definitions live here. Kept in separate files so the
/// core set can be compiled and tested independently.
enum ExtraSyntaxes {
    static var all: [SyntaxDefinition] { WebSyntaxes.all + SystemsSyntaxes.all + [MermaidSyntax()] }
}
