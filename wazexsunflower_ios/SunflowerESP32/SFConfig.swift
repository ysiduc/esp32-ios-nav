import Foundation
import UIKit

enum SFMapRenderMode: Int {
  case mapWithHud = 0
  case wazeScreenCapture = 1

  var title: String {
    switch self {
    case .mapWithHud: return "Bản đồ + HUD (Chạy nền)"
    case .wazeScreenCapture: return "Chụp màn hình Waze"
    }
  }
}

enum SFMapStyle: String, CaseIterable {
  case voyager = "voyager"
  case darkMatter = "dark_matter"
  case osmStandard = "osm_standard"

  var title: String {
    switch self {
    case .voyager: return "Sáng (Voyager)"
    case .darkMatter: return "Tối (Dark Matter)"
    case .osmStandard: return "Chuẩn OSM"
    }
  }

  func tileURL(z: Int, x: Int, y: Int) -> URL? {
    switch self {
    case .voyager:
      let sub = ["a", "b", "c"][abs(x + y) % 3]
      return URL(string: "https://\(sub).basemaps.cartocdn.com/rastertiles/voyager/\(z)/\(x)/\(y).png")
    case .darkMatter:
      let sub = ["a", "b", "c"][abs(x + y) % 3]
      return URL(string: "https://\(sub).basemaps.cartocdn.com/dark_all/\(z)/\(x)/\(y).png")
    case .osmStandard:
      return URL(string: "https://tile.openstreetmap.org/\(z)/\(x)/\(y).png")
    }
  }
}

final class SFConfig {
  static let shared = SFConfig()

  static let serviceFFE0 = "0000FFE0-0000-1000-8000-00805F9B34FB"
  static let charFFE1 = "0000FFE1-0000-1000-8000-00805F9B34FB"
  static let defaultApIp = "192.168.4.1"
  static let tcpStreamPort: UInt16 = 8081
  static let hotspotReversePort: UInt16 = 8082
  static let wsFallbackPort: UInt16 = 8080
  static let hlpLocalPort: UInt16 = 18080
  static let defaultApSsid = "Hoa hướng dương"
  static let defaultApPass = "12345678"
  static let defaultBleName = "Hoa hướng dương"
  static let maxWifiJpegBytes = 15500

  private let defaults = UserDefaults.standard
  private let lock = NSLock()

  static let didChangeNotification = Notification.Name("SFConfigDidChangeNotification")

  private enum Keys {
    static let enabled = "sunflower.enabled"
    static let bleName = "sunflower.bleName"
    static let blePeripheralId = "sunflower.blePeripheralId"
    static let bleMapStream = "sunflower.bleMapStream"
    static let mapMode = "sunflower.mapMode"
    static let mapStyle = "sunflower.mapStyle"
    static let minimapZoom = "sunflower.minimapZoom"
    static let fps = "sunflower.fps"
    static let brightness = "sunflower.brightness"
    static let theme = "sunflower.theme"
    static let man2Theme = "sunflower.man2Theme"
    static let previewScreen = "sunflower.previewScreen"
    static let apSsid = "sunflower.apSsid"
    static let apPass = "sunflower.apPass"
    static let hotspotMode = "sunflower.hotspotMode"
    static let hotspotSsid = "sunflower.hotspotSsid"
    static let hotspotPass = "sunflower.hotspotPass"
    static let showFloatingButton = "sunflower.showFloatingButton"
    static let lastEspStaIp = "sunflower.lastEspStaIp"
    static let forceNavScreen3 = "sunflower.forceNavScreen3"
    static let hlpHost = "WazeMod.hud.host"
  }

  private init() {
    defaults.register(defaults: [
      Keys.enabled: true,
      Keys.bleName: Self.defaultBleName,
      Keys.bleMapStream: true,
      Keys.mapMode: SFMapRenderMode.mapWithHud.rawValue,
      Keys.mapStyle: SFMapStyle.voyager.rawValue,
      Keys.minimapZoom: 17,
      Keys.fps: 18,
      Keys.brightness: 100,
      Keys.theme: 1,
      Keys.man2Theme: 0,
      Keys.previewScreen: 0,
      Keys.apSsid: Self.defaultApSsid,
      Keys.apPass: Self.defaultApPass,
      Keys.hotspotMode: false,
      Keys.hotspotSsid: "",
      Keys.hotspotPass: "",
      Keys.showFloatingButton: true,
      Keys.lastEspStaIp: "",
      Keys.forceNavScreen3: false
    ])
  }

  private func notifyChanged() {
    DispatchQueue.main.async {
      NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
    }
  }

  var enabled: Bool {
    get { lock.lock(); defer { lock.unlock() }; return defaults.bool(forKey: Keys.enabled) }
    set { lock.lock(); defaults.set(newValue, forKey: Keys.enabled); lock.unlock(); notifyChanged() }
  }

