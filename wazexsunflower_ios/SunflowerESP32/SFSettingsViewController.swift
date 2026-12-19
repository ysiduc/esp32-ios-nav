import UIKit
import UniformTypeIdentifiers

/// 3-tab dark control panel for WazexSunflower iOS (mirrors WazexSunflower APK features).
final class SFSettingsViewController: UIViewController, UIDocumentPickerDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
  private let segmented = UISegmentedControl(items: ["Kết nối & Map", "Mô phỏng & Theme", "OTA & Log"])
  private let scrollView = UIScrollView()
  private let stack = UIStackView()

  // Live views updated by notifications
  private var statusLabel: UILabel?
  private var routeLabel: UILabel?
  private var hlpLabel: UILabel?
  private var previewImageView: UIImageView?
  private var logTextView: UITextView?
  private var otaProgressView: UIProgressView?
  private var otaStatusLabel: UILabel?
  private var fwVersionLabel: UILabel?
  private var pendingBgTarget: String = "wait"

  private let bgColor = UIColor(red: 0.067, green: 0.075, blue: 0.102, alpha: 1.0)
  private let cardColor = UIColor(red: 0.118, green: 0.129, blue: 0.173, alpha: 1.0)
  private let accentYellow = UIColor(red: 0.98, green: 0.78, blue: 0.20, alpha: 1.0)

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = bgColor
    title = "WazexSunflower ESP32"
    navigationItem.rightBarButtonItem = UIBarButtonItem(title: "Đóng", style: .done, target: self, action: #selector(closeSelf))

    let appearance = UINavigationBarAppearance()
    appearance.configureWithOpaqueBackground()
    appearance.backgroundColor = bgColor
    appearance.titleTextAttributes = [.foregroundColor: accentYellow, .font: UIFont.systemFont(ofSize: 17, weight: .bold)]
    navigationController?.navigationBar.standardAppearance = appearance
    navigationController?.navigationBar.scrollEdgeAppearance = appearance
    navigationController?.navigationBar.tintColor = accentYellow

    segmented.selectedSegmentIndex = 0
    segmented.backgroundColor = cardColor
    segmented.selectedSegmentTintColor = accentYellow
    segmented.setTitleTextAttributes([.foregroundColor: UIColor.black, .font: UIFont.systemFont(ofSize: 13, weight: .bold)], for: .selected)
    segmented.setTitleTextAttributes([.foregroundColor: UIColor.white, .font: UIFont.systemFont(ofSize: 13, weight: .medium)], for: .normal)
    segmented.addTarget(self, action: #selector(tabChanged), for: .valueChanged)
    segmented.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(segmented)

    scrollView.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(scrollView)

    stack.axis = .vertical
    stack.spacing = 12
    stack.translatesAutoresizingMaskIntoConstraints = false
    scrollView.addSubview(stack)

    NSLayoutConstraint.activate([
      segmented.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
      segmented.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
      segmented.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),

      scrollView.topAnchor.constraint(equalTo: segmented.bottomAnchor, constant: 10),
      scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

      stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 4),
      stack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 14),
      stack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -14),
      stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24)
    ])

    let nc = NotificationCenter.default
    nc.addObserver(self, selector: #selector(refreshLiveData), name: SFBleManager.stateChangedNotification, object: nil)
    nc.addObserver(self, selector: #selector(refreshDevicesIfNeeded), name: SFBleManager.devicesChangedNotification, object: nil)
    nc.addObserver(self, selector: #selector(refreshLiveData), name: SFTcpStreamClient.stateChangedNotification, object: nil)
    nc.addObserver(self, selector: #selector(refreshPreview), name: SFHudBridge.previewUpdatedNotification, object: nil)
    nc.addObserver(self, selector: #selector(refreshLogs), name: SFTxRxLogger.didUpdateNotification, object: nil)

    rebuildContent()
  }

  deinit {
    NotificationCenter.default.removeObserver(self)
  }

  @objc private func closeSelf() {
    dismiss(animated: true)
  }

  @objc private func tabChanged() {
    rebuildContent()
  }

  private func clearStack() {
    statusLabel = nil
    routeLabel = nil
    hlpLabel = nil
    previewImageView = nil
    logTextView = nil
    otaProgressView = nil
    otaStatusLabel = nil
    fwVersionLabel = nil
    for v in stack.arrangedSubviews {
      stack.removeArrangedSubview(v)
      v.removeFromSuperview()
    }
  }

  private func rebuildContent() {
    clearStack()
    switch segmented.selectedSegmentIndex {
    case 0: buildConnectionTab()
    case 1: buildSimulatorTab()
    default: buildOtaLogTab()
    }
    refreshLiveData()
  }

  private func makeCard() -> UIStackView {
    let inner = UIStackView()
    inner.axis = .vertical
    inner.spacing = 10
    inner.isLayoutMarginsRelativeArrangement = true
    inner.layoutMargins = UIEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
    inner.backgroundColor = cardColor
    inner.layer.cornerRadius = 14
    return inner
  }

  private func makeSectionTitle(_ text: String) -> UILabel {
    let l = UILabel()
    l.text = text
    l.font = UIFont.systemFont(ofSize: 13, weight: .bold)
    l.textColor = accentYellow
    return l
  }

  private func makeSwitchRow(title: String, isOn: Bool, action: Selector) -> UIView {
    let row = UIStackView()
    row.axis = .horizontal
    row.alignment = .center
    let label = UILabel()
    label.text = title
    label.textColor = .white
    label.font = UIFont.systemFont(ofSize: 14, weight: .medium)
    let sw = UISwitch()
    sw.isOn = isOn
    sw.onTintColor = accentYellow
    sw.addTarget(self, action: action, for: .valueChanged)
    row.addArrangedSubview(label)
    row.addArrangedSubview(sw)
    return row
  }

  private func makeButton(_ title: String, color: UIColor? = nil, action: Selector) -> UIButton {
    let b = UIButton(type: .system)
    b.setTitle(title, for: .normal)
    b.backgroundColor = color ?? UIColor(red: 0.20, green: 0.22, blue: 0.29, alpha: 1.0)
    b.setTitleColor(color == accentYellow ? .black : .white, for: .normal)
    b.titleLabel?.font = UIFont.systemFont(ofSize: 14, weight: .bold)
    b.layer.cornerRadius = 10
    b.contentEdgeInsets = UIEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
    b.addTarget(self, action: action, for: .touchUpInside)
    return b
  }

  // MARK: - Tab 1: Connection & Map Stream

  private func buildConnectionTab() {
    let cfg = SFConfig.shared

    let statusCard = makeCard()
    statusCard.addArrangedSubview(makeSectionTitle("TRẠNG THÁI HỆ THỐNG"))
    let st = UILabel(); st.textColor = .white; st.font = .systemFont(ofSize: 13, weight: .semibold); st.numberOfLines = 0
    let rt = UILabel(); rt.textColor = .systemCyan; rt.font = .systemFont(ofSize: 13, weight: .medium); rt.numberOfLines = 0
    let hl = UILabel(); hl.textColor = .lightGray; hl.font = .systemFont(ofSize: 12); hl.numberOfLines = 0
    statusLabel = st; routeLabel = rt; hlpLabel = hl
    statusCard.addArrangedSubview(st)
    statusCard.addArrangedSubview(rt)
    statusCard.addArrangedSubview(hl)
    statusCard.addArrangedSubview(makeSwitchRow(title: "Bật Sunflower ESP32", isOn: cfg.enabled, action: #selector(toggleEnabled(_:))))
    statusCard.addArrangedSubview(makeSwitchRow(title: "Stream Map qua BLE (khi mất/khựng Wi-Fi)", isOn: cfg.bleMapStream, action: #selector(toggleBleMapStream(_:))))
    statusCard.addArrangedSubview(makeSwitchRow(title: "Ép Màn 3 (Test bản đồ full 320×216)", isOn: cfg.forceNavScreen3, action: #selector(toggleForceNav(_:))))
    statusCard.addArrangedSubview(makeSwitchRow(title: "Hiện nút nổi Hoa hướng dương", isOn: cfg.showFloatingButton, action: #selector(toggleFloating(_:))))
    statusCard.addArrangedSubview(makeButton("Kết nối nhanh ESP32", color: accentYellow, action: #selector(quickConnectBle)))
    statusCard.addArrangedSubview(makeButton("Kích hoạt lại HLP Link WazeMod", action: #selector(resetHlpHost)))
    stack.addArrangedSubview(statusCard)

    let bleCard = makeCard()
    bleCard.addArrangedSubview(makeSectionTitle("KẾT NỐI BLUETOOTH ESP32-S3"))
    let row = UIStackView()
    row.axis = .horizontal
    row.spacing = 8
    row.distribution = .fillEqually
    row.addArrangedSubview(makeButton("Quét BLE", color: accentYellow, action: #selector(scanBle)))
    row.addArrangedSubview(makeButton("Ngắt kết nối", color: .systemRed, action: #selector(disconnectBle)))
    bleCard.addArrangedSubview(row)

    let devices = SFBleManager.shared.discoveredDevices()
    if devices.isEmpty {
      let empty = UILabel()
      empty.text = "Chưa có thiết bị nào. Bấm 'Quét BLE' để tìm 'Hoa hướng dương'."
      empty.textColor = .lightGray
      empty.font = .systemFont(ofSize: 12)
      empty.numberOfLines = 0
      bleCard.addArrangedSubview(empty)
    } else {
      for (idx, d) in devices.prefix(8).enumerated() {
        let btn = makeButton("\(d.name)  (\(d.rssi) dBm)", action: #selector(connectDeviceTap(_:)))
        btn.tag = idx
        bleCard.addArrangedSubview(btn)
      }
    }
    stack.addArrangedSubview(bleCard)

    let mapCard = makeCard()
    mapCard.addArrangedSubview(makeSectionTitle("CHẾ ĐỘ STREAM BẢN ĐỒ"))
    let modeSeg = UISegmentedControl(items: ["Bản đồ + HUD (nền)", "Chụp màn Waze"])
    modeSeg.selectedSegmentIndex = cfg.mapMode.rawValue
    modeSeg.addTarget(self, action: #selector(mapModeChanged(_:)), for: .valueChanged)
    mapCard.addArrangedSubview(modeSeg)

    let styleSeg = UISegmentedControl(items: ["Sáng", "Tối", "OSM"])
    styleSeg.selectedSegmentIndex = SFMapStyle.allCases.firstIndex(of: cfg.mapStyle) ?? 0
    styleSeg.addTarget(self, action: #selector(mapStyleChanged(_:)), for: .valueChanged)
    mapCard.addArrangedSubview(styleSeg)

    let zoomLabel = UILabel()
    zoomLabel.text = "Zoom minimap: \(cfg.minimapZoom)  |  FPS tối đa: \(cfg.fps)  |  Độ sáng: \(cfg.brightness)%"
    zoomLabel.textColor = .lightGray
    zoomLabel.font = .systemFont(ofSize: 12)
    mapCard.addArrangedSubview(zoomLabel)

    let brightSlider = UISlider()
    brightSlider.minimumValue = 10
    brightSlider.maximumValue = 100
    brightSlider.value = Float(cfg.brightness)
    brightSlider.minimumTrackTintColor = accentYellow
    brightSlider.addTarget(self, action: #selector(brightnessChanged(_:)), for: .valueChanged)
    mapCard.addArrangedSubview(brightSlider)

    let fpsSeg = UISegmentedControl(items: ["10 FPS", "15 FPS", "20 FPS", "30 FPS"])
    let fpsVals = [10, 15, 20, 30]
    fpsSeg.selectedSegmentIndex = fpsVals.firstIndex(where: { abs($0 - cfg.fps) <= 3 }) ?? 2
    fpsSeg.addTarget(self, action: #selector(fpsChanged(_:)), for: .valueChanged)
    mapCard.addArrangedSubview(fpsSeg)

    let zoomSeg = UISegmentedControl(items: ["Z15", "Z16", "Z17", "Z18"])
    zoomSeg.selectedSegmentIndex = min(3, max(0, cfg.minimapZoom - 15))
    zoomSeg.addTarget(self, action: #selector(zoomChanged(_:)), for: .valueChanged)
    mapCard.addArrangedSubview(zoomSeg)
    stack.addArrangedSubview(mapCard)

    let wifiCard = makeCard()
    wifiCard.addArrangedSubview(makeSectionTitle("WI-FI & TÊN BLUETOOTH"))
    wifiCard.addArrangedSubview(makeButton("Cấu hình Wi-Fi SoftAP / Hotspot / Tên BLE", action: #selector(openWifiConfigAlert)))
    stack.addArrangedSubview(wifiCard)
  }

  // MARK: - Tab 2: Simulator & Themes

  private func buildSimulatorTab() {
    let cfg = SFConfig.shared

    let previewCard = makeCard()
    previewCard.addArrangedSubview(makeSectionTitle("MÔ PHỎNG MÀN HÌNH ESP32-S3 (320×240)"))
    let imgView = UIImageView()
    imgView.contentMode = .scaleAspectFit
    imgView.backgroundColor = .black
    imgView.layer.cornerRadius = 10
    imgView.layer.borderWidth = 2
    imgView.layer.borderColor = UIColor.darkGray.cgColor
    imgView.clipsToBounds = true
    imgView.heightAnchor.constraint(equalTo: imgView.widthAnchor, multiplier: 0.75).isActive = true
    previewImageView = imgView
    previewCard.addArrangedSubview(imgView)

    let prevSeg = UISegmentedControl(items: ["Tự động", "Khóa Màn 1", "Khóa Màn 2"])
    prevSeg.selectedSegmentIndex = cfg.previewScreen
    prevSeg.addTarget(self, action: #selector(previewModeChanged(_:)), for: .valueChanged)
    previewCard.addArrangedSubview(prevSeg)
    stack.addArrangedSubview(previewCard)

    let themeCard = makeCard()
    themeCard.addArrangedSubview(makeSectionTitle("THEME MÀN 1 (ĐỒNG HỒ CHỜ #1–#6)"))
    let themeSeg = UISegmentedControl(items: ["#1", "#2", "#3", "#4", "#5", "#6"])
    themeSeg.selectedSegmentIndex = min(5, max(0, cfg.theme - 1))
    themeSeg.addTarget(self, action: #selector(themeChanged(_:)), for: .valueChanged)
    themeCard.addArrangedSubview(themeSeg)

    themeCard.addArrangedSubview(makeSectionTitle("KIỂU MÀN 2 (MINIMAP)"))
    let man2Seg = UISegmentedControl(items: ["K0", "K1", "K2", "K3"])
    man2Seg.selectedSegmentIndex = min(3, max(0, cfg.man2Theme))
    man2Seg.addTarget(self, action: #selector(man2Changed(_:)), for: .valueChanged)
    themeCard.addArrangedSubview(man2Seg)

    let r1 = UIStackView(); r1.axis = .horizontal; r1.spacing = 8; r1.distribution = .fillEqually
    r1.addArrangedSubview(makeButton("Chọn ảnh nền Màn 1", action: #selector(pickWaitBg)))
    r1.addArrangedSubview(makeButton("Chọn ảnh nền Màn 2", action: #selector(pickMapBg)))
    themeCard.addArrangedSubview(r1)
    themeCard.addArrangedSubview(makeButton("Xóa ảnh nền trên ESP32", color: .systemRed, action: #selector(deleteAllBg)))
    stack.addArrangedSubview(themeCard)

    refreshPreview()
  }

  // MARK: - Tab 3: OTA & TX/RX Log

  private func buildOtaLogTab() {
    let otaCard = makeCard()
    otaCard.addArrangedSubview(makeSectionTitle("CẬP NHẬT FIRMWARE OTA (.BIN)"))
    let fw = UILabel()
    fw.textColor = .white
    fw.font = .systemFont(ofSize: 13, weight: .semibold)
    fwVersionLabel = fw
    otaCard.addArrangedSubview(fw)

    let prog = UIProgressView(progressViewStyle: .default)
    prog.progressTintColor = accentYellow
    otaProgressView = prog
    otaCard.addArrangedSubview(prog)

    let st = UILabel()
    st.text = "Yêu cầu kết nối Wi-Fi TCP tới ESP32 (192.168.4.1:8081 hoặc Hotspot) trước khi nạp OTA."
    st.textColor = .lightGray
    st.font = .systemFont(ofSize: 12)
    st.numberOfLines = 0
    otaStatusLabel = st
    otaCard.addArrangedSubview(st)

    let row = UIStackView(); row.axis = .horizontal; row.spacing = 8; row.distribution = .fillEqually
    row.addArrangedSubview(makeButton("Chọn file .bin OTA", color: accentYellow, action: #selector(pickFirmwareBin)))
    row.addArrangedSubview(makeButton("Hủy OTA", color: .systemRed, action: #selector(cancelOta)))
    otaCard.addArrangedSubview(row)
    stack.addArrangedSubview(otaCard)

    let logCard = makeCard()
    logCard.addArrangedSubview(makeSectionTitle("NHẬT KÝ TX / RX"))
    let tv = UITextView()
    tv.backgroundColor = .black
    tv.textColor = UIColor(red: 0.56, green: 0.94, blue: 0.62, alpha: 1.0)
    tv.font = UIFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
    tv.isEditable = false
    tv.layer.cornerRadius = 8
    tv.heightAnchor.constraint(equalToConstant: 260).isActive = true
    logTextView = tv
    logCard.addArrangedSubview(tv)

    let lrow = UIStackView(); lrow.axis = .horizontal; lrow.spacing = 8; lrow.distribution = .fillEqually
    lrow.addArrangedSubview(makeButton("Sao chép Log", action: #selector(copyLog)))
    lrow.addArrangedSubview(makeButton("Xóa Log", color: .systemRed, action: #selector(clearLog)))
    logCard.addArrangedSubview(lrow)
    stack.addArrangedSubview(logCard)

    refreshLogs()
  }

  // MARK: - Live Updates

  @objc private func refreshLiveData() {
    let ble = SFBleManager.shared
    let tcp = SFTcpStreamClient.shared
    let hlp = SFWazeHlpServer.shared
    let bleStateText = ble.isConnected
      ? "Đã nối (\(ble.connectedName), MTU \(ble.maxWritePayloadSize())B)"
      : (ble.isScanning ? "Đang quét..." : "Chưa nối")
    let wifiStateText = tcp.isWifiConnected ? "Đã nối (\(tcp.activeHost))" : "Chưa nối"
    statusLabel?.text = "BLE: \(bleStateText)\nWi-Fi: \(wifiStateText)"
    routeLabel?.text = "Tuyến stream: \(SFHudBridge.shared.activeRouteLabel)"
    let snap = hlp.snapshot()
    hlpLabel?.text = "Waze HLP/1: \(hlp.isReceivingData ? "Đang nhận (\(snap.speedKmh) km/h, limit \(snap.speedLimitKmh), nav=\(snap.isNavigating ? 1 : 0))" : (hlp.hasConnectedClient ? "Đã nối (chờ gói tin)" : "Chưa nối (bật HUD Link trong WazeMod)"))"
    if let fw = fwVersionLabel {
      let ver = ble.espFirmwareVersion.isEmpty ? "Chưa đọc (cần nối BLE)" : "v\(ble.espFirmwareVersion)"
      fw.text = "Phiên bản ESP32 hiện tại: \(ver)"
    }
  }

  @objc private func refreshDevicesIfNeeded() {
    if segmented.selectedSegmentIndex == 0 {
      rebuildContent()
    }
  }

  @objc private func refreshPreview() {
    guard let iv = previewImageView else { return }
    iv.image = SFHudBridge.shared.latestPreviewImage
  }

  @objc private func refreshLogs() {
    guard let tv = logTextView else { return }
    let text = SFTxRxLogger.shared.snapshot(limit: 160).map { "[\($0.time)] [\($0.dir)] \($0.message)" }.joined(separator: "\n")
    tv.text = text
    if !text.isEmpty {
      let bottom = NSRange(location: max(0, text.utf16.count - 1), length: 1)
      tv.scrollRangeToVisible(bottom)
    }
  }

  // MARK: - Actions

  @objc private func toggleEnabled(_ sender: UISwitch) { SFConfig.shared.enabled = sender.isOn }
  @objc private func toggleBleMapStream(_ sender: UISwitch) { SFConfig.shared.bleMapStream = sender.isOn }
  @objc private func toggleForceNav(_ sender: UISwitch) { SFConfig.shared.forceNavScreen3 = sender.isOn }
  @objc private func quickConnectBle() {
    SFBleManager.shared.tryAutoReconnect()
    SFBleManager.shared.startScan()
  }
  @objc private func toggleFloating(_ sender: UISwitch) {
    SFConfig.shared.showFloatingButton = sender.isOn
    SFFloatingOverlay.shared.refreshVisibility()
  }
  @objc private func resetHlpHost() {
    SFConfig.shared.ensureWazeModHlpHost()
    showToast("Đã đặt WazeMod.hud.host = 127.0.0.1:18080/hlp. Mở lại Waze để áp dụng.")
  }
  @objc private func scanBle() { SFBleManager.shared.startScan() }
  @objc private func disconnectBle() { SFBleManager.shared.disconnect() }

  @objc private func connectDeviceTap(_ sender: UIButton) {
    let devices = SFBleManager.shared.discoveredDevices()
    guard sender.tag >= 0 && sender.tag < devices.count else { return }
    let d = devices[sender.tag]
    SFBleManager.shared.connect(peripheral: d.peripheral, displayName: d.name)
  }

  @objc private func mapModeChanged(_ sender: UISegmentedControl) {
    SFConfig.shared.mapMode = SFMapRenderMode(rawValue: sender.selectedSegmentIndex) ?? .mapWithHud
  }
  @objc private func mapStyleChanged(_ sender: UISegmentedControl) {
    let styles = SFMapStyle.allCases
    if sender.selectedSegmentIndex >= 0 && sender.selectedSegmentIndex < styles.count {
      SFConfig.shared.mapStyle = styles[sender.selectedSegmentIndex]
    }
  }
  @objc private func brightnessChanged(_ sender: UISlider) {
    let val = Int(sender.value.rounded())
    SFConfig.shared.brightness = val
    SFBleManager.shared.sendBrightness(val)
  }
  @objc private func fpsChanged(_ sender: UISegmentedControl) {
    let vals = [10, 15, 20, 30]
    SFConfig.shared.fps = vals[min(3, max(0, sender.selectedSegmentIndex))]
    rebuildContent()
  }
  @objc private func zoomChanged(_ sender: UISegmentedControl) {
    SFConfig.shared.minimapZoom = 15 + sender.selectedSegmentIndex
    rebuildContent()
  }
  @objc private func previewModeChanged(_ sender: UISegmentedControl) {
    SFConfig.shared.previewScreen = sender.selectedSegmentIndex
    SFBleManager.shared.sendPreviewScreen(sender.selectedSegmentIndex)
  }
  @objc private func themeChanged(_ sender: UISegmentedControl) {
    let t = sender.selectedSegmentIndex + 1
    SFConfig.shared.theme = t
    SFBleManager.shared.sendThemeSelect(t)
  }
  @objc private func man2Changed(_ sender: UISegmentedControl) {
    let s = sender.selectedSegmentIndex
    SFConfig.shared.man2Theme = s
    SFBleManager.shared.sendMan2Style(s)
  }

  @objc private func openWifiConfigAlert() {
    let cfg = SFConfig.shared
    let ac = UIAlertController(title: "Cấu hình ESP32", message: "Cập nhật tên BLE, Wi-Fi SoftAP hoặc Personal Hotspot (STA).", preferredStyle: .alert)
    ac.addTextField { tf in tf.placeholder = "Tên BLE"; tf.text = cfg.bleName }
    ac.addTextField { tf in tf.placeholder = "SoftAP SSID"; tf.text = cfg.apSsid }
    ac.addTextField { tf in tf.placeholder = "SoftAP mật khẩu (>=8 ký tự)"; tf.text = cfg.apPass }
    ac.addTextField { tf in tf.placeholder = "Hotspot iPhone SSID (để trống = AP)"; tf.text = cfg.hotspotSsid }
    ac.addTextField { tf in tf.placeholder = "Hotspot mật khẩu"; tf.text = cfg.hotspotPass }
    ac.addAction(UIAlertAction(title: "Hủy", style: .cancel))
    ac.addAction(UIAlertAction(title: "Lưu & Gửi ESP32", style: .default) { _ in
      let bleName = ac.textFields?[0].text ?? cfg.bleName
      let apSsid = ac.textFields?[1].text ?? cfg.apSsid
      let apPass = ac.textFields?[2].text ?? cfg.apPass
      let hsSsid = (ac.textFields?[3].text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let hsPass = ac.textFields?[4].text ?? ""
      let useHotspot = !hsSsid.isEmpty
      cfg.bleName = bleName
      cfg.apSsid = apSsid
      cfg.apPass = apPass
      cfg.hotspotSsid = hsSsid
      cfg.hotspotPass = hsPass
      cfg.hotspotMode = useHotspot
      SFBleManager.shared.sendDeviceConfig(
        bleName: bleName,
        apSsid: apSsid,
        apPass: apPass,
        hotspotMode: useHotspot,
        hotspotSsid: hsSsid,
        hotspotPass: hsPass
      )
    })
    present(ac, animated: true)
  }

  @objc private func pickWaitBg() { pendingBgTarget = "wait"; presentImagePicker() }
  @objc private func pickMapBg() { pendingBgTarget = "map"; presentImagePicker() }

  private func presentImagePicker() {
    let picker = UIImagePickerController()
    picker.sourceType = .photoLibrary
    picker.delegate = self
    present(picker, animated: true)
  }

  func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
    picker.dismiss(animated: true)
    guard let img = info[.originalImage] as? UIImage else { return }
    let targetSize = pendingBgTarget == "map" ? CGSize(width: 144, height: 224) : CGSize(width: 320, height: 240)
    let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1.0; fmt.opaque = true
    let resized = UIGraphicsImageRenderer(size: targetSize, format: fmt).image { _ in
      let scale = max(targetSize.width / img.size.width, targetSize.height / img.size.height)
      let w = img.size.width * scale
      let h = img.size.height * scale
      img.draw(in: CGRect(x: (targetSize.width - w) / 2, y: (targetSize.height - h) / 2, width: w, height: h))
    }
    var jpg = resized.jpegData(compressionQuality: 0.72)
    if let d = jpg, d.count > 28000 { jpg = resized.jpegData(compressionQuality: 0.48) }
    guard let finalJpg = jpg else { return }
    try? finalJpg.write(to: SFConfig.customBgURL(target: pendingBgTarget))
    SFBleManager.shared.uploadBackgroundToSpiffs(finalJpg, target: pendingBgTarget, completion: { [weak self] ok in
      self?.showToast(ok ? "Đã tải ảnh nền lên ESP32!" : "Tải ảnh nền thất bại (kiểm tra kết nối BLE)")
    })
  }

  @objc private func deleteAllBg() {
    SFBleManager.shared.sendDeleteBg(target: "all")
    try? FileManager.default.removeItem(at: SFConfig.customBgURL(target: "wait"))
    try? FileManager.default.removeItem(at: SFConfig.customBgURL(target: "map"))
    showToast("Đã gửi lệnh xóa ảnh nền")
  }

  @objc private func pickFirmwareBin() {
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: true)
    picker.delegate = self
    present(picker, animated: true)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let url = urls.first, let data = try? Data(contentsOf: url) else {
      showToast("Không đọc được file .bin")
      return
    }
    let name = url.lastPathComponent
    otaProgressView?.progress = 0
    otaStatusLabel?.text = "Đang kiểm tra \(name)..."
    SFOtaManager.shared.flashFirmware(
      data,
      label: name,
      progress: { [weak self] pct, msg in
        self?.otaProgressView?.progress = Float(pct) / 100.0
        self?.otaStatusLabel?.text = "\(pct)% • \(msg)"
      },
      completion: { [weak self] ok, msg in
        self?.otaStatusLabel?.text = ok ? "✅ \(msg)" : "❌ \(msg)"
        self?.showToast(msg)
      }
    )
  }

  @objc private func cancelOta() { SFOtaManager.shared.requestCancel() }
  @objc private func copyLog() {
    UIPasteboard.general.string = SFTxRxLogger.shared.exportText()
    showToast("Đã sao chép nhật ký TX/RX")
  }
  @objc private func clearLog() { SFTxRxLogger.shared.clear() }

  private func showToast(_ msg: String) {
    let ac = UIAlertController(title: nil, message: msg, preferredStyle: .alert)
    present(ac, animated: true)
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
      ac.dismiss(animated: true)
    }
  }
}
