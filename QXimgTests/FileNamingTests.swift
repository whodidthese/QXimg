import Foundation
import XCTest

final class FileNamingTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("qximg-tests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func touch(_ names: String...) throws {
        for name in names {
            try Data().write(to: directory.appendingPathComponent(name), options: .withoutOverwriting)
        }
    }

    private func unique(_ base: String, _ ext: String) -> String {
        FileNaming.uniqueURL(in: directory, baseName: base, fileExtension: ext).lastPathComponent
    }

    func testKeepsNameWhenFree() {
        let url = FileNaming.uniqueURL(in: directory, baseName: "photo", fileExtension: "jpg")
        XCTAssertEqual(url.path, directory.path + "/photo.jpg")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "只找名稱，不建立檔案")
    }

    func testCountsUpFromTwo() throws {
        try touch("photo.jpg")
        XCTAssertEqual(unique("photo", "jpg"), "photo-2.jpg")
        try touch("photo-2.jpg", "photo-3.jpg")
        XCTAssertEqual(unique("photo", "jpg"), "photo-4.jpg")
        XCTAssertEqual(unique("photo", "png"), "photo.png", "副檔名不同就不算撞名")
    }

    func testFillsFirstGap() throws {
        try touch("photo.jpg", "photo-3.jpg")
        XCTAssertEqual(unique("photo", "jpg"), "photo-2.jpg")
    }

    func testWithoutExtension() throws {
        XCTAssertEqual(unique("README", ""), "README")
        try touch("README")
        XCTAssertEqual(unique("README", ""), "README-2")
    }

    func testNameAlreadyEndingInNumber() throws {
        try touch("photo-2.jpg")
        XCTAssertEqual(unique("photo-2", "jpg"), "photo-2-2.jpg")
        XCTAssertEqual(unique("photo", "jpg"), "photo.jpg")
    }

    func testSeveralExtensions() throws {
        try touch("layers.tar.gz")
        XCTAssertEqual(unique("layers.tar", "gz"), "layers.tar-2.gz", "只有最後一段算副檔名")
    }

    func testChineseAndSpaces() throws {
        try touch("圖片 一.png", "a b.png")
        XCTAssertEqual(unique("圖片 一", "png"), "圖片 一-2.png")
        XCTAssertEqual(unique("a b", "png"), "a b-2.png")
    }

    /// 資料夾、目標已經不在的符號連結，也都佔用了那個名稱。
    func testFoldersAndBrokenLinksCountAsTaken() throws {
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("album.jpg"), withIntermediateDirectories: false)
        XCTAssertEqual(unique("album", "jpg"), "album-2.jpg")
        try FileManager.default.createSymbolicLink(at: directory.appendingPathComponent("link.png"),
                                                   withDestinationURL: directory.appendingPathComponent("gone.png"))
        XCTAssertEqual(unique("link", "png"), "link-2.png")
    }

    func testIsSameFile() throws {
        try touch("a.png", "b.png")
        let a = directory.appendingPathComponent("a.png")
        let link = directory.appendingPathComponent("link.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: a)
        XCTAssertTrue(FileNaming.isSameFile(a, directory.appendingPathComponent("./x/../a.png")))
        XCTAssertTrue(FileNaming.isSameFile(a, link))
        XCTAssertFalse(FileNaming.isSameFile(a, directory.appendingPathComponent("b.png")))
    }
}