  var bleName: String {
    get {
      lock.lock(); defer { lock.unlock() }
      let v = defaults.string(forKey: Keys.bleName)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      return v.isEmpty ? Self.defaultBleName : v
    }
    set {
      lock.lock()
      defaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.bleName)
      lock.unlock()
      notifyChanged()
    }
  }

  var blePeripheralId: String {
    get { lock.lock(); defer { lock.unlock() }; return defaults.string(forKey: Keys.blePeripheralId) ?? "" }
    set { lock.lock(); defaults.set(newValue, forKey: Keys.blePeripheralId); lock.unlock() }
  }

  var bleMapStream: Bool {
    get { lock.lock(); defer { lock.unlock() }; return defaults.bool(forKey: Keys.bleMapStream) }
    set { lock.lock(); defaults.set(newValue, forKey: Keys.bleMapStream); lock.unlock(); notifyChanged() }
  }

  var mapMode: SFMapRenderMode {
    get {
      lock.lock(); defer { lock.unlock() }
      return SFMapRenderMode(rawValue: defaults.integer(forKey: Keys.mapMode)) ?? .mapWithHud
    }
    set { lock.lock(); defaults.set(newValue.rawValue, forKey: Keys.mapMode); lock.unlock(); notifyChanged() }
  }

  var mapStyle: SFMapStyle {
    get {
      lock.lock(); defer { lock.unlock() }
      let raw = defaults.string(forKey: Keys.mapStyle) ?? SFMapStyle.voyager.rawValue
      return SFMapStyle(rawValue: raw) ?? .voyager
    }
    set { lock.lock(); defaults.set(newValue.rawValue, forKey: Keys.mapStyle); lock.unlock(); notifyChanged() }
  }

  var minimapZoom: Int {
    get {
      lock.lock(); defer { lock.unlock() }
      return min(19, max(14, defaults.integer(forKey: Keys.minimapZoom)))
    }
    set { lock.lock(); defaults.set(min(19, max(14, newValue)), forKey: Keys.minimapZoom); lock.unlock(); notifyChanged() }
  }

  var fps: Int {
    get {
      lock.lock(); defer { lock.unlock() }
      return min(30, max(5, defaults.integer(forKey: Keys.fps)))
    }
    set { lock.lock(); defaults.set(min(30, max(5, newValue)), forKey: Keys.fps); lock.unlock(); notifyChanged() }
  }

  var brightness: Int {
    get {
      lock.lock(); defer { lock.unlock() }
      return min(100, max(5, defaults.integer(forKey: Keys.brightness)))
    }
    set { lock.lock(); defaults.set(min(100, max(5, newValue)), forKey: Keys.brightness); lock.unlock(); notifyChanged() }
  }

  var theme: Int {
    get {
      lock.lock(); defer { lock.unlock() }
      return min(6, max(1, defaults.integer(forKey: Keys.theme)))
    }
    set { lock.lock(); defaults.set(min(6, max(1, newValue)), forKey: Keys.theme); lock.unlock(); notifyChanged() }
  }

  var man2Theme: Int {
    get {
      lock.lock(); defer { lock.unlock() }
      return min(3, max(0, defaults.integer(forKey: Keys.man2Theme)))
    }
    set { lock.lock(); defaults.set(min(3, max(0, newValue)), forKey: Keys.man2Theme); lock.unlock(); notifyChanged() }
  }

  var previewScreen: Int {
    get {
      lock.lock(); defer { lock.unlock() }
      return min(2, max(0, defaults.integer(forKey: Keys.previewScreen)))
    }
    set { lock.lock(); defaults.set(min(2, max(0, newValue)), forKey: Keys.previewScreen); lock.unlock(); notifyChanged() }
  }

  var apSsid: String {
    get {
      lock.lock(); defer { lock.unlock() }
      let v = defaults.string(forKey: Keys.apSsid)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      return v.isEmpty ? Self.defaultApSsid : v
    }
    set {
      lock.lock()
      defaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.apSsid)
      lock.unlock()
      notifyChanged()
    }
  }

  var apPass: String {
    get {
      lock.lock(); defer { lock.unlock() }
      let v = defaults.string(forKey: Keys.apPass) ?? Self.defaultApPass
      return v.count >= 8 ? v : Self.defaultApPass
    }
    set {
      lock.lock()
      defaults.set(newValue, forKey: Keys.apPass)
      lock.unlock()
      notifyChanged()
    }
  }

  var hotspotMode: Bool {
    get { lock.lock(); defer { lock.unlock() }; return defaults.bool(forKey: Keys.hotspotMode) }
    set { lock.lock(); defaults.set(newValue, forKey: Keys.hotspotMode); lock.unlock(); notifyChanged() }
  }

  var hotspotSsid: String {
    get { lock.lock(); defer { lock.unlock() }; return defaults.string(forKey: Keys.hotspotSsid) ?? "" }
    set {
      lock.lock()
      defaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.hotspotSsid)
      lock.unlock()
      notifyChanged()
    }
  }

  var hotspotPass: String {
    get { lock.lock(); defer { lock.unlock() }; return defaults.string(forKey: Keys.hotspotPass) ?? "" }
    set { lock.lock(); defaults.set(newValue, forKey: Keys.hotspotPass); lock.unlock(); notifyChanged() }
  }

  var showFloatingButton: Bool {
    get { lock.lock(); defer { lock.unlock() }; return defaults.bool(forKey: Keys.showFloatingButton) }
    set { lock.lock(); defaults.set(newValue, forKey: Keys.showFloatingButton); lock.unlock(); notifyChanged() }
  }

  var lastEspStaIp: String {
    get { lock.lock(); defer { lock.unlock() }; return defaults.string(forKey: Keys.lastEspStaIp) ?? "" }
    set { lock.lock(); defaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.lastEspStaIp); lock.unlock() }
  }

  var forceNavScreen3: Bool {
    get { lock.lock(); defer { lock.unlock() }; return defaults.bool(forKey: Keys.forceNavScreen3) }
    set { lock.lock(); defaults.set(newValue, forKey: Keys.forceNavScreen3); lock.unlock(); notifyChanged() }
  }

  func ensureWazeModHlpHost() {
    let target = "127.0.0.1:\(Self.hlpLocalPort)/hlp"
    defaults.set(target, forKey: Keys.hlpHost)
    defaults.synchronize()
    SFTxRxLogger.shared.log("SYS", "Đã đặt WazeMod.hud.host = \(target)")
  }

  static func frameworkBundle() -> Bundle {
    return Bundle(for: SFConfig.self)
  }

  static func themeImage(index: Int) -> UIImage? {
    let bundle = frameworkBundle()
    let name = "theme_\(index)_bg"
    if let url = bundle.url(forResource: name, withExtension: "png", subdirectory: "Themes") {
      return UIImage(contentsOfFile: url.path)
    }
    if let url = bundle.url(forResource: name, withExtension: "png") {
      return UIImage(contentsOfFile: url.path)
    }
    return nil
  }

  static func sunflowerIconImage() -> UIImage? {
    let bundle = frameworkBundle()
    if let url = bundle.url(forResource: "app_icon", withExtension: "png", subdirectory: "Themes") {
      return UIImage(contentsOfFile: url.path)
    }
    if let url = bundle.url(forResource: "app_icon", withExtension: "png") {
      return UIImage(contentsOfFile: url.path)
    }
    return nil
  }

  static func customBgURL(target: String) -> URL {
    let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
      .appendingPathComponent("SunflowerESP32", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent(target == "map" ? "bg_map.jpg" : "bg_wait.jpg")
  }
}

