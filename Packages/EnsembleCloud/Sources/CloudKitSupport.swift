import CloudKit
import Foundation

/// Record helpers shared by the settings and listening zones.
enum CloudKitSupport {
    /// The part of a record the server owns (change tag and the like), so a later save updates it.
    static func systemFields(of record: CKRecord) -> Data {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: coder)
        coder.finishEncoding()
        return coder.encodedData
    }

    static func record(fromSystemFields data: Data) -> CKRecord? {
        guard let coder = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        coder.requiresSecureCoding = true
        defer { coder.finishDecoding() }
        return CKRecord(coder: coder)
    }

    /// An error as its code only, so a log line never carries account or record details.
    static func describe(_ error: Error) -> String {
        let error = error as NSError
        return error.domain == CKErrorDomain ? "CKError \(error.code)" : "error \(error.code)"
    }

    static func code(for error: Error) -> CKError.Code? {
        let error = error as NSError
        guard error.domain == CKErrorDomain else { return nil }
        return CKError.Code(rawValue: error.code)
    }
}

extension CKSyncEngine.PendingRecordZoneChange {
    var recordID: CKRecord.ID {
        switch self {
        case .saveRecord(let id), .deleteRecord(let id): return id
        @unknown default: return CKRecord.ID(recordName: "unknown")
        }
    }
}
