import CoreGraphics
import Foundation
import PerglassesCore

// MARK: - Expanded Native macOS System Commands (`G10`)

/// Fixed native Swift system commands for human launcher use only (NEVER callable by MCP).
public enum SystemCommandKind: String, CaseIterable, Identifiable, Sendable {
    // Power & Session
    case lockScreen
    case sleepDisplay
    case sleep
    case screenSaver
    case restart
    case shutDown
    case logOut

    // Appearance & Focus
    case toggleDarkMode
    case toggleDoNotDisturb
    case keepAwake

    // Audio & Volume
    case toggleMute
    case volumeUp
    case volumeDown
    case setVolume

    // Disk & Trash
    case emptyTrash
    case trashDownloads
    case ejectAllDisks
    case openTrash
    case openDownloads

    // Apps & Desktop
    case showDesktop
    case hideOtherApps
    case quitAllApps
    case forceQuitFrontApp
    case restartFinder
    case restartDock
    case toggleHiddenFiles
    case toggleDesktopIcons
    case toggleDockAutoHide

    // Diagnostics, Clipboard & Screenshots
    case flushDNSCache
    case copyIPAddress
    case copyMacOSVersion
    case screenshotSelection
    case screenshotWindow
    case screenshotFull
    case openActivityMonitor
    case openConsole
    case openInTerminal
    case characterViewer

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .lockScreen: "Lock Screen"
        case .sleepDisplay: "Sleep Display"
        case .sleep: "Sleep Mac"
        case .screenSaver: "Start Screen Saver"
        case .restart: "Restart Mac"
        case .shutDown: "Shut Down Mac"
        case .logOut: "Log Out"
        case .toggleDarkMode: "Toggle Dark Mode"
        case .toggleDoNotDisturb: "Toggle Do Not Disturb"
        case .keepAwake: "Toggle Keep Mac Awake"
        case .toggleMute: "Mute / Unmute Audio"
        case .volumeUp: "Volume Up"
        case .volumeDown: "Volume Down"
        case .setVolume: "Set Volume"
        case .emptyTrash: "Empty Trash"
        case .trashDownloads: "Move Downloads to Trash"
        case .ejectAllDisks: "Eject All Disks"
        case .openTrash: "Open Trash"
        case .openDownloads: "Open Downloads"
        case .showDesktop: "Show Desktop"
        case .hideOtherApps: "Hide All Other Apps"
        case .quitAllApps: "Quit All Apps"
        case .forceQuitFrontApp: "Force Quit Front App"
        case .restartFinder: "Restart Finder"
        case .restartDock: "Restart Dock"
        case .toggleHiddenFiles: "Toggle Hidden Files in Finder"
        case .toggleDesktopIcons: "Toggle Desktop Icons"
        case .toggleDockAutoHide: "Toggle Dock Auto-Hide"
        case .flushDNSCache: "Flush DNS Cache"
        case .copyIPAddress: "Copy Local IP Address"
        case .copyMacOSVersion: "Copy macOS Version"
        case .screenshotSelection: "Take Screenshot (Selection)"
        case .screenshotWindow: "Take Screenshot (Window)"
        case .screenshotFull: "Take Screenshot (Full Screen)"
        case .openActivityMonitor: "Open Activity Monitor"
        case .openConsole: "Open Console"
        case .openInTerminal: "Open in Terminal"
        case .characterViewer: "Emoji & Symbols Viewer"
        }
    }

    public var subtitle: String {
        switch self {
        case .lockScreen: "Lock this Mac immediately"
        case .sleepDisplay: "Turn off displays without sleeping Mac"
        case .sleep: "Put this Mac to sleep (requires confirmation)"
        case .screenSaver: "Start the macOS Screen Saver"
        case .restart: "Restart this Mac (requires confirmation)"
        case .shutDown: "Shut down this Mac (requires confirmation)"
        case .logOut: "Log out of the current macOS session (requires confirmation)"
        case .toggleDarkMode: "Switch between Light and Dark appearance"
        case .toggleDoNotDisturb: "Toggle Focus / Do Not Disturb or open Focus Settings"
        case .keepAwake: "Prevent idle sleep using native IOKit assertion"
        case .toggleMute: "Toggle default audio output mute state"
        case .volumeUp: "Increase system output volume by 10%"
        case .volumeDown: "Decrease system output volume by 10%"
        case .setVolume: "Set system output volume percentage (e.g. vol 50)"
        case .emptyTrash: "Permanently delete items in Trash (requires confirmation)"
        case .trashDownloads: "Move files in ~/Downloads to Trash (requires confirmation)"
        case .ejectAllDisks: "Safely unmount and eject all removable volumes"
        case .openTrash: "Open the Trash folder in Finder"
        case .openDownloads: "Open ~/Downloads in Finder"
        case .showDesktop: "Reveal the desktop by moving open windows aside"
        case .hideOtherApps: "Hide all background applications"
        case .quitAllApps: "Quit all open user applications (requires confirmation)"
        case .forceQuitFrontApp: "Force terminate the previously active app (requires confirmation)"
        case .restartFinder: "Relaunch Finder cleanly"
        case .restartDock: "Relaunch the macOS Dock"
        case .toggleHiddenFiles: "Show or hide dotfiles in Finder"
        case .toggleDesktopIcons: "Show or hide icons on the Desktop"
        case .toggleDockAutoHide: "Turn Dock automatic hiding on or off"
        case .flushDNSCache: "Clear the local macOS DNS resolver cache"
        case .copyIPAddress: "Copy this Mac's local LAN IP address to clipboard"
        case .copyMacOSVersion: "Copy macOS version and build number to clipboard"
        case .screenshotSelection: "Capture a selected area to the clipboard"
        case .screenshotWindow: "Capture a specific window to the clipboard"
        case .screenshotFull: "Capture the entire screen to the clipboard"
        case .openActivityMonitor: "Launch macOS Activity Monitor"
        case .openConsole: "Launch macOS Console log viewer"
        case .openInTerminal: "Open a new Terminal window"
        case .characterViewer: "Open macOS Character Viewer"
        }
    }

    public var symbol: String {
        switch self {
        case .lockScreen: "lock.fill"
        case .sleepDisplay: "display.trianglebadge.exclamationmark"
        case .sleep: "moon.zzz.fill"
        case .screenSaver: "sparkles.tv"
        case .restart: "arrow.clockwise.circle.fill"
        case .shutDown: "power.circle.fill"
        case .logOut: "rectangle.portrait.and.arrow.right"
        case .toggleDarkMode: "circle.lefthalf.filled"
        case .toggleDoNotDisturb: "moon.fill"
        case .keepAwake: "cup.and.saucer.fill"
        case .toggleMute: "speaker.slash.fill"
        case .volumeUp: "speaker.wave.3.fill"
        case .volumeDown: "speaker.wave.1.fill"
        case .setVolume: "speaker.wave.2.fill"
        case .emptyTrash: "trash.fill"
        case .trashDownloads: "arrow.down.circle"
        case .ejectAllDisks: "eject.fill"
        case .openTrash: "trash"
        case .openDownloads: "arrow.down.doc.fill"
        case .showDesktop: "menubar.dock.rectangle"
        case .hideOtherApps: "eye.slash"
        case .quitAllApps: "xmark.square.fill"
        case .forceQuitFrontApp: "exclamationmark.octagon.fill"
        case .restartFinder: "face.smiling.inverse"
        case .restartDock: "dock.rectangle"
        case .toggleHiddenFiles: "eye"
        case .toggleDesktopIcons: "macwindow.on.rectangle"
        case .toggleDockAutoHide: "dock.arrow.down.rectangle"
        case .flushDNSCache: "network"
        case .copyIPAddress: "wifi"
        case .copyMacOSVersion: "info.circle.fill"
        case .screenshotSelection: "viewfinder"
        case .screenshotWindow: "macwindow"
        case .screenshotFull: "camera.viewfinder"
        case .openActivityMonitor: "waveform.path.ecg"
        case .openConsole: "apple.terminal"
        case .openInTerminal: "terminal.fill"
        case .characterViewer: "face.smiling"
        }
    }

    /// Multilingual keywords & aliases (EN / ZH / JA / KO / DE / FR / ES) matched via `MultilingualSearchNormalizer`.
    public var keywords: [String] {
        switch self {
        case .lockScreen:
            ["lock", "lock screen", "suoping", "锁屏", "鎖屏", "画面をロック", "ロック", "화면 잠금", "sperren", "verrouiller", "bloquear"]
        case .sleepDisplay:
            ["sleep display", "display sleep", "screen off", "turn off display", "熄屏", "关闭显示器", "ディスプレイをスリープ", "화면 끄기"]
        case .sleep:
            ["sleep", "sleep mac", "suspend", "休眠", "睡眠", "スリープ", "잠자기", "ruhezustand", "suspendre"]
        case .screenSaver:
            ["screensaver", "screen saver", "屏保", "屏幕保护", "スクリーンセーバー", "화면 보호기", "bildschirmschoner"]
        case .restart:
            ["restart", "reboot", "restart mac", "重启", "重新启动", "再起動", "재시동", "neustart", "redémarrer", "reiniciar"]
        case .shutDown:
            ["shutdown", "shut down", "power off", "turn off", "关机", "關機", "システム終了", "시스템 종료", "ausschalten", "éteindre", "apagar"]
        case .logOut:
            ["logout", "log out", "sign out", "注销", "登出", "ログアウト", "로그아웃", "abmelden", "déconnexion", "cerrar sesión"]
        case .toggleDarkMode:
            ["dark", "dark mode", "light mode", "appearance", "theme", "深色模式", "暗黑模式", "浅色", "外观", "ダークモード", "다크 모드", "dunkel", "mode sombre", "modo oscuro"]
        case .toggleDoNotDisturb:
            ["dnd", "do not disturb", "focus", "mute notifications", "勿扰", "专注模式", "おやすみモード", "방해 금지", "nicht stören", "ne pas déranger"]
        case .keepAwake:
            ["caffeinate", "keep awake", "awake", "insomnia", "stay awake", "prevent sleep", "保持唤醒", "防休眠", "スリープ防止", "잠자기 방지", "wach halten"]
        case .toggleMute:
            ["mute", "unmute", "silence", "audio mute", "静音", "取消静音", "ミュート", "消音", "음소거", "stumm", "muet"]
        case .volumeUp:
            ["volume up", "louder", "increase volume", "vol up", "调高音量", "音量加", "音量を上げる", "볼륨 높이기", "lauter"]
        case .volumeDown:
            ["volume down", "quieter", "decrease volume", "vol down", "调低音量", "音量减", "音量を下げる", "볼륨 낮추기", "leiser"]
        case .setVolume:
            ["vol", "volume", "set volume", "音量", "ボリューム", "볼륨", "lautstärke"]
        case .emptyTrash:
            ["empty trash", "trash", "bin", "clear trash", "清空废纸篓", "清倒垃圾桶", "ゴミ箱を空にする", "휴지통 비우기", "papierkorb leeren", "vider la corbeille", "vaciar papelera"]
        case .trashDownloads:
            ["trash downloads", "clean downloads", "clear downloads", "清空下载", "ダウンロードを削除", "다운로드 정리"]
        case .ejectAllDisks:
            ["eject", "eject all", "unmount", "disk", "drive", "usb", "推出磁盘", "卸载硬盘", "取り出す", "디스크 추출", "auswerfen", "éjecter"]
        case .openTrash:
            ["open trash", "show trash", "bin", "打开废纸篓", "ゴミ箱を開く", "휴지통 열기"]
        case .openDownloads:
            ["open downloads", "downloads folder", "打开下载", "ダウンロードを開く", "다운로드 열기"]
        case .showDesktop:
            ["show desktop", "desktop", "显示桌面", "デスクトップを表示", "데스크탑 보기", "schreibtisch anzeigen"]
        case .hideOtherApps:
            ["hide others", "hide all other apps", "hide apps", "隐藏其他应用", "ほかを隠す", "다른 앱 가리기"]
        case .quitAllApps:
            ["quit all", "close all apps", "quit apps", "退出所有应用", "すべて終了", "모든 앱 종료"]
        case .forceQuitFrontApp:
            ["force quit", "kill app", "强制退出", "強制終了", "강제 종료", "sofort beenden"]
        case .restartFinder:
            ["restart finder", "relaunch finder", "kill finder", "重启访达", "重启 finder", "Finderを再起動", "Finder 재시동"]
        case .restartDock:
            ["restart dock", "relaunch dock", "kill dock", "重启程序坞", "重启 dock", "Dockを再起動", "Dock 재시동"]
        case .toggleHiddenFiles:
            ["hidden files", "show hidden", "dotfiles", "toggle hidden", "显示隐藏文件", "隐藏文件", "隠しファイル", "숨김 파일", "versteckte dateien"]
        case .toggleDesktopIcons:
            ["desktop icons", "hide desktop", "toggle desktop icons", "桌面图标", "隐藏桌面图标", "デスクトップアイコン", "데스크탑 아이콘"]
        case .toggleDockAutoHide:
            ["dock autohide", "auto hide dock", "hide dock", "自动隐藏程序坞", "Dockを自動的に隠す", "Dock 자동 가리기"]
        case .flushDNSCache:
            ["flush dns", "dns cache", "clear dns", "刷新dns", "清除dns缓存", "DNSキャッシュ", "DNS 캐시"]
        case .copyIPAddress:
            ["copy ip", "ip address", "local ip", "lan ip", "复制ip", "本机ip", "IPアドレス", "IP 주소"]
        case .copyMacOSVersion:
            ["macos version", "copy macos", "os version", "system version", "系统版本", "macOSバージョン", "macOS 버전"]
        case .screenshotSelection:
            ["screenshot", "screenshot selection", "capture area", "snip", "截图", "区域截图", "スクリーンショット", "스크린샷", "bildschirmfoto"]
        case .screenshotWindow:
            ["screenshot window", "capture window", "window screenshot", "窗口截图", "ウィンドウを撮影", "창 스크린샷"]
        case .screenshotFull:
            ["screenshot full", "full screenshot", "capture screen", "全屏截图", "画面全体を撮影", "전체 화면 스크린샷"]
        case .openActivityMonitor:
            ["activity monitor", "task manager", "cpu", "memory", "活动监视器", "アクティビティモニタ", "활성 상태 보기"]
        case .openConsole:
            ["console", "system log", "logs", "控制台", "コンソール", "콘솔"]
        case .openInTerminal:
            ["terminal", "shell", "cli", "终端", "ターミナル", "터미널"]
        case .characterViewer:
            ["emoji", "character", "symbols", "viewer", "表情符号", "絵文字", "이모지"]
        }
    }

    /// Destructive and power-state commands ALWAYS enforce double confirmation and are strictly human-only.
    public var requiresDoubleConfirm: Bool {
        switch self {
        case .sleep, .restart, .shutDown, .logOut, .emptyTrash, .trashDownloads, .quitAllApps, .forceQuitFrontApp:
            true
        default:
            false
        }
    }

    /// Whether this command is surfaced in the curated `⌘3` Actions browse mode empty state.
    public var featuredInBrowseMode: Bool {
        switch self {
        case .toggleDarkMode, .keepAwake, .lockScreen, .toggleMute, .ejectAllDisks,
             .screenshotSelection, .toggleHiddenFiles, .copyIPAddress, .restartFinder, .emptyTrash:
            true
        default:
            false
        }
    }
}

