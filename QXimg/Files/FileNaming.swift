import Foundation

enum FileNaming {
    /// 在資料夾裡找一個不會撞名的路徑：`名稱.副檔名`、`名稱-2.副檔名`、`名稱-3.副檔名`…
    ///
    /// 只回傳當下沒有人用的路徑，不會建立檔案。寫檔時仍要用「已存在就失敗」的方式
    /// （例如 `Data.WritingOptions.withoutOverwriting`、`FileManager.moveItem`），避免查完到寫入之間被別人搶先。
    static func uniqueURL(in directory: URL, baseName: String, fileExtension: String) -> URL {
        var number = 1
        while true {
            let candidate = url(in: directory, baseName: baseName, fileExtension: fileExtension, number: number)
            if !isTaken(candidate) { return candidate }
            number += 1
        }
    }

    /// 第幾個候選的路徑：1 是原名，之後是 `-2`、`-3`…。純計算，不讀磁碟。
    static func url(in directory: URL, baseName: String, fileExtension: String, number: Int) -> URL {
        let suffix = fileExtension.isEmpty ? "" : "." + fileExtension
        let base = number > 1 ? "\(baseName)-\(number)" : baseName
        return directory.appendingPathComponent(base + suffix, isDirectory: false)
    }

    /// 把檔名拆成主檔名與副檔名，接回去一定和原來相同。
    static func split(_ name: String) -> (baseName: String, fileExtension: String) {
        let base = (name as NSString).deletingPathExtension, fileExtension = (name as NSString).pathExtension
        return !fileExtension.isEmpty && base + "." + fileExtension == name ? (base, fileExtension) : (name, "")
    }

    static func isSameFile(_ a: URL, _ b: URL) -> Bool {
        a.standardizedFileURL.resolvingSymlinksInPath().path == b.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// 不用 `fileExists`：它會跟著符號連結走，連結的目標不在時會說「不存在」，但那個檔名其實已經有人用了。
    static func isTaken(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }
}
