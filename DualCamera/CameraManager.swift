import AVFoundation
import CoreImage
import Photos
import UIKit

/// 前后置真同时拍摄：AVCaptureMultiCamSession（Snapchat 同款系统接口）。
/// 两路预览走硬件预览层；拍照/录制时用两路最新帧合成画中画。
final class CameraManager: NSObject, ObservableObject {
    @Published var isRunning = false
    @Published var isRecording = false
    @Published var statusText = ""
    @Published var mainIsBack = true

    let session = AVCaptureMultiCamSession()
    private let sessionQueue = DispatchQueue(label: "dual.session")
    private let videoQueue = DispatchQueue(label: "dual.video")
    private let ciContext = CIContext()

    private var pendingPreviews: [(AVCaptureVideoPreviewLayer, Bool)] = []
    private var backInput: AVCaptureDeviceInput?
    private var frontInput: AVCaptureDeviceInput?
    private var backOutput = AVCaptureVideoDataOutput()
    private var frontOutput = AVCaptureVideoDataOutput()
    private var audioOutput = AVCaptureAudioDataOutput()

    // 最新帧（videoQueue 上读写）
    private var latestBack: CIImage?
    private var latestFront: CIImage?
    // 小窗位置（归一化坐标，左上角原点），UI 拖动时同步进来
    var pipRect = CGRect(x: 0.04, y: 0.06, width: 0.32, height: 0.24)

    // 录制
    private var writer: AVAssetWriter?
    private var writerVideoInput: AVAssetWriterInput?
    private var writerAudioInput: AVAssetWriterInput?
    private var pixelAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var recordingStart: CMTime?
    private var recordingURL: URL?
    private let canvasSize = CGSize(width: 1080, height: 1920)

    // MARK: - 权限与启动

