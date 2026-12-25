import AppKit
import Combine
import ServiceManagement

enum PointerStyle: String, Codable, CaseIterable, Identifiable {
    case yarn, dot
    var id: String { rawValue }
    var label: String {
        switch self {
        case .yarn: return "Mini yarn ball"
        case .dot: return "Simple dot"
        }
    }
}

enum DragMode: String, Codable, CaseIterable, Identifiable {
    case fade, hide, normal
    var id: String { rawValue }
    var label: String {
        switch self {
        case .fade: return "Fade & step back"
        case .hide: return "Hide while dragging"
        case .normal: return "Stay full size"
        }
    }
}

final class Model: ObservableObject {
    /// Tests set CATCURSOR_DIR and get their own settings, so they never touch the real ones.
    private let d = ProcessInfo.processInfo.environment["CATCURSOR_DIR"] == nil ? UserDefaults.standard : UserDefaults(suiteName: "local.catcursor.test")!
    private let file = Store.folder.appendingPathComponent("styles.json")
    @Published var custom: [Style] = [] { didSet { scheduleSave() } }
    @Published var selected: String { didSet { d.set(selected, forKey: "selected"); changed() } }
    @Published var enabled: Bool { didSet { d.set(enabled, forKey: "enabled"); onToggle?(enabled) } }
    @Published var size: Double { didSet { d.set(size, forKey: "size") } }
    @Published var opacity: Double { didSet { d.set(opacity, forKey: "opacity") } }
    @Published var hidePointer: Bool { didSet { d.set(hidePointer, forKey: "hidePointer") } }
    @Published var showDot: Bool { didSet { d.set(showDot, forKey: "showDot") } }
    @Published var pointerStyle: PointerStyle { didSet { d.set(pointerStyle.rawValue, forKey: "pointerStyle") } }
    @Published var replaceAllCursors: Bool { didSet { d.set(replaceAllCursors, forKey: "replaceAllCursors") } }
    @Published var hideTyping: Bool { didSet { d.set(hideTyping, forKey: "hideTyping") } }
    @Published var dragMode: DragMode { didSet { d.set(dragMode.rawValue, forKey: "dragMode") } }
    @Published var naps: Bool { didSet { d.set(naps, forKey: "naps") } }
    @Published var sounds: Bool { didSet { d.set(sounds, forKey: "sounds"); if !sounds { Sounds.shared.unload() } } }
    @Published var soundVolume: Double { didSet { d.set(soundVolume, forKey: "soundVolume") } }
    @Published var loginError: String?
    var onToggle: ((Bool) -> Void)?, onStyle: (() -> Void)?
    private var saving: DispatchWorkItem?

    init() {
        d.register(defaults: ["selected": "midnight", "enabled": true, "size": 72, "opacity": 1, "hidePointer": true, "showDot": true, "pointerStyle": PointerStyle.yarn.rawValue, "replaceAllCursors": true, "hideTyping": true, "dragMode": DragMode.fade.rawValue, "naps": true, "sounds": true, "soundVolume": 0.5])
        selected = d.string(forKey: "selected") ?? "midnight"; enabled = d.bool(forKey: "enabled")
        size = d.double(forKey: "size"); opacity = d.double(forKey: "opacity")
        hidePointer = d.bool(forKey: "hidePointer"); showDot = d.bool(forKey: "showDot")
        pointerStyle = PointerStyle(rawValue: d.string(forKey: "pointerStyle") ?? "") ?? .yarn
        replaceAllCursors = d.bool(forKey: "replaceAllCursors")
        hideTyping = d.bool(forKey: "hideTyping")
        dragMode = DragMode(rawValue: d.string(forKey: "dragMode") ?? "") ?? .fade
        naps = d.bool(forKey: "naps")
        sounds = d.bool(forKey: "sounds"); soundVolume = d.double(forKey: "soundVolume")
        if let x = try? Data(contentsOf: file) {
            if let l = try? JSONDecoder().decode([Style].self, from: x) { custom = l }
            else { try? FileManager.default.copyItem(at: file, to: Store.folder.appendingPathComponent("styles-unreadable-\(Int(Date().timeIntervalSince1970)).json")) }
        }
    }
    var all: [Style] { Style.builtins + custom }
    var current: Style { custom.first { $0.id == selected } ?? Style.builtins.first { $0.id == selected } ?? Style.builtins[0] }

    /// Changing a built-in style makes a copy first, so the originals always stay.
    func edit(_ change: (inout Style) -> Void) {
        var s = current; let old = s; change(&s)
        guard s != old else { return }
        if s.isBuiltin { s.id = UUID().uuidString; if s.name == old.name { s.name = "My \(old.name)" }; custom.append(s); selected = s.id }
        else if let i = custom.firstIndex(where: { $0.id == s.id }) { custom[i] = s; changed() }
    }
    func add(_ s: Style) { custom.append(s); selected = s.id }
    func duplicate() { var s = current; s.id = UUID().uuidString; s.name = "My \(s.name.replacingOccurrences(of: "My ", with: ""))"; add(s) }
    func remove(_ s: Style) { custom.removeAll { $0.id == s.id }; if selected == s.id { selected = "midnight" } }

    func choosePicture() {
        let p = NSOpenPanel(); p.allowedContentTypes = [.png, .jpeg, .gif, .webP, .heic, .tiff]; p.message = "Pick a picture. A PNG with a transparent background looks best."
        guard p.runModal() == .OK, let u = p.url else { return }
        let name = UUID().uuidString + "." + u.pathExtension
        do { try FileManager.default.copyItem(at: u, to: Store.folder.appendingPathComponent(name)); edit { $0.animal = .picture; $0.imageFile = name } }
        catch { NSAlert(error: error).runModal() }
    }

    var atLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send(); loginError = nil
            do { if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch { loginError = error.localizedDescription }
        }
    }
    func sound(_ a: Act) { if sounds { Sounds.shared.play(a, current.animal, volume: soundVolume) } }
    private func changed() { onStyle?() }
    private func scheduleSave() {
        saving?.cancel(); let w = DispatchWorkItem { [weak self] in self?.save() }; saving = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }
    func save() { if let x = try? JSONEncoder().encode(custom) { try? x.write(to: file, options: .atomic) } }
}
