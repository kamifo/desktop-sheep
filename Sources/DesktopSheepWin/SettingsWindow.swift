import SheepCore
import WinSDK

/// The settings window, built from standard Win32 controls (no resource file needed).
/// Layout is in 96-DPI units, scaled to the window's DPI.
final class SettingsWindow {
    static let className = "DesktopSheep.Settings"

    private let store: SettingsStore
    private(set) var hwnd: HWND?
    private var font: HFONT?
    private var dpi: UINT = 96
    private var controls: [Int: HWND] = [:]

    private enum ID {
        static let animal = 1001, count = 1002, entry = 1003, finale = 1004
        static let windows = 1010, walkOff = 1011, newPet = 1012, sounds = 1013, time = 1014, season = 1015
        static let speed = 1020, speedLabel = 1021
        static let behaviorBase = 1100
    }

    private static let behaviors = PetSettings.toggleableBehaviors

    init(store: SettingsStore) {
        self.store = store
        store.observe { [weak self] _ in self?.refresh() }
    }

    func show() {
        if hwnd == nil { create() }
        refresh()
        ShowWindow(hwnd, SW_SHOWNORMAL)
        SetForegroundWindow(hwnd)
    }

    // MARK: Building

    private func create() {
        var icc = INITCOMMONCONTROLSEX(dwSize: DWORD(MemoryLayout<INITCOMMONCONTROLSEX>.size), dwICC: DWORD(ICC_BAR_CLASSES))
        InitCommonControlsEx(&icc)

        var wc = WNDCLASSEXW()
        wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        wc.lpfnWndProc = settingsWindowProc
        wc.hInstance = hInstance
        wc.hCursor = LoadCursorW(nil, intResource(32512)) // IDC_ARROW
        wc.hbrBackground = HBRUSH(bitPattern: Int(COLOR_BTNFACE + 1))
        wc.hIcon = Sprites.shared.makeIcon(size: Int(GetSystemMetrics(SM_CXICON)))
        wc.hIconSm = Sprites.shared.makeIcon(size: Int(GetSystemMetrics(SM_CXSMICON)))
        let name = Self.className.wide
        name.withUnsafeBufferPointer { wc.lpszClassName = $0.baseAddress; RegisterClassExW(&wc) }

        dpi = GetDpiForSystem()
        let style = DWORD(WS_OVERLAPPED) | DWORD(WS_CAPTION) | DWORD(WS_SYSMENU) | DWORD(WS_MINIMIZEBOX)
        hwnd = CreateWindowExW(DWORD(WS_EX_CONTROLPARENT), Self.className.wide, "Desktop Sheep Settings".wide, style,
                               CW_USEDEFAULT, CW_USEDEFAULT, 100, 100, nil, nil, hInstance, nil)
        dpi = GetDpiForWindow(hwnd)
        makeFont()
        layOut(style: style)
    }

    private func makeFont() {
        var metrics = NONCLIENTMETRICSW()
        metrics.cbSize = UINT(MemoryLayout<NONCLIENTMETRICSW>.size)
        SystemParametersInfoForDpi(UINT(SPI_GETNONCLIENTMETRICS), metrics.cbSize, &metrics, 0, dpi)
        font = CreateFontIndirectW(&metrics.lfMessageFont)
    }

    private func px(_ v: Int) -> Int32 { Int32(MulDiv(Int32(v), Int32(dpi), 96)) }

    @discardableResult
    private func add(_ cls: String, _ text: String, id: Int, style: Int32, x: Int, y: Int, w: Int, h: Int) -> HWND? {
        let fullStyle = DWORD(WS_CHILD) | DWORD(WS_VISIBLE) | DWORD(UInt32(bitPattern: style))
        let control = CreateWindowExW(0, cls.wide, text.wide, fullStyle, px(x), px(y), px(w), px(h),
                                      hwnd, HMENU(bitPattern: id), hInstance, nil)
        SendMessageW(control, UINT(WM_SETFONT), WPARAM(UInt(bitPattern: font)), 1)
        if id != 0 { controls[id] = control }
        return control
    }

    private func label(_ text: String, y: Int) {
        add("STATIC", text, id: 0, style: SS_RIGHT, x: 12, y: y + 3, w: 110, h: 18)
    }

    private func combo(_ id: Int, items: [String], y: Int) {
        let box = add("COMBOBOX", "", id: id, style: CBS_DROPDOWNLIST | WS_TABSTOP | WS_VSCROLL, x: 130, y: y, w: 220, h: 300)
        for item in items {
            item.wide.withUnsafeBufferPointer { text in
                _ = SendMessageW(box, UINT(CB_ADDSTRING), 0, LPARAM(Int(bitPattern: text.baseAddress)))
            }
        }
    }

    private func check(_ id: Int, _ text: String, x: Int = 130, y: Int, w: Int = 330) {
        add("BUTTON", text, id: id, style: BS_AUTOCHECKBOX | WS_TABSTOP, x: x, y: y, w: w, h: 20)
    }

