import ApplicationCore
import CoreContracts
import CoreGraphics
import Domain
import Foundation
import ImageIO
import LocalData
import Testing
import UniformTypeIdentifiers
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreResourceWorkspaceTests {
    @Test func completeImportAndUpdateCommandsPublishRealObjectsAndPreserveExactVersions() async throws {
        let f = try CoreResourceWorkspaceFixture(); defer { f.close() }
        let first = try f.file("first.txt", Data("first owned bytes".utf8))
        let command = "/resource import --source \"\(first.path)\" --name \"Resource\" --notes \"own notes\""
        #expect(!f.command(command))
        #expect(f.task.session.commandDraft == command)
        await f.workspace.resourceWork?.value
        let old = try f.resources.readTarget(.name("Resource"))
        #expect(f.task.session.commandDraft.isEmpty)
        #expect(f.resources.items.count == 1 && old.metadata.notes == "own notes")
        let replacement = try f.file("second.txt", Data("second owned bytes".utf8))
        #expect(!f.command("/resource update \"Resource\" --source \"\(replacement.path)\" --name \"Renamed\" --notes \"new notes\""))
        await f.workspace.resourceWork?.value
        let current = try f.resources.readTarget(.name("Renamed"))
        #expect(current.metadata.reference.object == old.metadata.reference.object)
        #expect(current.content.reference != old.content.reference)
        #expect(!f.command("/resource open \"Renamed\" --version \(old.content.reference.contentRevision.rawValue.uuidString)"))
        await f.workspace.resourcePreviewWork?.value
        #expect(f.workspace.resourcePreview?.read?.bytes == Data("first owned bytes".utf8))
        #expect(f.workspace.resourcePreview?.read?.content.reference == old.content.reference)
        #expect(!f.command("/content open \"Renamed\" --owner resource"))
        await f.workspace.resourcePreviewWork?.value
        #expect(f.workspace.resourcePreview?.read?.bytes == Data("second owned bytes".utf8))
        #expect(f.task.session.commandDraft.isEmpty)
    }

    @Test func pickerAndCompleteCommandsReferenceOneResourceFromBothRealConsumersWithoutCopying() async throws {
        let f = try CoreResourceWorkspaceFixture(); defer { f.close() }
        let file = try f.file("source.txt", Data("same source bytes".utf8))
        let resource = try await f.importFile(file, name: "Shared")
        let independent = try await f.importFile(file, name: "Independent")
        #expect(resource.metadata.reference.object != independent.metadata.reference.object)
        #expect(resource.content.digest == independent.content.digest)
        let task = try f.task.seed("Task")
        #expect(f.command("/record create --title \"Record\""))
        let record = try f.records.readTarget(.name("Record"))
        #expect(f.command("/content reference-add \"Task\" --owner task --to \"Shared\" --to-owner resource"))
        #expect(f.records.open(record.metadata.reference.object))
        let editor = try #require(f.records.activeDraft?.document)
        f.workspace.referencePicker = .init(editorID: editor.id, replacing: nil)
        f.workspace.chooseReference(resource.metadata.reference.object, fixed: true)
        #expect(f.workspace.referencePicker == nil && editor.isDirty)
        #expect(f.records.save(try #require(f.records.activeDraft)))
        let incoming = try f.task.store.readBacklinks(to: resource.metadata.reference.object)
        #expect(incoming.count == 2)
        #expect(Set(incoming.map(\.source.owner)) == [task.definition.reference.object, record.metadata.reference.object])
        let savedRecord = try f.records.readTarget(.name("Record"))
        let block = try #require(savedRecord.document.blocks.last)
        guard case .reference(_, let relation) = block.content else { Issue.record("missing resource relation"); return }
        #expect(relation.target == .fixed(resource.content.reference))
        #expect(f.command("/content block-remove \"Record\" --owner record --block \(block.id.rawValue.uuidString)"))
        #expect(try f.task.store.readBacklinks(to: resource.metadata.reference.object).count == 1)
        #expect(try f.resources.readTarget(.reference(resource.metadata.reference.object)) == resource)
    }

    @Test func resourceNameAndNotesSearchOpenActualResourceWithoutFabricatingABody() async throws {
        let f = try CoreResourceWorkspaceFixture(); defer { f.close() }
        let resource = try await f.importFile(try f.file("not-indexed-filename.txt", Data("not-indexed-body".utf8)),
            name: "NameToken", notes: "NotesToken")
        for query in ["NameToken", "NotesToken"] {
            #expect(f.workspace.invokeSearch(.query, input: .init(text: query)))
            await f.workspace.search?.pendingOperation?.value
            let search = try #require(f.workspace.search)
            #expect(search.items.count == 1)
            let hit = try #require(search.items.first)
            #expect(hit.kind == .resource && hit.documentVersion == nil && hit.resourceVersion == resource.content.reference)
            #expect(f.workspace.invokeSearch(.open, input: .init(object: hit.object.object, source: search.source)))
            await search.pendingOperation?.value
            await f.workspace.resourcePreviewWork?.value
            #expect(f.workspace.resourcePreview?.read?.snapshot == resource)
            #expect(f.workspace.preview == nil && f.workspace.metadataPreview == nil)
            #expect(f.workspace.navigation.selectedTab == .attachments)
        }
        for query in ["not-indexed-filename", "not-indexed-body"] {
            _ = f.workspace.invokeSearch(.query, input: .init(text: query))
            await f.workspace.search?.pendingOperation?.value
            #expect(f.workspace.search?.items.isEmpty == true)
        }
    }

    @Test func dirtyDraftAndExplicitSourceBoundaryRejectWithoutLosingInputOrPublishing() async throws {
        let f = try CoreResourceWorkspaceFixture(); defer { f.close() }
        let own = try f.file("own.txt", Data("owned".utf8))
        f.resources.creator.notes = "unique draft"
        let blocked = "/resource import --source \"\(own.path)\" --name \"Blocked\""
        #expect(!f.command(blocked))
        #expect(f.task.session.commandDraft == blocked && f.resources.creator.notes == "unique draft")
        #expect(f.resources.items.isEmpty && f.workspace.resourceWork == nil)
        #expect(f.resources.discardCreator())
        let outside = f.task.root.appendingPathComponent("outside.txt"); try Data("self generated outside".utf8).write(to: outside)
        #expect(!f.command("/resource import --source \"\(outside.path)\" --name \"Outside\""))
        #expect(f.resources.items.isEmpty && !f.resources.creator.isDirty)
        let saved = try await f.importFile(own, name: "Saved")
        #expect(f.resources.open(saved.metadata.reference.object))
        f.resources.activeDraft?.notes = "unique edit"
        let edit = "/resource update \"Saved\" --notes \"replacement\""
        #expect(!f.command(edit))
        #expect(f.resources.activeDraft?.notes == "unique edit" && f.task.session.commandDraft == edit)
        #expect(try f.resources.readTarget(.name("Saved")).metadata.notes.isEmpty)
        let ids = Set(f.workspace.registry.allActions.map(\.id.rawValue))
        let lifecycleIDs = Set(CoreResourceOperation.allCases.filter(\.needsRecycling).map(\.rawValue))
        let originalIDs = Set(CoreResourceOperation.allCases.filter { !$0.needsRecycling }.map(\.rawValue))
        #expect(originalIDs.isSubset(of: ids) && lifecycleIDs.isDisjoint(with: ids))
        let capable = CoreResourceSession(port: f.task.store, library: f.task.library, commandBuffer: .init())
        let tasks = CoreTaskSession(port: f.task.store, library: f.task.library)
        let sameSource = CoreWorkspaceSession(tasks: tasks, records: f.records, objects: f.task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()), resources: capable,
            resourceSourceReader: f.workspace.resourceSourceReader)
        #expect(Set(CoreResourceOperation.allCases.map(\.rawValue)).isSubset(of: Set(sameSource.registry.allActions.map(\.id.rawValue))))
        let foreign = ObjectRef(library: .fresh(), object: saved.metadata.reference.object.object)
        #expect(!f.command("/resource open id:\(foreign.library.rawValue)/\(foreign.object.rawValue)"))
    }

    @Test func imagePDFAndUnsupportedFilePreviewsUseRealManagedBytesAndUnavailableFixedNeverFallsBack() async throws {
        let f = try CoreResourceWorkspaceFixture(); defer { f.close() }
        let image = try await f.importFile(try f.file("own.png", f.image()), name: "Image")
        _ = f.workspace.invokeResource(.open, input: .init(target: image.metadata.reference.object))
        await f.workspace.resourcePreviewWork?.value
        guard case .image = f.workspace.resourcePreview?.visual else { Issue.record("missing decoded image"); return }
        let pdf = try await f.importFile(try f.file("own.pdf", f.pdf()), name: "PDF")
        #expect(!f.command("/resource open \"PDF\" --page 2"))
        await f.workspace.resourcePreviewWork?.value
        guard case .pdf(_, let page, let count) = f.workspace.resourcePreview?.visual else { Issue.record("missing raster PDF"); return }
        #expect(page == 2 && count == 2)
        let binary = try await f.importFile(try f.file("own.bin", Data([0, 1, 2, 3])), name: "Binary")
        _ = f.workspace.invokeResource(.open, input: .init(target: binary.metadata.reference.object))
        await f.workspace.resourcePreviewWork?.value
        guard case .metadataOnly = f.workspace.resourcePreview?.visual else { Issue.record("binary executed or fabricated"); return }
        _ = f.workspace.invokeResource(.open, input: .init(reference: .fixed(.init(object: image.metadata.reference.object,
            contentRevision: pdf.content.reference.contentRevision))))
        await f.workspace.resourcePreviewWork?.value
        #expect(f.workspace.resourcePreview?.read == nil && f.workspace.resourcePreview?.visual == nil)
        #expect(f.workspace.resourcePreview?.errorKey == "resources.preview.versionUnavailable")
        guard case .resource(let opened) = try f.task.store.readContentObject(.current(image.metadata.reference.object), position: .object) else {
            Issue.record("resource fabricated as document"); return
        }
        #expect(opened.snapshot == image)
    }
    @Test(arguments: [false, true], [false, true])
    func laterResourceIntentWinsAndStaleSearchCallbackCannotCancelCurrentSearch(metadataOnly: Bool, oldSearchSource: Bool) async throws {
        let f = try CoreResourceWorkspaceFixture(); defer { f.close() }
        let resource = try await f.importFile(try f.file("slow.txt", Data("slow own file".utf8)), name: "Slow resource")
        _ = f.workspace.invokeSearch(.query, input: .init(text: "Slow resource"))
        await f.workspace.search?.pendingOperation?.value
        let search = try #require(f.workspace.search), staleSource = search.source
        let object: ObjectRef
        if metadataOnly {
            object = .init(library: f.task.library, object: .fresh())
            let definition = try TaskDefinition(reference: .init(object: object, revision: .fresh()), title: "New document", kind: .oneTime)
            try f.task.store.createTask(definition, occurrence: TaskOccurrence(definition: definition, id: .fresh(), revision: .fresh()))
        } else {
            #expect(f.command("/record create --title \"New document\""))
            object = try f.records.readTarget(.name("New document")).metadata.reference.object
        }
        _ = f.workspace.invokeSearch(.query, input: .init(text: "New document"))
        await search.pendingOperation?.value
        let newRead = f.searchPort.holdOpen(object)
        #expect(f.workspace.invokeSearch(.open, input: .init(object: object, source: search.source)))
        let current = search.pendingOperation
        try await newRead.wait()
        if oldSearchSource {
            f.workspace.startResourcePreview(.current(resource.metadata.reference.object), searchSource: staleSource)
            #expect(f.workspace.resourcePreviewWork == nil && f.workspace.resourcePreview == nil)
            newRead.release(); await current?.value
            #expect(metadataOnly ? f.workspace.metadataPreview?.object.object == object : f.workspace.preview?.object.owner.object == object)
            #expect(f.workspace.previewSearchQuery?.text == "New document")
        } else {
            let resourceRead = f.resourcePort.holdOpen(resource.metadata.reference.object)
            _ = f.workspace.invokeResource(.open, input: .init(target: resource.metadata.reference.object))
            let latest = f.workspace.resourcePreviewWork
            try await resourceRead.wait()
            newRead.release(); await current?.value
            #expect(f.workspace.preview == nil && f.workspace.metadataPreview == nil)
            resourceRead.release(); await latest?.value
            #expect(f.workspace.resourcePreview?.read?.snapshot == resource)
            #expect(f.workspace.previewSearchQuery == nil && f.workspace.navigation.selectedTab == .attachments)
        }
    }

    @Test(arguments: [false, true])
    func laterSearchIntentWinsWhenAnEarlierResourceReadArrivesLate(metadataOnly: Bool) async throws {
        let f = try CoreResourceWorkspaceFixture(); defer { f.close() }
        let resource = try await f.importFile(try f.file("older.txt", Data("older resource".utf8)), name: "Older resource")
        let target: ObjectRef
        if metadataOnly {
            target = .init(library: f.task.library, object: .fresh())
            let definition = try TaskDefinition(reference: .init(object: target, revision: .fresh()), title: "Latest target", kind: .oneTime)
            try f.task.store.createTask(definition, occurrence: TaskOccurrence(definition: definition, id: .fresh(), revision: .fresh()))
        } else {
            #expect(f.command("/record create --title \"Latest target\""))
            target = try f.records.readTarget(.name("Latest target")).metadata.reference.object
        }
        let oldRead = f.resourcePort.holdOpen(resource.metadata.reference.object)
        _ = f.workspace.invokeResource(.open, input: .init(target: resource.metadata.reference.object))
        let older = f.workspace.resourcePreviewWork
        try await oldRead.wait()
        _ = f.workspace.invokeSearch(.query, input: .init(text: "Latest target"))
        await f.workspace.search?.pendingOperation?.value
        let search = try #require(f.workspace.search)
        _ = f.workspace.invokeSearch(.open, input: .init(object: target, source: search.source))
        await search.pendingOperation?.value
        oldRead.release(); await older?.value
        #expect(metadataOnly ? f.workspace.metadataPreview?.object.object == target : f.workspace.preview?.object.owner.object == target)
        #expect(f.workspace.resourcePreview == nil && f.workspace.previewSearchQuery?.text == "Latest target")
    }

    @Test(arguments: [false, true])
    func laterDirectDocumentIntentWinsOverAnOlderSearchOpen(metadataOnly: Bool) async throws {
        let f = try CoreResourceWorkspaceFixture(); defer { f.close() }
        #expect(f.command("/record create --title \"Latest document\""))
        let latest = try f.records.readTarget(.name("Latest document")).metadata.reference.object
        let older: ObjectRef
        if metadataOnly {
            older = .init(library: f.task.library, object: .fresh())
            let definition = try TaskDefinition(reference: .init(object: older, revision: .fresh()), title: "Older target", kind: .oneTime)
            try f.task.store.createTask(definition, occurrence: TaskOccurrence(definition: definition, id: .fresh(), revision: .fresh()))
        } else {
            #expect(f.command("/record create --title \"Older target\""))
            older = try f.records.readTarget(.name("Older target")).metadata.reference.object
        }
        _ = f.workspace.invokeSearch(.query, input: .init(text: "Older target"))
        await f.workspace.search?.pendingOperation?.value
        let search = try #require(f.workspace.search)
        let barrier = f.searchPort.holdOpen(older)
        _ = f.workspace.invokeSearch(.open, input: .init(object: older, source: search.source))
        let previous = search.pendingOperation
        try await barrier.wait()
        #expect(f.workspace.open(.current(latest), position: .object))
        #expect(f.workspace.preview?.object.owner.object == latest)
        barrier.release(); await previous?.value
        #expect(f.workspace.preview?.object.owner.object == latest && f.workspace.metadataPreview == nil)
        #expect(f.workspace.navigation.selectedTab == .diary && f.workspace.previewSearchQuery == nil)
    }

    @Test func actionFreezesBothCreatorAndEditorBeforeReturningToTheCaller() async throws {
        let f = try CoreResourceWorkspaceFixture(); defer { f.close() }
        let first = try f.file("before.txt", Data("before bytes".utf8))
        let second = try f.file("after.txt", Data("after bytes".utf8))
        let command = "/resource import --source \"\(first.path)\" --name \"Submitted\" --notes \"before\""
        #expect(!f.command(command))
        f.resources.creator.name = "Later creator"
        f.resources.creator.notes = "later notes"
        f.resources.creator.source = CoreResourceImportSource(try CoreResourceSourceReader(root: f.sourceRoot).open(second))
        #expect(!f.workspace.invokeResource(.draftSave))
        await f.workspace.resourceWork?.value
        let saved = try f.resources.readTarget(.name("Submitted"))
        #expect(saved.metadata.notes == "before" && saved.content.filename == "before.txt")
        #expect(f.resources.items.count == 1 && f.resources.creator.name == "Later creator" && f.resources.creator.notes == "later notes")
        #expect(f.resources.creator.source?.filename == "after.txt")
        #expect(f.resources.open(saved.metadata.reference.object))
        let draft = try #require(f.resources.activeDraft)
        draft.name = "Submitted edit"; draft.notes = "edit before"
        draft.source = CoreResourceImportSource(try CoreResourceSourceReader(root: f.sourceRoot).open(first))
        #expect(!f.workspace.invokeResource(.draftSave, input: .init(target: saved.metadata.reference.object)))
        draft.name = "Later edit"; draft.notes = "edit after"
        draft.source = CoreResourceImportSource(try CoreResourceSourceReader(root: f.sourceRoot).open(second))
        #expect(!f.workspace.invokeResource(.draftSave, input: .init(target: saved.metadata.reference.object)))
        await f.workspace.resourceWork?.value
        let edited = try f.resources.readTarget(.name("Submitted edit"))
        #expect(edited.metadata.notes == "edit before" && edited.content.filename == "before.txt")
        #expect(draft.name == "Later edit" && draft.notes == "edit after" && draft.source?.filename == "after.txt" && draft.isDirty)
    }

    @Test func PDFPageActionAndCompletePageCommandPreserveSearchReturnOrigin() async throws {
        let f = try CoreResourceWorkspaceFixture(); defer { f.close() }
        let pdf = try await f.importFile(try f.file("search.pdf", f.pdf()), name: "Search PDF")
        for commandPage in [false, true] {
            _ = f.workspace.invokeSearch(.query, input: .init(text: "Search PDF"))
            await f.workspace.search?.pendingOperation?.value
            let search = try #require(f.workspace.search)
            _ = f.workspace.invokeSearch(.open, input: .init(object: pdf.metadata.reference.object, source: search.source))
            await search.pendingOperation?.value; await f.workspace.resourcePreviewWork?.value
            let previousPreview = try #require(f.workspace.resourcePreview)
            if commandPage { #expect(!f.command("/resource open \"Search PDF\" --page 2")) }
            else {
                _ = f.workspace.invokeResource(.open, input: .init(reference: .fixed(pdf.content.reference), page: 2,
                    previewID: previousPreview.id))
            }
            await f.workspace.resourcePreviewWork?.value
            let currentPreview = try #require(f.workspace.resourcePreview)
            #expect(!f.workspace.invokeResource(.open, input: .init(reference: .fixed(pdf.content.reference), page: 1,
                previewID: previousPreview.id)))
            #expect(f.workspace.resourcePreview?.id == currentPreview.id && f.workspace.resourcePreviewWork == nil)
            #expect(f.workspace.resourcePreview?.page == 2)
            #expect(f.workspace.previewSearchQuery?.text == "Search PDF")
            #expect(f.command("/content close"))
            #expect(f.task.session.commandDraft == "Search PDF" && search.isPresented && !f.workspace.hasPreview)
        }
    }

}

