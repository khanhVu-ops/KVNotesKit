import KVNotesCore
import SwiftUI

/// The words the canvas needs, already in the reader's language.
public struct NoteCanvasStrings {
    public var title: String
    public var body: String
    /// Names the VoiceOver action that ticks a box, given what the box is for.
    public var toggleTask: (String) -> String

    public init(title: String, body: String, toggleTask: @escaping (String) -> String) {
        self.title = title
        self.body = body
        self.toggleTask = toggleTask
    }
}

/// Lets the keys around the canvas reach the page they act on.
@MainActor
@Observable
public final class NoteCanvasProxy {
    /// Whether the keyboard is up for the title or the note.
    public internal(set) var isEditing = false
    /// Whether anything has scrolled under the bar above.
    public internal(set) var isScrolled = false

    #if canImport(UIKit)
    @ObservationIgnored weak var view: NoteCanvasUIView? {
        didSet {
            guard wantsTitle, let view else { return }
            wantsTitle = false
            view.focusTitle()
        }
    }
    @ObservationIgnored private var wantsTitle = false
    #endif

    public init() {}

    public func focusTitle() {
        #if canImport(UIKit)
        if let view { view.focusTitle() } else { wantsTitle = true }
        #endif
    }

    /// Starts typing at the end of the note. Does nothing when the caret is already in it.
    public func focusBody() {
        #if canImport(UIKit)
        view?.focusBody()
        #endif
    }

    public func endEditing() {
        #if canImport(UIKit)
        view?.endEditing(true)
        #endif
    }
}

/// A note as a page: read it, tick its boxes, and type anywhere in it, with no mode to switch.
///
/// `state` is a closure so that the reading happens here: a keystroke updates the page, and the
/// screen around it only for what that screen reads itself.
public struct NoteCanvas<Caption: View>: View {
    private let state: @MainActor () -> NoteEditorState
    private let send: @MainActor (NoteEditorViewModel.Action) -> Void
    private let proxy: NoteCanvasProxy
    private let theme: NoteTheme
    private let strings: NoteCanvasStrings
    private let topBar: CGFloat
    private let haptic: @MainActor () -> Void
    private let caption: Caption

    /// - Parameter topBar: how much of the page's top a floating bar covers at rest.
    public init(
        state: @escaping @MainActor () -> NoteEditorState,
        send: @escaping @MainActor (NoteEditorViewModel.Action) -> Void,
        proxy: NoteCanvasProxy,
        theme: NoteTheme,
        strings: NoteCanvasStrings,
        topBar: CGFloat,
        haptic: @escaping @MainActor () -> Void = {},
        @ViewBuilder caption: () -> Caption
    ) {
        self.state = state
        self.send = send
        self.proxy = proxy
        self.theme = theme
        self.strings = strings
        self.topBar = topBar
        self.haptic = haptic
        self.caption = caption()
    }

    public var body: some View {
        #if canImport(UIKit)
        GeometryReader { geometry in
            NoteCanvasRepresentable(
                state: state(),
                send: send,
                proxy: proxy,
                theme: theme,
                strings: strings,
                insets: UIEdgeInsets(
                    top: geometry.safeAreaInsets.top + topBar,
                    left: 0,
                    bottom: geometry.safeAreaInsets.bottom,
                    right: 0
                ),
                haptic: haptic,
                caption: caption
            )
            .ignoresSafeArea()
        }
        #else
        TextEditor(text: Binding(get: { state().body }, set: { send(.setBody($0)) }))
            .font(theme.bodyFont)
        #endif
    }
}

#if canImport(UIKit)
private struct NoteCanvasRepresentable<Caption: View>: UIViewRepresentable {
    let state: NoteEditorState
    let send: @MainActor (NoteEditorViewModel.Action) -> Void
    let proxy: NoteCanvasProxy
    let theme: NoteTheme
    let strings: NoteCanvasStrings
    let insets: UIEdgeInsets
    let haptic: @MainActor () -> Void
    let caption: Caption

    func makeUIView(context: Context) -> NoteCanvasUIView {
        let view = NoteCanvasUIView(theme: theme)
        view.onEditingChange = { [weak proxy] isEditing in
            // Told on the next turn: Return in the title ends one field and begins the other.
            Task { @MainActor in
                guard let proxy, let view = proxy.view else { return }
                let isEditing = isEditing || view.titleView.isFirstResponder || view.bodyView.isFirstResponder
                if proxy.isEditing != isEditing { proxy.isEditing = isEditing }
            }
        }
        view.onScrolledChange = { [weak proxy] isScrolled in
            Task { @MainActor in proxy?.isScrolled = isScrolled }
        }
        proxy.view = view
        return view
    }

    func updateUIView(_ view: NoteCanvasUIView, context: Context) {
        proxy.view = view
        view.setCaption(
            UIHostingConfiguration { caption.environment(\.locale, context.environment.locale) }.margins(.all, 0)
        )
        view.update(
            NoteCanvasUIView.Content(
                title: state.title,
                body: state.body,
                caret: state.pendingCaretOffset,
                matches: state.find.matches,
                currentMatch: state.find.currentMatch,
                isEditable: !state.isLoading && !state.loadFailed && !state.isLocked
            ),
            strings: strings,
            insets: insets,
            send: send,
            haptic: haptic
        )
    }
}
#endif
