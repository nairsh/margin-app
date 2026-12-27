/// Every call that would need Apple's real drawing, PDF, font, image or OCR code ends here. It crashes on purpose:
/// a made-up return value could make a test pass that fails on a Mac.
public func appleOnly(_ what: StaticString = #function, file: StaticString = #fileID, line: UInt = #line) -> Never {
    fatalError("APPLE-ONLY: \(what) has no Linux version. If a test needs it, add the test's name and the reason to scripts/linux-core/excluded-tests.txt", file: file, line: line)
}
