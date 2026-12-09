import AVKit
import Combine
import Foundation
import SwiftUI

enum PlayerPresentationState: Equatable {
    case hidden
    case expanded
    case minimized
}

@MainActor
final class PlaybackSession: ObservableObject {
    static let shared = PlaybackSession()

    @Published private(set) var presentation: PlayerPresentationState = .hidden
    @Published private(set) var controller: PlaybackController?

    private var controllerCancellable: AnyCancellable?

    var hasActivePlayback: Bool {
        controller != nil && presentation != .hidden
    }

    init() {}

    func play(_ selection: PlaybackSelection, autoStart: Bool = true) {
        if let existing = controller, presentation != .hidden {
            if existing.anime.id == selection.anime.id && existing.episode.id == selection.episode.id {
                if let startAt = selection.startAtSeconds {
                    existing.seek(startAt)
                }
                expand()
                return
            }
            if existing.anime.id == selection.anime.id {
                existing.selectEpisode(selection.episode, at: selection.startAtSeconds)
                expand()
                return
            }
            existing.stop(force: true)
        }

        let newController = PlaybackController(selection: selection)
        newController.onPiPDidStart = { [weak self] in
            self?.handlePiPStarted()
        }
        newController.onPiPRestoreUI = { [weak self] in
            self?.handlePiPRestoreUI()
        }
        newController.onPlaybackEndedClose = { [weak self] in
            self?.close()
        }

        controllerCancellable = newController.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        controller = newController
        presentation = .expanded

        if autoStart {
            newController.start(at: selection.startAtSeconds)
        }
    }

    func minimize() {
        guard controller != nil else { return }
        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
            presentation = .minimized
        }
    }

    func expand() {
        guard let controller else { return }
        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
            presentation = .expanded
        }
        controller.refreshVideoRendering()
    }

    func handlePiPStarted() {
        guard controller != nil, presentation == .expanded else { return }
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
            presentation = .minimized
        }
    }

    func handlePiPRestoreUI() {
        guard let controller else { return }
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
            presentation = .expanded
        }
        controller.refreshVideoRendering()
    }

    func close() {
        controller?.stop(force: true)
        controllerCancellable = nil
        controller = nil
        withAnimation(.easeOut(duration: 0.2)) {
            presentation = .hidden
        }
    }
}
