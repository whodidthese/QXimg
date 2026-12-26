import CoreGraphics
import ImageIO
import Synchronization
import UniformTypeIdentifiers
import XCTest

/// 每個測試有自己的暫存資料夾，結束時清掉。
class TemporaryFolderTestCase: XCTestCase {
    private(set) var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("qximg-tests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func file(_ name: String) -> URL { directory.appendingPathComponent(name) }

    @discardableResult
    func write(_ text: String, to name: String) throws -> URL {
        let url = file(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    func contents(_ name: String) -> String? {
        (try? Data(contentsOf: file(name))).map { String(decoding: $0, as: UTF8.self) }
    }

    func names() throws -> Set<String> { Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)) }

    /// 用 ImageIO 寫一個圖檔。
    func writeImage(_ frames: [(CGImage, [CFString: Any])], type: UTType, container: [CFString: Any] = [:],
                    to name: String) throws -> URL {
        let url = file(name)
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, frames.count, nil))
        if !container.isEmpty { CGImageDestinationSetProperties(destination, container as CFDictionary) }
        for (image, properties) in frames { CGImageDestinationAddImage(destination, image, properties as CFDictionary) }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }
}

/// 單色圖。
func solidImage(width: Int = 40, height: Int = 20, red: CGFloat = 1, green: CGFloat = 0, blue: CGFloat = 0) -> CGImage {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(colorSpace: space, components: [red, green, blue, 1])!)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()!
}

/// 轉成 sRGB 的 RGBA（預乘 alpha），(0, 0) 在左上角。
struct Pixels {
    private let bytes: [UInt8]
    private let width: Int

    init(_ image: CGImage) throws {
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        self.bytes = bytes
        self.width = width
    }

    subscript(x: Int, y: Int) -> [Int] { (0..<4).map { Int(bytes[(y * width + x) * 4 + $0]) } }
}

func assertClose(_ actual: [Int], _ expected: [Int], tolerance: Int = 12, _ message: String = "",
                 file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(actual.count == expected.count && zip(actual, expected).allSatisfy { abs($0 - $1) <= tolerance },
                  "\(message)：\(actual) 應為 \(expected)", file: file, line: line)
}

/// 等條件成立，成立就立刻繼續；逾時算失敗。
func waitUntil(_ message: String, timeout: Double = 10, isolation: isolated (any Actor)? = #isolation,
               file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(timeout)
    while !condition() {
        guard ContinuousClock.now < deadline else {
            XCTFail("等不到：\(message)", file: file, line: line)
            return
        }
        try? await Task.sleep(for: .milliseconds(2))
    }
}

func assertThrows<E: Error & Equatable>(_ expected: E, _ message: String = "", isolation: isolated (any Actor)? = #isolation,
                                        file: StaticString = #filePath, line: UInt = #line,
                                        _ body: () async throws -> Void) async {
    do {
        try await body()
        XCTFail("\(message) 應該丟出 \(expected)", file: file, line: line)
    } catch {
        XCTAssertEqual(error as? E, expected, "\(message) \(error)", file: file, line: line)
    }
}

func assertCancelled(isolation: isolated (any Actor)? = #isolation, file: StaticString = #filePath, line: UInt = #line,
                     _ body: () async throws -> Void) async {
    do {
        try await body()
        XCTFail("應該丟出 CancellationError", file: file, line: line)
    } catch {
        XCTAssertTrue(error is CancellationError, "\(error)", file: file, line: line)
    }
}
