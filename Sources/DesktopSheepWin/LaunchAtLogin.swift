import WinSDK

/// "Launch at Login" via the per-user `Run` registry key. No admin rights needed.
enum LaunchAtLogin {
    private static let runKey = #"Software\Microsoft\Windows\CurrentVersion\Run"#
    private static let valueName = "DesktopSheep"

    /// The command line that starts this executable.
    private static var command: String {
        var buffer = [WCHAR](repeating: 0, count: 32_768)
        let n = GetModuleFileNameW(nil, &buffer, DWORD(buffer.count))
        return "\"" + String(decoding: buffer.prefix(Int(n)), as: UTF16.self) + "\""
    }

    private static var registered: String? {
        var size: DWORD = 0
        guard RegGetValueW(hkeyCurrentUser, runKey.wide, valueName.wide, DWORD(RRF_RT_REG_SZ), nil, nil, &size)
            == ERROR_SUCCESS, size > 0 else { return nil }
        var buffer = [WCHAR](repeating: 0, count: Int(size) / 2 + 1)
        guard RegGetValueW(hkeyCurrentUser, runKey.wide, valueName.wide, DWORD(RRF_RT_REG_SZ), nil, &buffer, &size)
            == ERROR_SUCCESS else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }, as: UTF16.self)
    }

    /// On when the Run entry points at this executable (an entry for a moved copy counts as off).
    static var isEnabled: Bool { registered?.lowercased() == command.lowercased() }

    static func toggle() {
        let status: LSTATUS
        if isEnabled {
            status = RegDeleteKeyValueW(hkeyCurrentUser, runKey.wide, valueName.wide)
        } else {
            let value = command.wide
            status = RegSetKeyValueW(hkeyCurrentUser, runKey.wide, valueName.wide, DWORD(REG_SZ), value,
                                     DWORD(value.count * MemoryLayout<WCHAR>.size))
        }
        if status != ERROR_SUCCESS {
            _ = messageBox("Couldn't change Launch at Login (error \(status)).", title: "Desktop Sheep",
                           flags: MB_OK | MB_ICONWARNING)
        }
    }
}
