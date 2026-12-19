import Foundation
import Network

/// Manages SoftAP TCP (8081), Hotspot Reverse TCP (8082), and legacy WebSocket (8080) streaming to ESP32-S3.
/// Uses a bounded 2-frame 'K' (0x4B) ACK pipeline and supports exclusive handoff for OTA firmware updates.
final class SFTcpStreamClient {
  static let shared = SFTcpStreamClient()
  static let stateChangedNotification = Notification.Name("SFTcpStateChangedNotification")

  private let queue = DispatchQueue(label: "com.ysiduc.sunflower.tcp", qos: .userInteractive)
  private let lock = NSLock()

  private var tcpConn: NWConnection?
  private var reverseListener: NWListener?
  private var wsTask: URLSessionWebSocketTask?
  private var urlSession: URLSession?

  private var _tcpConnected = false
  private var _wsConnected = false
  private var _isHotspotTransport = false
  private var _inFlightFrames = 0
  private var _maxInFlight = 2
  private var _lastSendAt: Date = .distantPast
  private var _awaitingAckSince: Date? = nil
  private var _lastAckAt: Date = .distantPast
  private var _lastConnectAttemptAt: Date = .distantPast
  private var _activeHost: String = ""
  private var _otaModeActive = false
  private var _otaRxHandler: ((Data) -> Void)?
  private var _otaDisconnectHandler: ((String) -> Void)?

  var isTcpConnected: Bool { lock.lock(); defer { lock.unlock() }; return _tcpConnected }
  var isWsConnected: Bool { lock.lock(); defer { lock.unlock() }; return _wsConnected }
  var isWifiConnected: Bool { lock.lock(); defer { lock.unlock() }; return _tcpConnected || _wsConnected }
  var activeHost: String { lock.lock(); defer { lock.unlock() }; return _activeHost }
  var isOtaActive: Bool { lock.lock(); defer { lock.unlock() }; return _otaModeActive }

  var isStalled: Bool {
    lock.lock()
    defer { lock.unlock() }
    guard _tcpConnected || _wsConnected, let waiting = _awaitingAckSince else { return false }
    return Date().timeIntervalSince(waiting) >= 1.4
  }

  private init() {
    let cfg = URLSessionConfiguration.default
    cfg.waitsForConnectivity = false
    cfg.timeoutIntervalForRequest = 4.0
    urlSession = URLSession(configuration: cfg)
  }

  func start() {
    startReverseHotspotListener()
    ensureConnectedIfNeeded()
  }

  func stop() {
    reverseListener?.cancel()
    reverseListener = nil
    closeTcpConnection()
    closeWebSocket()
  }

  func enterOtaMode(onRx: @escaping (Data) -> Void, onDisconnect: @escaping (String) -> Void) {
    lock.lock()
    _otaModeActive = true
    _otaRxHandler = onRx
    _otaDisconnectHandler = onDisconnect
    lock.unlock()
  }

  func exitOtaMode() {
    lock.lock()
    _otaModeActive = false
    _otaRxHandler = nil
    _otaDisconnectHandler = nil
    _inFlightFrames = 0
    _awaitingAckSince = nil
    lock.unlock()
  }

  func sendRawOtaPacket(type: UInt8, payload: Data, completion: ((Bool) -> Void)? = nil) {
    guard let conn = tcpConn, isTcpConnected else {
      completion?(false)
      return
    }
    let len = payload.count
    var pkt = Data(capacity: 4 + len)
    pkt.append(0xAA)
    pkt.append(type)
    pkt.append(UInt8((len >> 8) & 0xFF))
    pkt.append(UInt8(len & 0xFF))
    pkt.append(payload)
    conn.send(content: pkt, completion: .contentProcessed { err in
      completion?(err == nil)
    })
  }

  func ensureConnectedIfNeeded() {
    lock.lock()
    if _otaModeActive {
      lock.unlock()
      return
    }
    let now = Date()
    if _tcpConnected {
      if let waiting = _awaitingAckSince {
        let staleLimit = _isHotspotTransport ? 4.5 : 3.8
        if now.timeIntervalSince(waiting) >= staleLimit && now.timeIntervalSince(_lastAckAt) >= staleLimit {
          lock.unlock()
          SFTxRxLogger.shared.log("SYS", "TCP không nhận ACK quá hạn -> kết nối lại")
          closeTcpConnection()
          return
        }
      }
      lock.unlock()
      return
    }
    if now.timeIntervalSince(_lastConnectAttemptAt) < 2.8 {
      lock.unlock()
      return
    }
    _lastConnectAttemptAt = now
    lock.unlock()

    let cfg = SFConfig.shared
    let staIp = SFBleManager.shared.espStaIp.isEmpty ? cfg.lastEspStaIp : SFBleManager.shared.espStaIp
    let targetHost: String
    if cfg.hotspotMode && !staIp.isEmpty {
      targetHost = staIp
    } else {
      targetHost = SFConfig.defaultApIp
    }
    connectTcp(host: targetHost, port: SFConfig.tcpStreamPort, isHotspot: cfg.hotspotMode && targetHost == staIp)
  }

