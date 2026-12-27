#if os(iOS)
import Foundation
import EngineClient

/// Everything that decides which printer profile the slicer needs.
struct PrinterSetupKey: Equatable {
    let hasEngine: Bool
    let printer: UUID?
    let model: String?
    let nozzle: Double?
}

@MainActor
extension Workspace {
    var printerSetupKey: PrinterSetupKey {
        let printer = printerSync.selected
        let sizes = Set((printer?.reading?.nozzles ?? []).compactMap(\.diameter))
        return PrinterSetupKey(hasEngine: engine != nil, printer: printer?.id, model: printer?.model,
                               nozzle: sizes.count == 1 ? sizes.first : nil)
    }

    /// The user picked the model. This also applies to an open project.
    func choosePrinterModel(_ model: String) {
        if let printer = printerSync.selected { printerSync.setModel(model, for: printer.id) }
        chosenModel = model
        matchPrinterProfile()
    }

    /// Runs one at a time. Changes that arrive meanwhile are picked up by the next round.
    func matchPrinterProfile() {
        guard engine != nil else { return }
        printerProfileOutdated = true
        guard !matchingPrinter else { return }
        matchingPrinter = true
        Task {
            while printerProfileOutdated {
                printerProfileOutdated = false
                while slicing || loading || writingPrinterSettings || editor.busy {
                    try? await Task.sleep(for: .milliseconds(300))
                }
                await matchPrinterOnce()
            }
            matchingPrinter = false
            settingUpPrinter = nil
        }
    }

    private func matchPrinterOnce() async {
        guard let engine else { return }
        let key = printerSetupKey
        let picked = chosenModel
        chosenModel = nil
        do {
            let current = try await engine.presets().printer
            let isEmpty = try await engine.project().objects.isEmpty
            let generic = try await !engine.printerIsSetUp()
            profileModel = generic ? nil : current.printerModel
            guard let model = picked ?? key.model else {
                if generic { askForPrinterModel() }
                return
            }
            let sameModel = current.printerModel == model
            let sameNozzle = key.nozzle.map { current.name.hasSuffix(" \($0) nozzle") } ?? true
            // An open project for another printer stays as it is unless the user picks the model.
            if generic || (!(sameModel && sameNozzle) && (isEmpty || (picked != nil && !sameModel))) {
                settingUpPrinter = model
                let updated = try await engine.setUpPrinter(model: model, nozzle: key.nozzle)
                guard updated.canceled != true else { return }
                profileModel = updated.printer.printerModel
                updateAfterPrinterSync(try await engine.project())
                await printerSync.refreshCatalog(engine)
            }
            if isEmpty { await checkInstalledPlate(ask: false) }
        } catch { problem = error.localizedDescription }
    }

    /// Runs on its own: the question may have to wait for an open sheet, slicing and opening files must not.
    private func askForPrinterModel() {
        Task {
            await dialogs.untilNoSheet()
            if let ready = try? await engine?.printerIsSetUp(), !ready { choosingPrinterModel = true }
        }
    }

    func needsPrinterReview(_ purpose: PrinterSyncReview.Purpose) async -> Bool {
        // Non-Bambu printers without spools only trigger preflight when used filaments exceed tool count.
        guard let engine, let target = printerSync.selected else { return false }
        if target.host != nil && purpose == .filaments && (target.reading?.spools.isEmpty ?? true) { return false }
        guard !checkingPrinter, printerReview == nil, !writingPrinterSettings else { return true }
        checkingPrinter = true
        let document = syncDocumentID
        defer { checkingPrinter = false }
        do {
            let context = try await engine.syncProject()
            if target.host != nil && purpose != .filaments && context.excessUsedFilaments.isEmpty { return false }
            if target.host == nil || purpose == .filaments { await printerSync.refreshCatalog(engine) }
            guard document == syncDocumentID, let record = printerSync.selected, record.id == target.id else {
                throw SyncApplyError.projectChanged
            }
            let review = PrinterSyncReview(purpose: purpose, documentID: document, printer: record,
                online: printerSync.link == .online, project: context, catalog: printerSync.catalog,
                catalogError: printerSync.catalogError)
            if purpose == .filaments || review.needsPreflight {
                printerReview = review
                return true
            }
            return false
        } catch {
            problem = error.localizedDescription
            return true
        }
    }

