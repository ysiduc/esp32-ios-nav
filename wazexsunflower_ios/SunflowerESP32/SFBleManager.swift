import CoreBluetooth
import Foundation

struct SFDiscoveredPeripheral {
  let id: UUID
  let name: String
  let rssi: Int
  let peripheral: CBPeripheral
  let hasNavService: Bool
}

final class SFBleManager: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
  static let shared = SFBleManager()

  static let stateChangedNotification = Notification.Name("SFBleStateChangedNotification")
  static let devicesChangedNotification = Notification.Name("SFBleDevicesChangedNotification")

  private static let serviceUUIDs: [CBUUID] = [
    CBUUID(string: "FFE0"),
    CBUUID(string: "0000FFE0-0000-1000-8000-00805F9B34FB"),
    CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E")
  ]

  // Separate queues so sem.wait() in txQueue never deadlocks CBCentralManager delegate callbacks.
  private let delegateQueue = DispatchQueue(label: "com.ysiduc.sunflower.ble.delegate", qos: .userInitiated)
  private let txQueue = DispatchQueue(label: "com.ysiduc.sunflower.ble.tx", qos: .userInteractive)
  private var central: CBCentralManager?
  private var activePeripheral: CBPeripheral?
  private var writeChar: CBCharacteristic?

  private var discoveredMap: [UUID: SFDiscoveredPeripheral] = [:]
  private let lock = NSLock()

  private var _isConnected = false
  private var _isScanning = false
  private var _connectedName = ""
  private var _espFirmwareVersion = ""
  private var _espSupportsOta = false
  private var _espSupportsBleScale = false
  private var _espWifiMode = "AP"
  private var _espWifiStatus = "disconnected"
  private var _espStaIp = ""
  private var _espGatewayIp = ""
  private var _espReportedTcp: Bool? = nil
  private var _isSendingJpeg = false
  private var _cancelJpegRequested = false
  private var _bleWriteWithResponseFailed = false
  private var _jpegSeq: UInt8 = 0
  private var _lastSentBattery: Int = -1
  private var _lastTxAt: Date = .distantPast
  private var pendingWriteSem: DispatchSemaphore?
  private var writeSemActive = false

  var onWifiStatusChanged: ((String, String, String, Bool?) -> Void)?
  var onConnectedChanged: ((Bool) -> Void)?

  var isConnected: Bool { lock.lock(); defer { lock.unlock() }; return _isConnected && writeChar != nil }
  var isScanning: Bool { lock.lock(); defer { lock.unlock() }; return _isScanning }
  var connectedName: String { lock.lock(); defer { lock.unlock() }; return _connectedName }
  var espFirmwareVersion: String { lock.lock(); defer { lock.unlock() }; return _espFirmwareVersion }
  var espSupportsOta: Bool { lock.lock(); defer { lock.unlock() }; return _espSupportsOta }
  var espSupportsBleScale: Bool { lock.lock(); defer { lock.unlock() }; return _espSupportsBleScale }
  var espWifiMode: String { lock.lock(); defer { lock.unlock() }; return _espWifiMode }
  var espWifiStatus: String { lock.lock(); defer { lock.unlock() }; return _espWifiStatus }
  var espStaIp: String { lock.lock(); defer { lock.unlock() }; return _espStaIp }
  var espGatewayIp: String { lock.lock(); defer { lock.unlock() }; return _espGatewayIp }
  var isSendingJpeg: Bool { lock.lock(); defer { lock.unlock() }; return _isSendingJpeg }
  var bleAuthStatusText: String {
    guard let c = central else { return "Đang khởi tạo..." }
    switch c.state {
    case .poweredOn: return "Đã bật"
    case .poweredOff: return "Đang tắt Bluetooth"
    case .unauthorized: return "Chưa cấp quyền BT"
    case .unsupported: return "Không hỗ trợ BLE"
    case .resetting: return "Đang reset BT..."
    default: return "Đang chờ..."
    }
  }

  private override init() {
    super.init()
  }

  func start() {
    guard central == nil else { return }
    let opts: [String: Any] = [
      CBCentralManagerOptionShowPowerAlertKey: false
    ]
    central = CBCentralManager(delegate: self, queue: delegateQueue, options: opts)
    SFTxRxLogger.shared.log("SYS", "Đã khởi tạo CoreBluetooth central (không restore ID)")
  }

  func discoveredDevices() -> [SFDiscoveredPeripheral] {
    lock.lock()
    defer { lock.unlock() }
    return discoveredMap.values.sorted { a, b in
      let aMatch = a.hasNavService || Self.isLikelySunflowerName(a.name)
      let bMatch = b.hasNavService || Self.isLikelySunflowerName(b.name)
      if aMatch != bMatch { return aMatch }
      return a.rssi > b.rssi
    }
  }

  private static func isLikelySunflowerName(_ name: String) -> Bool {
    let lower = name.lowercased()
    return lower.contains("hoa") || lower.contains("huong") || lower.contains("duong")
      || lower.contains("esp") || lower.contains("sunflower") || lower.contains("ysiduc")
  }

  private static func isNavServiceUUID(_ uuid: CBUUID) -> Bool {
    let s = uuid.uuidString.uppercased()
    return s == "FFE0" || s.contains("FFE0") || s.contains("6E400001")
  }

  private static func isNavWriteCharUUID(_ uuid: CBUUID) -> Bool {
    let s = uuid.uuidString.uppercased()
    return s == "FFE1" || s.contains("FFE1") || s.contains("6E400002")
  }

  func startScan() {
    guard let c = central, c.state == .poweredOn else {
      SFTxRxLogger.shared.log("ERR", "Bluetooth chưa bật hoặc chưa sẵn sàng (state=\(central?.state.rawValue ?? -1))", isError: true)
      return
    }
    lock.lock()
    discoveredMap.removeAll()
    _isScanning = true
    lock.unlock()

    // Check already system-connected peripherals (bonded via ANCS/AMS in iOS Settings)
    let bonded = c.retrieveConnectedPeripherals(withServices: Self.serviceUUIDs)
    for p in bonded {
      let item = SFDiscoveredPeripheral(
        id: p.identifier,
        name: p.name ?? SFConfig.defaultBleName,
        rssi: -45,
        peripheral: p,
        hasNavService: true
      )
      lock.lock()
      discoveredMap[p.identifier] = item
      lock.unlock()
      SFTxRxLogger.shared.log("SYS", "Tìm thấy ESP32 đã ghép nối hệ thống: \(item.name)")
    }

    c.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    notifyDevices()
    notifyState()
    SFTxRxLogger.shared.log("SYS", "Đang quét thiết bị BLE (16-bit & 128-bit FFE0)...")

    delegateQueue.asyncAfter(deadline: .now() + 8.0) { [weak self] in
      self?.stopScan()
    }
  }

  func stopScan() {
    central?.stopScan()
    lock.lock()
    let was = _isScanning
    _isScanning = false
    lock.unlock()
    if was {
      notifyState()
    }
  }

  func connect(peripheral: CBPeripheral, displayName: String? = nil) {
    stopScan()
    lock.lock()
    _connectedName = displayName ?? peripheral.name ?? SFConfig.defaultBleName
    _bleWriteWithResponseFailed = false
    lock.unlock()
    activePeripheral = peripheral
    peripheral.delegate = self
    SFConfig.shared.blePeripheralId = peripheral.identifier.uuidString
    if peripheral.state == .connected {
      SFTxRxLogger.shared.log("SYS", "Thiết bị đã nối hệ thống, đang dò dịch vụ GATT...")
      peripheral.discoverServices(nil)
    } else {
      central?.connect(peripheral, options: nil)
      SFTxRxLogger.shared.log("SYS", "Đang kết nối BLE tới \(connectedName)...")
    }
  }

  func disconnect() {
    if isConnected {
      sendJson(["type": "APP_DISCONNECT"])
    }
    cancelActiveJpeg()
    if let p = activePeripheral {
      central?.cancelPeripheralConnection(p)
    }
    handleDisconnected()
  }

  func tryAutoReconnect() {
    guard SFConfig.shared.enabled, !isConnected, let c = central, c.state == .poweredOn else { return }
    let connected = c.retrieveConnectedPeripherals(withServices: Self.serviceUUIDs)
    if let first = connected.first {
      connect(peripheral: first, displayName: first.name ?? SFConfig.shared.bleName)
      return
    }
    let savedId = SFConfig.shared.blePeripheralId
    if let uuid = UUID(uuidString: savedId) {
      let known = c.retrievePeripherals(withIdentifiers: [uuid])
      if let p = known.first {
        connect(peripheral: p, displayName: p.name ?? SFConfig.shared.bleName)
        return
      }
    }
  }

  func cancelActiveJpeg() {
    lock.lock()
    _cancelJpegRequested = true
    lock.unlock()
  }

  func maxWritePayloadSize() -> Int {
    guard let p = activePeripheral else { return 175 }
    let maxLen = p.maximumWriteValueLength(for: .withoutResponse)
    if maxLen > 23 {
      return min(495, max(20, maxLen - 5))
    }
    return 175
  }

  func maxBleJpegBudget(isNav: Bool) -> Int {
    let payload = maxWritePayloadSize()
    if payload >= 235 {
      return isNav ? 2400 : 1700
    } else if payload >= 175 {
      return isNav ? 1850 : 1350
    }
    return isNav ? 1450 : 1100
  }

  @discardableResult
  func sendJson(_ obj: [String: Any]) -> Bool {
    guard let data = try? JSONSerialization.data(withJSONObject: obj, options: []),
          let str = String(data: data, encoding: .utf8) else {
      return false
    }
    return sendRawString(str)
  }

  @discardableResult
  func sendRawString(_ text: String) -> Bool {
    guard let p = activePeripheral, let ch = writeChar,
          let data = text.data(using: .utf8) else {
      return false
    }
    delegateQueue.async { [weak self] in
      guard let self = self else { return }
      let writeType: CBCharacteristicWriteType = ch.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
      p.writeValue(data, for: ch, type: writeType)
      self.lock.lock()
      self._lastTxAt = Date()
      self.lock.unlock()
      if !text.contains("\"PING\"") {
        SFTxRxLogger.shared.log("TX", "BLE: \(text)")
      }
    }
    return true
  }

  func sendAppConnect() {
    let bat = SFLocationTracker.shared.currentBatteryPercent()
    let clock = Self.currentClockHHMM()
    let payload: [String: Any] = [
      "type": "APP_CONNECT",
      "clock": clock,
      "bat": bat,
      "brightness": SFConfig.shared.brightness
    ]
    sendJson(payload)
    lock.lock()
    _lastSentBattery = bat
    lock.unlock()
    delegateQueue.asyncAfter(deadline: .now() + 0.15) { [weak self] in
      self?.sendJson(["type": "DEVICE_QUERY"])
    }
  }

  func sendPingIfIdle() {
    guard isConnected else { return }
    lock.lock()
    let elapsed = Date().timeIntervalSince(_lastTxAt)
    let sendingJpeg = _isSendingJpeg
    let lastBat = _lastSentBattery
    lock.unlock()
    if sendingJpeg || elapsed < 3.5 { return }
    let bat = SFLocationTracker.shared.currentBatteryPercent()
    var obj: [String: Any] = ["type": "PING", "clock": Self.currentClockHHMM()]
    if bat != lastBat {
      obj["bat"] = bat
      lock.lock()
      _lastSentBattery = bat
      lock.unlock()
    }
    sendJson(obj)
  }

  func sendNavState(isNav: Bool, telemetry: SFWazeTelemetrySnapshot) {
    guard isConnected else { return }
    let bat = SFLocationTracker.shared.currentBatteryPercent()
    let clock = Self.currentClockHHMM()
    let etaMin = telemetry.etaMinutes > 0 ? telemetry.etaMinutes : 1
    let arrival = !telemetry.etaClock.isEmpty ? telemetry.etaClock : clock
    let street = !telemetry.nextStreet.isEmpty ? telemetry.nextStreet : telemetry.currentStreet
    var obj: [String: Any] = [
      "nav": isNav ? 1 : 0,
      "turn": telemetry.espTurnCode,
      "dist": telemetry.turnDistMeters,
      "tot_dist": telemetry.remainingMeters,
      "speed": telemetry.speedKmh,
      "eta": etaMin,
      "street": street,
      "arrival": arrival,
      "clock": clock,
      "head": Int(SFLocationTracker.shared.interpolatedSnapshot().headingDeg.rounded())
    ]
    lock.lock()
    let lastBat = _lastSentBattery
    lock.unlock()
    if bat != lastBat {
      obj["bat"] = bat
      lock.lock()
      _lastSentBattery = bat
      lock.unlock()
    }
    sendJson(obj)
  }

  func sendThemeSelect(_ theme: Int) {
    let fwTheme = (theme == 6 || theme == 0) ? 0 : min(5, max(1, theme))
    sendJson(["type": "THEME_SELECT", "theme": fwTheme])
  }

  func sendMan2Style(_ style: Int) {
    sendJson(["type": "SET_MAN2_STYLE", "theme": min(3, max(0, style))])
  }

  func sendBrightness(_ pct: Int) {
    sendJson(["type": "SET_BRIGHTNESS", "value": min(100, max(5, pct))])
  }

  func sendPreviewScreen(_ screen: Int) {
    sendJson(["type": "SET_PREVIEW_SCREEN", "screen": min(2, max(0, screen))])
  }

  func sendRestoreIdleMap() {
    sendJson(["type": "SET_PREVIEW_SCREEN", "screen": 0])
    sendJson(["type": "RESTORE_IDLE_MAP"])
  }

  func sendDeleteBg(target: String) {
    sendJson(["type": "DEL_BG", "target": target])
  }

  func sendDeviceConfig(
    bleName: String? = nil,
    apSsid: String? = nil,
    apPass: String? = nil,
    hotspotMode: Bool? = nil,
    hotspotSsid: String? = nil,
    hotspotPass: String? = nil
  ) {
    var obj: [String: Any] = ["type": "DEVICE_CONFIG"]
    if let v = bleName, !v.isEmpty { obj["ble_name"] = v }
    if let v = apSsid, !v.isEmpty { obj["ssid"] = v }
    if let v = apPass, v.count >= 8 { obj["pass"] = v }
    if let v = hotspotMode { obj["hotspot_mode"] = v ? 1 : 0 }
    if let v = hotspotSsid { obj["sta_ssid"] = v }
    if let v = hotspotPass { obj["sta_pass"] = v }
    sendJson(obj)
  }

  /// Sends a compact half-res JPEG frame over BLE GATT using 0xAA 0xBB chunked framing.
  /// Runs on txQueue so waiting on Write-With-Response never blocks delegateQueue callbacks.
  func sendJpegFrameOverBle(_ jpegData: Data, completion: ((Bool) -> Void)? = nil) {
    guard isConnected, let p = activePeripheral, let ch = writeChar else {
      completion?(false)
      return
    }
    lock.lock()
    if _isSendingJpeg {
      lock.unlock()
      completion?(false)
      return
    }
    _isSendingJpeg = true
    _cancelJpegRequested = false
    let seq = _jpegSeq
    _jpegSeq = seq &+ 1
    let wwrFailed = _bleWriteWithResponseFailed
    lock.unlock()

    let payloadMax = maxWritePayloadSize()
    let totalChunks = Int(ceil(Double(jpegData.count) / Double(payloadMax)))
    if totalChunks <= 0 || totalChunks > 255 || jpegData.count > 32700 {
      lock.lock()
      _isSendingJpeg = false
      lock.unlock()
      completion?(false)
      return
    }

    let supportsWrite = ch.properties.contains(.write) && !wwrFailed
    let supportsWriteNr = ch.properties.contains(.writeWithoutResponse)
    let bytes = [UInt8](jpegData)

    txQueue.async { [weak self] in
      guard let self = self else { return }
      var ok = true
      defer {
        self.lock.lock()
        self._isSendingJpeg = false
        self._cancelJpegRequested = false
        self.lock.unlock()
        completion?(ok)
      }

      for idx in 0..<totalChunks {
        self.lock.lock()
        let cancelled = self._cancelJpegRequested
        let stillConn = self._isConnected
        self.lock.unlock()
        if cancelled || !stillConn {
          ok = false
          return
        }

        let start = idx * payloadMax
        let end = min(start + payloadMax, bytes.count)
        var packet = Data(capacity: 5 + (end - start))
        packet.append(0xAA)
        packet.append(0xBB)
        packet.append(seq)
        packet.append(UInt8(totalChunks))
        packet.append(UInt8(idx))
        packet.append(contentsOf: bytes[start..<end])

        let isLast = (idx == totalChunks - 1)
        let useWithResponse = isLast && supportsWrite
        if useWithResponse {
          let sem = DispatchSemaphore(value: 0)
          self.lock.lock()
          self.pendingWriteSem = sem
          self.writeSemActive = true
          self.lock.unlock()
          p.writeValue(packet, for: ch, type: .withResponse)
          let waitRes = sem.wait(timeout: .now() + 2.0)
          self.lock.lock()
          self.writeSemActive = false
          self.pendingWriteSem = nil
          if waitRes == .timedOut {
            self._bleWriteWithResponseFailed = true
            self.lock.unlock()
            if supportsWriteNr {
              p.writeValue(packet, for: ch, type: .withoutResponse)
            }
          } else {
            self.lock.unlock()
          }
        } else {
          p.writeValue(packet, for: ch, type: supportsWriteNr ? .withoutResponse : .withResponse)
          if payloadMax < 160 && idx + 1 < totalChunks {
            Thread.sleep(forTimeInterval: 0.002)
          }
        }
        self.lock.lock()
        self._lastTxAt = Date()
        self.lock.unlock()
      }
    }
  }

  /// Uploads a JPEG background to ESP32 SPIFFS: target = "wait" (0xBC -> /bg_wait.jpg) or "map" (0xBD -> /bg_map.jpg).
  func uploadBackgroundToSpiffs(_ jpegData: Data, target: String, progress: ((Int) -> Void)? = nil, completion: ((Bool) -> Void)? = nil) {
    let magic2: UInt8 = (target == "map") ? 0xBD : 0xBC
    uploadSpiffsFile(jpegData, magic2: magic2, label: target == "map" ? "/bg_map.jpg" : "/bg_wait.jpg", progress: progress, completion: completion)
  }

  func uploadSpiffsFile(_ data: Data, magic2: UInt8, label: String, progress: ((Int) -> Void)? = nil, completion: ((Bool) -> Void)? = nil) {
    guard isConnected, let p = activePeripheral, let ch = writeChar else {
      completion?(false)
      return
    }
    cancelActiveJpeg()
    let payloadMax = min(170, maxWritePayloadSize())
    let totalChunks = Int(ceil(Double(data.count) / Double(payloadMax)))
    guard totalChunks > 0 && totalChunks <= 255 else {
      SFTxRxLogger.shared.log("ERR", "Ảnh \(label) quá lớn (\(data.count) B, \(totalChunks) chunk)", isError: true)
      completion?(false)
      return
    }
    let bytes = [UInt8](data)
    txQueue.async { [weak self] in
      guard let self = self else { return }
      let writeType: CBCharacteristicWriteType = ch.properties.contains(.write) ? .withResponse : .withoutResponse
      for idx in 0..<totalChunks {
        guard self.isConnected else {
          DispatchQueue.main.async { completion?(false) }
          return
        }
        let start = idx * payloadMax
        let end = min(start + payloadMax, bytes.count)
        var packet = Data(capacity: 5 + (end - start))
        packet.append(0xAA)
        packet.append(magic2)
        packet.append(0)
        packet.append(UInt8(totalChunks))
        packet.append(UInt8(idx))
        packet.append(contentsOf: bytes[start..<end])
        if writeType == .withResponse {
          let sem = DispatchSemaphore(value: 0)
          self.lock.lock()
          self.pendingWriteSem = sem
          self.writeSemActive = true
          self.lock.unlock()
          p.writeValue(packet, for: ch, type: .withResponse)
          _ = sem.wait(timeout: .now() + 2.0)
          self.lock.lock()
          self.writeSemActive = false
          self.pendingWriteSem = nil
          self.lock.unlock()
        } else {
          p.writeValue(packet, for: ch, type: .withoutResponse)
          Thread.sleep(forTimeInterval: 0.015)
        }
        let pct = Int(((idx + 1) * 100) / totalChunks)
        DispatchQueue.main.async { progress?(pct) }
      }
      SFTxRxLogger.shared.log("TX", "Đã upload \(label) (\(data.count) B) lên ESP32 SPIFFS")
      DispatchQueue.main.async { completion?(true) }
    }
  }

  // MARK: - CBCentralManagerDelegate

  func centralManagerDidUpdateState(_ central: CBCentralManager) {
    if central.state == .poweredOn {
      SFTxRxLogger.shared.log("SYS", "Bluetooth iPhone đã bật")
      tryAutoReconnect()
    } else if central.state == .poweredOff {
      handleDisconnected()
    }
    notifyState()
  }

  func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
    let advName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
    let advServices = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
    let hasNavSvc = advServices.contains(where: { Self.isNavServiceUUID($0) })
    if advName.isEmpty && !hasNavSvc && RSSI.intValue < -90 { return }
    let item = SFDiscoveredPeripheral(
      id: peripheral.identifier,
      name: advName.isEmpty ? "BLE \(peripheral.identifier.uuidString.prefix(6))" : advName,
      rssi: RSSI.intValue,
      peripheral: peripheral,
      hasNavService: hasNavSvc
    )
    lock.lock()
    discoveredMap[peripheral.identifier] = item
    lock.unlock()
    notifyDevices()
  }

  func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
    SFTxRxLogger.shared.log("RX", "Đã mở liên kết BLE tới \(peripheral.name ?? connectedName)")
    peripheral.delegate = self
    peripheral.discoverServices(nil)
  }

  func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
    SFTxRxLogger.shared.log("ERR", "Kết nối BLE lỗi: \(error?.localizedDescription ?? "unknown")", isError: true)
    handleDisconnected()
  }

  func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
    SFTxRxLogger.shared.log("SYS", "Đã ngắt kết nối BLE (\(error?.localizedDescription ?? "ok"))")
    handleDisconnected()
  }

  // MARK: - CBPeripheralDelegate

  func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
    if let err = error {
      SFTxRxLogger.shared.log("ERR", "Dò service BLE lỗi: \(err.localizedDescription)", isError: true)
      return
    }
    let services = peripheral.services ?? []
    if services.isEmpty {
      SFTxRxLogger.shared.log("ERR", "Thiết bị BLE không trả về service nào", isError: true)
      return
    }
    for svc in services where Self.isNavServiceUUID(svc.uuid) {
      peripheral.discoverCharacteristics(nil, for: svc)
      return
    }
    for svc in services {
      peripheral.discoverCharacteristics(nil, for: svc)
    }
  }

  func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
    if let err = error {
      SFTxRxLogger.shared.log("ERR", "Dò char BLE lỗi: \(err.localizedDescription)", isError: true)
      return
    }
    let chars = service.characteristics ?? []
    var selected: CBCharacteristic? = nil
    for ch in chars {
      let writable = ch.properties.contains(.write) || ch.properties.contains(.writeWithoutResponse)
      guard writable else { continue }
      if Self.isNavWriteCharUUID(ch.uuid) {
        selected = ch
        break
      }
      if selected == nil && !isConnected {
        selected = ch
      }
    }
    guard let ch = selected else { return }
    if isConnected && writeChar?.uuid == ch.uuid { return }

    writeChar = ch
    if ch.properties.contains(.notify) {
      peripheral.setNotifyValue(true, for: ch)
    }
    lock.lock()
    _isConnected = true
    _connectedName = peripheral.name ?? SFConfig.shared.bleName
    lock.unlock()
    SFTxRxLogger.shared.log("RX", "Sẵn sàng GATT \(ch.uuid.uuidString) trên \(_connectedName) (MTU payload: \(maxWritePayloadSize()) B)")
    onConnectedChanged?(true)
    notifyState()
    sendAppConnect()
  }

  func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
    lock.lock()
    if error != nil {
      _bleWriteWithResponseFailed = true
    }
    let sem = writeSemActive ? pendingWriteSem : nil
    lock.unlock()
    sem?.signal()
  }

  func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
    guard error == nil, let data = characteristic.value, !data.isEmpty,
          let text = String(data: data, encoding: .utf8) else {
      return
    }
    handleIncomingMessage(text)
  }

  private func handleIncomingMessage(_ msg: String) {
    SFTxRxLogger.shared.log("RX", "BLE: \(msg)")
    guard let data = msg.data(using: .utf8),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let type = obj["type"] as? String else {
      return
    }
    if type == "WIFI_STATUS" {
      let mode = (obj["mode"] as? String)?.uppercased() ?? "AP"
      let status = (obj["status"] as? String) ?? "disconnected"
      let ip = (obj["ip"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let gw = (obj["gw"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let tcp = obj["tcp"] as? Bool
      lock.lock()
      _espWifiMode = mode
      _espWifiStatus = status
      if !ip.isEmpty && mode == "STA" {
        _espStaIp = ip
        SFConfig.shared.lastEspStaIp = ip
      }
      if !gw.isEmpty { _espGatewayIp = gw }
      _espReportedTcp = tcp
      lock.unlock()
      onWifiStatusChanged?(mode, status, ip, tcp)
      notifyState()
    } else if type == "DEVICE_CONFIG" {
      lock.lock()
      if let fw = obj["fw_ver"] as? String {
        _espFirmwareVersion = fw
        if Self.isVersionAtLeast(fw, 2, 0, 3) {
          _espSupportsBleScale = true
        }
      }
      if let ota = obj["ota"] as? Bool { _espSupportsOta = ota }
      else if let otaNum = obj["ota"] as? Int { _espSupportsOta = (otaNum != 0) }
      if let scale = obj["ble_scale"] as? Bool { _espSupportsBleScale = scale }
      else if let scaleNum = obj["ble_scale"] as? Int { _espSupportsBleScale = (scaleNum != 0) }
      if let mode = obj["mode"] as? String { _espWifiMode = mode.uppercased() }
      lock.unlock()
      notifyState()
    }
  }

  private func handleDisconnected() {
    lock.lock()
    _isConnected = false
    _isSendingJpeg = false
    _cancelJpegRequested = false
    _bleWriteWithResponseFailed = false
    _espReportedTcp = nil
    let sem = writeSemActive ? pendingWriteSem : nil
    writeSemActive = false
    pendingWriteSem = nil
    lock.unlock()
    sem?.signal()
    writeChar = nil
    onConnectedChanged?(false)
    notifyState()
  }

  private func notifyState() {
    DispatchQueue.main.async {
      NotificationCenter.default.post(name: Self.stateChangedNotification, object: nil)
    }
  }

  private func notifyDevices() {
    DispatchQueue.main.async {
      NotificationCenter.default.post(name: Self.devicesChangedNotification, object: nil)
    }
  }

  private static func isVersionAtLeast(_ ver: String, _ major: Int, _ minor: Int, _ patch: Int) -> Bool {
    let cleaned = ver.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
    let parts = cleaned.split(separator: ".").map { Int($0) ?? 0 }
    let vMaj = parts.count > 0 ? parts[0] : 0
    let vMin = parts.count > 1 ? parts[1] : 0
    let vPat = parts.count > 2 ? parts[2] : 0
    if vMaj != major { return vMaj > major }
    if vMin != minor { return vMin > minor }
    return vPat >= patch
  }

  static func currentClockHHMM() -> String {
    let df = DateFormatter()
    df.dateFormat = "HH:mm"
    return df.string(from: Date())
  }
}