    func start() {
        guard AVCaptureMultiCamSession.isMultiCamSupported else {
            statusText = "这台设备不支持双摄"
            return
        }
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            guard let self else { return }
            if !granted {
                DispatchQueue.main.async { self.statusText = "没有摄像头权限，去设置里打开" }
                return
            }
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                self.sessionQueue.async { self.configureAndRun() }
            }
        }
    }

    private func configureAndRun() {
        if session.isRunning { return }
        session.beginConfiguration()

        guard let back = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let front = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
              let bIn = try? AVCaptureDeviceInput(device: back),
              let fIn = try? AVCaptureDeviceInput(device: front),
              session.canAddInput(bIn), session.canAddInput(fIn)
        else {
            session.commitConfiguration()
            DispatchQueue.main.async { self.statusText = "摄像头初始化失败" }
            return
        }
        backInput = bIn
        frontInput = fIn
        session.addInputWithNoConnections(bIn)
        session.addInputWithNoConnections(fIn)

        // 麦克风（可选，失败不影响画面）
        if let mic = AVCaptureDevice.default(for: .audio),
           let micIn = try? AVCaptureDeviceInput(device: mic),
           session.canAddInput(micIn) {
            session.addInput(micIn)
            if session.canAddOutput(audioOutput) {
                session.addOutput(audioOutput)
                audioOutput.setSampleBufferDelegate(self, queue: videoQueue)
            }
        }

        for (input, output) in [(bIn, backOutput), (fIn, frontOutput)] {
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            output.alwaysDiscardsLateVideoFrames = true
            guard session.canAddOutput(output) else { continue }
            session.addOutputWithNoConnections(output)
            guard let port = input.ports(for: .video,
                                         sourceDeviceType: input.device.deviceType,
                                         sourceDevicePosition: input.device.position).first
            else { continue }
            let connection = AVCaptureConnection(inputPorts: [port], output: output)
            if session.canAddConnection(connection) {
                session.addConnection(connection)
                connection.videoRotationAngle = 90
                if input.device.position == .front, connection.isVideoMirroringSupported {
                    connection.isVideoMirrored = true
                }
            }
            output.setSampleBufferDelegate(self, queue: videoQueue)
        }

        // 预览层可能比摄像头先建好，配置完统一接上
        for (layer, isBack) in pendingPreviews {
            attachPreviewLocked(layer, isBack: isBack)
        }
        pendingPreviews.removeAll()
        session.commitConfiguration()
        session.startRunning()
        DispatchQueue.main.async {
            self.isRunning = true
            self.statusText = "双摄已开启"
        }
    }

    /// 把预览层接到指定摄像头（MultiCam 必须手动建连接）
    func attachPreview(_ layer: AVCaptureVideoPreviewLayer, isBack: Bool) {
        sessionQueue.async {
            if self.backInput == nil || self.frontInput == nil {
                self.pendingPreviews.append((layer, isBack))
                return
            }
            self.session.beginConfiguration()
            self.attachPreviewLocked(layer, isBack: isBack)
            self.session.commitConfiguration()
        }
    }

    /// 调用前需已 beginConfiguration（或在 configureAndRun 的配置块内）
    private func attachPreviewLocked(_ layer: AVCaptureVideoPreviewLayer, isBack: Bool) {
        guard let input = isBack ? backInput : frontInput else { return }
        layer.setSessionWithNoConnection(session)
        guard let port = input.ports(for: .video,
                                     sourceDeviceType: input.device.deviceType,
                                     sourceDevicePosition: input.device.position).first
        else { return }
        let connection = AVCaptureConnection(inputPort: port, videoPreviewLayer: layer)
        if session.canAddConnection(connection) {
            session.addConnection(connection)
            connection.videoRotationAngle = 90
            if !isBack, connection.isVideoMirroringSupported {
                connection.isVideoMirrored = true
            }
        }
    }

    func swapMain() { mainIsBack.toggle() }

    // MARK: - 合成

    private func aspectFill(_ image: CIImage, to rect: CGRect) -> CIImage {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return image }
        let scale = max(rect.width / extent.width, rect.height / extent.height)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let dx = rect.midX - scaled.extent.midX
        let dy = rect.midY - scaled.extent.midY
        let moved = scaled.transformed(by: CGAffineTransform(translationX: dx, y: dy))
        return moved.cropped(to: rect)
    }

    /// 合成一帧：大窗铺满 + 小窗圆角画中画。坐标系为 CIImage（左下原点）
    private func composite(back: CIImage, front: CIImage, size: CGSize) -> CIImage {
        let main = mainIsBack ? back : front
        let pip = mainIsBack ? front : back
        let full = CGRect(origin: .zero, size: size)
        var result = aspectFill(main, to: full)

        // pipRect 是 UI 坐标（左上原点），翻到 CI 坐标（左下原点）
        let pipFrame = CGRect(
            x: pipRect.minX * size.width,
            y: (1 - pipRect.minY - pipRect.height) * size.height,
            width: pipRect.width * size.width,
            height: pipRect.height * size.height
        )
        let radius = min(pipFrame.width, pipFrame.height) * 0.08
        let pipImage = aspectFill(pip, to: pipFrame)
        if let mask = CIFilter(name: "CIRoundedRectangleGenerator", parameters: [
            "inputExtent": CIVector(cgRect: pipFrame),
            "inputRadius": radius,
            "inputColor": CIColor.white
        ])?.outputImage {
            let masked = pipImage.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: CIImage.empty(),
                kCIInputMaskImageKey: mask
            ])
            result = masked.composited(over: result)
        } else {
            result = pipImage.composited(over: result)
        }
        return result.cropped(to: full)
    }

    // MARK: - 拍照

    func capturePhoto() {
        videoQueue.async {
            guard let back = self.latestBack, let front = self.latestFront else {
                DispatchQueue.main.async { self.statusText = "画面还没准备好" }
                return
            }
            let image = self.composite(back: back, front: front, size: self.canvasSize)
            guard let cg = self.ciContext.createCGImage(image, from: CGRect(origin: .zero, size: self.canvasSize)) else { return }
            let uiImage = UIImage(cgImage: cg)
            self.saveToPhotos { _ = PHAssetChangeRequest.creationRequestForAsset(from: uiImage) }
        }
    }

    private func saveToPhotos(_ change: @escaping () -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async { self?.statusText = "没有相册权限" }
                return
            }
            PHPhotoLibrary.shared().performChanges(change) { ok, _ in
                DispatchQueue.main.async {
                    self?.statusText = ok ? "已保存到相册" : "保存失败"
                }
            }
        }
    }

    // MARK: - 录制

    func toggleRecording() {
        if isRecording { stopRecording() } else { startRecording() }
    }

    private func startRecording() {
        videoQueue.async {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("dual-\(Int(Date().timeIntervalSince1970)).mov")
            guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return }

            let videoSettings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: Int(self.canvasSize.width),
                AVVideoHeightKey: Int(self.canvasSize.height),
                AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 12_000_000]
            ]
            let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            vIn.expectsMediaDataInRealTime = true
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: vIn,
                sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferWidthKey as String: Int(self.canvasSize.width),
                    kCVPixelBufferHeightKey as String: Int(self.canvasSize.height)
                ])
            let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVNumberOfChannelsKey: 1,
                AVSampleRateKey: 44100,
                AVEncoderBitRateKey: 128000
            ])
            aIn.expectsMediaDataInRealTime = true

            guard writer.canAdd(vIn), writer.canAdd(aIn) else { return }
            writer.add(vIn)
            writer.add(aIn)
            guard writer.startWriting() else { return }

            self.writer = writer
            self.writerVideoInput = vIn
            self.writerAudioInput = aIn
            self.pixelAdaptor = adaptor
            self.recordingURL = url
            self.recordingStart = nil
            DispatchQueue.main.async {
                self.isRecording = true
                self.statusText = "录制中"
            }
        }
    }

    private func stopRecording() {
        videoQueue.async {
            guard let writer = self.writer else { return }
            self.writerVideoInput?.markAsFinished()
            self.writerAudioInput?.markAsFinished()
            let url = self.recordingURL
            self.writer = nil
            self.writerVideoInput = nil
            self.writerAudioInput = nil
            self.pixelAdaptor = nil
            self.recordingStart = nil
            writer.finishWriting {
                DispatchQueue.main.async { self.isRecording = false }
                guard let url else { return }
                self.saveToPhotos {
                    _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                }
            }
        }
    }
}

