//
//  TMListPicker.swift
//  tagmaster
//
//  "Add to list": every list the app knows, each row toggling this tag's
//  membership the moment it is tapped, so the chips and bar buttons behind the
//  sheet update live. The last row makes a new list and puts the tag in it.
//
//  A popover anchored to whatever opened it on iPad, a half-height sheet with a
//  grabber on iPhone.
//

import SwiftUI

/// The picker's state: the lists, this tag's membership, and naming a new list.
@Observable @MainActor
final class TMListPickerModel {
    let tagId: Int32
    private(set) var revision = 0
    /// The new-list naming alert while it is up; the same live-validating prompt Home uses.
    var namePrompt: TMNamePrompt?
    private var observer: NSObjectProtocol?

    init(tagId: Int32) {
        self.tagId = tagId
        observer = NotificationCenter.default.addObserver(forName: .userDataChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.revision += 1 }
        }
    }

    isolated deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    var keys: [String] {
        _ = revision
        return TMTagLists.allKeys()
    }

    func isMember(_ key: String) -> Bool {
        _ = revision
        return TMTagLists.contains(Int(tagId), in: key)
    }

    func count(_ key: String) -> Int {
        _ = revision
        return TMTagLists.ids(for: key).count
    }

    static func countText(_ count: Int) -> String {
        count == 1 ? "1 tag" : "\(count) tags"
    }

    /// Adds the tag to `key`, or takes it off, and says which.
    func toggle(_ key: String) {
        // The list may have been deleted on another device since this row was drawn;
        // adding to it here would bring it back under its raw key.
        guard TMTagLists.allKeys().contains(key) else { return }
        let added = TMTagLists.toggle(Int(tagId), in: key)
        let name = TMTagLists.name(for: key)
        UIAccessibility.post(notification: .announcement, argument: added ? "Added to \(name)" : "Removed from \(name)")
        if added { TagMasterUsage.tagAddedToList(key) }
    }

    // MARK: New list

    func beginNewList() {
        namePrompt = .create()
    }

    /// Makes the list named in the prompt and puts this tag straight into it.
    func createList(named name: String) {
        guard let key = TMTagLists.createList(named: name) else { return }
        TMTagLists.add(Int(tagId), to: key)
        UIAccessibility.post(notification: .announcement, argument: "Added to \(name)")
        TagMasterUsage.tagListCreated()
        TagMasterUsage.tagAddedToList(key)
    }
}

struct TMListPicker: View {
    /// The rows set their accent explicitly, as the UIKit cells did.
    private let accent = TMTheme.accent
    @State var model: TMListPickerModel
    /// UITableView's margins in the sheet or popover the picker is presented in.
    @State private var margins = TMTableMargins()
    /// Closes the picker; the presenter owns how.
    var onDone: (() -> Void)?
    /// Presented as a popover (iPad, an open iPhone Duo) rather than a phone sheet.
    var floating = UIDevice.current.userInterfaceIdiom == .pad
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(model.keys, id: \.self) { key in
                    row(key)
                }
                Button(action: model.beginNewList) {
                    TMPickerRowLayout(symbol: "plus.circle", iconColor: accent,
                                      name: "New list…", count: nil, member: false)
                }
                .listRowInsets(EdgeInsets())
                .accessibilityIdentifier("picker.row.new")
            }
            .listStyle(.insetGrouped)
            // Popovers and sheets draw their own glass, which UIKit's table let show through.
            .scrollContentBackground(.hidden)
            // A hardware keyboard would otherwise light the first row as focused.
            .focusEffectDisabled()
            .modifier(TMClearNavigationContainer())
            // UIKit's cards where a UIKit table put them in this sheet or popover,
            // whichever size class the popover reports.
            .tmInsetGroupMargins(always: floating)
            // A sheet's or popover's SwiftUI cards land on UIKit's 16/3 pt further in.
            .environment(\.tmGroupedMargin, margins.grouped + 16.0 / 3)
            .environment(\.tmGroupedTextInset, margins.groupedText)
            .background(TMTableMarginReader { margins = $0 })
            .focusEffectDisabled()
            .accessibilityIdentifier("picker.table")
            .navigationTitle("Add to list")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    TMDoneButton { if let onDone { onDone() } else { dismiss() } }
                        .accessibilityIdentifier("picker.done")
                }
            }
            .tmNamePrompt($model.namePrompt) { _, name in model.createList(named: name) }
        }
    }

    private func row(_ key: String) -> some View {
        let member = model.isMember(key)
        let count = TMListPickerModel.countText(model.count(key))
        return Button { model.toggle(key) } label: {
            TMPickerRowLayout(symbol: TagSummaryModel.symbolName(for: key), iconColor: Color(.secondaryLabel),
                              name: TMTagLists.name(for: key), count: count, member: member)
        }
        .listRowInsets(EdgeInsets())
        .focusable(false)
        .accessibilityLabel(TMTagLists.name(for: key))
        .accessibilityValue(count)
        .accessibilityAddTraits(member ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("picker.row.\(key)")
    }
}

extension View {
    /// Presents the list picker for the detail's tag while `source` is the one that opened
    /// it, anchored to this view.
    func tmListPicker(model: TagDetailModel, source: TMPickerSource) -> some View {
        background(TMListPickerPresenter(
            isPresented: Binding(get: { model.pickerPresented(from: source) },
                                 set: { if !$0, model.pickerSource == source { model.pickerSource = nil } }),
            tagId: model.tagId))
    }
}

