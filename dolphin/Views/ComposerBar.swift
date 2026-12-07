import Foundation
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Where a download starts, in Liquid Glass: a field for the link, the options button and the
/// download button. It's in the toolbar on the Mac, as Safari's address field is, at the top of the
/// screen on the iPad, and at the bottom on the iPhone, within reach of a thumb.
///
/// At rest, it's only the field. The options and the download button come out of it when they're
/// needed: on iOS, once the field is being edited (the keyboard is up) or holds a link, pasted
/// with the paste button say; on the Mac, where the keyboard is always there, once the field holds
/// a link.
///
/// Once a link is pasted, the field shows the video it leads to, its thumbnail and title, as the
/// share sheet does, rather than the link. Clicking or tapping the video shows the link again, to
/// edit it; so does typing one.
struct ComposerBar: View {
    @Environment(DownloadManager.self) private var manager
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @AppStorage(DownloadOptions.audioOnlyKey, store: DownloadOptions.store) private var audioOnly = false
    @AppStorage(DownloadOptions.subtitlesKey, store: DownloadOptions.store) private var subtitles = false
    @AppStorage(DownloadOptions.resolutionKey, store: DownloadOptions.store) private var resolution = VideoResolution.best
    @AppStorage(DownloadOptions.h264OnlyKey, store: DownloadOptions.store) private var h264Only = false
    @State private var text = ""
    @FocusState private var isFocused: Bool
    @Namespace private var glass
    /// The video the link in the field leads to, once it has loaded.
    @State private var preview: LinkPreview?
    /// Whether the field shows the link rather than the video: while it's being typed or edited.
    @State private var isEditingLink = false

    /// The link in the field, if there's one.
    private var link: URL? {
        URL.webLink(in: text)
    }

    /// Whether to show the options and the download button.
    private var isExpanded: Bool {
        #if os(macOS)
        link != nil
        #else
        isFocused || link != nil
        #endif
    }

    /// The video to show in the field in place of the link, if there's one to show.
    private var shownPreview: LinkPreview? {
        guard !isEditingLink, let preview, preview.link == link else { return nil }
        return preview
    }

    private var options: Binding<DownloadOptions> {
        Binding {
            DownloadOptions(audioOnly: audioOnly, subtitles: subtitles, resolution: resolution, h264Only: h264Only)
        } set: { options in
            audioOnly = options.audioOnly
            subtitles = options.subtitles
            resolution = options.resolution
            h264Only = options.h264Only
        }
    }

    var body: some View {
        GlassEffectContainer(spacing: Self.spacing) {
            HStack(spacing: Self.spacing) {
                field
                if isExpanded {
                    OptionsButton(options: options, showsSummary: showsSummary)
                        .glassEffectID("options", in: glass)
                    downloadButton
                }
            }
        }
        .animation(.smooth(duration: 0.3), value: isExpanded)
        .animation(.smooth(duration: 0.25), value: shownPreview?.link)
        .task(id: link) {
            await loadPreview()
        }
        .onChange(of: text) { old, new in
            // A link pasted or dropped in at once shows its video; one typed, or edited, stays a
            // link until it's done.
            isEditingLink = !new.isEmpty && new.count <= old.count + 1
        }
        #if os(iOS)
        .onChange(of: isFocused) {
            // Done editing: back to the video.
            if !isFocused {
                isEditingLink = false
            }
        }
        #else
        .onReceive(NotificationCenter.default.publisher(for: .editComposerLink)) { _ in
            editLink()
        }
        #endif
    }

    /// Whether the options button has room to name the options: not on an iPhone, where the
    /// field needs it.
    private var showsSummary: Bool {
        #if os(macOS)
        true
        #else
        horizontalSizeClass == .regular
        #endif
    }

    /// Whether the field shows the video's site under its title rather than beside it: where the
    /// field is narrow, as the options button doesn't name the options there either.
    private var stacksPreview: Bool {
        !showsSummary
    }

    private static var spacing: CGFloat {
        #if os(macOS)
        10
        #else
        8
        #endif
    }

    // MARK: - The field

    private var field: some View {
        HStack(spacing: 10) {
            ZStack(alignment: .leading) {
                HStack(spacing: 10) {
                    Button {
                        editLink()
                    } label: {
                        Image(systemName: "link")
                            .font(.body.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    #if os(iOS)
                    // How ⌘L puts the cursor in the field with a hardware keyboard, as in Safari.
                    // On the Mac, File > Open Location does (`DolphinApp`): focus doesn't reach a
                    // field in the toolbar.
                    .keyboardShortcut("l", modifiers: .command)
                    #endif
                    .accessibilityHidden(true)

                    // Kept under the video while it's shown, only hidden, so that it can be
                    // focused from the menu on the Mac.
                    TextField(placeholder, text: $text)
                        .textFieldStyle(.plain)
                        .focused($isFocused)
                        .autocorrectionDisabled()
                        .onSubmit(submit)
                        #if os(iOS)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .submitLabel(.go)
                        #endif
                }
                .opacity(shownPreview == nil ? 1 : 0)
                .accessibilityHidden(shownPreview != nil)

                if let shownPreview {
                    previewLabel(shownPreview)
                        // The thumbnail sits close to the field's rounded end.
                        .padding(.leading, Self.thumbnailInset - Self.fieldLeadingPadding)
                        .transition(.opacity)
                }
            }

            if !text.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") {
                    text = ""
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.tertiary)
            }
            #if os(iOS)
            if text.isEmpty {
                // Pastes without asking for permission, unlike reading the pasteboard.
                PasteButton(payloadType: String.self) { strings in
                    if let string = strings.first {
                        text = string
                    }
                }
                .labelStyle(.iconOnly)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                // The paste button draws its symbol in white on the tint: gray reads in both
                // appearances, where the app's black or white accent wouldn't.
                .tint(.gray)
            }
            #endif
        }
        .padding(.leading, Self.fieldLeadingPadding)
        .padding(.trailing, 10)
        .frame(height: Design.composerHeight)
        .glassEffect(in: .capsule)
        .glassEffectID("field", in: glass)
    }