  func canSendFrame() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    if _otaModeActive { return false }
    let now = Date()
    if _tcpConnected {
      let elapsedMs = now.timeIntervalSince(_lastSendAt) * 1000.0
      if elapsedMs < 22.0 { return false }
      let staleTimeoutMs = _isHotspotTransport ? 1200.0 : 900.0
      if _inFlightFrames >= _maxInFlight && elapsedMs < staleTimeoutMs {
        return false
      }
      return true
    }
    if _wsConnected {
      let elapsedMs = now.timeIntervalSince(_lastSendAt) * 1000.0
      if elapsedMs < 28.0 { return false }
      if _inFlightFrames >= 1 && elapsedMs < 650.0 { return false }
      return true
    }
    return false
  }

  func sendJpegFrame(_ jpegData: Data) -> Bool {
    guard canSendFrame(), jpegData.count > 100, jpegData.count <= 32700 else { return false }
    lock.lock()
    let useTcp = _tcpConnected
    let tcp = tcpConn
    let useWs = _wsConnected
    let ws = wsTask
    lock.unlock()

    if useTcp, let conn = tcp {
      var pkt = Data(capacity: 4 + jpegData.count)
      pkt.append(0xAA)
      pkt.append(0xBB)
      pkt.append(UInt8((jpegData.count >> 8) & 0xFF))
      pkt.append(UInt8(jpegData.count & 0xFF))
      pkt.append(jpegData)

      lock.lock()
      let now = Date()
      _inFlightFrames = min(_maxInFlight, _inFlightFrames + 1)
      _lastSendAt = now
      if _awaitingAckSince == nil { _awaitingAckSince = now }
      lock.unlock()

      conn.send(content: pkt, completion: .contentProcessed { [weak self] err in
        if let err = err {
          SFTxRxLogger.shared.log("ERR", "TCP gửi frame lỗi: \(err.localizedDescription)", isError: true)
          self?.closeTcpConnection()
        }
      })
      return true
    }

    if useWs, let task = ws {
      lock.lock()
      let now = Date()
      _inFlightFrames = 1
      _lastSendAt = now
      if _awaitingAckSince == nil { _awaitingAckSince = now }
      lock.unlock()
      task.send(.data(jpegData)) { [weak self] err in
        if err != nil {
          self?.closeWebSocket()
        }
      }
      return true
    }
    return false
  }

  func sendJsonPacket(_ obj: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: obj, options: []),
          data.count <= 1020 else { return }
    lock.lock()
    let useTcp = _tcpConnected
    let tcp = tcpConn
    let useWs = _wsConnected
    let ws = wsTask
    lock.unlock()

    if useTcp, let conn = tcp {
      var pkt = Data(capacity: 4 + data.count)
      pkt.append(0xAA)
      pkt.append(0xCC)
      pkt.append(UInt8((data.count >> 8) & 0xFF))
      pkt.append(UInt8(data.count & 0xFF))
      pkt.append(data)
      conn.send(content: pkt, completion: .idempotent)
    } else if useWs, let task = ws, let str = String(data: data, encoding: .utf8) {
      task.send(.string(str)) { _ in }
    }
  }

  private func connectTcp(host: String, port: UInt16, isHotspot: Bool) {
    closeTcpConnection()
    let params = NWParameters.tcp
    let tcpOpts = NWProtocolTCP.Options()
    tcpOpts.noDelay = true
    tcpOpts.connectionTimeout = 2
    params.defaultProtocolStack.transportProtocol = tcpOpts

    guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
    let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
    tcpConn = conn
    lock.lock()
    _isHotspotTransport = isHotspot
    _activeHost = host
    lock.unlock()

    conn.stateUpdateHandler = { [weak self] state in
      guard let self = self else { return }
      switch state {
      case .ready:
        self.lock.lock()
        self._tcpConnected = true
        self._inFlightFrames = 0
        self._awaitingAckSince = nil
        self._lastAckAt = Date()
        self.lock.unlock()
        self.closeWebSocket()
        SFTxRxLogger.shared.log("RX", "Đã kết nối TCP stream \(host):\(port)")
        self.notifyState()
        self.receiveTcpLoop(conn)
      case .failed, .cancelled:
        let wasConnected = self.isTcpConnected
        self.handleTcpDisconnected(reason: "TCP \(host):\(port) closed")
        if !wasConnected {
          self.connectWebSocketFallback(host: host)
        }
      default:
        break
      }
    }
    conn.start(queue: queue)
  }

  private func startReverseHotspotListener() {
    guard reverseListener == nil else { return }
    let params = NWParameters.tcp
    params.allowLocalEndpointReuse = true
    let tcpOpts = NWProtocolTCP.Options()
    tcpOpts.noDelay = true
    params.defaultProtocolStack.transportProtocol = tcpOpts
    guard let port = NWEndpoint.Port(rawValue: SFConfig.hotspotReversePort),
          let listener = try? NWListener(using: params, on: port) else {
      return
    }
    listener.newConnectionHandler = { [weak self] incoming in
      guard let self = self else { return }
      self.closeTcpConnection()
      self.tcpConn = incoming
      self.lock.lock()
      self._isHotspotTransport = true
      self._activeHost = "Hotspot:8082"
      self.lock.unlock()
      incoming.stateUpdateHandler = { [weak self] state in
        guard let self = self else { return }
        switch state {
        case .ready:
          self.lock.lock()
          self._tcpConnected = true
          self._inFlightFrames = 0
          self._awaitingAckSince = nil
          self._lastAckAt = Date()
          self.lock.unlock()
          SFTxRxLogger.shared.log("RX", "ESP32 đã kết nối ngược vào Hotspot TCP 8082")
          self.notifyState()
          self.receiveTcpLoop(incoming)
        case .failed, .cancelled:
          self.handleTcpDisconnected(reason: "Hotspot 8082 closed")
        default:
          break
        }
      }
      incoming.start(queue: self.queue)
    }
    listener.start(queue: queue)
    reverseListener = listener
  }

  private func receiveTcpLoop(_ conn: NWConnection) {
    conn.receive(minimumIncompleteLength: 1, maximumLength: 256) { [weak self] data, _, isComplete, error in
      guard let self = self else { return }
      if let d = data, !d.isEmpty {
        self.lock.lock()
        let ota = self._otaModeActive
        let otaHandler = self._otaRxHandler
        if !ota {
          let ackCount = d.filter { $0 == 0x4B }.count
          if ackCount > 0 {
            self._inFlightFrames = max(0, self._inFlightFrames - ackCount)
            self._lastAckAt = Date()
            if self._inFlightFrames == 0 {
              self._awaitingAckSince = nil
            }
          }
        }
        self.lock.unlock()
        if ota {
          otaHandler?(d)
        }
      }
      if isComplete || error != nil {
        self.handleTcpDisconnected(reason: error?.localizedDescription ?? "EOF")
        return
      }
      self.receiveTcpLoop(conn)
    }
  }

  private func connectWebSocketFallback(host: String) {
    guard !isTcpConnected, !isWsConnected,
          let url = URL(string: "ws://\(host):\(SFConfig.wsFallbackPort)"),
          let session = urlSession else {
      return
    }
    let task = session.webSocketTask(with: url)
    wsTask = task
    task.resume()
    lock.lock()
    _wsConnected = true
    _inFlightFrames = 0
    _awaitingAckSince = nil
    _activeHost = "\(host):\(SFConfig.wsFallbackPort) (WS)"
    lock.unlock()
    notifyState()
    receiveWsLoop(task)
  }

  private func receiveWsLoop(_ task: URLSessionWebSocketTask) {
    task.receive { [weak self] result in
      guard let self = self else { return }
      switch result {
      case .success(let msg):
        if case .string(let s) = msg, s.contains("K") {
          self.lock.lock()
          self._inFlightFrames = 0
          self._awaitingAckSince = nil
          self._lastAckAt = Date()
          self.lock.unlock()
        }
        self.receiveWsLoop(task)
      case .failure:
        self.closeWebSocket()
      }
    }
  }

  private func closeTcpConnection() {
    let conn = tcpConn
    tcpConn = nil
    conn?.cancel()
    handleTcpDisconnected(reason: "closed")
  }

  private func handleTcpDisconnected(reason: String) {
    lock.lock()
    let was = _tcpConnected
    _tcpConnected = false
    _inFlightFrames = 0
    _awaitingAckSince = nil
    let otaDisc = _otaDisconnectHandler
    lock.unlock()
    if was {
      notifyState()
      otaDisc?(reason)
    }
  }

  private func closeWebSocket() {
    let ws = wsTask
    wsTask = nil
    ws?.cancel(with: .normalClosure, reason: nil)
    lock.lock()
    let was = _wsConnected
    _wsConnected = false
    lock.unlock()
    if was {
      notifyState()
    }
  }

  private func notifyState() {
    DispatchQueue.main.async {
      NotificationCenter.default.post(name: Self.stateChangedNotification, object: nil)
    }
  }
}
