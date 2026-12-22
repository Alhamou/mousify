import AppKit

/// The front window as a picture, for what the text of the screen can't tell: icons without a name, charts, photos, colours.
/// Off until the user turns it on: the picture goes to the model's provider, and macOS asks for Screen Recording first.
enum Look {
    static var on: Bool { Config.env["MOUSIFY_PICTURES"] == "1" }
}
