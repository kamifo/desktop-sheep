import Foundation
import SheepCore
import WinSDK

/// The Windows counterpart of the macOS `AppDelegate`: a notification-area (tray) icon with the
/// menu, the 30 fps simulation loop, the flock of pet windows, treats and sounds.
final class App {
    nonisolated(unsafe) static var shared: App?

    static let mainClassName = "DesktopSheep.Main"
    private static let trayMessage = UINT(WM_APP) + 1
    private static let treatClickMessage = UINT(WM_APP) + 2
    private static let tickTimer: UINT_PTR = 1

    private(set) var hwnd: HWND?
    private let store = SettingsStore()
    private lazy var settingsWindow = SettingsWindow(store: store)
    private var flock: [PetController] = []
    private var lastTick = Clock.now()
    private var lastScan = 0.0
    private var lastRaise = 0.0
    private var world = World(screens: [])
    private var rng = SystemRandomNumberGenerator()
    /// How many pets there were before the last finale, so they can be brought back.
    private var petsBeforeFinale = 0
    private let sounds = SoundPlayer()
    private var lastBehaviors: [UInt64: Behavior] = [:]
    private var treats: [Treat] = []
    private var treatWindows: [Int: TreatWindow] = [:]
    private var nextTreatID = 1
    private var lastMouse = (x: 0.0, y: 0.0)
    private var mouseHook: HHOOK?
    /// Times (Clock.now) when a new pet will show up after one walked off.
    private var pendingArrivals: [Double] = []
    private var currentAnimalChoice: AnimalChoice?
    private var trayIcon: HICON?
    private var taskbarCreatedMessage: UINT = 0
    /// Re-applies the config when the hour changes (night falls, a new month starts…).
    private var lastHour = -1

    var settingsWindowIfCreated: SettingsWindow { settingsWindow }

    func controller(for hwnd: HWND) -> PetController? { flock.first { $0.window.hwnd == hwnd } }

    // MARK: Launch

    func start() {
        if let count = Self.countArgument() {
            store.persists = false
            store.update { $0.petCount = count }
        }
        LayeredWindow.registerClass()
        registerMainClass()
        hwnd = CreateWindowExW(DWORD(WS_EX_TOOLWINDOW), Self.mainClassName.wide, "Desktop Sheep".wide, DWORD(WS_POPUP),
                               0, 0, 0, 0, nil, nil, hInstance, nil)
        taskbarCreatedMessage = RegisterWindowMessageW("TaskbarCreated".wide)
        addTrayIcon()
        rescan()
        syncFlock()
        currentAnimalChoice = store.settings.animal
        store.observe { [weak self] _ in self?.settingsChanged() }
        SetTimer(hwnd, Self.tickTimer, 1000 / 30, nil)
        // Alt-click anywhere drops a treat (the macOS version uses Option-click).
        mouseHook = SetWindowsHookExW(WH_MOUSE_LL, mouseHookProc, hInstance, 0)
    }

