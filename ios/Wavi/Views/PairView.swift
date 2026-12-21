// 首次打开 · 扫码配对 (PRD F22 v1.372, Figma A1 `2652:2617`, A2 `2652:2648`, A3 `2652:2786`): the camera fills the screen;
// scan the QR code 设置 · 手机 shows on the Mac, or type its address and pairing code (the PAKE in Net/Crypto.swift brings
// the Mac's key then). The line under the title says what is going on — pairing, a failure, why there is no camera —
// and 打开设置 comes in when the camera was refused. Typed in, a failure is written under the box it is about. Opened with
// an offer (a `wavi://pair` link from elsewhere), it asks which Mac first and says when that replaces the current pairing.
import AVFoundation
import SwiftUI

struct PairView: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @Binding var offer: PairingOffer?
  /// The Mac paired now, which a confirmed offer replaces.
  var replacing: String?
  /// Opens with 输入配对码 up (WaviTests/ShellShots draws A2 this way).
  var startTyping = false
  @State private var busy = false
  @State private var error: PairError?
  @State private var typing = false
  @State private var address = ""
  @State private var code = ""
  @State private var handled: String?
  /// The linked offer was answered (the alert does not come back while its attempt runs or after it failed).
  @State private var asked = false
  /// The Mac being paired with (from the scanned code), for 正在和「…」配对.
  @State private var pairingWith: String?
  /// No camera picture: `denied` when access was refused (打开设置 helps), otherwise there is no camera.
  @State private var cameraBlocked = false
  @State private var cameraDenied = false
  @State private var torch = false
  private let hasTorch = AVCaptureDevice.default(for: .video)?.hasTorch == true

  var body: some View {
    ZStack {
      LinearGradient(colors: [Color(white: 0.16), Color(white: 0.27)], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
      QRScanner(torch: torch, onCode: { scanned($0) }, onBlocked: { denied in cameraBlocked = true; cameraDenied = denied })
        .ignoresSafeArea()
      VStack(spacing: 0) {
        VStack(spacing: 6) {
          Text("扫描 Mac 上的二维码").font(.ui(.title3, medium: true)).foregroundStyle(.white)
          status
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 32)
        .padding(.top, 72)
        Spacer()
        RoundedRectangle(cornerRadius: 32, style: .continuous)
          .stroke(.white, lineWidth: 3)
          .frame(width: 200, height: 200)
          .opacity(cameraBlocked ? 0.3 : 1)
        Spacer()
        HStack(spacing: 12) {
          if cameraDenied {
            Button("打开设置") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
              .buttonStyle(.glassProminent)
          }
          Button { error = nil; typing = true } label: { Label("输入配对码", systemImage: "keyboard") }
            .buttonStyle(.glass)
            .disabled(busy)
          if hasTorch && !cameraBlocked {
            Button { torch.toggle() } label: { Image(systemName: torch ? "flashlight.on.fill" : "flashlight.off.fill") }
              .buttonStyle(.glass)
              .buttonBorderShape(.circle)
              .accessibilityLabel(torch ? String(localized: "关手电筒") : String(localized: "开手电筒"))
          }
        }
        .controlSize(.large)
        .padding(.bottom, 32)
      }
    }
    // Over a pairing that stays (配对另一台 Mac, a link from elsewhere): ✕ goes back to it. Unpaired, this is the app's
    // only screen and there is nothing behind it.
    .overlay(alignment: .topLeading) {
      if replacing != nil {
        Button { dismiss() } label: { Image(systemName: "xmark") }
          .accessibilityLabel("关闭")
          .buttonStyle(.glass)
          .buttonBorderShape(.circle)
          .controlSize(.large)
          .disabled(busy)
          .padding(.leading, 16)
          .padding(.top, 8)
      }
    }
    .environment(\.colorScheme, .dark)
    .sheet(isPresented: $typing) { typed }
    .onAppear { if startTyping { typing = true } }
    // Another link opened: ask about that one.
    .onChange(of: offer?.code) { asked = false }
    .alert(offer.map { String(localized: "和「\($0.name)」配对？") } ?? "", isPresented: Binding(get: { offer != nil && !asked }, set: { if !$0 && !asked { offer = nil } }), presenting: offer) { offer in
      Button("取消", role: .cancel) { self.offer = nil; if replacing != nil { dismiss() } }
      Button("配对") {
        asked = true
        run { try await Link.pair(offer: offer, phoneName: AppModel.phoneName) }
      }
    } message: { offer in
      let hosts = offer.urls.map { $0.replacing(/^wss?:\/\//, with: "") }.joined(separator: String(localized: "、", comment: "Between the addresses of a Mac"))
      Text(replacing.map { String(localized: "\(hosts)\n会替换现在配对的「\($0)」") } ?? hosts)
    }
  }

  /// The line under the title: where the code is on the Mac, or what is going on now.
  @ViewBuilder private var status: some View {
    if busy && !typing {
      Text(pairingWith.map { String(localized: "正在和 \($0) 配对") } ?? String(localized: "正在配对")).font(.ui(.footnote)).foregroundStyle(.white.opacity(0.7))
    } else if let error, !typing {
      Text(error.message).font(.ui(.footnote)).foregroundStyle(Color.noticeDanger)
    } else if cameraBlocked {
      Text(cameraDenied ? String(localized: "在设置里允许 Wavi 使用相机，或者输入配对码") : String(localized: "这台设备没有相机，输入配对码")).font(.ui(.footnote)).foregroundStyle(.white.opacity(0.7))
    } else {
      Text("Wavi · 设置 · 手机").font(.ui(.footnote)).foregroundStyle(.white.opacity(0.7))
    }
  }

  private var typed: some View {
    let url = Link.addressURL(address, defaultPort: Shared.data.pairing.defaultPort)
    let bare = code.uppercased().filter { $0.isLetter || $0.isNumber }
    return VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text("输入配对码").font(.ui(.title3, medium: true)).foregroundStyle(Color.textPrimary)
        Spacer()
        Button { typing = false } label: { Image(systemName: "xmark") }
          .buttonStyle(.glass)
          .buttonBorderShape(.circle)
          .accessibilityLabel("关闭")
          .disabled(busy)
      }
      field(String(localized: "Mac 的地址"), error: error?.field == .address ? error : nil) {
        TextField("100.101.1.2", text: $address).font(.mono()).keyboardType(.URL)
      }
      field(String(localized: "配对码"), error: error?.field == .code ? error : nil) {
        TextField("4KX-92Q", text: $code).font(.mono()).textInputAutocapitalization(.characters)
          .onChange(of: code) { _, now in
            let letters = now.uppercased().filter { $0.isLetter || $0.isNumber }
            if letters.count == 6, now != "\(letters.prefix(3))-\(letters.suffix(3))" { code = "\(letters.prefix(3))-\(letters.suffix(3))" }
          }
      }
      if let error, error.field == nil { Text(error.message).font(.ui(.footnote)).foregroundStyle(Color.noticeDanger) }
      Button {
        guard let url else { return }
        run { try await Link.pair(url: url, rawCode: bare, phoneName: AppModel.phoneName) }
      } label: {
        Group { if busy { ProgressView() } else { Text("配对") } }.frame(maxWidth: .infinity)
      }
      .buttonStyle(.glassProminent)
      .controlSize(.large)
      .disabled(url == nil || bare.count != 6 || busy)
    }
    .padding(.horizontal, 20)
    .padding(.top, 20)
    .padding(.bottom, 20)
    .presentationDetents([.medium])
    .interactiveDismissDisabled(busy)
  }

  private func field(_ label: String, error: PairError?, @ViewBuilder input: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(label).font(.ui(.footnote)).foregroundStyle(Color.textSecondary)
      input().foregroundStyle(Color.textPrimary).autocorrectionDisabled().textInputAutocapitalization(.never)
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
      if let error { Text(error.message).font(.ui(.footnote)).foregroundStyle(Color.noticeDanger) }
    }
  }

  private func scanned(_ text: String) {
    guard !busy, handled != text else { return }
    handled = text
    guard let offer = Link.parseOffer(text) else {
      error = PairError(String(localized: "这不是 Wavi 的配对二维码"))
      return
    }
    pairingWith = offer.name
    run { try await Link.pair(offer: offer, phoneName: AppModel.phoneName) }
  }

  private func run(_ attempt: @escaping () async throws -> Pairing) {
    busy = true
    error = nil
    Task {
      do {
        let pairing = try await attempt()
        model.adopt(pairing)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        typing = false
        offer = nil
        if replacing != nil { dismiss() }
      } catch {
        self.error = (error as? PairError) ?? PairError(String(localized: "配对没有成功"))
        handled = nil
        pairingWith = nil
      }
      busy = false
    }
  }
}