    private func layOut(style: DWORD) {
        var y = 14
        let row = 30, line = 22
        label("Animal:", y: y)
        combo(ID.animal, items: AnimalChoice.all.map(\.title), y: y)
        y += row
        label("Number of pets:", y: y)
        combo(ID.count, items: (0...PetSettings.maxPets).map(String.init), y: y)
        y += row
        label("Entry style:", y: y)
        combo(ID.entry, items: EntryStyle.allCases.map(\.title), y: y)
        y += row
        label("Grand finale:", y: y)
        combo(ID.finale, items: FinaleStyle.allCases.map(\.title), y: y)
        y += row + 4

        label("Wandering:", y: y - 3)
        check(ID.windows, "Walk on top of windows", y: y)
        check(ID.walkOff, "Walk off the screen edge and leave", y: y + line)
        check(ID.newPet, "…and sometimes a new pet shows up later", y: y + 2 * line)
        y += 3 * line + 10

        label("Speed:", y: y)
        let slider = add("msctls_trackbar32", "", id: ID.speed, style: TBS_HORZ | TBS_NOTICKS | WS_TABSTOP,
                         x: 126, y: y, w: 190, h: 26)
        // Quarter steps from 0.25× to 3×.
        let steps = Int(PetSettings.speedRange.upperBound * 4)
        SendMessageW(slider, UINT(TBM_SETRANGE), 1, LPARAM(steps << 16 | 1))
        add("STATIC", "", id: ID.speedLabel, style: 0, x: 322, y: y + 4, w: 60, h: 18)
        y += row + 2

        label("Sound:", y: y - 3)
        check(ID.sounds, "Play sounds (bleats, meows, barks…)", y: y)
        y += line + 10
        label("Calendar:", y: y - 3)
        check(ID.time, "Sleepier at night, livelier in the morning", y: y)
        check(ID.season, "Seasonal touches (December hats, October pumpkins)", y: y + line)
        y += 2 * line + 10

        label("Behaviors:", y: y - 3)
        // Two columns of checkboxes.
        let half = (Self.behaviors.count + 1) / 2
        for (i, behavior) in Self.behaviors.enumerated() {
            let column = i / half, rowIndex = i % half
            check(ID.behaviorBase + i, Self.title(for: behavior), x: 130 + column * 200, y: y + rowIndex * line, w: 196)
        }
        y += half * line + 12

        // Size the window so the client area fits the controls.
        var rect = RECT(left: 0, top: 0, right: px(540), bottom: px(y))
        AdjustWindowRectExForDpi(&rect, style, false, DWORD(WS_EX_CONTROLPARENT), dpi)
        let width = rect.right - rect.left, height = rect.bottom - rect.top
        // Centered on the primary display's work area.
        var work = RECT()
        SystemParametersInfoW(UINT(SPI_GETWORKAREA), 0, &work, 0)
        SetWindowPos(hwnd, nil, work.left + (work.right - work.left - width) / 2, work.top + (work.bottom - work.top - height) / 2,
                     width, height, UINT(SWP_NOZORDER))
    }

    static func title(for behavior: Behavior) -> String {
        switch behavior {
        case .walk: return "Walk"
        case .run: return "Run"
        case .sit: return "Sit"
        case .sleep: return "Sleep"
        case .eat: return "Eat (grass, fish, bones…)"
        case .call: return "Call (bleat, meow, bark…)"
        case .climb: return "Climb walls and windows"
        case .hang: return "Hang from window edges"
        case .tumble: return "Trip and tumble"
        case .dig: return "Dig"
        case .butterfly: return "Chase butterflies"
        case .yawn: return "Yawn (contagious)"
        case .nuzzle: return "Nuzzle"
        case .chase: return "Chase and tag"
        case .follow: return "Follow the leader"
        case .playFight: return "Play-fight"
        case .ride: return "Stack up on each other"
        case .chaseCursor: return "Chase the mouse cursor"
        case .startled: return "Startle at fast mouse moves"
        case .peek: return "Peek out from behind windows"
        case .menuNap: return "Nap on a top taskbar"
        default: return behavior.rawValue.capitalized
        }
    }

    // MARK: State

    private func setCheck(_ id: Int, _ on: Bool) {
        SendMessageW(controls[id], UINT(BM_SETCHECK), WPARAM(on ? BST_CHECKED : BST_UNCHECKED), 0)
    }

    private func isChecked(_ id: Int) -> Bool {
        SendMessageW(controls[id], UINT(BM_GETCHECK), 0, 0) == LRESULT(BST_CHECKED)
    }

    private func select(_ id: Int, _ index: Int) { SendMessageW(controls[id], UINT(CB_SETCURSEL), WPARAM(index), 0) }

    private func selection(_ id: Int) -> Int { Int(SendMessageW(controls[id], UINT(CB_GETCURSEL), 0, 0)) }