/// A concrete matched system command invocation (optionally carrying a parsed volume percentage for `vol 50`).
public struct SystemCommandInvocation: Equatable, Sendable {
    public let kind: SystemCommandKind
    public let volumePercent: Int?
    public let isActive: Bool

    public init(kind: SystemCommandKind, volumePercent: Int? = nil, isActive: Bool = false) {
        self.kind = kind
        self.volumePercent = volumePercent
        self.isActive = isActive
    }

    public var id: String {
        if let volumePercent {
            return "cmd:\(kind.rawValue):\(volumePercent)"
        }
        return "cmd:\(kind.rawValue)"
    }

    public var title: String {
        if kind == .setVolume, let pct = volumePercent {
            return "Set Volume to \(pct)%"
        }
        if kind == .keepAwake, isActive {
            return "Keep Mac Awake (Active)"
        }
        return kind.title
    }

    public var subtitle: String {
        if kind == .setVolume, let pct = volumePercent {
            return "Set system audio output volume to \(pct)%"
        }
        if kind == .keepAwake, isActive {
            return "Preventing idle sleep via IOKit assertion — press Return to stop"
        }
        return kind.subtitle
    }
}

/// Pure multilingual matcher & volume-argument parser for `SystemCommandKind` (`G10`).
public nonisolated enum SystemCommandCatalog {
    private struct IndexedCommand: Sendable {
        let kind: SystemCommandKind
        let titleKeys: MultilingualSearchNormalizer.CombinedSearchKeys
        let keywordKeys: MultilingualSearchNormalizer.CombinedSearchKeys
    }

    private static let indexed: [IndexedCommand] = SystemCommandKind.allCases.map { kind in
        let titleKeys = MultilingualSearchNormalizer.combinedSearchKeys(primaryName: kind.title)
        let firstKW = kind.keywords.first ?? kind.title
        let keywordKeys = MultilingualSearchNormalizer.combinedSearchKeys(
            primaryName: firstKW,
            aliases: Array(kind.keywords.dropFirst())
        )
        return IndexedCommand(kind: kind, titleKeys: titleKeys, keywordKeys: keywordKeys)
    }

    /// Parses explicit volume-setting commands like `"vol 50"`, `"volume 75%"`, `"音量 40"` -> `0...100`.
    public static func parseVolumeQuery(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let folded = MultilingualSearchNormalizer.fold(trimmed)
        let parts = folded.split(whereSeparator: \.isWhitespace).map(String.init)
        guard parts.count == 2 else { return nil }
        let prefix = parts[0]
        guard prefix == "vol" || prefix == "volume" || prefix == "音量" || prefix == "ボリューム" || prefix == "볼륨" else {
            return nil
        }
        let numStr = parts[1].replacingOccurrences(of: "%", with: "")
        guard let value = Int(numStr), (0...100).contains(value) else { return nil }
        return value
    }

    /// True when the query is an exact match for a system command's title, exact keyword, or explicit `vol <0..100>`.
    public static func isExactCommandQuery(_ rawQuery: String) -> Bool {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if parseVolumeQuery(trimmed) != nil { return true }
        let prepared = MultilingualSearchNormalizer.prepareQuery(trimmed)
        guard !prepared.folded.isEmpty else { return false }
        for entry in indexed {
            if entry.titleKeys.foldedNames.contains(prepared.folded)
                || entry.keywordKeys.foldedNames.contains(prepared.folded) {
                return true
            }
        }
        return false
    }

    /// Matches system commands across all `G1` scripts (Latin diacritics, Chinese Pinyin/S↔T, Japanese Kana/Romaji,
    /// Korean Choseong, European aliases).
    public static func match(
        _ rawQuery: String,
        keepAwakeActive: Bool = false,
        limit: Int = 6
    ) -> [SystemCommandInvocation] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }

        if let pct = parseVolumeQuery(trimmed) {
            return [SystemCommandInvocation(kind: .setVolume, volumePercent: pct)]
        }

        let prepared = MultilingualSearchNormalizer.prepareQuery(trimmed)
        guard !prepared.folded.isEmpty else { return [] }

        let minLengthOK = prepared.folded.count >= 2
            || MultilingualSearchNormalizer.containsHanOrKana(prepared.folded)
            || MultilingualSearchNormalizer.containsHangul(prepared.folded)
        guard minLengthOK else { return [] }

        let queryTokens = prepared.folded
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }

        var scored: [(SystemCommandKind, Double)] = []
        scored.reserveCapacity(12)

        for entry in indexed {
            // Only show `.setVolume` when user explicitly types a number or "set volume".
            if entry.kind == .setVolume && !prepared.folded.contains("set") {
                continue
            }
            if let s = score(query: prepared, queryTokens: queryTokens, entry: entry) {
                scored.append((entry.kind, s))
            }
        }

        scored.sort { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
            return lhs.0.title.localizedCaseInsensitiveCompare(rhs.0.title) == .orderedAscending
        }

        return scored.prefix(limit).map { kind, _ in
            SystemCommandInvocation(kind: kind, isActive: kind == .keepAwake ? keepAwakeActive : false)
        }
    }

    /// Curated commands shown when browsing `⌘3` Actions mode on an empty query.
    public static func browseCommands(keepAwakeActive: Bool = false) -> [SystemCommandInvocation] {
        SystemCommandKind.allCases
            .filter(\.featuredInBrowseMode)
            .map { SystemCommandInvocation(kind: $0, isActive: $0 == .keepAwake ? keepAwakeActive : false) }
    }

    private static func score(
        query: MultilingualSearchNormalizer.PreparedQuery,
        queryTokens: [String],
        entry: IndexedCommand
    ) -> Double? {
        var best: Double?
        func consider(_ val: Double) {
            if best == nil || val > best! { best = val }
        }

        if let titleScore = matchKeys(query: query, queryTokens: queryTokens, keys: entry.titleKeys, bonus: 10) {
            consider(titleScore)
        }
        if let kwScore = matchKeys(query: query, queryTokens: queryTokens, keys: entry.keywordKeys, bonus: 0) {
            consider(kwScore)
        }
        return best
    }

    private static func matchKeys(
        query: MultilingualSearchNormalizer.PreparedQuery,
        queryTokens: [String],
        keys: MultilingualSearchNormalizer.CombinedSearchKeys,
        bonus: Double
    ) -> Double? {
        let q = query.folded
        let qc = query.compact
        var best: Double?

        func consider(_ candidate: Double) {
            let total = candidate + bonus
            if best == nil || total > best! { best = total }
        }

        for folded in keys.foldedNames {
            if folded == q {
                consider(120)
            } else if folded.hasPrefix(q) {
                consider(105 - Double(min(folded.count - q.count, 40)) * 0.1)
            } else if folded.contains(" " + q) {
                consider(92)
            } else if q.count >= 3 && folded.contains(q) {
                consider(78)
            }
        }

        if !qc.isEmpty {
            for compact in keys.compactNames {
                if compact == qc {
                    consider(116)
                } else if compact.hasPrefix(qc) {
                    consider(100)
                }
            }
        }

        if query.isChoseongOnly && !query.choseong.isEmpty {
            for cho in keys.hangulChoseongs {
                if cho == query.choseong { consider(112) }
                else if cho.hasPrefix(query.choseong) { consider(96) }
            }
        }

        if query.isASCIIAlphaNumeric && qc.count >= 2 {
            for latin in keys.latinCompact {
                if latin == qc { consider(110) }
                else if latin.hasPrefix(qc) { consider(95) }
                else if qc.count >= 3 && latin.contains(qc) { consider(80) }
            }
            for spaced in keys.latinSpaced {
                if spaced == q { consider(110) }
                else if spaced.hasPrefix(q) { consider(95) }
                else if spaced.contains(" " + q) { consider(84) }
            }
            for initStr in keys.initials {
                if initStr == qc { consider(96) }
                else if qc.count >= 2 && initStr.hasPrefix(qc) { consider(84) }
            }
        }

        if queryTokens.count >= 2 {
            let allTargets = keys.foldedNames.flatMap {
                $0.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
            }
            if !allTargets.isEmpty && queryTokens.allSatisfy({ qt in
                allTargets.contains { $0 == qt || $0.hasPrefix(qt) }
            }) {
                consider(98)
            }
        }

        return best
    }
}

