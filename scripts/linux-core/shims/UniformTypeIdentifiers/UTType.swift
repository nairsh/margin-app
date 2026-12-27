/// Only the types MarginCore names, with Apple's documented identifiers.
public struct UTType: Hashable, Sendable {
    public let identifier: String
    public static let png = UTType(identifier: "public.png")
    public static let pdf = UTType(identifier: "com.adobe.pdf")
}
