import CryptoKit
import Foundation

/// Lock-step Wi-Fi TCP OTA Firmware Updater for ESP32-S3 (0xAA 0xE0..0xE3).
/// Validates magic byte 0xE9, ESP32-S3 chip ID 9, size bounds, and streams 4096-byte blocks with MD5 check.
final class SFOtaManager {
  static let shared = SFOtaManager()

  private let minSize = 65536
  private let maxSize = 0x330000
  private let chunkSize = 4096
  private let lock = NSLock()
  private var cancelRequested = false
  private var isRunning = false
  private var respBuffer: [UInt8] = []
  private var respSem: DispatchSemaphore?

  private init() {}

  func requestCancel() {
    lock.lock()
    cancelRequested = true
    lock.unlock()
  }

  func validateFirmware(_ data: Data) -> (ok: Bool, message: String, md5: String) {
    if data.count < minSize || data.count > maxSize {
      return (false, "Dung lượng không hợp lệ (\(data.count) bytes)", "")
    }
    let bytes = [UInt8](data.prefix(16))
    if bytes.count < 16 || bytes[0] != 0xE9 {
      return (false, "File .bin không đúng chuẩn ESP32 image (magic != 0xE9)", "")
    }
    let chipId = Int(bytes[12]) | (Int(bytes[13]) << 8)
    if chipId != 9 {
      return (false, "Firmware không phải ESP32-S3 (chipId=\(chipId))", "")
    }
    let digest = Insecure.MD5.hash(data: data)
    let md5Hex = digest.map { String(format: "%02x", $0) }.joined()
    return (true, "Hợp lệ ESP32-S3 (\(data.count / 1024) KB)", md5Hex)
  }

  func flashFirmware(
    _ data: Data,
    label: String,
    progress: @escaping (Int, String) -> Void,
    completion: @escaping (Bool, String) -> Void
  ) {
    lock.lock()
    if isRunning {
      lock.unlock()
      completion(false, "Đang có tiến trình OTA khác chạy")
      return
    }
    isRunning = true
    cancelRequested = false
    respBuffer.removeAll()
    lock.unlock()

    guard SFTcpStreamClient.shared.isTcpConnected else {
      lock.lock(); isRunning = false; lock.unlock()
      completion(false, "Cần kết nối Wi-Fi TCP tới ESP32 trước khi nạp OTA")
      return
    }

    let check = validateFirmware(data)
    guard check.ok else {
      lock.lock(); isRunning = false; lock.unlock()
      completion(false, check.message)
      return
    }

    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      guard let self = self else { return }
      var disconnectedReason: String? = nil

      SFTcpStreamClient.shared.enterOtaMode(
        onRx: { [weak self] rx in
          guard let self = self else { return }
          self.lock.lock()
          for b in rx where b != 0x4B {
            self.respBuffer.append(b)
          }
          let sem = self.respSem
          self.lock.unlock()
          sem?.signal()
        },
        onDisconnect: { [weak self] reason in
          disconnectedReason = reason
          self?.lock.lock()
          let sem = self?.respSem
          self?.lock.unlock()
          sem?.signal()
        }
      )

      defer {
        SFTcpStreamClient.shared.exitOtaMode()
        self.lock.lock()
        self.isRunning = false
        self.respSem = nil
        self.lock.unlock()
      }

      let beginObj: [String: Any] = [
        "size": data.count,
        "md5": check.md5,
        "label": String(label.prefix(48))
      ]
      guard let beginData = try? JSONSerialization.data(withJSONObject: beginObj, options: []) else {
        DispatchQueue.main.async { completion(false, "Không tạo được gói OTA BEGIN") }
        return
      }

      DispatchQueue.main.async { progress(0, "Đang gửi lệnh bắt đầu OTA...") }
      guard self.sendAndWait(type: 0xE0, payload: beginData, expected: 0x4F, timeout: 10.0) else {
        DispatchQueue.main.async { completion(false, disconnectedReason ?? "ESP32 từ chối OTA BEGIN") }
        return
      }

      let startTime = Date()
      var offset = 0
      while offset < data.count {
        self.lock.lock()
        let cancel = self.cancelRequested
        self.lock.unlock()
        if cancel {
          let abort = "ABORT".data(using: .utf8) ?? Data([0x41])
          SFTcpStreamClient.shared.sendRawOtaPacket(type: 0xE3, payload: abort)
          DispatchQueue.main.async { completion(false, "Đã hủy OTA") }
          return
        }

        let end = min(offset + self.chunkSize, data.count)
        let chunk = data.subdata(in: offset..<end)
        guard self.sendAndWait(type: 0xE1, payload: chunk, expected: 0x4F, timeout: 8.0) else {
          DispatchQueue.main.async { completion(false, disconnectedReason ?? "Lỗi ghi khối OTA tại \(offset) B") }
          return
        }
        offset = end
        let pct = Int((Double(offset) / Double(data.count)) * 100.0)
        let elapsed = max(0.1, Date().timeIntervalSince(startTime))
        let kbps = (Double(offset) / 1024.0) / elapsed
        let msg = String(format: "%d / %d KB (%.1f KB/s)", offset / 1024, data.count / 1024, kbps)
        DispatchQueue.main.async { progress(pct, msg) }
      }

      DispatchQueue.main.async { progress(100, "Đang xác thực MD5 & khởi động lại ESP32...") }
      let endPayload = "END".data(using: .utf8) ?? Data([0x45])
      if self.sendAndWait(type: 0xE2, payload: endPayload, expected: 0x52, timeout: 12.0) {
        SFTxRxLogger.shared.log("SYS", "Nạp OTA hoàn tất! ESP32 đang khởi động lại.")
        DispatchQueue.main.async { completion(true, "Cập nhật thành công! ESP32 đang khởi động lại.") }
      } else {
        DispatchQueue.main.async { completion(false, disconnectedReason ?? "Xác thực MD5 hoặc OTA END thất bại") }
      }
    }
  }

  private func sendAndWait(type: UInt8, payload: Data, expected: UInt8, timeout: TimeInterval) -> Bool {
    lock.lock()
    respBuffer.removeAll()
    let sem = DispatchSemaphore(value: 0)
    respSem = sem
    lock.unlock()

    var sent = false
    let sendSem = DispatchSemaphore(value: 0)
    SFTcpStreamClient.shared.sendRawOtaPacket(type: type, payload: payload) { ok in
      sent = ok
      sendSem.signal()
    }
    _ = sendSem.wait(timeout: .now() + 5.0)
    if !sent { return false }

    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      lock.lock()
      if let idx = respBuffer.firstIndex(where: { $0 == expected || $0 == 0x45 || $0 == 0x41 }) {
        let code = respBuffer[idx]
        respBuffer.removeFirst(idx + 1)
        lock.unlock()
        return code == expected
      }
      lock.unlock()
      _ = sem.wait(timeout: .now() + 0.25)
    }
    return false
  }
}
