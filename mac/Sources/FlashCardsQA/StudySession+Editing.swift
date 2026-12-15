import FlashCardsCore
import Foundation

/// A change to the workbook from the question list or the main page.
enum EditOp: Sendable {
    case update(Card, question: String, answer: String)
    /// `at`: the Excel row to insert at (rows below move down); nil adds at the end.
    case add(sheet: SheetInfo, question: String, answer: String, at: Int?)
    /// Moves rows of one sheet: the content of `rows[i]` goes to the i-th smallest row.
    case reorder(sheetPath: String, rows: [Int])
    case delete(Card)
    case addDivider(sheet: SheetInfo, title: String, at: Int?)
    case renameDivider(SectionDivider, sheet: SheetInfo, title: String)
    case deleteDivider(SectionDivider, sheet: SheetInfo)
    case addCategory(name: String)
}

/// One row of a category's question list: a question or a section divider.
enum ListItem: Identifiable, Hashable {
    case card(Card)
    case divider(SectionDivider)

    var id: String {
        switch self {
        case .card(let c): return c.key
        case .divider(let d): return d.id
        }
    }

    var excelRow: Int {
        switch self {
        case .card(let c): return c.excelRow
        case .divider(let d): return d.excelRow
        }
    }
}

extension StudySession {
    var canEdit: Bool { sourceURL?.pathExtension.lowercased() == "xlsx" }
    var backupFolder: URL { progress.fileURL.deletingLastPathComponent().appendingPathComponent("backups", isDirectory: true) }
    var isWaitingForExcel: Bool { pendingEdit != nil }

    /// Whether another card already has this question (questions must be unique).
    func isDuplicate(_ question: String, excluding card: Card? = nil) -> Bool {
        let key = CardKey.make(question)
        return cards.contains { $0.key == key && $0.id != card?.id }
    }

    func cardsInSheet(of topic: String) -> [Card] { cards.filter { $0.topic == topic } }

    func sheetInfo(for topic: String) -> SheetInfo? { sheetInfos.first { $0.name == topic } }

    /// Questions and dividers of a category, in workbook order.
    func listItems(of topic: String) -> [ListItem] {
        (cards.filter { $0.topic == topic }.map(ListItem.card) + dividers.filter { $0.sheet == topic }.map(ListItem.divider))
            .sorted { $0.excelRow < $1.excelRow }
    }

    /// Saves one change to the workbook, reloads it, and updates the study plan.
    @discardableResult
    func save(_ op: EditOp) async -> Bool {
        guard let url = sourceURL, canEdit else {
            setEditStatus("This workbook can't be edited from the app (only .xlsx files can).", error: true)
            return false
        }
        if let pending = pendingEdit {
            // While waiting for Excel, only newer text for the same card replaces the queued save.
            if case .update(let a, _, _) = pending, case .update(let b, _, _) = op, a.id == b.id {
                pendingEdit = op
            } else {
                setEditStatus("\(url.lastPathComponent) is open in Excel. Close it there first; your earlier change is waiting to be saved.", error: true)
            }
            return false
        }
        setEditStatus("Saving…")
        let backups = backupFolder
        do {
            try await Task.detached { try Self.write(op, to: url, backups: backups) }.value
            if case .update(let card, let question, _) = op {
                progress.data.renameCard(from: card.key, to: CardKey.make(question))
            }
            await reloadAfterEdit(url)
            if case .addCategory(let name) = op {
                let created = categories.first { $0.caseInsensitiveCompare(name.trimmingCharacters(in: .whitespaces)) == .orderedSame }
                newlyCreatedCategory = created
                if let created { setFilter(created) }
            }
            setEditStatus("Saved to \(url.lastPathComponent) ✓")
            return true
        } catch let error as WorkbookWriterError {
            if case .locked = error {
                pendingEdit = op
                startRetry(url)
            }
            setEditStatus(error.localizedDescription, error: true)
            return false
        } catch {
            setEditStatus("Couldn't save: \(error.localizedDescription)", error: true)
            return false
        }
    }

