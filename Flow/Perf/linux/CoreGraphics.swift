// Stand-in for the few names of Apple's CoreGraphics that FlowRenderer uses, so that the picture calculation also runs
// on a Linux machine. Only for Perf/bench_linux.sh.

public struct CGColorSpace: Sendable {
    public static let sRGB = "sRGB"
    public init?(name: String) {}
}

public enum CGImageAlphaInfo: UInt32 { case noneSkipLast = 5, noneSkipFirst = 6 }

public struct CGBitmapInfo: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let byteOrder32Little = CGBitmapInfo(rawValue: 2 << 12)
}

public enum CGColorRenderingIntent { case defaultIntent }

public final class CGDataProvider {
    private let info: UnsafeMutableRawPointer?, data: UnsafeRawPointer?, size: Int
    private let done: ((UnsafeMutableRawPointer?, UnsafeRawPointer, Int) -> Void)?

    public init?(dataInfo: UnsafeMutableRawPointer?, data: UnsafeRawPointer, size: Int,
                 releaseData: @escaping (UnsafeMutableRawPointer?, UnsafeRawPointer, Int) -> Void) {
        info = dataInfo
        self.data = data
        self.size = size
        done = releaseData
    }

    deinit { if let data { done?(info, data, size) } }
}

public final class CGImage {
    public let width: Int, height: Int, dataProvider: CGDataProvider?

    public init?(width: Int, height: Int, bitsPerComponent: Int, bitsPerPixel: Int, bytesPerRow: Int, space: CGColorSpace, bitmapInfo: CGBitmapInfo,
                 provider: CGDataProvider, decode: UnsafePointer<Double>?, shouldInterpolate: Bool, intent: CGColorRenderingIntent) {
        self.width = width
        self.height = height
        dataProvider = provider
    }
}