/// The back camera reading QR codes, with its torch; without a camera or access it shows nothing and says so through
/// `onBlocked`.
struct QRScanner: UIViewControllerRepresentable {
  var torch = false
  let onCode: (String) -> Void
  /// No camera access (or no camera): the screen offers 打开设置.
  var onBlocked: (_ denied: Bool) -> Void = { _ in }

  func makeUIViewController(context: Context) -> ScannerController {
    let controller = ScannerController()
    controller.onCode = onCode
    controller.onBlocked = onBlocked
    return controller
  }

  func updateUIViewController(_ controller: ScannerController, context: Context) {
    controller.onCode = onCode
    controller.onBlocked = onBlocked
    controller.setTorch(torch)
  }

  final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?
    var onBlocked: ((_ denied: Bool) -> Void)?
    private let session = AVCaptureSession()
    private var preview: AVCaptureVideoPreviewLayer?
    private var camera: AVCaptureDevice?

    func setTorch(_ on: Bool) {
      guard let camera, camera.hasTorch, (camera.torchMode == .on) != on, (try? camera.lockForConfiguration()) != nil else { return }
      camera.torchMode = on ? .on : .off
      camera.unlockForConfiguration()
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = .clear
      // No camera (the simulator, some iPads): nothing to ask access for.
      guard AVCaptureDevice.default(for: .video) != nil else {
        DispatchQueue.main.async { self.onBlocked?(false) }
        return
      }
      AVCaptureDevice.requestAccess(for: .video) { granted in
        DispatchQueue.main.async {
          if granted { self.setUp() } else { self.onBlocked?(true) }
        }
      }
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      preview?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
      super.viewWillDisappear(animated)
      let session = self.session
      DispatchQueue.global(qos: .userInitiated).async { session.stopRunning() }
    }

    private func setUp() {
      guard let camera = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) else {
        onBlocked?(false)
        return
      }
      self.camera = camera
      session.addInput(input)
      let output = AVCaptureMetadataOutput()
      guard session.canAddOutput(output) else { return }
      session.addOutput(output)
      output.setMetadataObjectsDelegate(self, queue: .main)
      output.metadataObjectTypes = [.qr]
      let preview = AVCaptureVideoPreviewLayer(session: session)
      preview.videoGravity = .resizeAspectFill
      preview.frame = view.bounds
      view.layer.insertSublayer(preview, at: 0)
      self.preview = preview
      let session = self.session
      DispatchQueue.global(qos: .userInitiated).async { session.startRunning() }
    }

    nonisolated func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
      let code = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue
      MainActor.assumeIsolated { if let code { onCode?(code) } }
    }
  }
}