    nonisolated static func write(_ op: EditOp, to url: URL, backups: URL) throws {
        switch op {
        case .update(let card, let q, let a):
            guard let sheet = card.sheetPath else { throw WorkbookWriterError.sheetNotFound(card.sourceSheet) }
            try WorkbookWriter.setCells(url, sheetPath: sheet, row: card.excelRow,
                                        cells: [card.questionColumn: q, card.answerColumn: a], backupFolder: backups)
        case .add(let sheet, let q, let a, let row):
            guard let path = sheet.path else { throw WorkbookWriterError.sheetNotFound(sheet.name) }
            let cells = [sheet.questionColumn: q, sheet.answerColumn: a]
            if let row {
                try WorkbookWriter.insertRow(url, sheetPath: path, at: row, cells: cells, backupFolder: backups)
            } else {
                try WorkbookWriter.appendRow(url, sheetPath: path, cells: cells, backupFolder: backups)
            }
        case .reorder(let path, let rows):
            try WorkbookWriter.reorderRows(url, sheetPath: path, order: rows, backupFolder: backups)
        case .delete(let card):
            guard let sheet = card.sheetPath else { throw WorkbookWriterError.sheetNotFound(card.sourceSheet) }
            try WorkbookWriter.deleteRow(url, sheetPath: sheet, row: card.excelRow, backupFolder: backups)
        case .addDivider(let sheet, let title, let row):
            guard let path = sheet.path else { throw WorkbookWriterError.sheetNotFound(sheet.name) }
            let cells = [sheet.questionColumn: SectionDivider.cellText(title)]
            if let row {
                try WorkbookWriter.insertRow(url, sheetPath: path, at: row, cells: cells, backupFolder: backups)
            } else {
                try WorkbookWriter.appendRow(url, sheetPath: path, cells: cells, backupFolder: backups)
            }
        case .renameDivider(let divider, let sheet, let title):
            guard let path = sheet.path else { throw WorkbookWriterError.sheetNotFound(sheet.name) }
            try WorkbookWriter.setCells(url, sheetPath: path, row: divider.excelRow,
                                        cells: [sheet.questionColumn: SectionDivider.cellText(title)], backupFolder: backups)
        case .deleteDivider(let divider, let sheet):
            guard let path = sheet.path else { throw WorkbookWriterError.sheetNotFound(sheet.name) }
            try WorkbookWriter.deleteRow(url, sheetPath: path, row: divider.excelRow, backupFolder: backups)
        case .addCategory(let name):
            try WorkbookWriter.addSheet(url, name: name, backupFolder: backups)
        }
    }

    /// Re-reads the workbook after a save, keeping the selected category and screen.
    func reloadAfterEdit(_ url: URL) async {
        guard let loaded = try? await Task.detached(operation: { try WorkbookLoader.load(url: url) }).value else { return }
        cards = loaded.result.cards
        // Keep an open Study/Practice deck showing the edited text.
        deck = deck.map { old in cards.first { $0.id == old.id } ?? old }
        dividers = loaded.result.dividers
        sheetInfos = loaded.result.sheets
        categories = loaded.result.loadedSheets
        if topic != "All" && !categories.contains(topic) { topic = "All" }
        rangeTo = String(max(1, count(for: topic)))
        onPlanChanged?()
    }

    /// Retries the waiting save every 10 seconds until Excel closes the file.
    private func startRetry(_ url: URL) {
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard let self, let op = self.pendingEdit else { return }
                if WorkbookWriter.isLocked(url) { continue }
                self.pendingEdit = nil
                await self.save(op)
                return
            }
        }
    }

    func setEditStatus(_ text: String, error: Bool = false) {
        editStatus = text
        editStatusIsError = error
    }
}
