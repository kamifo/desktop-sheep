import SheepCore
import WinSDK

/// Reads the displays and the on-screen windows into a SheepCore `World`.
enum DesktopScanner {
    static func world(headroom: Double, includeWindows: Bool) -> World {
        Screen.refresh()
        let monitors = self.monitors()
        let screens = monitors.map { m -> Rect in
            let r = Screen.rect(m.work)
            return Rect(x: r.x, y: r.y, width: r.width, height: r.height)
        }
        // A taskbar docked at the top plays the part of the macOS menu bar (pets nap on it).
        let menuBars = monitors.compactMap { m -> Rect? in
            guard m.work.top > m.frame.top else { return nil }
            let r = Screen.rect(RECT(left: m.frame.left, top: m.frame.top, right: m.frame.right, bottom: m.work.top))
            return Rect(x: r.x, y: r.y, width: r.width, height: r.height)
        }
        var world = World(screens: screens)
        if includeWindows {
            let frames = windowFrames()
            world = World(
                screens: screens,
                windowTops: World.windowTops(frontToBack: frames, screens: screens, headroom: headroom),
                windows: frames
            )
        }
        world.menuBars = menuBars
        return world
    }

    // MARK: Monitors

    private struct Monitor {
        var frame: RECT
        var work: RECT
        var isPrimary: Bool
    }

    nonisolated(unsafe) private static var found: [Monitor] = []

    /// All displays, primary first.
    private static func monitors() -> [Monitor] {
        found = []
        EnumDisplayMonitors(nil, nil, { monitor, _, _, _ in
            var info = MONITORINFO()
            info.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
            if GetMonitorInfoW(monitor, &info) {
                DesktopScanner.found.append(Monitor(frame: info.rcMonitor, work: info.rcWork,
                                                    isPrimary: info.dwFlags & DWORD(MONITORINFOF_PRIMARY) != 0))
            }
            return true
        }, 0)
        return found.filter(\.isPrimary) + found.filter { !$0.isPrimary }
    }

    // MARK: Windows

    nonisolated(unsafe) private static var handles: [HWND] = []

    private static let ignoredClasses: Set<String> = [
        "Progman", "WorkerW", "Shell_TrayWnd", "Shell_SecondaryTrayWnd", "Windows.UI.Core.CoreWindow",
        "NotifyIconOverflowWindow", "TopLevelWindowForOverflowXamlIsland", "XamlExplorerHostIslandWindow",
    ]

    /// Frames of normal app windows, front to back, in SheepCore coordinates.
    static func windowFrames() -> [Rect] {
        handles = []
        EnumWindows({ hwnd, _ in
            if let hwnd { DesktopScanner.handles.append(hwnd) }
            return true
        }, 0)
        let ownPID = GetCurrentProcessId()
        let minWidth = 80 * Screen.scale, minHeight = 40 * Screen.scale

        return handles.compactMap { hwnd -> Rect? in
            guard IsWindowVisible(hwnd), !IsIconic(hwnd) else { return nil }
            var pid: DWORD = 0
            GetWindowThreadProcessId(hwnd, &pid)
            guard pid != ownPID else { return nil }
            let exStyle = DWORD(truncatingIfNeeded: GetWindowLongPtrW(hwnd, GWL_EXSTYLE))
            // Tool windows (palettes, overlays) and click-through overlays aren't solid ground.
            guard exStyle & DWORD(WS_EX_TOOLWINDOW) == 0, exStyle & DWORD(WS_EX_TRANSPARENT) == 0 else { return nil }
            var cloaked: DWORD = 0
            // Cloaked windows live on other virtual desktops or are suspended UWP apps.
            if DwmGetWindowAttribute(hwnd, DWORD(DWMWA_CLOAKED.rawValue), &cloaked, DWORD(MemoryLayout<DWORD>.size)) == S_OK,
               cloaked != 0 { return nil }
            guard !ignoredClasses.contains(className(hwnd)) else { return nil }
            var frame = RECT()
            // The visible frame, without the invisible resize borders around Windows 10/11 windows.
            if DwmGetWindowAttribute(hwnd, DWORD(DWMWA_EXTENDED_FRAME_BOUNDS.rawValue), &frame,
                                     DWORD(MemoryLayout<RECT>.size)) != S_OK {
                GetWindowRect(hwnd, &frame)
            }
            guard Double(frame.right - frame.left) >= minWidth, Double(frame.bottom - frame.top) >= minHeight
            else { return nil }
            let r = Screen.rect(frame)
            return Rect(x: r.x, y: r.y, width: r.width, height: r.height)
        }
    }

    private static func className(_ hwnd: HWND) -> String {
        var buffer = [WCHAR](repeating: 0, count: 256)
        let n = GetClassNameW(hwnd, &buffer, Int32(buffer.count))
        return String(decoding: buffer.prefix(Int(max(n, 0))), as: UTF16.self)
    }
}