struct SFLogEntry {
  let time: String
  let dir: String
  let message: String
  let isError: Bool
}

final class SFTxRxLogger {
  static let shared = SFTxRxLogger()
  static let didUpdateNotification = Notification.Name("SFLoggerDidUpdateNotification")

  private let lock = NSLock()
  private var entries: [SFLogEntry] = []
  private let maxEntries = 1000
  private let formatter: DateFormatter = {
    let df = DateFormatter()
    df.dateFormat = "HH:mm:ss.SSS"
    return df
  }()

  private init() {}

  func log(_ dir: String, _ message: String, isError: Bool = false) {
    let entry = SFLogEntry(
      time: formatter.string(from: Date()),
      dir: dir,
      message: message,
      isError: isError
    )
    lock.lock()
    entries.append(entry)
    if entries.count > maxEntries {
      entries.removeFirst(entries.count - maxEntries)
    }
    lock.unlock()
    DispatchQueue.main.async {
      NotificationCenter.default.post(name: Self.didUpdateNotification, object: nil)
    }
  }

  func snapshot(limit: Int = 200) -> [SFLogEntry] {
    lock.lock()
    defer { lock.unlock() }
    if entries.count <= limit {
      return entries
    }
    return Array(entries.suffix(limit))
  }

  func exportText() -> String {
    lock.lock()
    let copy = entries
    lock.unlock()
    return copy.map { "[\($0.time)] [\($0.dir)] \($0.message)" }.joined(separator: "\n")
  }

  func clear() {
    lock.lock()
    entries.removeAll()
    lock.unlock()
    DispatchQueue.main.async {
      NotificationCenter.default.post(name: Self.didUpdateNotification, object: nil)
    }
  }
}
