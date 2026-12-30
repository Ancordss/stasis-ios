import SwiftUI
import StasisTransport

@MainActor
struct SessionView: View {
    let app: StasisTransport.App
    let profile: ServerProfile
    let status: ServerStatus
    let api: StasisAPI

    @State private var controller: SessionController
    @State private var leftToBackground = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    init(
        app: StasisTransport.App,
        profile: ServerProfile,
        status: ServerStatus,
        api: StasisAPI,
        openSettingsOnActivate: Bool = false
    ) {
        self.app = app
        self.profile = profile
        self.status = status
        self.api = api
        _controller = State(initialValue: SessionController(
            app: app,
            profile: profile,
            status: status,
            api: api,
            openAppSettingsOnActivate: openSettingsOnActivate
        ))
    }

    var body: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()

            KeyboardCaptureView(
                isFocused: controller.keyboardVisible,
                onText: { text in
                    controller.sendText(text)
                },
                onKey: { keycode in
                    controller.sendKey(keycode)
                },
                onEndEditing: {
                    controller.keyboardDidEndEditing()
                }
            )
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            MetalHostView(renderer: controller.renderer)
                .ignoresSafeArea()

            TouchSurfaceView(controller: controller, videoSize: videoSize)
                .ignoresSafeArea()

            SessionStateOverlay(controller: controller) {
                closeAndDismiss()
            }

            if controller.debugEnabled {
                SessionDebugHUD(controller: controller)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.top, 66)
                    .padding(.leading, 12)
                    .allowsHitTesting(false)
            }

            if controller.overlayVisible && !controller.isTerminalPhase {
                SessionControlsOverlay(controller: controller) {
                    closeAndDismiss()
                }
                .transition(.opacity)
            } else if controller.isStreaming && !controller.isTerminalPhase {
                // Minimal handle on the left edge: it does not cover the remote app UI
                // or intercept touches outside its area.
                HStack {
                    Button {
                        controller.showOverlay()
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white.opacity(0.9))
                            .frame(width: 26, height: 44)
                            .background(.black.opacity(0.30), in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Show controls")
                    Spacer(minLength: 0)
                }
                .padding(.leading, 3)
                .transition(.opacity)
            }

            if let notice = controller.noticeMessage {
                SessionNoticeToast(message: notice)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 72)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                    .allowsHitTesting(false)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .ignoresSafeArea(.keyboard)
        .animation(.easeInOut(duration: 0.2), value: controller.overlayVisible)
        .animation(.easeInOut(duration: 0.2), value: controller.noticeMessage)
        .statusBarHidden(true)
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            controller.start(app: app)
        }
        .onDisappear {
            Task {
                await controller.handleDisappear()
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .background:
                leftToBackground = true
                controller.suspend()
            case .active:
                if leftToBackground {
                    leftToBackground = false
                    controller.resumeFromBackground()
                }
            default:
                break
            }
        }
    }

    private var videoSize: CGSize {
        if case .active(let params) = controller.phase,
           params.width > 0,
           params.height > 0 {
            return CGSize(width: params.width, height: params.height)
        }
        return CGSize(width: 720, height: 1600)
    }

    private func closeAndDismiss() {
        Task {
            await controller.close()
            dismiss()
        }
    }
}
