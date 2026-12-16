import CoreAudioKit
import SwiftUI

#if os(macOS)
typealias PlatformHostingController = NSHostingController
#else
typealias PlatformHostingController = UIHostingController
#endif

/// The extension's principal class: makes the audio unit and shows PedalJam's screen.
public class JamViewController: AUViewController, AUAudioUnitFactory {
    nonisolated(unsafe) var audioUnit: JamAudioUnit?
    private var hosting: PlatformHostingController<ContentView>?

    #if os(macOS)
    public override init(nibName: NSNib.Name?, bundle: Bundle?) {
        super.init(nibName: nil, bundle: Bundle(for: JamViewController.self))
    }
    required init?(coder: NSCoder) { super.init(coder: coder) }
    public override func loadView() { view = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 680)) }
    #endif

    public override func viewDidLoad() {
        super.viewDidLoad()
        #if os(macOS)
        view.appearance = NSAppearance(named: .darkAqua)
        #else
        overrideUserInterfaceStyle = .dark
        #endif
        preferredContentSize = CGSize(width: 480, height: 680)
        if audioUnit != nil { attachUI() }
    }

    nonisolated public func createAudioUnit(with componentDescription: AudioComponentDescription) throws -> AUAudioUnit {
        let au = try JamAudioUnit(componentDescription: componentDescription, options: [])
        audioUnit = au
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isViewLoaded else { return }
            self.attachUI()
        }
        return au
    }

    private func attachUI() {
        guard hosting == nil, let au = audioUnit else { return }
        let model = JamModel(jam: au.jam, kits: au.kits, audio: nil, write: { [weak au] p, v in au?.setParameter(p, v) },
                             inputStatus: { [weak au] in au?.inputStatus ?? JamInputStatus() })
        let hc = PlatformHostingController(rootView: ContentView(model: model))
        addChild(hc)
        hc.view.frame = view.bounds
        #if os(macOS)
        hc.view.autoresizingMask = [.width, .height]
        #else
        hc.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        hc.view.backgroundColor = .clear
        hc.didMove(toParent: self)
        #endif
        view.addSubview(hc.view)
        hosting = hc
    }
}
