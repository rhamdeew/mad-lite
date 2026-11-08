import Foundation

extension Bundle {
    /// A SwiftPM resource bundle inside `Contents/Resources` of the packaged app, or nil outside one.
    ///
    /// `Bundle.module` looks in the `.app` root and then at the absolute build path. The root cannot
    /// be used because codesign rejects extra files there, and the build path exists only on the
    /// build machine, so call sites use `Bundle.packaged(name) ?? Bundle.module`.
    public static func packaged(_ name: String) -> Bundle? {
        Bundle.main.url(forResource: name, withExtension: "bundle").flatMap(Bundle.init(url:))
    }
}