// MARK: - 帧回调

extension CameraManager: AVCaptureVideoDataOutputSampleBufferDelegate,
                         AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        if output === audioOutput {
            appendAudio(sampleBuffer)
            return
        }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        if output === backOutput {
            latestBack = image
        } else if output === frontOutput {
            latestFront = image
        }
        // 后摄帧驱动录制合成（约 30fps）
        if output === backOutput {
            appendVideoFrame(at: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
        }
    }

    private func appendVideoFrame(at time: CMTime) {
        guard let writer, let vIn = writerVideoInput, let adaptor = pixelAdaptor,
              let back = latestBack, let front = latestFront,
              writer.status == .writing, vIn.isReadyForMoreMediaData
        else { return }
        if recordingStart == nil {
            recordingStart = time
            writer.startSession(atSourceTime: time)
        }
        let composed = composite(back: back, front: front, size: canvasSize)
        var buffer: CVPixelBuffer?
        guard let pool = adaptor.pixelBufferPool,
              CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
              let buffer
        else { return }
        ciContext.render(composed, to: buffer)
        adaptor.append(buffer, withPresentationTime: time)
    }

    private func appendAudio(_ sampleBuffer: CMSampleBuffer) {
        guard let writer, let aIn = writerAudioInput, recordingStart != nil,
              writer.status == .writing, aIn.isReadyForMoreMediaData
        else { return }
        aIn.append(sampleBuffer)
    }
}
