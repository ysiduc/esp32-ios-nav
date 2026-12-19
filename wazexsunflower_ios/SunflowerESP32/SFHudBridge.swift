import Foundation
import UIKit

@objc(SunflowerRuntime)
public final class SunflowerRuntime: NSObject {
  private static var bootstrapped = false

  @objc public static func startHlpEarly() {
    SFConfig.shared.ensureWazeModHlpHost()
    SFWazeHlpServer.shared.start()
  }

  @objc public static func updateDirectHookWithDictionary(_ dict: NSDictionary) {
    var swiftDict: [String: Any] = [:]
    for (k, v) in dict {
      if let ks = k as? String {
        swiftDict[ks] = v
      }
    }
    SFWazeHlpServer.shared.applyDirectHookUpdate(swiftDict)
  }

  @objc public static func bootstrap() {
    guard !bootstrapped else { return }
    bootstrapped = true
    SFHudBridge.shared.start()
    SFFloatingOverlay.shared.install()
    SFTxRxLogger.shared.log("SYS", "WazexSunflower ESP32-S3 framework đã khởi động")
  }
}

final class SFHudBridge {
  static let shared = SFHudBridge()
  static let previewUpdatedNotification = Notification.Name("SFPreviewUpdatedNotification")

  private let renderQueue = DispatchQueue(label: "com.ysiduc.sunflower.render", qos: .userInteractive)
  private let lock = NSLock()
  private var streamTimer: DispatchSourceTimer?
  private var maintainTimer: DispatchSourceTimer?
  private var isRendering = false
  private var lastNavSent: Bool? = nil
  private var lastNavSyncAt: Date = .distantPast
  private var lastBleFrameAt: Date = .distantPast
  private var _latestPreview: UIImage? = nil
  private var _activeRouteLabel = "Chờ kết nối"

  var latestPreviewImage: UIImage? { lock.lock(); defer { lock.unlock() }; return _latestPreview }
  var activeRouteLabel: String { lock.lock(); defer { lock.unlock() }; return _activeRouteLabel }

  private init() {}

  func start() {
    SFConfig.shared.ensureWazeModHlpHost()
    SFWazeHlpServer.shared.start()
    SFLocationTracker.shared.start()
    SFBleManager.shared.start()
    SFTcpStreamClient.shared.start()

    SFBleManager.shared.onWifiStatusChanged = { _, status, ip, _ in
      if status == "connected" && !ip.isEmpty {
        SFTcpStreamClient.shared.ensureConnectedIfNeeded()
      }
    }
    SFBleManager.shared.onConnectedChanged = { [weak self] connected in
      if connected {
        self?.lock.lock()
        self?.lastNavSent = nil
        self?.lock.unlock()
      }
    }
    SFTcpStreamClient.shared.onConnectedChanged = { [weak self] connected in
      if connected {
        self?.lock.lock()
        self?.lastNavSent = nil
        self?.lock.unlock()
      }
    }

    startTimers()
  }

  private func startTimers() {
    streamTimer?.cancel()
    let st = DispatchSource.makeTimerSource(queue: renderQueue)
    st.schedule(deadline: .now() + 0.5, repeating: .milliseconds(33))
    st.setEventHandler { [weak self] in
      self?.streamTick()
    }
    st.resume()
    streamTimer = st

    maintainTimer?.cancel()
    let mt = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
    mt.schedule(deadline: .now() + 1.0, repeating: .seconds(2))
    mt.setEventHandler { [weak self] in
      self?.maintenanceTick()
    }
    mt.resume()
    maintainTimer = mt
  }

  private func maintenanceTick() {
    guard SFConfig.shared.enabled else { return }
    if !SFBleManager.shared.isConnected {
      SFBleManager.shared.tryAutoReconnect()
    } else {
      SFBleManager.shared.sendPingIfIdle()
    }
    SFTcpStreamClient.shared.ensureConnectedIfNeeded()
  }

