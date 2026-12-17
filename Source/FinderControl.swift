import AppKit

@MainActor enum FinderControl {
    static let bundle = "com.apple.finder"
    static var running:NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier:bundle).first{!$0.isTerminated}
    }
    static func launch() async -> Bool {
        if running == nil {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            config.addsToRecentItems = false
            do {
                _ = try await NSWorkspace.shared.openApplication(at:URL(fileURLWithPath:"/System/Library/CoreServices/Finder.app"), configuration:config)
            } catch { return false }
        }
        for _ in 0..<40 {
            if let app = running,app.isFinishedLaunching {return true}
            try? await Task.sleep(nanoseconds:150_000_000)
        }
        return false
    }
    static func set(_ key:String,_ value:Bool) async -> String? {
        let old = running
        let domain = bundle as CFString
        let original = CFPreferencesCopyAppValue(key as CFString,domain)
        func write(_ new:CFPropertyList?) -> Bool {
            CFPreferencesSetAppValue(key as CFString,new,domain)
            return CFPreferencesAppSynchronize(domain)
        }
        guard write(value as CFBoolean) else {return "访达设置写入失败"}
        if let old,!old.isTerminated {
            _ = old.terminate()
            for _ in 0..<60 {
                if old.isTerminated {break}
                try? await Task.sleep(nanoseconds:150_000_000)
            }
            if !old.isTerminated {
                _ = write(original)
                return "访达未退出，已尝试还原设置。请等文件操作结束再试。"
            }
        }
        if !(await launch()) {
            _ = write(original)
            _ = await launch()
            return "访达启动异常，请点击「启动访达」恢复。"
        }
        try? await Task.sleep(nanoseconds:600_000_000)
        guard running?.isFinishedLaunching == true,
              CFPreferencesAppSynchronize(domain),
              (CFPreferencesCopyAppValue(key as CFString,domain) as? NSNumber)?.boolValue == value
        else {return "未能确认访达重启和设置，请检查桌面。"}
        return nil
    }
}