// MARK: - CoreAudio Output Device Switcher Model & Matcher (`G10`)

/// Pure data model representing a macOS CoreAudio output device.
public struct AudioOutputDevice: Identifiable, Equatable, Sendable {
    public let id: UInt32
    public let uid: String
    public let name: String
    public let transportType: String?
    public let isDefault: Bool
    public let searchKeys: MultilingualSearchNormalizer.CombinedSearchKeys

    public init(
        id: UInt32,
        uid: String,
        name: String,
        transportType: String? = nil,
        isDefault: Bool
    ) {
        self.id = id
        self.uid = uid
        self.name = name
        self.transportType = transportType
        self.isDefault = isDefault
        var aliases: [String] = []
        if let transportType, !transportType.isEmpty {
            aliases.append(transportType)
        }
        self.searchKeys = MultilingualSearchNormalizer.combinedSearchKeys(primaryName: name, aliases: aliases)
    }

    public var subtitle: String {
        var parts: [String] = []
        if isDefault {
            parts.append("Current Output ✓")
        } else {
            parts.append("Audio Output")
        }
        if let transportType, !transportType.isEmpty {
            parts.append(transportType)
        }
        return parts.joined(separator: " · ")
    }

    public var symbolName: String {
        let lower = name.lowercased()
        if lower.contains("airpods max") { return "airpodsmax" }
        if lower.contains("airpods pro") { return "airpodspro" }
        if lower.contains("airpods") { return "airpods.gen3" }
        if lower.contains("headphone") || lower.contains("beats") || lower.contains("ear") { return "headphones" }
        if lower.contains("display") || lower.contains("hdmi") || lower.contains("monitor") { return "display" }
        if lower.contains("homepod") { return "homepod.fill" }
        if transportType == "AirPlay" { return "airplayaudio" }
        return isDefault ? "speaker.wave.2.fill" : "hifispeaker.fill"
    }

