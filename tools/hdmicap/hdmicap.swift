// hdmicap.swift: pictures of the HDMI capture card exactly as the card delivers them (8-bit 4:2:2, no conversion), 60 a second, each with its time stamp.
//   swiftc -O -o hdmicap hdmicap.swift
//   hdmicap list                                   formats of the card
//   hdmicap raw  <file> [skip]                     one picture (after <skip> pictures, default 120) as raw UYVY
//   hdmicap stat <seconds> [x y w h]               different pictures a second in this window, repeated and lost pictures, longest standstill
//   hdmicap rec  <file> <seconds> [x y w h]        all pictures that differ from the one before: raw UYVY of the window, time stamps in <file>.txt
// Only the capture card is ever opened (USB vendor id 11145 or the id given in HDMICAP_VENDOR); no camera, no microphone, no screen.
import AVFoundation
import CoreVideo
import Foundation

setbuf(stdout, nil)
let args = CommandLine.arguments, vendor = "VendorID_" + (ProcessInfo.processInfo.environment["HDMICAP_VENDOR"] ?? "11145")
func die(_ s: String) -> Never { FileHandle.standardError.write((s + "\n").data(using: .utf8)!); exit(1) }
guard args.count > 1 else { die("hdmicap list | raw <file> [skip] | stat <seconds> [x y w h] | rec <file> <seconds> [x y w h]") }
let found = AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .video, position: .unspecified).devices.filter { $0.modelID.contains(vendor) }
guard let dev = found.first else { die("no capture card with \(vendor)") }
func cc(_ c: FourCharCode) -> String { String(bytes: [24, 16, 8, 0].map { UInt8(c >> $0 & 255) }, encoding: .ascii) ?? "?" }
func size(_ f: AVCaptureDevice.Format) -> CMVideoDimensions { CMVideoFormatDescriptionGetDimensions(f.formatDescription) }
if args[1] == "list" {
  print(dev.localizedName, dev.modelID)
  for f in dev.formats { print("  \(size(f).width)x\(size(f).height) \(cc(CMFormatDescriptionGetMediaSubType(f.formatDescription))) \(f.videoSupportedFrameRateRanges.map { String(format: "%.2f", $0.maxFrameRate) }.joined(separator: " "))") }
  exit(0)
}
let W = 1280, H = 720
let cand = dev.formats.filter { size($0).width == Int32(W) && size($0).height == Int32(H) && ["2vuy", "yuvs"].contains(cc(CMFormatDescriptionGetMediaSubType($0.formatDescription))) }
guard let fmt = cand.max(by: { $0.videoSupportedFrameRateRanges[0].maxFrameRate < $1.videoSupportedFrameRateRanges[0].maxFrameRate }) else { die("no uncompressed 4:2:2 format 1280x720") }
let native = CMFormatDescriptionGetMediaSubType(fmt.formatDescription)