/// Presents the picker the way UIKit did: a popover with its arrow on whatever opened it
/// on iPad (a bar button, a chip), a half-height sheet with a grabber on iPhone.
/// SwiftUI's popover inside a toolbar lands on top of the button without an arrow.
struct TMListPickerPresenter: UIViewRepresentable {
    @Binding var isPresented: Bool
    let tagId: Int32

    /// Marks a presented picker, so only one is ever up. It keeps its own closer, so
    /// Done, a swipe or a tap outside still clears the request after the control that
    /// opened it has gone (an iPhone Duo opening or closing swaps the whole shell).
    final class Host: UIHostingController<TMListPicker> {
        var closer: Closer?
    }

    /// Hears the picker go, however it goes, and clears the request in the model.
    final class Closer: NSObject, UIAdaptivePresentationControllerDelegate, UIPopoverPresentationControllerDelegate {
        let closed: () -> Void
        init(closed: @escaping () -> Void) { self.closed = closed }
        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { closed() }
        // A popover stays a popover on iPad even in a narrow column; a Duo folded shut takes the phone sheet.
        func adaptivePresentationStyle(for controller: UIPresentationController,
                                       traitCollection: UITraitCollection) -> UIModalPresentationStyle {
            traitCollection.tmFloatsPopovers ? .none : .pageSheet
        }
    }

    func makeUIView(context: Context) -> TMPresentingAnchor { TMPresentingAnchor() }

    func updateUIView(_ anchor: TMPresentingAnchor, context: Context) {
        let binding = $isPresented
        let tagId = tagId
        anchor.alreadyUp = { $0 is Host }
        // A picker already up for this control (opened from its copy in the shell the
        // window had before) is this control's to close now.
        anchor.adoptsPresented = true
        anchor.make = { anchor in
            let floating = anchor.traitCollection.tmFloatsPopovers
            let picker = Host(rootView: TMListPicker(model: TMListPickerModel(tagId: tagId), floating: floating))
            let closer = Closer { [weak picker] in
                TMPresentingAnchor.closed(picker)
                binding.wrappedValue = false
            }
            picker.closer = closer
            picker.rootView.onDone = { [weak picker] in
                closer.closed()
                if let picker, picker.presentingViewController != nil, !picker.isBeingDismissed {
                    picker.dismiss(animated: true)
                }
            }
            picker.view.backgroundColor = .clear
            if floating {
                picker.modalPresentationStyle = .popover
                // UIKit sized the navigation controller's list at 340 × 420 and added its bar.
                picker.preferredContentSize = CGSize(width: 340, height: 420 + 63)
                let popover = picker.popoverPresentationController
                popover?.sourceView = anchor
                popover?.sourceRect = anchor.bounds
                popover?.permittedArrowDirections = [.up, .down]
                popover?.delegate = closer
            } else {
                picker.modalPresentationStyle = .pageSheet
                picker.sheetPresentationController?.detents = [.medium(), .large()]
                picker.sheetPresentationController?.prefersGrabberVisible = true
                picker.presentationController?.delegate = closer
            }
            return picker
        }
        anchor.wanted = isPresented
        // Let the bar finish placing this copy before anchoring to it.
        DispatchQueue.main.async { anchor.sync() }
    }
}

/// A picker row laid out as UITableViewCell's value1 style laid it out: the icon
/// centred in its column, the name 48 pt in, the count at the trailing edge
/// (or beside the checkmark accessory).
struct TMPickerRowLayout: View {
    private let accent = TMTheme.accent
    let symbol: String
    let iconColor: Color
    let name: String
    let count: String?
    let member: Bool

    /// UITableViewCell's legacy image and text: the image at its own size, centred
    /// 22.4 pt in, and the text 27.6 pt past that centre or 15 pt clear of a wide
    /// image, whichever is further (measured from a real cell).
    static let iconCenter: CGFloat = 22.4

    static func textInset(for image: UIImage) -> CGFloat {
        max(iconCenter + 27.6, iconCenter + image.size.width / 2 + 15)
    }

    var body: some View {
        let image = UIImage(systemName: symbol) ?? UIImage()
        let textPadding = TMPickerRowLayout.textInset(for: image) - TMPickerRowLayout.iconCenter * 2
        HStack(spacing: 0) {
            Image(uiImage: image)
                .renderingMode(.template)
                .foregroundStyle(iconColor)
                .frame(width: TMPickerRowLayout.iconCenter * 2)
            Text(name)
                .foregroundStyle(Color(.label))
                .padding(.leading, textPadding)
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] + textPadding }
            Spacer(minLength: 8)
            if let count {
                Text(count).foregroundStyle(Color(.secondaryLabel))
            }
            if member {
                Image(systemName: "checkmark")
                    .fontWeight(.semibold)
                    .foregroundStyle(accent)
                    .padding(.leading, 13)
            }
        }
        .font(.body)
        .padding(.trailing, member ? 18.67 : 10.33)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

/// A navigation bar Done button in UIKit's .done style: the prominent accent glass on iOS 26.
struct TMDoneButton: View {
    private let accent = TMTheme.accent
    let action: () -> Void

    var body: some View {
        if #available(iOS 26.0, *) {
            Button("Done", action: action)
                .buttonStyle(.glassProminent)
                .tint(accent)
        } else {
            Button("Done", action: action).fontWeight(.semibold)
        }
    }
}

/// Lets the popover's or sheet's own glass show through the navigation container.
private struct TMClearNavigationContainer: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.containerBackground(.clear, for: .navigation)
        } else {
            content
        }
    }
}