@MainActor final class CoreResourceWorkspaceFixture {
    let task: CoreTaskSessionFixture
    let records: CoreRecordSession
    let resources: CoreResourceSession
    let resourcePort: CoreResourceWorkspacePort
    let searchPort: CoreSearchBarrierPort
    let workspace: CoreWorkspaceSession
    let ocr: CoreOCRSession?
    let sourceRoot: URL
    init(ocr enabled: Bool = false, ocrPort: ((TemporaryTaskStore) -> any OCRPersistencePort)? = nil,
         ocrResources: ((TemporaryTaskStore) -> any ResourcePersistencePort)? = nil,
         outputRecords: ((TemporaryTaskStore) -> any RecordPersistencePort)? = nil,
         outputTasks: ((TemporaryTaskStore) -> any TaskAggregatePersistencePort)? = nil) throws {
        task = try CoreTaskSessionFixture()
        let tasks = outputTasks == nil ? task.session :
            CoreTaskSession(port: task.store, library: task.library, commandBuffer: task.session.commandBuffer)
        sourceRoot = task.root.appendingPathComponent("ResourceSources")
        try FileManager.default.createDirectory(at: sourceRoot, withIntermediateDirectories: false)
        records = try CoreRecordSession(port: task.store, library: task.library, commandBuffer: task.session.commandBuffer)
        searchPort = CoreSearchBarrierPort(task.store)
        resourcePort = CoreResourceWorkspacePort(task.store)
        resources = CoreResourceSession(port: resourcePort, library: task.library, commandBuffer: task.session.commandBuffer)
        ocr = enabled ? CoreOCRSession(port: ocrPort?(task.store) ?? task.store, resources: ocrResources?(task.store) ?? task.store,
            library: task.library, commandBuffer: task.session.commandBuffer,
            outputs: CoreOCROutputs(tasks: outputTasks?(task.store) ?? task.port, records: outputRecords?(task.store) ?? task.store)) : nil
        workspace = CoreWorkspaceSession(tasks: tasks, records: records, objects: task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()), searchPort: searchPort,
            resources: resources, resourceSourceReader: CoreResourceSourceReader(root: sourceRoot), ocr: ocr)
        workspace.navigation.selectedTab = .attachments
    }
    func command(_ source: String) -> Bool { workspace.tasks.commandDraft = source; return workspace.tasks.submitCommand() }
    func file(_ filename: String, _ bytes: Data) throws -> URL {
        let url = sourceRoot.appendingPathComponent(filename); try bytes.write(to: url, options: .withoutOverwriting); return url
    }
    func importFile(_ source: URL, name: String, notes: String = "") async throws -> ResourceSnapshot {
        #expect(!command("/resource import --source \"\(source.path)\" --name \"\(name)\" --notes \"\(notes)\""))
        await workspace.resourceWork?.value
        return try resources.readTarget(.name(name))
    }
    func close() { resourcePort.releaseAll(); searchPort.releaseAll(); workspace.search?.cancel(); workspace.dismissPreview(); task.close() }
    func image() throws -> Data {
        let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let image = try #require(context.makeImage()), data = try #require(CFDataCreateMutable(nil, 0))
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil); try #require(CGImageDestinationFinalize(destination)); return data as Data
    }
    func pdf() throws -> Data {
        let data = try #require(CFDataCreateMutable(nil, 0)), consumer = try #require(CGDataConsumer(data: data))
        var box = CGRect(x: 0, y: 0, width: 100, height: 100)
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        for index in 0..<2 {
            context.beginPDFPage(nil); context.setFillColor(CGColor(gray: CGFloat(index), alpha: 1))
            context.fill(box); context.endPDFPage()
        }
        context.closePDF(); return data as Data
    }
}

