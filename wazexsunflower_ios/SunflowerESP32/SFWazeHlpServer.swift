import Foundation
import Network

struct SFWazeTelemetrySnapshot {
  var isNavigating: Bool = false
  var speedKmh: Int = 0
  var speedLimitKmh: Int = 50
  var isOverSpeed: Bool = false
  var hlpTurnCode: Int = 0
  var espTurnCode: Int = 0
  var turnDistMeters: Int = 0
  var exitNumber: Int = 0
  var nextStreet: String = ""
  var currentStreet: String = ""
  var etaClock: String = ""
  var etaMinutes: Int = 0
  var remainingMeters: Int = 0
  var hazardType: String = ""
  var hazardDistMeters: Int = -1
  var lastPacketAt: Date? = nil
  var lastDirectHookAt: Date? = nil
}

/// Local WebSocket server implementing WazeMod HLP/1 protocol on 127.0.0.1:18080/hlp.
/// Receives live speed, limit, navigation maneuver, street names, ETA, and camera alerts directly from WazeMod.framework.
final class SFWazeHlpServer {
  static let shared = SFWazeHlpServer()

  private let queue = DispatchQueue(label: "com.ysiduc.sunflower.hlp", qos: .userInteractive)
  private let lock = NSLock()
  private var listener: NWListener?
  private var connections: [ObjectIdentifier: NWConnection] = [:]
  private var latest = SFWazeTelemetrySnapshot()
  private var isRunning = false

  var onTelemetryUpdated: ((SFWazeTelemetrySnapshot) -> Void)?

  private init() {}

  func snapshot() -> SFWazeTelemetrySnapshot {
    lock.lock()
    defer { lock.unlock() }
    return latest
  }

  var isReceivingData: Bool {
    let s = snapshot()
    let now = Date()
    if let last = s.lastPacketAt, now.timeIntervalSince(last) < 6.0 { return true }
    if let dh = s.lastDirectHookAt, now.timeIntervalSince(dh) < 6.0 { return true }
    return false
  }

  var hasDirectHookData: Bool {
    guard let dh = snapshot().lastDirectHookAt else { return false }
    return Date().timeIntervalSince(dh) < 8.0
  }

  func applyDirectHookUpdate(_ obj: [String: Any]) {
    lock.lock()
    var s = latest
    s.lastDirectHookAt = Date()
    if let nav = intValue(obj["nav"]) { s.isNavigating = (nav != 0) }
    if let spd = intValue(obj["speed"]) { s.speedKmh = max(0, spd) }
    if let lim = intValue(obj["limit"]) { s.speedLimitKmh = lim > 0 ? lim : s.speedLimitKmh }
    if let over = intValue(obj["over"]) { s.isOverSpeed = (over != 0) }
    if let trn = intValue(obj["turn"]) { s.espTurnCode = trn }
    if let td = intValue(obj["turnDist"]) { s.turnDistMeters = max(0, td) }
    if let rm = intValue(obj["remainingMeters"]) { s.remainingMeters = max(0, rm) }
    if let etaMin = intValue(obj["etaMinutes"]) { s.etaMinutes = max(0, etaMin) }
    if let next = obj["nextStreet"] as? String, !next.isEmpty { s.nextStreet = next }
    if let cur = obj["currentStreet"] as? String, !cur.isEmpty { s.currentStreet = cur }
    latest = s
    lock.unlock()
    onTelemetryUpdated?(s)
  }

  var hasConnectedClient: Bool {
    lock.lock()
    defer { lock.unlock() }
    return !connections.isEmpty
  }

  func start() {
    guard !isRunning else { return }
    isRunning = true

    let wsOptions = NWProtocolWebSocket.Options()
    wsOptions.autoReplyPing = true
    wsOptions.setSubprotocols(["hlp.v1"])

    let params = NWParameters.tcp
    params.allowLocalEndpointReuse = true
    params.requiredLocalEndpoint = NWEndpoint.hostPort(
      host: NWEndpoint.Host("127.0.0.1"),
      port: NWEndpoint.Port(rawValue: SFConfig.hlpLocalPort) ?? 18080
    )
    params.defaultProtocolStack.applicationProtocols.insert(wsOptions, at: 0)

    do {
      let l = try NWListener(using: params)
      l.stateUpdateHandler = { [weak self] state in
        switch state {
        case .ready:
          SFTxRxLogger.shared.log("SYS", "Waze HLP/1 server sẵn sàng tại ws://127.0.0.1:\(SFConfig.hlpLocalPort)/hlp")
        case .failed(let err):
          SFTxRxLogger.shared.log("ERR", "Waze HLP server lỗi: \(err.localizedDescription)", isError: true)
          self?.isRunning = false
          self?.listener?.cancel()
          self?.listener = nil
        default:
          break
        }
      }
      l.newConnectionHandler = { [weak self] conn in
        self?.handleNewConnection(conn)
      }
      l.start(queue: queue)
      listener = l
    } catch {
      isRunning = false
      SFTxRxLogger.shared.log("ERR", "Không mở được cổng HLP 18080: \(error.localizedDescription)", isError: true)
    }
  }

  func stop() {
    isRunning = false
    listener?.cancel()
    listener = nil
    lock.lock()
    let conns = Array(connections.values)
    connections.removeAll()
    lock.unlock()
    for c in conns {
      c.cancel()
    }
  }

  private func handleNewConnection(_ conn: NWConnection) {
    let id = ObjectIdentifier(conn)
    lock.lock()
    connections[id] = conn
    lock.unlock()

    conn.stateUpdateHandler = { [weak self] state in
      switch state {
      case .ready:
        SFTxRxLogger.shared.log("RX", "WazeMod đã kết nối vào HLP/1 local bridge")
        self?.receiveLoop(conn)
      case .failed, .cancelled:
        self?.lock.lock()
        self?.connections.removeValue(forKey: id)
        self?.lock.unlock()
      default:
        break
      }
    }
    conn.start(queue: queue)
  }

