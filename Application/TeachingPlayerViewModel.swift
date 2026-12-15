import Combine
import Foundation

enum TeachingRowHighlight: Equatable {
    case matched
    case nullExtended
    case filteredOut
    case emitted
}

@MainActor
final class TeachingPlayerViewModel: ObservableObject {
    @Published private(set) var analysis: TeachingAnalysisResult?
    @Published private(set) var currentStepIndex: Int = 0
    @Published private(set) var isPlaying: Bool = false

    private var playbackTask: Task<Void, Never>?

    deinit {
        playbackTask?.cancel()
    }

    var steps: [TeachingStep] {
        analysis?.plan.steps ?? []
    }

    var currentStep: TeachingStep? {
        guard currentStepIndex >= 0, currentStepIndex < steps.count else { return nil }
        return steps[currentStepIndex]
    }

    var canGoPrevious: Bool {
        currentStepIndex > 0
    }

    var canGoNext: Bool {
        currentStepIndex + 1 < steps.count
    }

    var isDynamicSimulationAvailable: Bool {
        guard let analysis else { return false }
        if case .mismatch = analysis.verificationStatus { return false }
        return analysis.plan.analysisStatus == .fullySupported && !steps.isEmpty
    }

    var inputSnapshots: [TeachingRelationSnapshot] {
        guard let analysis, let step = currentStep else { return [] }
        return step.inputRelationIDs.compactMap { analysis.relationsByID[$0] }
    }

    var outputSnapshot: TeachingRelationSnapshot? {
        guard let analysis, let outID = currentStep?.outputRelationID else { return nil }
        return analysis.relationsByID[outID]
    }

    var inputRowHighlights: [String: TeachingRowHighlight] {
        guard let step = currentStep else { return [:] }
        var map: [String: TeachingRowHighlight] = [:]
        for event in step.events {
            switch event.type {
            case .joinMatch, .rowRead, .rowSorted, .rowLimited, .resultEmitted:
                for id in event.leftRowIDs + event.rightRowIDs { map[id] = .matched }
            case .nullExtended:
                for id in event.leftRowIDs { map[id] = .nullExtended }
            case .joinNoMatch, .rowFiltered, .groupFiltered:
                for id in event.leftRowIDs { map[id] = .filteredOut }
            default:
                break
            }
        }
        return map
    }

    var outputRowHighlights: [String: TeachingRowHighlight] {
        guard let step = currentStep else { return [:] }
        var map: [String: TeachingRowHighlight] = [:]
        for event in step.events {
            guard let outID = event.outputRowID else { continue }
            switch event.type {
            case .joinMatch:
                map[outID] = .matched
            case .nullExtended:
                map[outID] = .nullExtended
            case .resultEmitted, .rowSorted, .rowLimited:
                map[outID] = .emitted
            default:
                break
            }
        }
        return map
    }

    func highlightedSQLSnippet(in sql: String) -> String? {
        guard let range = currentStep?.sqlRange else { return nil }
        let chars = Array(sql)
        guard range.start >= 0, range.end <= chars.count, range.start < range.end else { return nil }
        return String(chars[range.start..<range.end]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func load(_ newAnalysis: TeachingAnalysisResult?) {
        pause()
        analysis = newAnalysis
        currentStepIndex = 0
    }

    func nextStep() {
        guard canGoNext else {
            pause()
            return
        }
        currentStepIndex += 1
    }

    func previousStep() {
        pause()
        guard canGoPrevious else { return }
        currentStepIndex -= 1
    }

    func selectStep(at index: Int) {
        pause()
        guard index >= 0, index < steps.count else { return }
        currentStepIndex = index
    }

    func reset() {
        pause()
        currentStepIndex = 0
    }

    func togglePlay() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func play() {
        guard isDynamicSimulationAvailable, !steps.isEmpty else { return }
        if !canGoNext {
            currentStepIndex = 0
        }
        isPlaying = true
        playbackTask?.cancel()
        playbackTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                guard !Task.isCancelled else { break }
                guard let self else { break }
                if self.canGoNext {
                    self.currentStepIndex += 1
                } else {
                    self.isPlaying = false
                    break
                }
            }
        }
    }

    func pause() {
        isPlaying = false
        playbackTask?.cancel()
        playbackTask = nil
    }
}