final class Sink: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
  var n = 0, lost = 0, changed = 0, t0 = 0.0, last = 0.0, lastChange = 0.0, still = 0.0, skip = 0, gaps = 0; var prev = [UInt8](), x = 0, y = 0, w = W, h = H, T = 0.0, mode = "", file: FileHandle?, times = "", done = false, per = [Int]()
  func captureOutput(_ o: AVCaptureOutput, didDrop s: CMSampleBuffer, from c: AVCaptureConnection) { lost += 1 }
  func captureOutput(_ o: AVCaptureOutput, didOutput s: CMSampleBuffer, from c: AVCaptureConnection) {
    if done { return }; n += 1; if n <= skip { return }
    guard let b = CMSampleBufferGetImageBuffer(s) else { return }
    CVPixelBufferLockBaseAddress(b, .readOnly); defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
    let t = CMSampleBufferGetPresentationTimeStamp(s).seconds, base = CVPixelBufferGetBaseAddress(b)!, pitch = CVPixelBufferGetBytesPerRow(b)
    if t0 == 0 { t0 = t; last = t; lastChange = t; prev = [UInt8](repeating: 0, count: w * 2 * h) }
    if t - last > 0.025 { gaps += Int(((t - last) * 60).rounded()) - 1 }; last = t
    var diff = n == skip + 1
    prev.withUnsafeMutableBytes { p in
      for r in 0..<h { let q = p.baseAddress! + r * w * 2, a = base + (y + r) * pitch + x * 2; if diff || memcmp(q, a, w * 2) != 0 { diff = true; memcpy(q, a, w * 2) } }
    }
    if diff { changed += 1; still = max(still, t - lastChange); lastChange = t; let k = Int(t - t0); while per.count <= k { per.append(0) }; per[k] += 1
      if let f = file { prev.withUnsafeBytes { f.write(Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: $0.baseAddress!), count: $0.count, deallocator: .none)) }; times += String(format: "%.4f %d\n", t - t0, n - skip) } }
    if mode == "raw" || t - t0 >= T { done = true; still = max(still, t - lastChange); finish() }
  }
  func finish() {
    let d = max(last - t0, 1e-9), m = n - skip
    if mode == "raw" { print("\(W)x\(H) \(cc(native)) picture \(n)") } else {
      print(String(format: "%d pictures in %.2f s (%.2f a second), %d different = %.2f a second, longest standstill %.0f ms, lost %d (dropped %d, gaps %d)", m, d, Double(m - 1) / d, changed, Double(changed - 1) / d, still * 1000, lost + gaps, lost, gaps))
      print("different pictures in each second:", per.map(String.init).joined(separator: " "))
      if mode == "rec" { try? "\(w) \(h) \(cc(native))\n\(times)".write(toFile: args[2] + ".txt", atomically: true, encoding: .utf8) }
    }
    file?.closeFile(); exit(0)
  }
}
let sink = Sink(); sink.mode = args[1]; var win = [Int]()
switch args[1] {
case "raw": guard args.count > 2 else { die("raw <file>") }; sink.skip = args.count > 3 ? Int(args[3])! : 120; FileManager.default.createFile(atPath: args[2], contents: nil); sink.file = FileHandle(forWritingAtPath: args[2])
case "stat": guard args.count > 2 else { die("stat <seconds>") }; sink.T = Double(args[2])!; sink.skip = 60; win = args.dropFirst(3).compactMap { Int($0) }
case "rec": guard args.count > 3 else { die("rec <file> <seconds>") }; sink.T = Double(args[3])!; sink.skip = 60; win = args.dropFirst(4).compactMap { Int($0) }; FileManager.default.createFile(atPath: args[2], contents: nil); sink.file = FileHandle(forWritingAtPath: args[2])
default: die("unknown command")
}
if win.count == 4 { sink.x = win[0] & ~1; sink.y = win[1]; sink.w = win[2] & ~1; sink.h = win[3] }
guard sink.x >= 0, sink.y >= 0, sink.w > 0, sink.h > 0, sink.x + sink.w <= W, sink.y + sink.h <= H else { die("window outside of the picture") }

let ses = AVCaptureSession(), out = AVCaptureVideoDataOutput(), que = DispatchQueue(label: "cap", qos: .userInteractive)
guard let inp = try? AVCaptureDeviceInput(device: dev), ses.canAddInput(inp), ses.canAddOutput(out) else { die("cannot open \(dev.localizedName)") }
ses.beginConfiguration(); ses.addInput(inp); ses.addOutput(out); out.alwaysDiscardsLateVideoFrames = false
out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_422YpCbCr8, kCVPixelBufferWidthKey as String: W, kCVPixelBufferHeightKey as String: H]
out.setSampleBufferDelegate(sink, queue: que); ses.commitConfiguration()
do { try dev.lockForConfiguration() } catch { die("lock: \(error)") }
dev.activeFormat = fmt; if let r = fmt.videoSupportedFrameRateRanges.first { dev.activeVideoMinFrameDuration = r.minFrameDuration; dev.activeVideoMaxFrameDuration = r.minFrameDuration }
ses.startRunning(); dev.unlockForConfiguration()
DispatchQueue.main.asyncAfter(deadline: .now() + (args[1] == "raw" ? 20 : sink.T + 20)) { die("no pictures from the card (\(sink.n) so far)") }
RunLoop.main.run()
