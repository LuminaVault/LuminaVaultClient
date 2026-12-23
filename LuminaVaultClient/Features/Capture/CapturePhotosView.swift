// LuminaVaultClient/LuminaVaultClient/Features/Capture/CapturePhotosView.swift
//
// HER-34 / HER-305 — sheet body for the "+" FAB's Photos mode. Rebuilt
// as a stack of glass cards on the cinematic shell; toolbar lives in
// `CaptureSheet` so this view focuses on content only.

import PhotosUI
import SwiftUI

struct CapturePhotosView: View {
    @Environment(\.lvPalette) private var palette
    @State private var viewModel: CapturePhotosViewModel
    @State private var isPickingPhotos = false

    init(viewModel: CapturePhotosViewModel) {
        _viewModel = State(initialValue: viewModel)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: LVSpacing.lg) {
                pickerCard
                if !viewModel.loadedItems.isEmpty {
                    capturesCard
                    spaceCard
                    locationCard
                }
            }
            .padding(.horizontal, LVSpacing.base)
            .padding(.top, LVSpacing.sm)
            .padding(.bottom, LVSpacing.xxl)
        }
        .scrollDismissesKeyboard(.interactively)
        .task { await viewModel.loadSpacesIfNeeded() }
    }

    private var pickerCard: some View {
        CaptureCard(
            eyebrowIcon: .photoOnRectangleAngled,
            eyebrowTitle: "Photos",
            footer: "HEIC and JPEG both upload losslessly. Captures sync when you're online."
        ) {
            // A Button plus `.photosPicker` rather than `PhotosPicker`: that
            // initializer's label closure is `@Sendable`, so it cannot read
            // this view's main-actor state under Swift 6.
            Button(action: pickPhotos) {
                HStack(spacing: LVSpacing.sm) {
                    LVIconView(.plus, size: 14, tint: palette.glowPrimary)
                    Text(viewModel.loadedItems.isEmpty
                        ? "Pick photos"
                        : "Pick more (\(viewModel.loadedItems.count) selected)")
                        .lvFont(.bodyEmphasis)
                        .foregroundStyle(palette.textPrimary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, LVSpacing.md)
                .lvGlowStroke(cornerRadius: LVRadius.pill, intensity: 0.55)
                .contentShape(.rect)
            }
            .lvGlowPress()
            .photosPicker(
                isPresented: $isPickingPhotos,
                selection: $viewModel.pickerItems,
                maxSelectionCount: 10,
                matching: .images,
                photoLibrary: .shared()
            )
        }
    }

    private func pickPhotos() {
        isPickingPhotos = true
    }

    private var capturesCard: some View {
        CaptureCard(eyebrowIcon: .docOnDoc, eyebrowTitle: "Captures") {
            LazyVStack(spacing: LVSpacing.md) {
                ForEach($viewModel.loadedItems) { $item in
                    HStack(alignment: .top, spacing: LVSpacing.md) {
                        // Pre-decoded at 256px by the view model. Building a
                        // full-resolution `UIImage(data:)` here meant decoding
                        // every picked photo on every body pass — including
                        // every keystroke in the caption field below.
                        thumbnail(item.thumbnail)
                        TextField(
                            "Add a caption (optional)",
                            text: $item.caption,
                            axis: .vertical
                        )
                        .lineLimit(1 ... 3)
                        .lvFont(.body)
                        .foregroundStyle(palette.textPrimary)
                        .tint(palette.glowPrimary)
                    }
                }
            }
        }
    }

    /// 64pt square preview. Decorative — the caption field beside it carries
    /// the row's meaning, and there is no alt text for a picked photo.
    @ViewBuilder
    private func thumbnail(_ image: UIImage?) -> some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                RoundedRectangle(cornerRadius: LVRadius.sm, style: .continuous)
                    .fill(palette.surface)
            }
        }
        .frame(width: 64, height: 64)
        .clipShape(RoundedRectangle(cornerRadius: LVRadius.sm, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: LVRadius.sm, style: .continuous)
                .stroke(palette.glowPrimary.opacity(0.35), lineWidth: 1)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var spaceCard: some View {
        if let spaces = viewModel.availableSpaces, !spaces.isEmpty {
            CaptureCard(
                eyebrowIcon: .folder,
                eyebrowTitle: "Space",
                footer: "Pick a Space to file this capture into. Unfiled captures land at the vault root."
            ) {
                Picker(selection: $viewModel.selectedSpaceID) {
                    Text("Unfiled").tag(UUID?.none)
                    ForEach(spaces, id: \.id) { space in
                        Text(space.name).tag(UUID?.some(space.id))
                    }
                } label: {
                    Text("Space")
                        .lvFont(.body)
                        .foregroundStyle(palette.textPrimary)
                }
                .pickerStyle(.menu)
                .tint(palette.glowPrimary)
            }
        }
    }

    private var locationCard: some View {
        CaptureCard(
            eyebrowIcon: .location,
            eyebrowTitle: "Location",
            footer: "Off by default. Turning it on sends one location fix and the place name with this capture."
        ) {
            Toggle(isOn: $viewModel.locationEnabled) {
                Text("Tag with current location")
                    .lvFont(.body)
                    .foregroundStyle(palette.textPrimary)
            }
            .tint(palette.glowPrimary)
        }
    }
}