    public static func == (lhs: AudioOutputDevice, rhs: AudioOutputDevice) -> Bool {
        lhs.id == rhs.id
            && lhs.uid == rhs.uid
            && lhs.name == rhs.name
            && lhs.transportType == rhs.transportType
            && lhs.isDefault == rhs.isDefault
    }
}

/// Pure, testable CoreAudio output device matcher (`G10`).
public nonisolated enum AudioDeviceMatcher {
    private static let genericTriggers: Set<String> = [
        "audio", "sound", "output", "speaker", "speakers", "headphone", "headphones",
        "airpods", "dac", "bluetooth", "音频", "声音", "输出", "扬声器", "耳机",
        "オーディオ", "音声", "スピーカー", "오디오", "소리", "스피커", "ton", "son",
    ]

    public static func isGenericAudioQuery(_ rawQuery: String) -> Bool {
        let folded = MultilingualSearchNormalizer.fold(rawQuery.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !folded.isEmpty else { return false }
        if genericTriggers.contains(folded) { return true }
        if folded.hasPrefix("audio ") || folded.hasPrefix("sound ") || folded.hasPrefix("output ") || folded.hasPrefix("音频 ") {
            return true
        }
        return folded.count >= 3 && genericTriggers.contains(where: { $0.hasPrefix(folded) })
    }

    /// Surfaces CoreAudio output devices when searching `"audio"`, `"sound"`, `"airpods"`, `"speakers"`,
    /// `"音频"`, or any specific device name.
    public static func match(
        _ rawQuery: String,
        in devices: [AudioOutputDevice],
        limit: Int = 6
    ) -> [AudioOutputDevice] {
        guard !devices.isEmpty, limit > 0 else { return [] }
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return Array(sortDefaultFirst(devices).prefix(limit))
        }

        let prepared = MultilingualSearchNormalizer.prepareQuery(trimmed)
        guard !prepared.folded.isEmpty else { return [] }

        // Handle prefixed queries like `"audio airpods"` or `"sound macbook"`
        var effectiveQuery = prepared
        for prefix in ["audio ", "sound ", "output ", "音频 ", "声音 "] where prepared.folded.hasPrefix(prefix) {
            let rest = String(prepared.folded.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty {
                effectiveQuery = MultilingualSearchNormalizer.prepareQuery(rest)
            } else {
                return Array(sortDefaultFirst(devices).prefix(limit))
            }
            break
        }

        let q = effectiveQuery.folded
        let qc = effectiveQuery.compact

        var scored: [(AudioOutputDevice, Double)] = []
        for device in devices {
            var best: Double?
            func consider(_ val: Double) {
                if best == nil || val > best! { best = val }
            }
            for folded in device.searchKeys.foldedNames {
                if folded == q { consider(130) }
                else if folded.hasPrefix(q) { consider(112) }
                else if folded.contains(" " + q) { consider(100) }
                else if q.count >= 2 && folded.contains(q) { consider(86) }
            }
            if !qc.isEmpty {
                for compact in device.searchKeys.compactNames {
                    if compact == qc { consider(124) }
                    else if compact.hasPrefix(qc) { consider(104) }
                    else if qc.count >= 3 && compact.contains(qc) { consider(82) }
                }
            }
            if effectiveQuery.isASCIIAlphaNumeric && qc.count >= 2 {
                for latin in device.searchKeys.latinCompact {
                    if latin == qc { consider(110) }
                    else if latin.hasPrefix(qc) { consider(94) }
                }
                for initStr in device.searchKeys.initials {
                    if initStr == qc { consider(92) }
                }
            }
            if let s = best {
                scored.append((device, s + (device.isDefault ? 2.0 : 0.0)))
            }
        }

        if !scored.isEmpty {
            scored.sort { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
                if lhs.0.isDefault != rhs.0.isDefault { return lhs.0.isDefault }
                return lhs.0.name.localizedCaseInsensitiveCompare(rhs.0.name) == .orderedAscending
            }
            return Array(scored.prefix(limit).map(\.0))
        }

        // Generic trigger ("audio", "sound", "音频", "speakers") surfaces all outputs with default first.
        if isGenericAudioQuery(trimmed) {
            return Array(sortDefaultFirst(devices).prefix(limit))
        }

        return []
    }

    private static func sortDefaultFirst(_ devices: [AudioOutputDevice]) -> [AudioOutputDevice] {
        devices.sorted { lhs, rhs in
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }
}

// MARK: - Live Open Window Switcher Model & Matcher (`G10`)

/// Pure data model representing a visible open window across running macOS applications.
public struct OpenWindowItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let windowNumber: Int
    public let pid: Int32
    public let appName: String
    public let appBundleID: String?
    public let title: String
    public let displayLabel: String?
    public let bounds: CGRect
    public let searchKeys: MultilingualSearchNormalizer.CombinedSearchKeys
    public let titleTokens: [String]
    public let combinedTokens: [String]

    public init(
        windowNumber: Int,
        pid: Int32,
        appName: String,
        appBundleID: String?,
        title: String,
        displayLabel: String? = nil,
        bounds: CGRect = .zero
    ) {
        self.windowNumber = windowNumber
        self.pid = pid
        self.appName = appName
        self.appBundleID = appBundleID
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.displayLabel = displayLabel
        self.bounds = bounds
        self.id = "openwin:\(pid):\(windowNumber)"
        let combined = "\(appName) \(self.title)"
        self.searchKeys = MultilingualSearchNormalizer.combinedSearchKeys(
            primaryName: self.title,
            aliases: [combined, appName]
        )
        self.titleTokens = MultilingualSearchNormalizer.fold(self.title)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        self.combinedTokens = MultilingualSearchNormalizer.fold(combined)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    public var subtitle: String {
        if let displayLabel, !displayLabel.isEmpty {
            return "\(appName) · \(displayLabel)"
        }
        return "\(appName) · Open Window"
    }

    public static func == (lhs: OpenWindowItem, rhs: OpenWindowItem) -> Bool {
        lhs.id == rhs.id
            && lhs.windowNumber == rhs.windowNumber
            && lhs.pid == rhs.pid
            && lhs.appName == rhs.appName
            && lhs.appBundleID == rhs.appBundleID
            && lhs.title == rhs.title
            && lhs.displayLabel == rhs.displayLabel
    }
}

/// Pure filtering and multilingual matching engine for Live Window Switcher (`G10`).
public nonisolated enum WindowSwitcherIndex {
    private static let excludedOwners: Set<String> = [
        "window server", "dock", "control center", "notification center",
        "systemuiserver", "spotlight", "wallpaper", "loginwindow",
        "universalcontrol", "screensaverengine", "universalaccessauthwarn",
        "usernotificationcenter", "coreservicesuiagent",
    ]

    /// Filters out invisible, system overlay, tiny helper, or self windows so only real user windows appear.
    public static func isValidWindow(
        layer: Int,
        alpha: Double,
        bounds: CGRect,
        ownerName: String?,
        title: String?,
        bundleID: String?,
        selfBundleID: String?
    ) -> Bool {
        guard layer == 0, alpha > 0.01 else { return false }
        guard bounds.width >= 80, bounds.height >= 50 else { return false }
        if let selfBundleID, let bundleID, bundleID == selfBundleID {
            return false
        }
        if let ownerName, excludedOwners.contains(ownerName.lowercased()) {
            return false
        }
        guard let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        return true
    }

    /// Parses explicit window-switcher prefixes (`"win"`, `"window"`, `"win <q>"`, `"window <q>"`, `"窗口"`).
    /// Returns `(isExplicitPrefix, filterQuery)`.
    public static func parseWindowPrefix(_ rawQuery: String) -> (isExplicit: Bool, filter: String) {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let exactPrefixes = ["window", "win", "windows", "窗口", "視窗", "ウィンドウ", "창"]
        if exactPrefixes.contains(lower) {
            return (true, "")
        }
        for prefix in ["window ", "win ", "windows ", "win:", "window:", "窗口 ", "窗口:", "視窗 "] {
            if lower.hasPrefix(prefix) {
                let rest = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                return (true, rest)
            }
        }
        return (false, trimmed)
    }

    /// Searches live open windows by explicit `win`/`window` prefix or direct multilingual title matching.
    public static func match(
        _ rawQuery: String,
        in windows: [OpenWindowItem],
        limit: Int = 8
    ) -> [OpenWindowItem] {
        guard !windows.isEmpty, limit > 0 else { return [] }
        let (isExplicit, filterText) = parseWindowPrefix(rawQuery)
        if isExplicit && filterText.isEmpty {
            return Array(windows.prefix(limit))
        }

        let prepared = MultilingualSearchNormalizer.prepareQuery(filterText)
        guard !prepared.folded.isEmpty else { return [] }

        if !isExplicit {
            let minLengthOK = prepared.folded.count >= 2
                || MultilingualSearchNormalizer.containsHanOrKana(prepared.folded)
                || MultilingualSearchNormalizer.containsHangul(prepared.folded)
            guard minLengthOK else { return [] }
        }

        let q = prepared.folded
        let qc = prepared.compact
        let queryTokens = q.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }

        var scored: [(OpenWindowItem, Double, Int)] = []
        for (idx, win) in windows.enumerated() {
            var best: Double?
            func consider(_ val: Double) {
                if best == nil || val > best! { best = val }
            }

            let titleFolded = MultilingualSearchNormalizer.fold(win.title)
            if titleFolded == q {
                consider(135)
            } else if titleFolded.hasPrefix(q) {
                consider(118)
            } else if titleFolded.contains(" " + q) {
                consider(102)
            } else if q.count >= 2 && titleFolded.contains(q) {
                consider(88)
            }

            // Explicit `win <app>` also matches app name; direct search requires either title match or multi-word app+title match.
            if isExplicit {
                let appFolded = MultilingualSearchNormalizer.fold(win.appName)
                if appFolded == q { consider(115) }
                else if appFolded.hasPrefix(q) { consider(98) }
                else if q.count >= 2 && appFolded.contains(q) { consider(84) }
            }

            if prepared.isChoseongOnly && !prepared.choseong.isEmpty {
                for cho in win.searchKeys.hangulChoseongs {
                    if cho == prepared.choseong { consider(112) }
                    else if cho.hasPrefix(prepared.choseong) { consider(96) }
                }
            }

            if prepared.isASCIIAlphaNumeric && qc.count >= 2 {
                for latin in win.searchKeys.latinCompact {
                    if latin == qc { consider(110) }
                    else if latin.hasPrefix(qc) { consider(94) }
                    else if qc.count >= 3 && latin.contains(qc) { consider(80) }
                }
                for spaced in win.searchKeys.latinSpaced {
                    if spaced == q { consider(110) }
                    else if spaced.hasPrefix(q) { consider(94) }
                    else if spaced.contains(" " + q) { consider(84) }
                }
            }

            if queryTokens.count >= 2 {
                let allTitleMatch = queryTokens.allSatisfy { qt in
                    win.titleTokens.contains { $0 == qt || $0.hasPrefix(qt) }
                }
                if allTitleMatch {
                    consider(106)
                } else if queryTokens.allSatisfy({ qt in
                    win.combinedTokens.contains { $0 == qt || $0.hasPrefix(qt) }
                }) {
                    consider(92)
                }
            }

            if let s = best {
                scored.append((win, s, idx))
            }
        }

        scored.sort { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
            return lhs.2 < rhs.2
        }
        return Array(scored.prefix(limit).map(\.0))
    }
}