  private func receiveLoop(_ conn: NWConnection) {
    conn.receiveMessage { [weak self] content, context, _, error in
      guard let self = self else { return }
      if let data = content, !data.isEmpty {
        if let meta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata {
          if meta.opcode == .text {
            self.handleTextMessage(data, on: conn)
          }
        } else {
          self.handleTextMessage(data, on: conn)
        }
      }
      if error == nil {
        self.receiveLoop(conn)
      } else {
        conn.cancel()
      }
    }
  }

  private func sendText(_ text: String, on conn: NWConnection) {
    guard let data = text.data(using: .utf8) else { return }
    let meta = NWProtocolWebSocket.Metadata(opcode: .text)
    let ctx = NWConnection.ContentContext(identifier: "hlp", metadata: [meta])
    conn.send(content: data, contentContext: ctx, isComplete: true, completion: .idempotent)
  }

  private func handleTextMessage(_ data: Data, on conn: NWConnection) {
    guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let type = obj["t"] as? String else {
      return
    }

    if type == "hi" {
      let want = #"{"v":1,"t":"want","rate":5,"fields":["spd","lim","over","nav","trn","trn2","dst","exit","lan","st","st2","eta","rmin","rm","rkm","avg","avgL","alr","alrD","alrS","alrM","alrV","alrs"]}"#
      sendText(want, on: conn)
      SFTxRxLogger.shared.log("TX", "Đã gửi HLP want tới WazeMod")
      return
    }

    if type == "ping" {
      sendText(#"{"v":1,"t":"pong"}"#, on: conn)
      return
    }

    if type == "s" {
      let snap = parseState(obj)
      lock.lock()
      latest = snap
      lock.unlock()
      onTelemetryUpdated?(snap)
    }
  }

  private func parseState(_ obj: [String: Any]) -> SFWazeTelemetrySnapshot {
    lock.lock()
    var s = latest
    lock.unlock()

    s.lastPacketAt = Date()
    if let nav = intValue(obj["nav"]) { s.isNavigating = (nav != 0) }
    if let spd = intValue(obj["spd"]) { s.speedKmh = max(0, spd) }
    if let lim = intValue(obj["lim"]) { s.speedLimitKmh = lim > 0 ? lim : 50 }
    if let over = intValue(obj["over"]) {
      s.isOverSpeed = (over != 0)
    } else {
      s.isOverSpeed = (s.speedLimitKmh > 0 && s.speedKmh > s.speedLimitKmh + 2)
    }
    if let trn = intValue(obj["trn"]) {
      s.hlpTurnCode = trn
      s.espTurnCode = Self.mapHlpTurnToEspTurn(trn)
    }
    if let dst = intValue(obj["dst"]) { s.turnDistMeters = max(0, dst) }
    if let exitNo = intValue(obj["exit"]) { s.exitNumber = max(0, exitNo) }
    if let st = obj["st"] as? String { s.nextStreet = st }
    if let st2 = obj["st2"] as? String { s.currentStreet = st2 }
    if let eta = obj["eta"] as? String { s.etaClock = eta }
    if let rmin = intValue(obj["rmin"]) { s.etaMinutes = max(0, rmin) }
    if let rm = intValue(obj["rm"]) {
      s.remainingMeters = max(0, rm)
    } else if let rkm = obj["rkm"] as? Double {
      s.remainingMeters = max(0, Int((rkm * 1000.0).rounded()))
    } else if let rkmNum = obj["rkm"] as? NSNumber {
      s.remainingMeters = max(0, Int((rkmNum.doubleValue * 1000.0).rounded()))
    }

    // Parse alert / speed camera
    if let alrs = obj["alrs"] as? [[String: Any]], let first = alrs.first {
      let kind = intValue(first["k"]) ?? 0
      let dist = intValue(first["d"]) ?? -1
      s.hazardType = Self.mapAlertKind(kind)
      s.hazardDistMeters = dist
    } else if let alr = intValue(obj["alr"]), alr > 0 {
      s.hazardType = Self.mapAlertKind(alr)
      s.hazardDistMeters = intValue(obj["alrD"]) ?? -1
    } else {
      s.hazardType = ""
      s.hazardDistMeters = -1
    }

    return s
  }

  private func intValue(_ any: Any?) -> Int? {
    if let i = any as? Int { return i }
    if let n = any as? NSNumber { return n.intValue }
    if let s = any as? String { return Int(s) }
    return nil
  }

  /// Maps WazeMod HLP/1 turn codes (from HudTurnCodec) into ESP32 firmware turn codes:
  /// 0=straight, 1..3=right, 4=u-turn, 5..7=left
  static func mapHlpTurnToEspTurn(_ hlpTurn: Int) -> Int {
    switch hlpTurn {
    case 2, 11, 13, 15: return 6   // Left / roundabout left / keep left / exit left
    case 4: return 5               // Slight left
    case 6: return 7               // Sharp left
    case 3, 12, 14, 16: return 2   // Right / roundabout right / keep right / exit right
    case 5: return 1               // Slight right
    case 7: return 3               // Sharp right
    case 8, 20: return 4           // U-turn / roundabout U
    default: return 0              // Straight / approaching
    }
  }

  private static func mapAlertKind(_ kind: Int) -> String {
    switch kind {
    case 1, 2, 3, 4, 5, 10, 11, 12, 13, 14:
      return "speed_camera"
    default:
      return kind > 0 ? "hazard" : ""
    }
  }
}
