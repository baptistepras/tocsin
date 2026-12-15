/// Project-wide constants shared by the hook and the app.
public enum Tocsin {
    /// Version string reported by `tocsin-hook --version` and the app. `make app` puts it in Info.plist.
    public static let version: String = "0.1.0-dev"
    /// The app's bundle identifier, also in `Resources/Info.plist`.
    public static let bundleIdentifier: String = "io.github.baptistepras.tocsin"
}
