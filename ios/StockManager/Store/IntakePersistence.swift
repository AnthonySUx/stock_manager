import UIKit

/// 会话文件只保存图片 ID，JPEG 单独写入。
struct IntakePersistence {
    let directory: URL

    static var applicationSupport: Self {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return Self(directory: root.appendingPathComponent("AIIntake", isDirectory: true))
    }

    private var file: URL { directory.appendingPathComponent("session.json") }

    private func photoFile(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString).appendingPathExtension("jpg")
    }

    func save(_ session: IntakeSession, server: URL) throws {
        let files = FileManager.default
        var folder = directory
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try folder.setResourceValues(attributes)

        for photo in session.photos {
            guard let jpeg = photo.preparedJPEG else { throw CocoaError(.fileWriteUnknown) }
            let path = photoFile(photo.id)
            if !files.fileExists(atPath: path.path) {
                try jpeg.write(to: path, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
        }
        let saved = Snapshot(session, server: server)
        try JSONEncoder().encode(saved).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])

        // 先替换 JSON，再清除已消费的图片，避免旧草稿引用不存在的文件。
        let retained = Set(saved.photoIDs.map { photoFile($0).lastPathComponent })
        for path in try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            where path.pathExtension == "jpg" && !retained.contains(path.lastPathComponent) {
            try files.removeItem(at: path)
        }
    }

    func load(server: URL) -> IntakeSession? {
        do {
            let saved = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: file))
            guard saved.isValid, saved.server == server else {
                clear()
                return nil
            }
            let photos = try saved.photoIDs.map { id in
                let jpeg = try Data(contentsOf: photoFile(id))
                guard let image = UIImage(data: jpeg) else { throw CocoaError(.fileReadCorruptFile) }
                return IntakePhoto(id: id, image: image, preparedJPEG: jpeg)
            }
            let session = IntakeSession(id: saved.id)
            session.draft = saved.draft
            session.candidates = saved.candidates
            session.text = saved.text
            session.addPhotos(photos)
            session.phase = saved.phase
            session.state = saved.state
            session.updatedAt = saved.updatedAt
            session.round = saved.round
            session.interruptedRound = saved.interruptedRound
            session.activeJobID = saved.activeJobID
            session.jobs = saved.jobs
            session.needsRecoveryProbe = saved.activeJobID != nil
            session.updateStepProgress()
            return session
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            // 设备尚未首次解锁时，保留原文件等下一次读取。
            return nil
        } catch {
            clear()
            return nil
        }
    }

    func clear() {
        try? FileManager.default.removeItem(at: directory)
    }

    private struct Snapshot: Codable {
        let version: Int
        let id: UUID
        let server: URL
        let text: String
        let photoIDs: [UUID]
        let draft: IntakeDraftBook
        let candidates: [AICandidate]
        let phase: AIIntakeView.Phase
        let state: AITaskState
        let updatedAt: Date
        let round: IntakeParseRound?
        let interruptedRound: IntakeParseRound?
        let jobs: [IntakeJobRecord]
        let activeJobID: UUID?

        init(_ session: IntakeSession, server: URL) {
            version = 1
            id = session.id
            self.server = server
            text = session.text
            photoIDs = session.photos.map(\.id)
            draft = session.draft
            candidates = session.candidates
            phase = session.phase
            state = session.state
            updatedAt = session.updatedAt
            round = session.round
            interruptedRound = session.interruptedRound
            jobs = session.jobs
            activeJobID = session.activeJobID
        }

        var isValid: Bool {
            guard version == 1, photoIDs.count <= IntakeSession.photoLimit,
                  Set(photoIDs).count == photoIDs.count,
                  round?.isValid != false, interruptedRound?.isValid != false,
                  (round != nil) == state.isRunning, (phase == .parsing) == state.isRunning
            else { return false }
            if let activeJobID {
                guard let round else { return false }
                return jobs.contains { $0.id == activeJobID && $0.roundID == round.id && $0.stepNumber == round.nextIndex + 1 }
            }
            return true
        }
    }
}
