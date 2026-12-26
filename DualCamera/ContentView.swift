import AVFoundation
import SwiftUI

struct PreviewView: UIViewRepresentable {
    let manager: CameraManager
    let isBack: Bool

    final class PreviewUIView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.backgroundColor = .black
        view.previewLayer.videoGravity = .resizeAspectFill
        manager.attachPreview(view.previewLayer, isBack: isBack)
        return view
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {}
}

struct ContentView: View {
    @StateObject private var manager = CameraManager()
    @State private var isVideoMode = false
    @State private var pipOffset = CGSize.zero
    @State private var pipDragStart = CGSize.zero
    @State private var recordSeconds = 0
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        GeometryReader { geo in
            let pipW = geo.size.width * 0.32
            let pipH = pipW * 4 / 3
            ZStack {
                Color.black.ignoresSafeArea()

                // 两路预览固定存在，互换只改尺寸和层级，不重建连接
                cameraView(isBack: true, geo: geo, pipW: pipW, pipH: pipH)
                cameraView(isBack: false, geo: geo, pipW: pipW, pipH: pipH)

                VStack {
                    if manager.isRecording {
                        Text(String(format: "%02d:%02d", recordSeconds / 60, recordSeconds % 60))
                            .font(.system(size: 15, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12).padding(.vertical, 5)
                            .background(.red, in: Capsule())
                            .padding(.top, 12)
                    }
                    Spacer()
                    if !manager.statusText.isEmpty {
                        Text(manager.statusText)
                            .font(.footnote)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(.black.opacity(0.55), in: Capsule())
                    }
                    // 模式栏：只留视频 / 照片
                    HStack(spacing: 28) {
                        modeButton("视频", selected: isVideoMode) { isVideoMode = true }
                        modeButton("照片", selected: !isVideoMode) { isVideoMode = false }
                    }
                    .padding(.vertical, 10)

                    // 快门
                    Button {
                        if isVideoMode {
                            if !manager.isRecording { recordSeconds = 0 }
                            manager.toggleRecording()
                        } else {
                            manager.capturePhoto()
                        }
                    } label: {
                        ZStack {
                            Circle().stroke(.white, lineWidth: 4).frame(width: 72, height: 72)
                            if isVideoMode && manager.isRecording {
                                RoundedRectangle(cornerRadius: 6).fill(.red).frame(width: 30, height: 30)
                            } else {
                                Circle().fill(isVideoMode ? .red : .white).frame(width: 60, height: 60)
                            }
                        }
                    }
                    .padding(.bottom, 28)
                }
            }
            .onAppear {
                syncPipRect(geo: geo, pipW: pipW, pipH: pipH)
                manager.start()
            }
            .onReceive(timer) { _ in
                if manager.isRecording { recordSeconds += 1 }
            }
        }
    }

    private func cameraView(isBack: Bool, geo: GeometryProxy, pipW: CGFloat, pipH: CGFloat) -> some View {
        let isMain = manager.mainIsBack == isBack
        // 同一个 PreviewView 只改尺寸/位置，互换时不重建预览连接
        return PreviewView(manager: manager, isBack: isBack)
            .frame(width: isMain ? geo.size.width : pipW,
                   height: isMain ? geo.size.height : pipH)
            .clipShape(RoundedRectangle(cornerRadius: isMain ? 0 : 16))
            .overlay(
                RoundedRectangle(cornerRadius: isMain ? 0 : 16)
                    .stroke(.black.opacity(isMain ? 0 : 0.6), lineWidth: 1.5)
            )
            .shadow(radius: isMain ? 0 : 8)
            .position(
                x: isMain ? geo.size.width / 2 : 16 + pipW / 2 + pipOffset.width,
                y: isMain ? geo.size.height / 2 : 70 + pipH / 2 + pipOffset.height
            )
            .zIndex(isMain ? 0 : 1)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard !isMain else { return }
                        pipOffset = CGSize(
                            width: pipDragStart.width + value.translation.width,
                            height: pipDragStart.height + value.translation.height
                        )
                        syncPipRect(geo: geo, pipW: pipW, pipH: pipH)
                    }
                    .onEnded { value in
                        guard !isMain else { return }
                        let moved = hypot(value.translation.width, value.translation.height)
                        if moved < 8 {
                            manager.swapMain()
                        }
                        pipDragStart = pipOffset
                        syncPipRect(geo: geo, pipW: pipW, pipH: pipH)
                    }
            )
    }

    private func modeButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: selected ? .bold : .regular))
                .foregroundStyle(selected ? .yellow : .white)
        }
    }

    private func syncPipRect(geo: GeometryProxy, pipW: CGFloat, pipH: CGFloat) {
        manager.pipRect = CGRect(
            x: (16 + pipOffset.width) / geo.size.width,
            y: (70 + pipOffset.height) / geo.size.height,
            width: pipW / geo.size.width,
            height: pipH / geo.size.height
        )
    }
}
