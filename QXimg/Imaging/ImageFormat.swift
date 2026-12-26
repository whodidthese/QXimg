import ImageIO
import UniformTypeIdentifiers

/// 哪些檔案算圖片。只看名稱，不讀檔案。
enum ImageFormat {
    /// 這台系統的 ImageIO 能解碼的型別。整個執行期間只取一次。
    ///
    /// 完全以系統為準，不另外增減：系統更新後能解的新格式（例如 JPEG XL）會自動支援。
    static let decodableTypes = Set(CGImageSourceCopyTypeIdentifiers() as? [String] ?? [])

    static func type(ofFileNamed name: String) -> UTType? {
        let fileExtension = (name as NSString).pathExtension
        return fileExtension.isEmpty ? nil : UTType(filenameExtension: fileExtension)
    }

    static func canOpen(fileNamed name: String) -> Bool {
        guard let type = type(ofFileNamed: name) else { return false }
        return decodableTypes.contains(type.identifier)
            || type.supertypes.contains { decodableTypes.contains($0.identifier) }
    }
}
