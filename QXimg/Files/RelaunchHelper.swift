import Foundation

/// 重新啟動 App 用的小程序：等 App 完全結束後再打開它，新的 App 才讀得到剛存好的設定。
enum RelaunchHelper {
    /// - Parameters:
    ///   - app: App 的位置。
    ///   - image: 打開之後要回到的圖。到時候已經不在就只打開 App。
    ///   - process: 要等它結束的程序。最多等 30 秒，之後放棄，不會在使用者過很久才結束時又把 App 打開。
    ///   - opener: 測試用替身。
    static func make(app: String, image: String?, waitingFor process: pid_t, opener: String = "/usr/bin/open") -> Process {
        let script = """
            count=0
            while kill -0 "$1" 2>/dev/null; do
              count=$((count + 1)); [ "$count" -gt 300 ] && exit 0
              sleep 0.1
            done
            if [ -n "$4" ] && [ -e "$4" ]; then exec "$2" -a "$3" "$4"; fi
            exec "$2" "$3"
            """
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", script, "qximg-restart", String(process), opener, app, image ?? ""]
        return helper
    }
}
