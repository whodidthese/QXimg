import Foundation

/// 把狀態變成畫面上的文字。
extension AppState {
    /// 視窗標題：檔名。網格裡沒有單獨選一張時是資料夾名稱。
    var title: String {
        guard isGridVisible else { return current?.name ?? "QXimg" }
        if gridSelection.count == 1, let item = selectedItems.first { return item.name }
        return source.folder?.lastPathComponent ?? "QXimg"
    }

    /// 「位置 / 總數 · 寬 × 高 · 檔案大小」。寬高要解碼之後才知道，切換中先不顯示。
    /// 網格裡是「已選 3 張，共 48 張」。
    var subtitle: String {
        if isGridVisible {
            return gridSelection.isEmpty ? String(localized: "\(items.count) images")
                : String(localized: "\(gridSelection.count) of \(items.count) images selected")
        }
        guard let current, let index else { return "" }
        var parts = ["\((index + 1).formatted()) / \(items.count.formatted())"]
        if let displayed, displayed.item == current { parts.append(displayed.image.pixelSize.text) }
        parts.append(Self.bytes(current.fileSize))
        return parts.joined(separator: " · ")
    }

    /// 工具列上的倍率。沒有圖片時是空的。
    var scaleText: String {
        if isGridVisible, !items.isEmpty { return "–" }
        guard displayed != nil else { return "" }
        return scale.formatted(.percent.precision(.fractionLength(scale < 0.0995 ? 0...1 : 0...0)))
    }

    struct InfoRow: Identifiable {
        let label: String
        let value: String
        var id: String { label }
    }

    /// 資訊視窗的內容，分成檔案、影像、拍攝三段。沒有值的列與空的段落不列出。
    var infoSections: [[InfoRow]] {
        guard let current else { return [] }
        let info = info ?? ImageInfo()
        func section(_ rows: [(String, String?)]) -> [InfoRow] {
            rows.compactMap { label, value in value.map { InfoRow(label: label, value: $0) } }
        }
        let date = Date.FormatStyle(date: .abbreviated, time: .shortened)
        let isReduced = (info.pixelSize?.longSide ?? 0) > ImageDecoder.maximumPixelSize
        let capture = info.capture
        return [
            section([
                (String(localized: "Name"), current.name),
                (String(localized: "Path"), current.path),
                (String(localized: "Kind"), info.kind),
                (String(localized: "Size"), Self.bytes(info.fileSize ?? current.fileSize)),
                (String(localized: "Created"), info.creationDate?.formatted(date)),
                (String(localized: "Modified"), (info.modificationDate ?? current.modificationDate).formatted(date)),
            ]),
            section([
                (String(localized: "Dimensions"), info.pixelSize?.text),
                (String(localized: "Shown as"), isReduced
                    ? String(localized: "Reduced to \(ImageDecoder.maximumPixelSize) pixels on the long side") : nil),
                (String(localized: "Color profile"), info.colorProfile),
                (String(localized: "Color mode"), info.colorModel.map { model in
                    info.bitsPerComponent.map { String(localized: "\(model), \($0) bits per channel") } ?? model
                }),
                (String(localized: "DPI"), info.resolution.map { resolution in
                    let x = resolution.horizontal.formatted(.number.precision(.fractionLength(0...1)))
                    let y = resolution.vertical.formatted(.number.precision(.fractionLength(0...1)))
                    return x == y ? x : "\(x) × \(y)"
                }),
                (String(localized: "Frames"), info.frameCount > 1 ? info.frameCount.formatted() : nil),
                (String(localized: "Duration"), info.duration.map(Self.seconds)),
            ]),
            section([
                (String(localized: "Camera"), capture.camera),
                (String(localized: "Lens"), capture.lens),
                (String(localized: "Focal length"), capture.focalLength.map { "\($0.formatted(.number.precision(.fractionLength(0...1)))) mm" }),
                (String(localized: "Aperture"), capture.aperture.map { "f/\($0.formatted(.number.precision(.fractionLength(0...1))))" }),
                (String(localized: "Shutter"), capture.exposureTime.map(Self.shutter)),
                (String(localized: "ISO"), capture.iso.map { "\($0)" }),
                (String(localized: "Taken"), capture.date.flatMap(Calendar(identifier: .gregorian).date(from:))?.formatted(date)),
                // 沒有拍攝資訊的檔案（截圖、繪圖）不必特別說它沒有位置。
                (String(localized: "Location"), info.hasLocation ? String(localized: "Yes")
                    : capture == .init() ? nil : String(localized: "None")),
            ]),
        ].filter { !$0.isEmpty }
    }

    static func bytes(_ count: Int) -> String { Int64(count).formatted(.byteCount(style: .file)) }

    private static func seconds(_ value: TimeInterval) -> String {
        Duration.seconds(value).formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated,
                                                 fractionalPart: .show(length: value < 60 ? 1 : 0)))
    }

    /// 不到 0.3 秒的寫成幾分之一秒。
    static func shutter(_ seconds: Double) -> String {
        let value = seconds < 0.3 ? "1/\(Int((1 / seconds).rounded()))"
                                  : seconds.formatted(.number.precision(.fractionLength(0...1)))
        return String(localized: "\(value) s")
    }
}

extension PixelSize {
    var text: String { "\(width.formatted()) × \(height.formatted())" }
}

extension String {
    /// 兩句接成一則訊息：做不到什麼，接著是原因。英文中間空一格，中文與日文不空，所以接法也放在字串目錄。
    func followed(by reason: String) -> String { String(localized: "\(self) \(reason)") }
}

extension ImageDecodeError {
    var message: String {
        switch self {
        case .fileNotFound: String(localized: "The file is no longer there.")
        case .notReadable: String(localized: "You don’t have permission to read this file.")
        case .unsupportedFormat: String(localized: "This format isn’t supported.")
        case .corrupted: String(localized: "The file is damaged or isn’t an image.")
        }
    }
}