    private func refresh() {
        guard hwnd != nil else { return }
        let s = store.settings
        select(ID.animal, AnimalChoice.all.firstIndex(of: s.animal) ?? 0)
        select(ID.count, s.petCount)
        select(ID.entry, EntryStyle.allCases.firstIndex(of: s.entryStyle) ?? 0)
        select(ID.finale, FinaleStyle.allCases.firstIndex(of: s.finaleStyle) ?? 0)
        setCheck(ID.windows, s.walkOnWindows)
        setCheck(ID.walkOff, s.walkOffScreen)
        setCheck(ID.newPet, s.newPetAfterWalkOff)
        EnableWindow(controls[ID.newPet], s.walkOffScreen)
        setCheck(ID.sounds, s.sounds)
        setCheck(ID.time, s.timeOfDay)
        setCheck(ID.season, s.seasonalTouches)
        SendMessageW(controls[ID.speed], UINT(TBM_SETPOS), 1, LPARAM((s.speed * 4).rounded()))
        SetWindowTextW(controls[ID.speedLabel], (Self.speedText(s.speed)).wide)
        for (i, behavior) in Self.behaviors.enumerated() { setCheck(ID.behaviorBase + i, s.isEnabled(behavior)) }
    }

    /// "1×", "1.25×", "0.5×".
    static func speedText(_ speed: Double) -> String {
        var text = String(speed)
        if text.hasSuffix(".0") { text.removeLast(2) }
        return text + "×"
    }

    fileprivate func command(id: Int, code: Int32) {
        switch id {
        case ID.animal, ID.count, ID.entry, ID.finale:
            guard code == CBN_SELCHANGE else { return }
            let i = selection(id)
            guard i >= 0 else { return }
            switch id {
            case ID.animal: store.update { $0.animal = AnimalChoice.all[i] }
            case ID.count: store.update { $0.petCount = i }
            case ID.entry: store.update { $0.entryStyle = EntryStyle.allCases[i] }
            default: store.update { $0.finaleStyle = FinaleStyle.allCases[i] }
            }
        case ID.windows: store.update { $0.walkOnWindows = isChecked(id) }
        case ID.walkOff: store.update { $0.walkOffScreen = isChecked(id) }
        case ID.newPet: store.update { $0.newPetAfterWalkOff = isChecked(id) }
        case ID.sounds: store.update { $0.sounds = isChecked(id) }
        case ID.time: store.update { $0.timeOfDay = isChecked(id) }
        case ID.season: store.update { $0.seasonalTouches = isChecked(id) }
        case ID.behaviorBase..<(ID.behaviorBase + Self.behaviors.count):
            let checked = isChecked(id)
            store.update { $0.setEnabled(Self.behaviors[id - ID.behaviorBase], checked) }
        default: break
        }
    }

    fileprivate func sliderMoved() {
        let position = SendMessageW(controls[ID.speed], UINT(TBM_GETPOS), 0, 0)
        store.update { $0.speed = Double(position) / 4 }
        SetWindowTextW(controls[ID.speedLabel], Self.speedText(store.settings.speed).wide)
    }

    fileprivate func dpiChanged(_ suggested: RECT) {
        // Rebuild the controls at the new size.
        var child = GetWindow(hwnd, UINT(GW_CHILD))
        while let c = child {
            child = GetWindow(c, UINT(GW_HWNDNEXT))
            DestroyWindow(c)
        }
        controls = [:]
        if let font { DeleteObject(font) }
        dpi = GetDpiForWindow(hwnd)
        makeFont()
        let style = DWORD(truncatingIfNeeded: GetWindowLongPtrW(hwnd, GWL_STYLE))
        layOut(style: style)
        SetWindowPos(hwnd, nil, suggested.left, suggested.top, 0, 0, UINT(SWP_NOZORDER | SWP_NOSIZE))
        refresh()
    }
}

private func settingsWindowProc(_ hwnd: HWND?, _ msg: UINT, _ wParam: WPARAM, _ lParam: LPARAM) -> LRESULT {
    guard let window = App.shared?.settingsWindowIfCreated, window.hwnd == hwnd else {
        return DefWindowProcW(hwnd, msg, wParam, lParam)
    }
    switch Int32(msg) {
    case WM_COMMAND:
        window.command(id: Int(loword(wParam)), code: Int32(hiword(wParam)))
        return 0
    case WM_HSCROLL:
        window.sliderMoved()
        return 0
    case WM_DPICHANGED:
        if let rect = UnsafePointer<RECT>(bitPattern: Int(lParam)) { window.dpiChanged(rect.pointee) }
        return 0
    case WM_CLOSE:
        // Keep the window around for next time.
        ShowWindow(hwnd, SW_HIDE)
        return 0
    default:
        return DefWindowProcW(hwnd, msg, wParam, lParam)
    }
}