    func checkInstalledPlate(ask: Bool) async {
        guard let engine, let printer = printerSync.selected, let bed = printer.bed else { return }
        let document = syncDocumentID
        do {
            let context = try await engine.syncProject()
            guard document == syncDocumentID, printerSync.selected?.id == printer.id,
                  printerSync.selected?.bed == bed, context.bed != bed.value else { return }
            if ask {
                let review = PrinterSyncReview(purpose: .openedProject, documentID: document,
                    printer: printer, online: printerSync.link == .online, project: context,
                    catalog: printerSync.catalog, catalogError: printerSync.catalogError)
                Task {
                    await dialogs.untilNoSheet()
                    if document == syncDocumentID, printerReview == nil { printerReview = review }
                }
            } else {
                writingPrinterSettings = true
                defer { writingPrinterSettings = false }
                let updated = try await engine.applyInstalledBed(bed.value, expected: context)
                updateAfterPrinterSync(updated)
            }
        } catch { problem = error.localizedDescription }
    }

    func finishPrinterReview(_ review: PrinterSyncReview, decision: PrinterSyncReview.Decision) async throws {
        guard let engine, syncDocumentID == review.documentID, !slicing, !loading,
              !writingPrinterSettings else { throw SyncApplyError.projectChanged }
        switch decision {
        case .printer:
            printerReview = nil
            area = .printer
        case .settings:
            printerReview = nil
            area = .settings
        case .mapFilaments:
            if review.purpose == .slice || review.purpose == .send { resumeSlicing = true } else { area = .printer }
            pendingPrinterAction = .filaments
            printerReview = nil
        case .keepProject:
            if [.slice, .export, .send].contains(review.purpose) {
                guard review.sameSetup(as: printerSync.selected) else { throw PrinterSyncIssue.changedReading }
                acceptedReview = review
            }
            pendingPrinterAction = review.purpose
            printerReview = nil
        case .applyBed:
            guard printerSync.selected?.id == review.printer.id,
                  let bed = review.printer.bed, printerSync.selected?.bed == bed else {
                throw PrinterSyncIssue.changedReading
            }
            writingPrinterSettings = true
            defer { writingPrinterSettings = false }
            let updated = try await engine.applyInstalledBed(bed.value, expected: review.project)
            updateAfterPrinterSync(updated)
            recheckSlice = review.purpose == .slice || review.purpose == .send
            printerReview = nil
        case .adoptFilaments(let rows):
            guard review.sameSetup(as: printerSync.selected) else { throw PrinterSyncIssue.changedReading }
            writingPrinterSettings = true
            defer { writingPrinterSettings = false }
            do {
                let updated = try await engine.applyPrinterFilaments(rows, expected: review.project,
                    fillingEmptyProject: review.fillingEmptyProject)
                updateAfterPrinterSync(updated)
                recheckSlice = resumeSlicing
                printerReview = nil
            } catch {
                if let updated = try? await engine.project() { updateAfterPrinterSync(updated) }
                throw error
            }
        }
    }

    private func updateAfterPrinterSync(_ updated: Project) {
        project = updated
        invalidateEditorPreview()
        settings.projectChanged()
        renderToken &+= 1
    }

    func continueAfterPrinterReview() {
        let action = pendingPrinterAction
        pendingPrinterAction = nil
        // After a fix the check runs again: it shows what is left or slices.
        let resume = recheckSlice
        recheckSlice = false
        if action != .filaments { resumeSlicing = false }
        Task {
            if resume { await startSlice() }
            if action == .slice { await startSlice(checked: true) }
            if action == .export { await exportSliced3MF(checked: true) }
            if action == .send { await startSending(checked: true) }
            if action == .filaments { _ = await needsPrinterReview(.filaments) }
        }
    }
}
#endif
