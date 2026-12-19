import UIKit
import UniformTypeIdentifiers

/// Intuitive 3-tab dark control center for WazexSunflower iOS:
/// Tab 1: Visual BLE + Wi-Fi cards, Waze Live pill, BLE device list with signal bars, Wi-Fi SoftAP/Hotspot switcher, OSM 2.5D map settings.
/// Tab 2: ESP32-S3 320x240 Simulator & Theme #1-#6 manager + SPIFFS background upload.
/// Tab 3: OTA .bin Firmware updater & TX/RX Live Log.
final class SFSettingsViewController: UIViewController, UIDocumentPickerDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
  private let segmented = UISegmentedControl(items: ["Kết nối & Map", "Mô phỏng & Theme", "OTA & Log"])
  private let scrollView = UIScrollView()
  private let stack = UIStackView()

  // Live views updated by notifications
  private var bleDotView: UIView?
  private var bleCardValueLabel: UILabel?
  private var bleCardSubLabel: UILabel?
  private var bleActionBtn: UIButton?
  private var wifiDotView: UIView?
  private var wifiCardValueLabel: UILabel?
  private var wifiCardSubLabel: UILabel?
  private var wazePillLabel: UILabel?
  private var wazePillView: UIView?
  private var routeBadgeLabel: UILabel?
  private var brightnessValueLabel: UILabel?
  private var previewImageView: UIImageView?
  private var logTextView: UITextView?
  private var otaProgressView: UIProgressView?
  private var otaStatusLabel: UILabel?
  private var fwVersionLabel: UILabel?
  private var pendingBgTarget: String = "wait"

  private let bgColor = UIColor(red: 0.055, green: 0.063, blue: 0.086, alpha: 1.0)
  private let cardColor = UIColor(red: 0.106, green: 0.118, blue: 0.157, alpha: 1.0)
  private let subCardColor = UIColor(red: 0.145, green: 0.161, blue: 0.216, alpha: 1.0)
  private let accentYellow = UIColor(red: 0.98, green: 0.78, blue: 0.20, alpha: 1.0)
  private let accentGreen = UIColor(red: 0.20, green: 0.84, blue: 0.45, alpha: 1.0)
  private let accentBlue = UIColor(red: 0.24, green: 0.62, blue: 1.0, alpha: 1.0)
  private let accentOrange = UIColor(red: 1.0, green: 0.62, blue: 0.18, alpha: 1.0)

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
    scrollView.alwaysBounceVertical = true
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
      stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -28)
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

  @objc private func closeSelf() { dismiss(animated: true) }
  @objc private func tabChanged() { rebuildContent() }

  private func clearStack() {
    bleDotView = nil; bleCardValueLabel = nil; bleCardSubLabel = nil; bleActionBtn = nil
    wifiDotView = nil; wifiCardValueLabel = nil; wifiCardSubLabel = nil
    wazePillLabel = nil; wazePillView = nil; routeBadgeLabel = nil; brightnessValueLabel = nil
    previewImageView = nil; logTextView = nil
    otaProgressView = nil; otaStatusLabel = nil; fwVersionLabel = nil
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

  private func makeCard(bg: UIColor? = nil, border: UIColor? = nil) -> UIStackView {
    let inner = UIStackView()
    inner.axis = .vertical
    inner.spacing = 10
    inner.isLayoutMarginsRelativeArrangement = true
    inner.layoutMargins = UIEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
    inner.backgroundColor = bg ?? cardColor
    inner.layer.cornerRadius = 16
    if let b = border {
      inner.layer.borderWidth = 1.0
      inner.layer.borderColor = b.cgColor
    } else {
      inner.layer.borderWidth = 1.0
      inner.layer.borderColor = UIColor(white: 1.0, alpha: 0.06).cgColor
    }
    return inner
  }

  private func makeSectionTitle(_ text: String, symbol: String? = nil) -> UIView {
    let row = UIStackView()
    row.axis = .horizontal
    row.spacing = 6
    row.alignment = .center
    if let sym = symbol, let img = UIImage(systemName: sym) {
      let iv = UIImageView(image: img)
      iv.tintColor = accentYellow
      iv.contentMode = .scaleAspectFit
      iv.widthAnchor.constraint(equalToConstant: 15).isActive = true
      iv.heightAnchor.constraint(equalToConstant: 15).isActive = true
      row.addArrangedSubview(iv)
    }
    let l = UILabel()
    l.text = text
    l.font = .systemFont(ofSize: 12, weight: .heavy)
    l.textColor = accentYellow
    row.addArrangedSubview(l)
    return row
  }

  private func makeSwitchRow(title: String, subtitle: String? = nil, isOn: Bool, action: Selector) -> UIView {
    let row = UIStackView()
    row.axis = .horizontal
    row.alignment = .center
    row.spacing = 10

    let textCol = UIStackView()
    textCol.axis = .vertical
    textCol.spacing = 2
    let label = UILabel()
    label.text = title
    label.textColor = .white
    label.font = .systemFont(ofSize: 13.5, weight: .semibold)
    label.numberOfLines = 0
    textCol.addArrangedSubview(label)
    if let sub = subtitle {
      let sl = UILabel()
      sl.text = sub
      sl.textColor = UIColor(white: 0.65, alpha: 1.0)
      sl.font = .systemFont(ofSize: 11.5)
      sl.numberOfLines = 0
      textCol.addArrangedSubview(sl)
    }

    let sw = UISwitch()
    sw.isOn = isOn
    sw.onTintColor = accentYellow
    sw.setContentHuggingPriority(.required, for: .horizontal)
    sw.addTarget(self, action: action, for: .valueChanged)

    row.addArrangedSubview(textCol)
    row.addArrangedSubview(sw)
    return row
  }

  private func makeButton(_ title: String, color: UIColor? = nil, textColor: UIColor? = nil, height: CGFloat = 40, action: Selector) -> UIButton {
    let b = UIButton(type: .system)
    b.setTitle(title, for: .normal)
    let bg = color ?? subCardColor
    b.backgroundColor = bg
    let tc = textColor ?? (bg == accentYellow ? .black : .white)
    b.setTitleColor(tc, for: .normal)
    b.titleLabel?.font = .systemFont(ofSize: 13.5, weight: .bold)
    b.layer.cornerRadius = 11
    b.heightAnchor.constraint(equalToConstant: height).isActive = true
    b.addTarget(self, action: action, for: .touchUpInside)
    return b
  }

  // MARK: - Tab 1: Intuitive BLE & Wi-Fi Dashboard + OSM 2.5D Stream

  private func buildConnectionTab() {
    let cfg = SFConfig.shared

    // 1. Dual side-by-side visual status cards (BLE + Wi-Fi)
    let dualRow = UIStackView()
    dualRow.axis = .horizontal
    dualRow.spacing = 10
    dualRow.distribution = .fillEqually

    // Bluetooth Card
    let bleCard = makeCard(bg: cardColor, border: accentBlue.withAlphaComponent(0.35))
    let bleTop = UIStackView(); bleTop.axis = .horizontal; bleTop.spacing = 6; bleTop.alignment = .center
    let bleIcon = UIImageView(image: UIImage(systemName: "dot.radiowaves.left.and.right"))
    bleIcon.tintColor = accentBlue
    bleIcon.contentMode = .scaleAspectFit
    bleIcon.widthAnchor.constraint(equalToConstant: 20).isActive = true
    bleIcon.heightAnchor.constraint(equalToConstant: 20).isActive = true
    let bleTitle = UILabel(); bleTitle.text = "BLUETOOTH"; bleTitle.font = .systemFont(ofSize: 11, weight: .heavy); bleTitle.textColor = .lightGray
    let bleDot = UIView(); bleDot.layer.cornerRadius = 5; bleDot.backgroundColor = .systemGray
    bleDot.widthAnchor.constraint(equalToConstant: 10).isActive = true
    bleDot.heightAnchor.constraint(equalToConstant: 10).isActive = true
    bleDotView = bleDot
    bleTop.addArrangedSubview(bleIcon); bleTop.addArrangedSubview(bleTitle); bleTop.addArrangedSubview(UIView()); bleTop.addArrangedSubview(bleDot)
    let bleVal = UILabel(); bleVal.textColor = .white; bleVal.font = .systemFont(ofSize: 14, weight: .bold); bleVal.numberOfLines = 1
    let bleSub = UILabel(); bleSub.textColor = UIColor(white: 0.68, alpha: 1.0); bleSub.font = .systemFont(ofSize: 11); bleSub.numberOfLines = 2
    bleCardValueLabel = bleVal; bleCardSubLabel = bleSub
    let bleBtn = makeButton("Quét & Nối", color: accentBlue, textColor: .white, height: 34, action: #selector(quickConnectOrDisconnect))
    bleActionBtn = bleBtn
    bleCard.addArrangedSubview(bleTop)
    bleCard.addArrangedSubview(bleVal)
    bleCard.addArrangedSubview(bleSub)
    bleCard.addArrangedSubview(bleBtn)

    // Wi-Fi Card
    let wifiCard = makeCard(bg: cardColor, border: accentGreen.withAlphaComponent(0.35))
    let wifiTop = UIStackView(); wifiTop.axis = .horizontal; wifiTop.spacing = 6; wifiTop.alignment = .center
    let wifiIcon = UIImageView(image: UIImage(systemName: "wifi"))
    wifiIcon.tintColor = accentGreen
    wifiIcon.contentMode = .scaleAspectFit
    wifiIcon.widthAnchor.constraint(equalToConstant: 20).isActive = true
    wifiIcon.heightAnchor.constraint(equalToConstant: 20).isActive = true
    let wifiTitle = UILabel(); wifiTitle.text = "WI-FI STREAM"; wifiTitle.font = .systemFont(ofSize: 11, weight: .heavy); wifiTitle.textColor = .lightGray
    let wifiDot = UIView(); wifiDot.layer.cornerRadius = 5; wifiDot.backgroundColor = .systemGray
    wifiDot.widthAnchor.constraint(equalToConstant: 10).isActive = true
    wifiDot.heightAnchor.constraint(equalToConstant: 10).isActive = true
    wifiDotView = wifiDot
    wifiTop.addArrangedSubview(wifiIcon); wifiTop.addArrangedSubview(wifiTitle); wifiTop.addArrangedSubview(UIView()); wifiTop.addArrangedSubview(wifiDot)
    let wifiVal = UILabel(); wifiVal.textColor = .white; wifiVal.font = .systemFont(ofSize: 14, weight: .bold); wifiVal.numberOfLines = 1
    let wifiSub = UILabel(); wifiSub.textColor = UIColor(white: 0.68, alpha: 1.0); wifiSub.font = .systemFont(ofSize: 11); wifiSub.numberOfLines = 2
    wifiCardValueLabel = wifiVal; wifiCardSubLabel = wifiSub
    let wifiBtn = makeButton("Mở Wi-Fi iOS", color: subCardColor, textColor: .white, height: 34, action: #selector(openIosSettings))
    wifiCard.addArrangedSubview(wifiTop)
    wifiCard.addArrangedSubview(wifiVal)
    wifiCard.addArrangedSubview(wifiSub)
    wifiCard.addArrangedSubview(wifiBtn)

    dualRow.addArrangedSubview(bleCard)
    dualRow.addArrangedSubview(wifiCard)
    stack.addArrangedSubview(dualRow)

    // 2. Waze Live Telemetry Pill Bar
    let wazeCard = makeCard(bg: subCardColor)
    let pillBg = UIView()
    pillBg.layer.cornerRadius = 10
    pillBg.backgroundColor = UIColor(white: 0.0, alpha: 0.25)
    let wlbl = UILabel()
    wlbl.textColor = .white
    wlbl.font = .systemFont(ofSize: 12.5, weight: .bold)
    wlbl.numberOfLines = 2
    wlbl.translatesAutoresizingMaskIntoConstraints = false
    pillBg.addSubview(wlbl)
    NSLayoutConstraint.activate([
      wlbl.topAnchor.constraint(equalTo: pillBg.topAnchor, constant: 8),
      wlbl.bottomAnchor.constraint(equalTo: pillBg.bottomAnchor, constant: -8),
      wlbl.leadingAnchor.constraint(equalTo: pillBg.leadingAnchor, constant: 10),
      wlbl.trailingAnchor.constraint(equalTo: pillBg.trailingAnchor, constant: -10)
    ])
    wazePillView = pillBg
    wazePillLabel = wlbl
    let rtBadge = UILabel()
    rtBadge.font = .systemFont(ofSize: 11.5, weight: .semibold)
    rtBadge.textColor = accentYellow
    routeBadgeLabel = rtBadge
    wazeCard.addArrangedSubview(pillBg)
    wazeCard.addArrangedSubview(rtBadge)
    stack.addArrangedSubview(wazeCard)

    // 3. BLE Device Discovery List Card
    let bleListCard = makeCard()
    let scanHeader = UIStackView()
    scanHeader.axis = .horizontal
    scanHeader.alignment = .center
    scanHeader.addArrangedSubview(makeSectionTitle("THIẾT BỊ BLUETOOTH GẦN ĐÂY", symbol: "magnifyingglass"))
    if SFBleManager.shared.isScanning {
      let sp = UIActivityIndicatorView(style: .medium)
      sp.color = accentYellow
      sp.startAnimating()
      scanHeader.addArrangedSubview(sp)
    }
    bleListCard.addArrangedSubview(scanHeader)

    let scanRow = UIStackView(); scanRow.axis = .horizontal; scanRow.spacing = 8; scanRow.distribution = .fillEqually
    scanRow.addArrangedSubview(makeButton("Quét thiết bị", color: accentYellow, height: 36, action: #selector(scanBle)))
    scanRow.addArrangedSubview(makeButton("Ngắt BLE", color: UIColor.systemRed.withAlphaComponent(0.85), height: 36, action: #selector(disconnectBle)))
    bleListCard.addArrangedSubview(scanRow)

    let devices = SFBleManager.shared.discoveredDevices()
    if devices.isEmpty {
      let empty = UILabel()
      empty.text = "Bấm \"Quét thiết bị\" để tìm màn hình ESP32 (Hoa hướng dương). Nếu đã ghép nối trong Cài đặt iPhone, thiết bị sẽ tự hiện đầu tiên."
      empty.textColor = UIColor(white: 0.62, alpha: 1.0)
      empty.font = .systemFont(ofSize: 11.5)
      empty.numberOfLines = 0
      bleListCard.addArrangedSubview(empty)
    } else {
      for (idx, d) in devices.prefix(8).enumerated() {
        let isThisConnected = SFBleManager.shared.isConnected && SFBleManager.shared.connectedName == d.name
        let rowView = UIStackView()
        rowView.axis = .horizontal
        rowView.alignment = .center
        rowView.spacing = 10
        rowView.isLayoutMarginsRelativeArrangement = true
        rowView.layoutMargins = UIEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        rowView.backgroundColor = isThisConnected ? accentGreen.withAlphaComponent(0.14) : subCardColor
        rowView.layer.cornerRadius = 12
        rowView.layer.borderWidth = 1
        rowView.layer.borderColor = (isThisConnected ? accentGreen : UIColor(white: 1, alpha: 0.08)).cgColor

        let ic = UIImageView(image: UIImage(systemName: d.hasNavService ? "sun.max.fill" : "dot.radiowaves.left.and.right"))
        ic.tintColor = d.hasNavService ? accentYellow : accentBlue
        ic.widthAnchor.constraint(equalToConstant: 20).isActive = true
        ic.heightAnchor.constraint(equalToConstant: 20).isActive = true

        let infoCol = UIStackView(); infoCol.axis = .vertical; infoCol.spacing = 2
        let nm = UILabel(); nm.text = d.name; nm.textColor = .white; nm.font = .systemFont(ofSize: 13.5, weight: .bold)
        let rssiColor: UIColor = d.rssi >= -65 ? accentGreen : (d.rssi >= -82 ? accentOrange : .systemRed)
        let sub = UILabel()
        sub.text = "\(d.rssi) dBm" + (d.hasNavService ? " • Hỗ trợ ESP32 FFE0" : "")
        sub.textColor = rssiColor
        sub.font = .systemFont(ofSize: 11, weight: .semibold)
        infoCol.addArrangedSubview(nm); infoCol.addArrangedSubview(sub)

        let btn = UIButton(type: .system)
        btn.setTitle(isThisConnected ? "Đã nối ✓" : "Kết nối", for: .normal)
        btn.setTitleColor(isThisConnected ? .black : .white, for: .normal)
        btn.backgroundColor = isThisConnected ? accentGreen : accentBlue
        btn.titleLabel?.font = .systemFont(ofSize: 12, weight: .bold)
        btn.layer.cornerRadius = 10
        btn.contentEdgeInsets = UIEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        btn.tag = idx
        btn.addTarget(self, action: #selector(connectDeviceTap(_:)), for: .touchUpInside)
        btn.setContentHuggingPriority(.required, for: .horizontal)

        rowView.addArrangedSubview(ic)
        rowView.addArrangedSubview(infoCol)
        rowView.addArrangedSubview(btn)
        bleListCard.addArrangedSubview(rowView)
      }
    }
    stack.addArrangedSubview(bleListCard)

    // 4. Wi-Fi SoftAP / Personal Hotspot Card
    let wifiCfgCard = makeCard()
    wifiCfgCard.addArrangedSubview(makeSectionTitle("WI-FI TRUYỀN BẢN ĐỒ MƯỢT", symbol: "wifi.router"))
    let modeText = cfg.hotspotMode
      ? "Chế độ: Hotspot iPhone (STA) — SSID: \(cfg.hotspotSsid.isEmpty ? "Chưa nhập" : cfg.hotspotSsid)"
      : "Chế độ: SoftAP ESP32 — Wi-Fi: \"\(cfg.apSsid)\" | Mật khẩu: \"\(cfg.apPass)\" (IP 192.168.4.1)"
    let wInfo = UILabel()
    wInfo.text = modeText
    wInfo.textColor = UIColor(white: 0.85, alpha: 1.0)
    wInfo.font = .systemFont(ofSize: 12)
    wInfo.numberOfLines = 0
    wifiCfgCard.addArrangedSubview(wInfo)

    let wRow = UIStackView(); wRow.axis = .horizontal; wRow.spacing = 8; wRow.distribution = .fillEqually
    wRow.addArrangedSubview(makeButton("Cấu hình Wi-Fi / Tên BLE", color: subCardColor, height: 38, action: #selector(openWifiConfigAlert)))
    wRow.addArrangedSubview(makeButton("Kết nối lại Wi-Fi", color: accentGreen.withAlphaComponent(0.24), textColor: accentGreen, height: 38, action: #selector(retryWifiNow)))
    wifiCfgCard.addArrangedSubview(wRow)
    stack.addArrangedSubview(wifiCfgCard)

    // 5. OSM 2.5D Map & Stream Settings Card
    let mapCard = makeCard()
    mapCard.addArrangedSubview(makeSectionTitle("BẢN ĐỒ OSM KHỐI 2.5D & STREAM", symbol: "map.fill"))
    mapCard.addArrangedSubview(makeSwitchRow(title: "Bật Sunflower ESP32", isOn: cfg.enabled, action: #selector(toggleEnabled(_:))))
    mapCard.addArrangedSubview(makeSwitchRow(
      title: "Stream Map qua BLE (phụ trợ Wi-Fi)",
      subtitle: "Tự động stream qua BLE khi không nối Wi-Fi hoặc lúc Wi-Fi khựng",
      isOn: cfg.bleMapStream,
      action: #selector(toggleBleMapStream(_:))
    ))
    mapCard.addArrangedSubview(makeSwitchRow(
      title: "Ép Màn 3 (Test full 320×216)",
      subtitle: "Bật để xem thử giao diện dẫn đường Màn 3 ngay tại chỗ",
      isOn: cfg.forceNavScreen3,
      action: #selector(toggleForceNav(_:))
    ))
    mapCard.addArrangedSubview(makeSwitchRow(title: "Hiện nút nổi Hoa hướng dương", isOn: cfg.showFloatingButton, action: #selector(toggleFloating(_:))))

    let modeSeg = UISegmentedControl(items: ["OSM Khối 2.5D (nền)", "Chụp màn Waze"])
    modeSeg.selectedSegmentIndex = cfg.mapMode.rawValue
    modeSeg.addTarget(self, action: #selector(mapModeChanged(_:)), for: .valueChanged)
    mapCard.addArrangedSubview(modeSeg)

    let styleSeg = UISegmentedControl(items: ["Khối 2.5D Sáng", "Khối 2.5D Tối"])
    styleSeg.selectedSegmentIndex = cfg.mapStyle == .osm3dDark ? 1 : 0
    styleSeg.addTarget(self, action: #selector(mapStyleChanged(_:)), for: .valueChanged)
    mapCard.addArrangedSubview(styleSeg)

    let bLabel = UILabel()
    bLabel.text = "Độ sáng màn hình ESP32: \(cfg.brightness)%  |  Zoom: Z\(cfg.minimapZoom)  |  FPS: \(cfg.fps)"
    bLabel.textColor = .lightGray
    bLabel.font = .systemFont(ofSize: 12, weight: .semibold)
    brightnessValueLabel = bLabel
    mapCard.addArrangedSubview(bLabel)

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
  }

  // MARK: - Tab 2: Simulator & Themes

  private func buildSimulatorTab() {
    let cfg = SFConfig.shared

    let previewCard = makeCard()
    previewCard.addArrangedSubview(makeSectionTitle("MÔ PHỎNG MÀN HÌNH ESP32-S3 (320×240)", symbol: "display"))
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
    themeCard.addArrangedSubview(makeSectionTitle("THEME MÀN 1 (ĐỒNG HỒ CHỜ #1–#6)", symbol: "paintpalette.fill"))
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
    r1.addArrangedSubview(makeButton("Ảnh nền Màn 1", action: #selector(pickWaitBg)))
    r1.addArrangedSubview(makeButton("Ảnh nền Màn 2", action: #selector(pickMapBg)))
    themeCard.addArrangedSubview(r1)
    themeCard.addArrangedSubview(makeButton("Xóa ảnh nền trên ESP32", color: UIColor.systemRed.withAlphaComponent(0.85), action: #selector(deleteAllBg)))
    stack.addArrangedSubview(themeCard)

    refreshPreview()
  }

  // MARK: - Tab 3: OTA & TX/RX Log

  private func buildOtaLogTab() {
    let otaCard = makeCard()
    otaCard.addArrangedSubview(makeSectionTitle("CẬP NHẬT FIRMWARE OTA (.BIN)", symbol: "arrow.down.circle.fill"))
    let fw = UILabel(); fw.textColor = .white; fw.font = .systemFont(ofSize: 13, weight: .semibold)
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
    row.addArrangedSubview(makeButton("Hủy OTA", color: UIColor.systemRed.withAlphaComponent(0.85), action: #selector(cancelOta)))
    otaCard.addArrangedSubview(row)
    stack.addArrangedSubview(otaCard)

    let logCard = makeCard()
    logCard.addArrangedSubview(makeSectionTitle("NHẬT KÝ TX / RX", symbol: "terminal.fill"))
    let tv = UITextView()
    tv.backgroundColor = .black
    tv.textColor = UIColor(red: 0.56, green: 0.94, blue: 0.62, alpha: 1.0)
    tv.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
    tv.isEditable = false
    tv.layer.cornerRadius = 8
    tv.heightAnchor.constraint(equalToConstant: 260).isActive = true
    logTextView = tv
    logCard.addArrangedSubview(tv)

    let lrow = UIStackView(); lrow.axis = .horizontal; lrow.spacing = 8; lrow.distribution = .fillEqually
    lrow.addArrangedSubview(makeButton("Sao chép Log", action: #selector(copyLog)))
    lrow.addArrangedSubview(makeButton("Xóa Log", color: UIColor.systemRed.withAlphaComponent(0.85), action: #selector(clearLog)))
    logCard.addArrangedSubview(lrow)
    stack.addArrangedSubview(logCard)

    refreshLogs()
  }

  // MARK: - Live Updates

  @objc private func refreshLiveData() {
    let ble = SFBleManager.shared
    let tcp = SFTcpStreamClient.shared
    let hlp = SFWazeHlpServer.shared
    let cfg = SFConfig.shared

    // BLE card
    if ble.isConnected {
      bleDotView?.backgroundColor = accentGreen
      bleCardValueLabel?.text = "Đã kết nối"
      bleCardSubLabel?.text = "\(ble.connectedName)\nMTU: \(ble.maxWritePayloadSize()) B" + (ble.espSupportsBleScale ? " • 2x" : "")
      bleActionBtn?.setTitle("Ngắt kết nối", for: .normal)
      bleActionBtn?.backgroundColor = UIColor.systemRed.withAlphaComponent(0.85)
    } else if ble.isScanning {
      bleDotView?.backgroundColor = accentYellow
      bleCardValueLabel?.text = "Đang quét..."
      bleCardSubLabel?.text = "Tìm 'Hoa hướng dương'\nBluetooth: \(ble.bleAuthStatusText)"
      bleActionBtn?.setTitle("Đang quét...", for: .normal)
      bleActionBtn?.backgroundColor = accentOrange
    } else {
      bleDotView?.backgroundColor = .systemGray
      bleCardValueLabel?.text = "Chưa nối"
      bleCardSubLabel?.text = "Bluetooth: \(ble.bleAuthStatusText)\nBấm để quét & nối nhanh"
      bleActionBtn?.setTitle("Quét & Nối", for: .normal)
      bleActionBtn?.backgroundColor = accentBlue
    }

    // Wi-Fi card
    if tcp.isWifiConnected {
      wifiDotView?.backgroundColor = accentGreen
      wifiCardValueLabel?.text = tcp.isTcpConnected ? "TCP Sẵn sàng" : "WebSocket"
      wifiCardSubLabel?.text = "\(tcp.activeHost)\nStream mượt 320×216"
    } else {
      wifiDotView?.backgroundColor = cfg.bleMapStream && ble.isConnected ? accentOrange : .systemGray
      wifiCardValueLabel?.text = "Chưa nối Wi-Fi"
      wifiCardSubLabel?.text = cfg.hotspotMode
        ? "Chờ Hotspot STA\n\(cfg.hotspotSsid)"
        : "Nối Wi-Fi: \(cfg.apSsid)\n(Pass: \(cfg.apPass))"
    }

    // Waze Live pill
    let snap = hlp.snapshot()
    let effNav = snap.isNavigating || cfg.forceNavScreen3
    let srcTag = hlp.hasDirectHookData ? "Direct Hook" : (hlp.isReceivingData ? "HLP/1" : "GPS")
    if effNav {
      wazePillView?.backgroundColor = accentGreen.withAlphaComponent(0.22)
      let stName = !snap.nextStreet.isEmpty ? snap.nextStreet : (!snap.currentStreet.isEmpty ? snap.currentStreet : "Đang dẫn đường")
      wazePillLabel?.text = "● MÀN 3 • DẪN ĐƯỜNG (\(srcTag))\n\(snap.speedKmh) km/h (GH \(snap.speedLimitKmh)) • \(stName)"
    } else {
      wazePillView?.backgroundColor = accentBlue.withAlphaComponent(0.18)
      wazePillLabel?.text = "● MÀN 2 • CHỜ DẪN ĐƯỜNG (\(srcTag))\n\(snap.speedKmh) km/h • Bắt đầu dẫn đường trên Waze để tự vào Màn 3"
    }
    routeBadgeLabel?.text = "Tuyến stream: \(SFHudBridge.shared.activeRouteLabel)"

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
    previewImageView?.image = SFHudBridge.shared.latestPreviewImage
  }

  @objc private func refreshLogs() {
    guard let tv = logTextView else { return }
    let text = SFTxRxLogger.shared.snapshot(limit: 160).map { "[\($0.time)] [\($0.dir)] \($0.message)" }.joined(separator: "\n")
    tv.text = text
    if !text.isEmpty {
      tv.scrollRangeToVisible(NSRange(location: max(0, text.utf16.count - 1), length: 1))
    }
  }

  // MARK: - Actions

  @objc private func quickConnectOrDisconnect() {
    if SFBleManager.shared.isConnected {
      SFBleManager.shared.disconnect()
    } else {
      SFBleManager.shared.tryAutoReconnect()
      SFBleManager.shared.startScan()
    }
    refreshLiveData()
  }

  @objc private func openIosSettings() {
    if let url = URL(string: UIApplication.openSettingsURLString) {
      UIApplication.shared.open(url)
    }
  }

  @objc private func retryWifiNow() {
    SFTcpStreamClient.shared.ensureConnectedIfNeeded()
    showToast("Đang thử kết nối lại Wi-Fi ESP32...")
  }

  @objc private func toggleEnabled(_ sender: UISwitch) { SFConfig.shared.enabled = sender.isOn }
  @objc private func toggleBleMapStream(_ sender: UISwitch) { SFConfig.shared.bleMapStream = sender.isOn; refreshLiveData() }
  @objc private func toggleForceNav(_ sender: UISwitch) { SFConfig.shared.forceNavScreen3 = sender.isOn; refreshLiveData() }
  @objc private func toggleFloating(_ sender: UISwitch) {
    SFConfig.shared.showFloatingButton = sender.isOn
    SFFloatingOverlay.shared.refreshVisibility()
  }
  @objc private func scanBle() { SFBleManager.shared.startScan(); rebuildContent() }
  @objc private func disconnectBle() { SFBleManager.shared.disconnect(); rebuildContent() }

  @objc private func connectDeviceTap(_ sender: UIButton) {
    let devices = SFBleManager.shared.discoveredDevices()
    guard sender.tag >= 0 && sender.tag < devices.count else { return }
    let d = devices[sender.tag]
    SFBleManager.shared.connect(peripheral: d.peripheral, displayName: d.name)
    showToast("Đang kết nối tới \(d.name)...")
  }

  @objc private func mapModeChanged(_ sender: UISegmentedControl) {
    SFConfig.shared.mapMode = SFMapRenderMode(rawValue: sender.selectedSegmentIndex) ?? .mapWithHud
  }
  @objc private func mapStyleChanged(_ sender: UISegmentedControl) {
    SFConfig.shared.mapStyle = (sender.selectedSegmentIndex == 1) ? .osm3dDark : .osm3dLight
  }
  @objc private func brightnessChanged(_ sender: UISlider) {
    let val = Int(sender.value.rounded())
    SFConfig.shared.brightness = val
    let cfg = SFConfig.shared
    brightnessValueLabel?.text = "Độ sáng màn hình ESP32: \(val)%  |  Zoom: Z\(cfg.minimapZoom)  |  FPS: \(cfg.fps)"
    SFBleManager.shared.sendBrightness(val)
  }
  @objc private func fpsChanged(_ sender: UISegmentedControl) {
    let vals = [10, 15, 20, 30]
    SFConfig.shared.fps = vals[min(3, max(0, sender.selectedSegmentIndex))]
    let cfg = SFConfig.shared
    brightnessValueLabel?.text = "Độ sáng màn hình ESP32: \(cfg.brightness)%  |  Zoom: Z\(cfg.minimapZoom)  |  FPS: \(cfg.fps)"
  }
  @objc private func zoomChanged(_ sender: UISegmentedControl) {
    SFConfig.shared.minimapZoom = 15 + sender.selectedSegmentIndex
    let cfg = SFConfig.shared
    brightnessValueLabel?.text = "Độ sáng màn hình ESP32: \(cfg.brightness)%  |  Zoom: Z\(cfg.minimapZoom)  |  FPS: \(cfg.fps)"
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
      self.rebuildContent()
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
