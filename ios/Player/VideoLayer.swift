import AVKit
import SwiftUI
import Combine

@MainActor
enum WideScreen {
    static var scene:UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first(where:{ $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive })
    }
    static func preferLandscape() {
        guard let window = scene,window.traitCollection.userInterfaceIdiom == .pad,
              window.interfaceOrientation.isPortrait else { return }
        // Stage Manager and multitasking may keep their own window size.
        window.requestGeometryUpdate(.iOS(interfaceOrientations:.landscapeRight)) { _ in }
    }
}

final class FilmSurface:UIView {
    override class var layerClass:AnyClass { AVPlayerLayer.self }
    var screen:AVPlayerLayer { layer as! AVPlayerLayer }
}

@MainActor
final class FloatingPlayer:NSObject,ObservableObject,@preconcurrency AVPictureInPictureControllerDelegate {
    @Published private(set) var available = false
    @Published private(set) var active = false
    @Published private(set) var pending = false
    private var controller:AVPictureInPictureController?
    private var observe:AnyCancellable?
    var supported:Bool { AVPictureInPictureController.isPictureInPictureSupported() }
    var playing:Bool { active || pending || controller?.isPictureInPictureActive == true }
    func attach(_ layer:AVPlayerLayer) {
        guard supported,controller == nil,let pipe = AVPictureInPictureController(playerLayer:layer) else { return }
        pipe.canStartPictureInPictureAutomaticallyFromInline = false
        pipe.delegate = self
        controller = pipe
        observe = pipe.publisher(for:\.isPictureInPicturePossible,options:[.initial,.new])
            .receive(on:DispatchQueue.main).sink { [weak self] allowed in self?.available = allowed }
    }
    func toggle() {
        guard let controller,!pending else { return }
        if controller.isPictureInPictureActive { controller.stopPictureInPicture() }
        else if controller.isPictureInPicturePossible { pending = true;controller.startPictureInPicture() }
    }
    func detach() {
        observe?.cancel();observe = nil
        controller?.delegate = nil
        if playing { controller?.stopPictureInPicture() }
        controller = nil
    }
    func pictureInPictureControllerDidStartPictureInPicture(_ controller:AVPictureInPictureController) {
        active = true;pending = false
    }
    func pictureInPictureController(_ controller:AVPictureInPictureController,failedToStartPictureInPictureWithError error:Error) {
        active = false;pending = false
    }
    func pictureInPictureControllerDidStopPictureInPicture(_ controller:AVPictureInPictureController) {
        active = false;pending = false
    }
    func pictureInPictureController(_ controller:AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler:@escaping (Bool)->Void) {
        completionHandler(self.controller === controller)
    }
}

struct NativeVideo:UIViewRepresentable {
    let player:AVPlayer
    let fit:PictureFit
    let floating:FloatingPlayer
    func makeUIView(context:Context) -> FilmSurface {
        let surface = FilmSurface()
        surface.backgroundColor = .black
        surface.screen.player = player
        surface.screen.videoGravity = fit.gravity
        floating.attach(surface.screen)
        return surface
    }
    func updateUIView(_ surface:FilmSurface,context:Context) {
        if surface.screen.player !== player { surface.screen.player = player }
        if surface.screen.videoGravity != fit.gravity { surface.screen.videoGravity = fit.gravity }
    }
    static func dismantleUIView(_ surface:FilmSurface,coordinator:()) { surface.screen.player = nil }
}

struct PlayerIcon:View {
    let symbol:String
    let title:String
    var active = false
    var large = false
    var disable = false
    var action:()->Void
    init(_ symbol:String,_ title:String,active:Bool = false,large:Bool = false,disable:Bool = false,action:@escaping ()->Void) {
        self.symbol = symbol;self.title = title;self.active = active;self.large = large;self.disable = disable;self.action = action
    }
    var body:some View {
        Button(action:action) {
            Image(systemName:symbol).flipsForRightToLeftLayoutDirection(false)
                .font(.system(size:large ? 25:18,weight:.semibold)).symbolRenderingMode(.hierarchical)
                .foregroundStyle(active ? Color.ice:.white)
                .frame(width:large ? 52:44,height:large ? 52:44).contentShape(Rectangle())
                .shadow(color:.black.opacity(0.65),radius:2,y:1)
        }.buttonStyle(.plain).opacity(disable ? 0.37:1).disabled(disable).accessibilityLabel(title)
    }
}