    /// `--count N` on the command line sets the number of pets; nothing is saved in that session.
    static func countArgument() -> Int? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--count"), i + 1 < args.count else { return nil }
        return Int(args[i + 1])
    }

    private func registerMainClass() {
        var wc = WNDCLASSEXW()
        wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        wc.lpfnWndProc = mainWindowProc
        wc.hInstance = hInstance
        let name = Self.mainClassName.wide
        name.withUnsafeBufferPointer { wc.lpszClassName = $0.baseAddress; RegisterClassExW(&wc) }
    }

    func quit() {
        if let mouseHook { UnhookWindowsHookEx(mouseHook) }
        removeTrayIcon()
        for controller in flock { controller.close() }
        flock = []
        for window in treatWindows.values { window.close() }
        PostQuitMessage(0)
    }

    fileprivate func handle(_ msg: UINT, _ wParam: WPARAM, _ lParam: LPARAM) -> LRESULT? {
        switch msg {
        case UINT(WM_TIMER) where wParam == Self.tickTimer:
            tick()
            return 0
        case Self.trayMessage:
            switch Int32(truncatingIfNeeded: lParam) {
            case WM_LBUTTONUP, WM_RBUTTONUP: showTrayMenu()
            case WM_LBUTTONDBLCLK: settingsWindow.show()
            default: break
            }
            return 0
        case Self.treatClickMessage:
            dropTreat(at: Screen.point(x: Int32(truncatingIfNeeded: Int(wParam)), y: Int32(truncatingIfNeeded: lParam)))
            return 0
        case taskbarCreatedMessage where taskbarCreatedMessage != 0:
            // Explorer restarted; the tray icon has to be added again.
            addTrayIcon()
            return 0
        case UINT(WM_DISPLAYCHANGE), UINT(WM_DPICHANGED), UINT(WM_SETTINGCHANGE):
            rescan()
            return nil
        default:
            return nil
        }
    }

    // MARK: Tray icon and menu

    private func trayData() -> NOTIFYICONDATAW {
        var data = NOTIFYICONDATAW()
        data.cbSize = DWORD(MemoryLayout<NOTIFYICONDATAW>.size)
        data.hWnd = hwnd
        data.uID = 1
        return data
    }

    private func addTrayIcon() {
        if trayIcon == nil {
            trayIcon = Sprites.shared.makeIcon(size: Int(GetSystemMetricsForDpi(SM_CXSMICON, GetDpiForSystem())))
        }
        var data = trayData()
        data.uFlags = UINT(NIF_ICON | NIF_MESSAGE | NIF_TIP)
        data.uCallbackMessage = Self.trayMessage
        data.hIcon = trayIcon
        setWideTuple(&data.szTip, "Desktop Sheep")
        Shell_NotifyIconW(DWORD(NIM_ADD), &data)
    }

    private func removeTrayIcon() {
        var data = trayData()
        Shell_NotifyIconW(DWORD(NIM_DELETE), &data)
    }

    /// Shows a popup menu at the cursor and returns the chosen command (0 if dismissed).
    func trackPopupMenu(_ menu: HMENU?) -> Int {
        var p = POINT()
        GetCursorPos(&p)
        // The owner must be in the foreground, or the menu won't close when clicking elsewhere.
        SetForegroundWindow(hwnd)
        let flags = UINT(TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON | TPM_BOTTOMALIGN)
        let choice = trackPopupMenuEx(menu, flags, p.x, p.y, hwnd, nil)
        PostMessageW(hwnd, UINT(WM_NULL), 0, 0)
        return Int(choice)
    }

    private enum Command: Int {
        case bringBack = 1, addPet, removePet, walkOnWindows, dropTreat, settings, sounds, launchAtLogin, quit
        static let animalBase = 100, entryBase = 200, finaleBase = 300
    }

    private func showTrayMenu() {
        let s = store.settings
        func item(_ menu: HMENU?, _ title: String, _ id: Int, checked: Bool = false, enabled: Bool = true) {
            var flags = UINT(MF_STRING)
            if checked { flags |= UINT(MF_CHECKED) }
            if !enabled { flags |= UINT(MF_GRAYED) }
            AppendMenuW(menu, flags, UINT_PTR(id), title.wide)
        }
        func submenu(_ menu: HMENU?, _ title: String, _ sub: HMENU?, enabled: Bool = true) {
            var flags = UINT(MF_POPUP)
            if !enabled { flags |= UINT(MF_GRAYED) }
            AppendMenuW(menu, flags, UINT_PTR(UInt(bitPattern: UnsafeRawPointer(sub))), title.wide)
        }
        func separator(_ menu: HMENU?) { AppendMenuW(menu, UINT(MF_SEPARATOR), 0, nil) }

        let menu = CreatePopupMenu()
        if flock.isEmpty && petsBeforeFinale > 0 {
            item(menu, petsBeforeFinale == 1 ? "Bring Back a Pet" : "Bring Back \(petsBeforeFinale) Pets", Command.bringBack.rawValue)
        }
        item(menu, "Add Pet", Command.addPet.rawValue, enabled: flock.count < PetSettings.maxPets)
        item(menu, "Remove Pet", Command.removePet.rawValue, enabled: !flock.isEmpty)
        let animals = CreatePopupMenu()
        for (i, choice) in AnimalChoice.all.enumerated() {
            item(animals, choice.title, Command.animalBase + i, checked: choice == s.animal)
        }
        submenu(menu, "Animal (All Pets)", animals)
        let entries = CreatePopupMenu()
        for (i, style) in EntryStyle.allCases.enumerated() {
            item(entries, style.title, Command.entryBase + i, checked: style == s.entryStyle)
        }
        submenu(menu, "New Pets Arrive By", entries)
        let finales = CreatePopupMenu()
        for (i, style) in FinaleStyle.allCases.enumerated() {
            item(finales, style.title + "…", Command.finaleBase + i, checked: style == s.finaleStyle)
        }
        submenu(menu, "Grand Finale", finales,
                enabled: flock.contains { $0.sheep.behavior != .countdown && $0.sheep.behavior != .finale })
        separator(menu)
        item(menu, "Walk on Windows", Command.walkOnWindows.rawValue, checked: s.walkOnWindows)
        item(menu, "Drop a Treat (or Alt-click anywhere)", Command.dropTreat.rawValue)
        item(menu, "Settings…", Command.settings.rawValue)
        item(menu, "Sounds", Command.sounds.rawValue, checked: s.sounds)
        item(menu, "Launch at Login", Command.launchAtLogin.rawValue, checked: LaunchAtLogin.isEnabled)
        separator(menu)
        item(menu, "Quit Desktop Sheep", Command.quit.rawValue)

        let choice = trackPopupMenu(menu)
        DestroyMenu(menu) // also destroys the submenus
        perform(choice)
    }

    private func perform(_ choice: Int) {
        switch choice {
        case Command.animalBase..<(Command.animalBase + AnimalChoice.all.count):
            store.update { $0.animal = AnimalChoice.all[choice - Command.animalBase] }
        case Command.entryBase..<(Command.entryBase + EntryStyle.allCases.count):
            store.update { $0.entryStyle = EntryStyle.allCases[choice - Command.entryBase] }
        case Command.finaleBase..<(Command.finaleBase + FinaleStyle.allCases.count):
            startFinale(FinaleStyle.allCases[choice - Command.finaleBase])
        default:
            switch Command(rawValue: choice) {
            case .bringBack: bringBackPets()
            case .addPet: store.update { $0.petCount += 1 }
            case .removePet: store.update { $0.petCount -= 1 }
            case .walkOnWindows: store.update { $0.walkOnWindows.toggle() }
            case .dropTreat: dropTreatNearPet()
            case .settings: settingsWindow.show()
            case .sounds: store.update { $0.sounds.toggle() }
            case .launchAtLogin: LaunchAtLogin.toggle()
            case .quit: quit()
            case nil: break
            }
        }
    }

    // MARK: Actions

    /// Sounds for what pets just started doing.
    private func playSounds(for pets: [Pet], now: Double) {
        defer { lastBehaviors = Dictionary(uniqueKeysWithValues: pets.map { ($0.id, $0.behavior) }) }
        guard store.settings.sounds else { return }
        for pet in pets where lastBehaviors[pet.id] != pet.behavior && lastBehaviors[pet.id] != nil {
            switch pet.behavior {
            case .call: sounds.play(.call(for: pet.animal), now: now)
            case .impact, .tumble: sounds.play(.thud, now: now)
            case .startled: sounds.play(.pop, now: now)
            case .finale: sounds.play(.finale(pet.finaleStyle), now: now)
            default: break
            }
        }
    }

    private func startFinale(_ style: FinaleStyle) {
        store.update { $0.finaleStyle = style }
        let count = flock.count
        guard count > 0 else { return }
        let text = (count == 1 ? "Your pet will " : "All \(count) pets will ") + style.phrase
            + " after a short countdown. You can bring them back afterwards."
        guard messageBox(text, title: "Grand finale?", flags: MB_OKCANCEL | MB_ICONQUESTION) == IDOK else { return }
        petsBeforeFinale = count
        for controller in flock { controller.sheep.beginFinale(style: style) }
    }

    private func dropTreatNearPet() {
        // Over a random pet, or the middle of the main screen.
        if let pet = flock.randomElement()?.sheep {
            dropTreat(at: (pet.x + Double.random(in: -150...150, using: &rng), pet.y + 200))
        } else if let s = world.screens.first {
            dropTreat(at: (s.minX + s.width / 2, s.maxY - 100))
        }
    }

    private func dropTreat(at point: (x: Double, y: Double)) {
        guard treats.count < 10 else { return }
        let treat = Treat(id: nextTreatID, x: point.x, y: point.y)
        nextTreatID += 1
        treats.append(treat)
        let window = TreatWindow(id: treat.id)
        window.move(to: treat)
        treatWindows[treat.id] = window
    }

    fileprivate func postTreatClick(_ p: POINT) {
        PostMessageW(hwnd, Self.treatClickMessage, WPARAM(UInt32(bitPattern: p.x)), LPARAM(p.y))
    }

    private func bringBackPets() {
        let count = petsBeforeFinale
        petsBeforeFinale = 0
        store.update { $0.petCount = count }
    }

    // MARK: Flock

    private func settingsChanged() {
        rescan()
        syncFlock()
        // Choosing an animal for all pets converts the existing ones too.
        if store.settings.animal != currentAnimalChoice {
            currentAnimalChoice = store.settings.animal
            for controller in flock {
                controller.sheep.animal = store.settings.animal.pick(using: &rng)
                controller.render()
            }
        }
        let config = currentConfig()
        for controller in flock { controller.sheep.apply(config) }
    }

    /// Settings plus the current time of day and season.
    private func currentConfig() -> PetConfig {
        var config = PetConfig()
        let now = Calendar.current.dateComponents([.hour, .month], from: Date())
        store.settings.apply(to: &config, hour: now.hour ?? 12, month: now.month ?? 1)
        return config
    }

    /// Adds or removes pets to match the configured count.
    private func syncFlock() {
        guard !world.screens.isEmpty else { return }
        while flock.count > store.settings.petCount { flock.removeLast().close() }
        while flock.count < store.settings.petCount {
            let config = currentConfig()
            let animal = store.settings.animal.pick(using: &rng)
            let pet = Pet.spawn(in: world, rng: &rng, animal: animal, entry: store.settings.entryStyle, config: config)
            guard let controller = PetController(sheep: pet) else { break }
            flock.append(controller)
        }
    }

    // MARK: Loop

    private func rescan() {
        world = DesktopScanner.world(headroom: Sprites.shared.size.height, includeWindows: store.settings.walkOnWindows)
        lastScan = Clock.now()
    }

    private func tick() {
        let now = Clock.now()
        let dt = min(now - lastTick, 0.1)
        lastTick = now
        if now - lastScan > 0.4 { rescan() }
        if now - lastRaise > 2 {
            // Stay above other always-on-top windows such as the taskbar.
            lastRaise = now
            for controller in flock { controller.window.raise() }
            for window in treatWindows.values { window.raise() }
        }
        let hour = Calendar.current.component(.hour, from: Date())
        if hour != lastHour {
            lastHour = hour
            let config = currentConfig()
            for controller in flock { controller.sheep.apply(config) }
        }
        if let due = pendingArrivals.firstIndex(where: { $0 <= now }) {
            pendingArrivals.remove(at: due)
            if store.settings.walkOffScreen && flock.count < PetSettings.maxPets { store.update { $0.petCount += 1 } }
        }

        let mouse = Screen.mouse()
        var pets = flock.map(\.sheep)
        for i in pets.indices {
            pets[i].step(dt: dt, world: Social.world(world, for: i, in: pets), rng: &rng)
        }
        Social.interact(&pets, dt: dt, rng: &rng)
        let speed = hypot(mouse.x - lastMouse.x, mouse.y - lastMouse.y) / max(dt, 1.0 / 120)
        lastMouse = mouse
        Cursor.react(&pets, cursor: CursorInput(x: mouse.x, y: mouse.y, speed: speed), dt: dt, rng: &rng)
        Cursor.step(&treats, pets: &pets, world: world, dt: dt, rng: &rng)
        playSounds(for: pets, now: now)
        for (id, window) in treatWindows {
            if let treat = treats.first(where: { $0.id == id }) { window.move(to: treat) } else {
                window.close()
                treatWindows[id] = nil
            }
        }
        for (controller, pet) in zip(flock, pets) {
            controller.sheep = pet
            controller.render()
            controller.updateClickThrough()
        }
        // Pets that finished their finale or walked off-screen leave for good.
        if flock.contains(where: { $0.sheep.isGone }) {
            for controller in flock where controller.sheep.isGone {
                controller.close()
                if controller.sheep.exit == .walkedOff && store.settings.newPetAfterWalkOff
                    && Double.random(in: 0..<1, using: &rng) < 0.6 {
                    pendingArrivals.append(now + Double.random(in: 15...60, using: &rng))
                }
            }
            flock.removeAll { $0.sheep.isGone }
            store.update { $0.petCount = flock.count }
        }
    }
}

private func mainWindowProc(_ hwnd: HWND?, _ msg: UINT, _ wParam: WPARAM, _ lParam: LPARAM) -> LRESULT {
    if let app = App.shared, app.hwnd == hwnd, let result = app.handle(msg, wParam, lParam) { return result }
    return DefWindowProcW(hwnd, msg, wParam, lParam)
}

/// Low-level mouse hook: Alt + left click anywhere drops a treat. Only posts a message, so
/// the click itself goes on to whatever was under the cursor.
private func mouseHookProc(_ code: Int32, _ wParam: WPARAM, _ lParam: LPARAM) -> LRESULT {
    if code == HC_ACTION, wParam == WPARAM(WM_LBUTTONDOWN), GetAsyncKeyState(VK_MENU) < 0,
       let info = UnsafePointer<MSLLHOOKSTRUCT>(bitPattern: Int(lParam)) {
        App.shared?.postTreatClick(info.pointee.pt)
    }
    return CallNextHookEx(nil, code, wParam, lParam)
}
