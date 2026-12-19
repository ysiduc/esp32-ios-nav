import UIKit

/// Draggable Sunflower floating button overlaid on Waze UIWindow with live connection indicator dot.
final class SFFloatingOverlay {
  static let shared = SFFloatingOverlay()

  private var button: UIButton?
  private var statusDot: UIView?
  private var installRetries = 0
  private var statusTimer: Timer?

  private init() {}

  func install() {
    DispatchQueue.main.async { [weak self] in
      self?.tryAttach()
    }
  }

  func setTemporarilyHidden(_ hidden: Bool) {
    if Thread.isMainThread {
      button?.isHidden = hidden || !SFConfig.shared.showFloatingButton
    } else {
      DispatchQueue.main.sync { [weak self] in
        self?.button?.isHidden = hidden || !SFConfig.shared.showFloatingButton
      }
    }
  }

  func refreshVisibility() {
    DispatchQueue.main.async { [weak self] in
      guard let self = self else { return }
      self.button?.isHidden = !SFConfig.shared.showFloatingButton
      self.updateStatusDot()
    }
  }

  private func tryAttach() {
    guard button == nil else { return }
    guard let window = Self.findKeyWindow() else {
      if installRetries < 25 {
        installRetries += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
          self?.tryAttach()
        }
      }
      return
    }

    let size: CGFloat = 50
    let btn = UIButton(type: .custom)
    btn.frame = CGRect(x: window.bounds.width - size - 14, y: 170, width: size, height: size)
    btn.backgroundColor = UIColor(red: 0.11, green: 0.12, blue: 0.16, alpha: 0.92)
    btn.layer.cornerRadius = size / 2
    btn.layer.borderWidth = 2.0
    btn.layer.borderColor = UIColor(red: 0.98, green: 0.78, blue: 0.20, alpha: 1.0).cgColor
    btn.layer.shadowColor = UIColor.black.cgColor
    btn.layer.shadowOpacity = 0.35
    btn.layer.shadowRadius = 6
    btn.layer.shadowOffset = CGSize(width: 0, height: 3)

    if let icon = SFConfig.sunflowerIconImage() {
      btn.setImage(icon, for: .normal)
      btn.imageView?.contentMode = .scaleAspectFill
      btn.imageView?.layer.cornerRadius = (size - 8) / 2
      btn.imageView?.clipsToBounds = true
      btn.imageEdgeInsets = UIEdgeInsets(top: 4, left: 4, bottom: 4, right: 4)
    } else {
      btn.setTitle("🌻", for: .normal)
      btn.titleLabel?.font = UIFont.systemFont(ofSize: 24)
    }

    let dot = UIView(frame: CGRect(x: size - 13, y: 2, width: 12, height: 12))
    dot.layer.cornerRadius = 6
    dot.layer.borderWidth = 1.5
    dot.layer.borderColor = UIColor.black.cgColor
    dot.backgroundColor = UIColor.systemGray
    dot.isUserInteractionEnabled = false
    btn.addSubview(dot)

    btn.addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
    btn.addGestureRecognizer(pan)

    btn.isHidden = !SFConfig.shared.showFloatingButton
    window.addSubview(btn)
    button = btn
    statusDot = dot

    NotificationCenter.default.addObserver(self, selector: #selector(handleStateChanged), name: SFBleManager.stateChangedNotification, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(handleStateChanged), name: SFTcpStreamClient.stateChangedNotification, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(handleStateChanged), name: SFConfig.didChangeNotification, object: nil)

    statusTimer?.invalidate()
    statusTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
      self?.updateStatusDot()
    }
    updateStatusDot()
  }

  @objc private func handleStateChanged() {
    DispatchQueue.main.async { [weak self] in
      guard let self = self else { return }
      self.button?.isHidden = !SFConfig.shared.showFloatingButton
      self.updateStatusDot()
    }
  }

  private func updateStatusDot() {
    guard let dot = statusDot else { return }
    if SFTcpStreamClient.shared.isWifiConnected {
      dot.backgroundColor = UIColor.systemGreen
    } else if SFBleManager.shared.isConnected {
      dot.backgroundColor = UIColor.systemBlue
    } else {
      dot.backgroundColor = UIColor.systemGray
    }
  }

  @objc private func handleTap() {
    guard let window = Self.findKeyWindow(),
          var top = window.rootViewController else { return }
    while let next = top.presentedViewController {
      top = next
    }
    if top is SFSettingsViewController { return }
    let vc = SFSettingsViewController()
    let nav = UINavigationController(rootViewController: vc)
    nav.modalPresentationStyle = .pageSheet
    if let sheet = nav.sheetPresentationController {
      sheet.detents = [.large()]
      sheet.prefersGrabberVisible = true
    }
    top.present(nav, animated: true)
  }

  @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
    guard let btn = button, let superview = btn.superview else { return }
    let translation = gesture.translation(in: superview)
    gesture.setTranslation(.zero, in: superview)
    var center = btn.center
    center.x += translation.x
    center.y += translation.y
    let half = btn.bounds.width / 2
    center.x = min(max(half + 6, center.x), superview.bounds.width - half - 6)
    center.y = min(max(60, center.y), superview.bounds.height - 80)
    btn.center = center

    if gesture.state == .ended || gesture.state == .cancelled {
      let targetX: CGFloat = (center.x < superview.bounds.width / 2) ? (half + 10) : (superview.bounds.width - half - 10)
      UIView.animate(withDuration: 0.22) {
        btn.center.x = targetX
      }
    }
  }

  static func findKeyWindow() -> UIWindow? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    for scene in scenes where scene.activationState == .foregroundActive {
      if let key = scene.windows.first(where: { $0.isKeyWindow }) {
        return key
      }
      if let first = scene.windows.first {
        return first
      }
    }
    return scenes.first?.windows.first
  }
}