  private func streamTick() {
    let cfg = SFConfig.shared
    if SFTcpStreamClient.shared.isOtaActive { return }

    lock.lock()
    if isRendering {
      lock.unlock()
      return
    }
    isRendering = true
    lock.unlock()

    defer {
      lock.lock()
      isRendering = false
      lock.unlock()
    }

    let telemetry = SFWazeHlpServer.shared.snapshot()
    let isNav = telemetry.isNavigating || cfg.forceNavScreen3
    let location = SFLocationTracker.shared.interpolatedSnapshot()

    if !cfg.enabled {
      setRouteLabel("Đã tắt")
      return
    }

    let bleConnected = SFBleManager.shared.isConnected
    let wifiConnected = SFTcpStreamClient.shared.isWifiConnected
    let wifiStalled = SFTcpStreamClient.shared.isStalled

    // Keep ESP32 nav screen state (Màn 2 / Màn 3) synchronized via BOTH BLE and Wi-Fi TCP.
    let nowNav = Date()
    let shouldSyncNav = (lastNavSent != isNav) || (isNav && nowNav.timeIntervalSince(lastNavSyncAt) >= 1.5)
    if shouldSyncNav && (bleConnected || wifiConnected) {
      lastNavSent = isNav
      lastNavSyncAt = nowNav
      if bleConnected {
        SFBleManager.shared.sendNavState(isNav: isNav, telemetry: telemetry)
      }
      if wifiConnected {
        let navObj: [String: Any] = [
          "nav": isNav ? 1 : 0,
          "turn": telemetry.espTurnCode,
          "dist": telemetry.turnDistMeters,
          "speed": telemetry.speedKmh,
          "eta": max(1, telemetry.etaMinutes),
          "street": !telemetry.nextStreet.isEmpty ? telemetry.nextStreet : telemetry.currentStreet
        ]
        SFTcpStreamClient.shared.sendJsonPacket(navObj)
      }
    }

    let previewMode = cfg.previewScreen
    if previewMode == 1 {
      // Màn 1 preview on local simulator
      let img = SFMapRenderer.shared.renderStandbyThemePreview(theme: cfg.theme, telemetry: telemetry)
      updatePreview(img)
      setRouteLabel("Khóa xem Màn 1")
      return
    }

    // Decide transport route
    enum Route { case none, wifi, ble, bleAssist }
    let route: Route
    if wifiConnected && !wifiStalled {
      route = .wifi
    } else if wifiConnected && wifiStalled && bleConnected && cfg.bleMapStream {
      route = .bleAssist
    } else if bleConnected && cfg.bleMapStream {
      route = .ble
    } else {
      route = .none
    }

    let now = Date()
    switch route {
    case .wifi:
      if SFBleManager.shared.isSendingJpeg {
        SFBleManager.shared.cancelActiveJpeg()
      }
      setRouteLabel(SFTcpStreamClient.shared.isTcpConnected ? "Wi-Fi TCP (\(SFTcpStreamClient.shared.activeHost))" : "Wi-Fi WS")
      let minInterval = 1.0 / Double(max(5, cfg.fps))
      if now.timeIntervalSince(lastBleFrameAt) < minInterval && !SFTcpStreamClient.shared.canSendFrame() {
        return
      }
      guard SFTcpStreamClient.shared.canSendFrame() else { return }
      let res = SFMapRenderer.shared.renderFrame(
        isNav: isNav,
        halfRes: false,
        maxBytes: SFConfig.maxWifiJpegBytes,
        location: location,
        telemetry: telemetry,
        hideOverlayBlock: { SFFloatingOverlay.shared.setTemporarilyHidden(true) },
        showOverlayBlock: { SFFloatingOverlay.shared.setTemporarilyHidden(false) }
      )
      if let preview = res.preview { updatePreview(preview) }
      if let jpg = res.jpeg {
        _ = SFTcpStreamClient.shared.sendJpegFrame(jpg)
        lastBleFrameAt = now
      }

    case .ble, .bleAssist:
      if SFBleManager.shared.isSendingJpeg { return }
      let minIntervalMs: Double = (route == .bleAssist) ? 350.0 : (isNav ? 45.0 : 220.0)
      if now.timeIntervalSince(lastBleFrameAt) * 1000.0 < minIntervalMs { return }
      let halfRes = SFBleManager.shared.espSupportsBleScale
      setRouteLabel(route == .bleAssist ? "BLE hỗ trợ Wi-Fi" : (halfRes ? "BLE half-res" : "BLE"))
      let budget = SFBleManager.shared.maxBleJpegBudget(isNav: isNav)
      let res = SFMapRenderer.shared.renderFrame(
        isNav: isNav,
        halfRes: halfRes,
        maxBytes: budget,
        location: location,
        telemetry: telemetry,
        hideOverlayBlock: { SFFloatingOverlay.shared.setTemporarilyHidden(true) },
        showOverlayBlock: { SFFloatingOverlay.shared.setTemporarilyHidden(false) }
      )
      if let preview = res.preview { updatePreview(preview) }
      if let jpg = res.jpeg {
        lastBleFrameAt = now
        SFBleManager.shared.sendJpegFrameOverBle(jpg)
      }

    case .none:
      setRouteLabel(bleConnected ? "BLE JSON (Tắt stream map)" : "Chờ kết nối ESP32")
      if now.timeIntervalSince(lastBleFrameAt) >= 0.6 {
        lastBleFrameAt = now
        let res = SFMapRenderer.shared.renderFrame(
          isNav: isNav,
          halfRes: false,
          maxBytes: SFConfig.maxWifiJpegBytes,
          location: location,
          telemetry: telemetry
        )
        if let preview = res.preview { updatePreview(preview) }
      }
    }
  }

  private func updatePreview(_ img: UIImage) {
    lock.lock()
    _latestPreview = img
    lock.unlock()
    DispatchQueue.main.async {
      NotificationCenter.default.post(name: Self.previewUpdatedNotification, object: nil)
    }
  }

  private func setRouteLabel(_ label: String) {
    lock.lock()
    _activeRouteLabel = label
    lock.unlock()
  }
}