final class CoreResourceWorkspacePort: ResourcePersistencePort, @unchecked Sendable {
    private let store: TemporaryTaskStore
    private let lock = NSLock()
    private var openings: [ObjectRef: CoreSearchBarrier] = [:]
    private var versions: [ContentVersionRef: CoreSearchBarrier] = [:]
    private var barriers: [CoreSearchBarrier] = []
    private var bounded: [ContentVersionRef] = []
    var boundedVersionReads: [ContentVersionRef] { lock.withLock { bounded } }
    init(_ store: TemporaryTaskStore) { self.store = store }
    func holdOpen(_ object: ObjectRef) -> CoreSearchBarrier {
        lock.lock(); defer { lock.unlock() }
        let barrier = CoreSearchBarrier(); openings[object] = barrier; barriers.append(barrier); return barrier
    }
    func releaseAll() { lock.lock(); let values = barriers; lock.unlock(); values.forEach { $0.release() } }
    func holdVersion(_ reference: ContentVersionRef) -> CoreSearchBarrier {
        lock.lock(); defer { lock.unlock() }
        let barrier = CoreSearchBarrier(); versions[reference] = barrier; barriers.append(barrier); return barrier
    }
    func openResourceVersion(_ reference: ContentVersionRef) throws -> ResourceVersionRead {
        lock.lock(); let barrier = versions.removeValue(forKey: reference); lock.unlock()
        let value = try store.openResourceVersion(reference); barrier?.pause(); return value
    }
    func openResourceVersion(_ reference: ContentVersionRef, maximumByteCount: Int) throws -> ResourceVersionRead {
        let barrier = lock.withLock { bounded.append(reference); return versions.removeValue(forKey: reference) }
        let value = try store.openResourceVersion(reference, maximumByteCount: maximumByteCount)
        barrier?.pause(); return value
    }
    func openResource(_ reference: ContentReference) throws -> ResourceRead {
        lock.lock(); let barrier = openings.removeValue(forKey: reference.object); lock.unlock()
        let value = try store.openResource(reference); barrier?.pause(); return value
    }
    func stageResource(_ input: ResourceStageInput) throws -> ResourceContentVersion { try store.stageResource(input) }
    func stageResource(_ input: ResourceStreamStageInput) throws -> ResourceContentVersion { try store.stageResource(input) }
    func readResource(_ reference: ObjectRef) throws -> ResourceSnapshot? { try store.readResource(reference) }
    func readResourceTarget(_ lookup: ResourceTargetLookup) throws -> ResourceSnapshot { try store.readResourceTarget(lookup) }
    func listResources(limit: Int, after: ObjectID?) throws -> ResourcePage { try store.listResources(limit: limit, after: after) }
    func commitResource(_ request: LocalResourceRequest) throws -> CommitOutcome<ResourceSnapshot> { try store.commitResource(request) }
    func resolveResource(_ reference: CommitRequestRef) throws -> CommitOutcome<ResourceSnapshot>? { try store.resolveResource(reference) }
}
