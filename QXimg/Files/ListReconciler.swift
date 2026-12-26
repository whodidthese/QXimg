/// 資料夾變動後重新列出清單時，決定目前要顯示哪一張。規則在產品規格的「開啟」。純計算。
enum ListReconciler {
    enum Outcome: Equatable, Sendable {
        /// 目前的圖還在，內容沒變：畫面不動，只更新位置。
        case unchanged(index: Int)
        /// 目前的圖還在，但大小或修改時間變了：重新載入。
        case modified(index: Int)
        /// 目前的圖不在了：改顯示這一張。
        case replaced(index: Int)
        /// 清單變空。
        case empty

        var index: Int? {
            switch self {
            case .unchanged(let index), .modified(let index), .replaced(let index): index
            case .empty: nil
            }
        }
    }

    /// 外部改名看起來就是刪除加新增，會換到下一張。App 自己改名時，先把 `old` 裡那一項換成新的路徑再比對，
    /// 就會跟著同一張圖。
    static func reconcile(old: [FileItem], current: Int?, new: [FileItem]) -> Outcome {
        guard !new.isEmpty else { return .empty }
        guard let current, old.indices.contains(current) else { return .replaced(index: 0) }
        let positions = Dictionary(new.enumerated().map { ($1.path, $0) }, uniquingKeysWith: { first, _ in first })
        if let index = positions[old[current].path] {
            return new[index] == old[current] ? .unchanged(index: index) : .modified(index: index)
        }
        // 後面最近的一張還在的圖，沒有就往前找。
        let survivor = old[(current + 1)...].lazy.compactMap { positions[$0.path] }.first
            ?? old[..<current].reversed().lazy.compactMap { positions[$0.path] }.first
        return .replaced(index: survivor ?? min(current, new.count - 1))
    }
}
