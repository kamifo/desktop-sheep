import WinSDK

// Small helpers for the Win32 API: macros Swift can't import, wide strings, a clock, and the
// mapping between SheepCore's coordinates and Windows screen pixels.

extension String {
    /// NUL-terminated UTF-16, for `LPCWSTR` parameters.
    var wide: [WCHAR] { Array(utf16) + [0] }
}

func loword(_ value: UInt64) -> UInt16 { UInt16(truncatingIfNeeded: value) }
func hiword(_ value: UInt64) -> UInt16 { UInt16(truncatingIfNeeded: value >> 16) }

/// Copies a string into a fixed-size WCHAR array that Swift imports as a tuple (e.g. `szTip`).
func setWideTuple<T>(_ tuple: inout T, _ text: String) {
    withUnsafeMutableBytes(of: &tuple) { buffer in
        let capacity = buffer.count / MemoryLayout<WCHAR>.size
        let units = Array(text.utf16.prefix(capacity - 1)) + [0]
        for (i, unit) in units.enumerated() {
            buffer.storeBytes(of: unit, toByteOffset: i * MemoryLayout<WCHAR>.size, as: WCHAR.self)
        }
    }
}

/// `MAKEINTRESOURCEW`.
func intResource(_ id: Int) -> UnsafePointer<WCHAR>? { UnsafePointer(bitPattern: id) }

/// `HKEY_CURRENT_USER` (a sign-extended constant handle).
let hkeyCurrentUser = HKEY(bitPattern: UInt(bitPattern: Int(Int32(bitPattern: 0x8000_0001))))

/// Seconds from a monotonic high-resolution clock (like `CACurrentMediaTime`).
enum Clock {
    private static let frequency: Double = {
        var f = LARGE_INTEGER()
        QueryPerformanceFrequency(&f)
        return Double(f.QuadPart)
    }()

    static func now() -> Double {
        var c = LARGE_INTEGER()
        QueryPerformanceCounter(&c)
        return Double(c.QuadPart) / frequency
    }
}

/// SheepCore works in AppKit-style points: origin at the bottom-left of the primary display,
/// y growing upward. Windows uses physical pixels with the origin at the top-left of the
/// primary display and y growing downward. `Screen` converts between the two, scaling by the
/// primary display's DPI so pets move at the same apparent speed as on a Mac.
enum Screen {
    /// Physical pixels per point (1.0 at 96 DPI, 1.5 at 144 DPI…).
    nonisolated(unsafe) private(set) static var scale = 1.0
    /// Height of the primary display in pixels (its top edge is y = 0).
    nonisolated(unsafe) private(set) static var primaryHeight = 1080.0

    static func refresh() {
        scale = Double(GetDpiForSystem()) / 96
        let primary = MonitorFromPoint(POINT(x: 0, y: 0), DWORD(MONITOR_DEFAULTTOPRIMARY))
        var info = MONITORINFO()
        info.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
        if GetMonitorInfoW(primary, &info) {
            primaryHeight = Double(info.rcMonitor.bottom)
        }
    }

    /// A Windows pixel rectangle as a SheepCore rect.
    static func rect(_ r: RECT) -> (x: Double, y: Double, width: Double, height: Double) {
        (Double(r.left) / scale, (primaryHeight - Double(r.bottom)) / scale,
         Double(r.right - r.left) / scale, Double(r.bottom - r.top) / scale)
    }

    /// A Windows pixel point as SheepCore coordinates.
    static func point(x: Int32, y: Int32) -> (x: Double, y: Double) {
        (Double(x) / scale, (primaryHeight - Double(y)) / scale)
    }

    /// Top-left pixel of a window whose bottom-left corner is at the given point and whose
    /// height is `heightPixels`.
    static func windowOrigin(x: Double, y: Double, heightPixels: Int) -> POINT {
        POINT(x: Int32((x * scale).rounded()), y: Int32((primaryHeight - y * scale).rounded()) - Int32(heightPixels))
    }

    /// The mouse cursor in SheepCore coordinates.
    static func mouse() -> (x: Double, y: Double) {
        var p = POINT()
        GetCursorPos(&p)
        return point(x: p.x, y: p.y)
    }
}

/// `TrackPopupMenuEx` as declared in C. Swift imports its `BOOL` result as `Bool`, but with
/// `TPM_RETURNCMD` it returns the chosen command id, so call it through an `Int32` signature.
let trackPopupMenuEx: @convention(c) (HMENU?, UINT, Int32, Int32, HWND?, UnsafeMutableRawPointer?) -> Int32 = {
    let user32 = GetModuleHandleW("user32.dll".wide)
    return unsafeBitCast(GetProcAddress(user32, "TrackPopupMenuEx"),
                         to: (@convention(c) (HMENU?, UINT, Int32, Int32, HWND?, UnsafeMutableRawPointer?) -> Int32).self)
}()

/// The current module (for window classes and hooks).
let hInstance: HINSTANCE? = GetModuleHandleW(nil)

func messageBox(_ text: String, title: String, flags: Int32) -> Int32 {
    MessageBoxW(nil, text.wide, title.wide, UINT(flags) | UINT(MB_SETFOREGROUND) | UINT(MB_TOPMOST))
}
