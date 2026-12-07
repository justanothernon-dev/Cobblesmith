import SmithCore

public enum ScreenErrorTranslator {
    static let unimplemented = SmithError(
        code: "screen_slice_unimplemented", message: "Screen Capture is not implemented in this acceptance scaffold."
    )

    public static func translate(_ error: any Error) -> SmithError { unimplemented }
}