    private static let fieldLeadingPadding: CGFloat = 16
    private static let thumbnailInset: CGFloat = 5

    /// The video in the field: its thumbnail, title and site, as in the share sheet.
    /// On one line where the field is wide (the Mac, a full-width iPad): the title, then the site.
    /// On two where it's narrow (the iPhone), which leaves the title the field's whole width: the
    /// field is taller there, with room for the site under the title.
    private func previewLabel(_ preview: LinkPreview) -> some View {
        HStack(spacing: 9) {
            thumbnail(preview)
            let title = preview.title ?? preview.link.displayHost
            let site = preview.link.displayHost
            if stacksPreview {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(site)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .truncationMode(.tail)
            } else {
                let titleText = Text(title)
                    .fontWeight(.semibold)
                    .foregroundStyle(.primary)
                let siteText = Text(verbatim: "· \(site)")
                    .foregroundStyle(.secondary)
                Text("\(titleText) \(siteText)")
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .onTapGesture(perform: editLink)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Shows the link")
        .help(preview.link.absoluteString)
    }

    private func thumbnail(_ preview: LinkPreview) -> some View {
        let height = Design.composerHeight - Self.thumbnailInset * 2
        return ZStack {
            Rectangle()
                .fill(.quaternary)
            if let image = preview.image {
                Image(platformImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "play.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        // Narrower where the field is (the iPhone), to leave the title more room: cropped to 4:3.
        .frame(width: (height * (stacksPreview ? 4 / 3 : 16 / 9)).rounded(), height: height)
        // Rounded as the field is on the leading side, where the thumbnail follows its end.
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: height / 2, bottomLeadingRadius: height / 2,
                                          bottomTrailingRadius: 5, topTrailingRadius: 5,
                                          style: .continuous))
        .accessibilityHidden(true)
    }

    private var placeholder: LocalizedStringKey {
        #if os(macOS)
        "Paste a link to a video"
        #else
        // The buttons leave less room beside the field on an iPhone.
        "Paste a link"
        #endif
    }

    /// Shows the link in the field, in place of the video, and puts the cursor in it.
    private func editLink() {
        isEditingLink = true
        #if os(macOS)
        // `@FocusState` doesn't reach a field in the toolbar: once the field is shown, ask the
        // window.
        DispatchQueue.main.async {
            ToolbarField.focus()
        }
        #else
        isFocused = true
        #endif
    }

    private func loadPreview() async {
        guard let link else {
            preview = nil
            return
        }
        guard preview?.link != link else { return }
        // Not for each letter of a link being typed.
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        let loaded = await LinkPreview.load(link)
        guard !Task.isCancelled else { return }
        preview = loaded
    }

    // MARK: - Downloading

    private var downloadButton: some View {
        Button(action: submit) {
            Image(systemName: "arrow.down")
                .font(.system(size: Design.composerHeight * 0.4, weight: .bold))
                .foregroundStyle(link == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Self.inverse))
                .frame(width: Design.composerHeight, height: Design.composerHeight)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        // The one solid control: black in light mode, white in dark mode, as the options are glass.
        .glassEffect(link == nil ? Glass.regular : Glass.regular.tint(.primary).interactive(), in: .circle)
        .disabled(link == nil)
        .animation(.smooth(duration: 0.2), value: link == nil)
        .glassEffectID("download", in: glass)
        .help("Download")
        .accessibilityLabel("Download")
    }

    /// The opposite of the label color, for a symbol on the solid button: white in light mode,
    /// black in dark mode.
    private static var inverse: Color {
        #if os(macOS)
        Color(nsColor: .textBackgroundColor)
        #else
        Color(uiColor: .systemBackground)
        #endif
    }

    private func submit() {
        guard let link else { return }
        withAnimation(.snappy) {
            _ = manager.add(url: link.absoluteString, options: options.wrappedValue)
        }
        text = ""
        preview = nil
        #if os(iOS)
        isFocused = false
        #endif
    }
}

#if os(macOS)
extension Notification.Name {
    /// Asks the composer to show the link in its field and put the cursor there: File > Open
    /// Location (⌘L).
    static let editComposerLink = Notification.Name("editComposerLink")
}

/// The composer's link field, in the window's toolbar, where `@FocusState` doesn't reach.
enum ToolbarField {
    /// Puts the cursor in the field.
    static func focus() {
        let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first { $0.toolbar != nil }
        guard let window,
              let field = window.toolbar?.items.lazy.compactMap({ $0.view.flatMap(textField(in:)) }).first
        else { return }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(field)
    }

    private static func textField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable {
            return field
        }
        return view.subviews.lazy.compactMap(textField(in:)).first
    }
}
#endif
