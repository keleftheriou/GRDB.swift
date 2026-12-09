// Import C SQLite functions
#if GRDBCIPHER // CocoaPods (SQLCipher subspec)
import SQLCipher
#elseif GRDBFRAMEWORK // GRDB.xcodeproj or CocoaPods (standard subspec)
import SQLite3
#elseif GRDBCUSTOMSQLITE // GRDBCustom Framework
#elseif SQLCipher
import SQLCipher
#else // Default SPM trait must be the default. It impossible to detect from Xcode.
import GRDBSQLite
#endif

import XCTest
import GRDB

class DatabasePoolTests: GRDBTestCase {
    func testJournalModeConfiguration() throws {
        do {
            // Factory default
            let config = Configuration()
            let dbPool = try makeDatabasePool(filename: "factory", configuration: config)
            let journalMode = try dbPool.read { db in
                try String.fetchOne(db, sql: "PRAGMA journal_mode")
            }
            XCTAssertEqual(journalMode, "wal")
        }
        do {
            // Explicit default
            var config = Configuration()
            config.journalMode = .default
            let dbPool = try makeDatabasePool(filename: "default", configuration: config)
            let journalMode = try dbPool.read { db in
                try String.fetchOne(db, sql: "PRAGMA journal_mode")
            }
            XCTAssertEqual(journalMode, "wal")
        }
        do {
            // Explicit wal
            var config = Configuration()
            config.journalMode = .wal
            let dbPool = try makeDatabasePool(filename: "wal", configuration: config)
            let journalMode = try dbPool.read { db in
                try String.fetchOne(db, sql: "PRAGMA journal_mode")
            }
            XCTAssertEqual(journalMode, "wal")
        }
    }
    
    func testDatabasePoolCreatesWalShm() throws {
        let dbPool = try makeDatabasePool(filename: "test")
        try withExtendedLifetime(dbPool) {
            let fm = FileManager()
            XCTAssertTrue(fm.fileExists(atPath: dbPool.path + "-wal"))
            XCTAssertTrue(fm.fileExists(atPath: dbPool.path + "-shm"))

#if SQLITE_ENABLE_SNAPSHOT && !SQLITE_DISABLE_SNAPSHOT
            // A non-empty wal file makes sure ValueObservation can use wal snapshots.
            // See <https://github.com/groue/GRDB.swift/issues/1383>
            let walURL = URL(fileURLWithPath: dbPool.path + "-wal")
            let walSize = try walURL.resourceValues(forKeys: [.fileSizeKey]).fileSize!
            XCTAssertGreaterThan(walSize, 0)
#endif
        }
    }
    
    func testDatabasePoolCreatesWalShmFromNonWalDatabase() throws {
        do {
            let dbQueue = try makeDatabaseQueue(filename: "test")
            try dbQueue.writeWithoutTransaction { db in
                try db.execute(sql: "CREATE TABLE t(a)")
            }
        }
        do {
            let dbPool = try makeDatabasePool(filename: "test")
            try withExtendedLifetime(dbPool) {
                let fm = FileManager()
                XCTAssertTrue(fm.fileExists(atPath: dbPool.path + "-wal"))
                XCTAssertTrue(fm.fileExists(atPath: dbPool.path + "-shm"))
                
#if SQLITE_ENABLE_SNAPSHOT && !SQLITE_DISABLE_SNAPSHOT
                // A non-empty wal file makes sure ValueObservation can use wal snapshots.
                // See <https://github.com/groue/GRDB.swift/issues/1383>
                let walURL = URL(fileURLWithPath: dbPool.path + "-wal")
                let walSize = try walURL.resourceValues(forKeys: [.fileSizeKey]).fileSize!
                XCTAssertGreaterThan(walSize, 0)
#endif
            }
        }
    }

    func testDatabasePoolCreatesWalShmFromTruncatedWalFile() throws {
        do {
            let dbPool = try makeDatabasePool(filename: "test")
            try dbPool.writeWithoutTransaction { db in
                try db.execute(sql: "CREATE TABLE t(a)")
                try db.checkpoint(.truncate)
            }
        }
        do {
            let dbPool = try makeDatabasePool(filename: "test")
            try withExtendedLifetime(dbPool) {
                let fm = FileManager()
                XCTAssertTrue(fm.fileExists(atPath: dbPool.path + "-wal"))
                XCTAssertTrue(fm.fileExists(atPath: dbPool.path + "-shm"))
                
#if SQLITE_ENABLE_SNAPSHOT && !SQLITE_DISABLE_SNAPSHOT
                // A non-empty wal file makes sure ValueObservation can use wal snapshots.
                // See <https://github.com/groue/GRDB.swift/issues/1383>
                let walURL = URL(fileURLWithPath: dbPool.path + "-wal")
                let walSize = try walURL.resourceValues(forKeys: [.fileSizeKey]).fileSize!
                XCTAssertGreaterThan(walSize, 0)
#endif
            }
        }
    }

    func testDatabasePoolCreatesWalShmFromIssue1383() throws {
        let url = testBundle.url(forResource: "Issue1383", withExtension: "sqlite")!
        // Delete files created by previous test runs
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent().appendingPathComponent("Issue1383.sqlite-wal"))
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent().appendingPathComponent("Issue1383.sqlite-shm"))

        let dbPool = try DatabasePool(path: url.path)
        try withExtendedLifetime(dbPool) {
            let fm = FileManager()
            XCTAssertTrue(fm.fileExists(atPath: dbPool.path + "-wal"))
            XCTAssertTrue(fm.fileExists(atPath: dbPool.path + "-shm"))
            
#if SQLITE_ENABLE_SNAPSHOT && !SQLITE_DISABLE_SNAPSHOT
            // A non-empty wal file makes sure ValueObservation can use wal snapshots.
            // See <https://github.com/groue/GRDB.swift/issues/1383>
            let walURL = URL(fileURLWithPath: dbPool.path + "-wal")
            let walSize = try walURL.resourceValues(forKeys: [.fileSizeKey]).fileSize!
            XCTAssertGreaterThan(walSize, 0)
#endif
        }
    }
    
    func testCanReadFromNewInstance() throws {
        let dbPool = try makeDatabasePool()
        try dbPool.read { _ in }
    }
    
    func testCanReadFromTruncatedWalFile() throws {
        do {
            let dbPool = try makeDatabasePool(filename: "test")
            try dbPool.writeWithoutTransaction { db in
                try db.execute(sql: "CREATE TABLE t(a)")
                try db.checkpoint(.truncate)
            }
        }
        do {
            let dbPool = try makeDatabasePool(filename: "test")
            let count = try dbPool.read(Table("t").fetchCount)
            XCTAssertEqual(count, 0)
        }
    }
    
    func testPersistentWALModeEnabled() throws {
        let path: String
        do {
            dbConfiguration.prepareDatabase { db in
                var flag: CInt = 1
                let code = withUnsafeMutablePointer(to: &flag) { flagP in
                    sqlite3_file_control(db.sqliteConnection, nil, SQLITE_FCNTL_PERSIST_WAL, flagP)
                }
                guard code == SQLITE_OK else {
                    throw DatabaseError(resultCode: ResultCode(rawValue: code))
                }
            }
            let dbPool = try makeDatabasePool()
            path = dbPool.path
        }
        let fm = FileManager()
        XCTAssertTrue(fm.fileExists(atPath: path))
        XCTAssertTrue(fm.fileExists(atPath: path + "-wal"))
        XCTAssertTrue(fm.fileExists(atPath: path + "-shm"))
    }
    
    func testPersistentWALModeDisabled() throws {
        let path: String
        do {
            dbConfiguration.prepareDatabase { db in
                var flag: CInt = 0
                let code = withUnsafeMutablePointer(to: &flag) { flagP in
                    sqlite3_file_control(db.sqliteConnection, nil, SQLITE_FCNTL_PERSIST_WAL, flagP)
                }
                guard code == SQLITE_OK else {
                    throw DatabaseError(resultCode: ResultCode(rawValue: code))
                }
            }
            let dbPool = try makeDatabasePool()
            path = dbPool.path
        }
        let fm = FileManager()
        XCTAssertTrue(fm.fileExists(atPath: path))
        XCTAssertFalse(fm.fileExists(atPath: path + "-wal"))
        XCTAssertFalse(fm.fileExists(atPath: path + "-shm"))
    }
    
    // Regression test
    func testIssue931() throws {
        dbConfiguration.prepareDatabase { db in
            var flag: CInt = 0
            let code = withUnsafeMutablePointer(to: &flag) { flagP in
                sqlite3_file_control(db.sqliteConnection, nil, SQLITE_FCNTL_PERSIST_WAL, flagP)
            }
            guard code == SQLITE_OK else {
                throw DatabaseError(resultCode: ResultCode(rawValue: code))
            }
        }
        let dbQueue = try makeDatabaseQueue()
        
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1", migrate: { _ in })
        migrator.eraseDatabaseOnSchemaChange = true
        try migrator.migrate(dbQueue)
        
        // Trigger #931: the migrator creates a temporary database and
        // calls `sqlite3_file_control` as part of the preparation function.
        try migrator.migrate(dbQueue)
    }
    
    func testNumberOfThreads_asyncUnsafeRead() throws {
#if SWIFT_PACKAGE
        // Can't access getThreadsCount() C function
        throw XCTSkip("Thread count is not available")
#else
        if getThreadsCount() < 0 {
            throw XCTSkip("Thread count is not available")
        }
        
        let pool = try makeDatabasePool()
        
        // Keep this number big, so that we have a good chance to detect
        // thread explosion.
        let numberOfConcurrentReads = 10000
        
        // Wait for all concurrent reads to end
        let group = DispatchGroup()
        
        // The maximum number of threads we could witness
        let maxThreadCountMutex: Mutex<CInt> = Mutex(0)
        for _ in (0..<numberOfConcurrentReads) {
            group.enter()
            pool.asyncUnsafeRead { result in
                if case let .failure(error) = result {
                    XCTFail("Unexpected error \(error)")
                }
                
                let threadsCount = getThreadsCount()
                maxThreadCountMutex.withLock {
                    $0 = max($0, threadsCount)
                }
                
                group.leave()
            }
        }
        group.wait()
        XCTAssert(maxThreadCountMutex.load() < 50)
#endif
    }
    
    func testNumberOfThreads_asyncRead() throws {
#if SWIFT_PACKAGE
        // Can't access getThreadsCount() C function
        throw XCTSkip("Thread count is not available")
#else
        if getThreadsCount() < 0 {
            throw XCTSkip("Thread count is not available")
        }
        
        let pool = try makeDatabasePool()
        
        // Keep this number big, so that we have a good chance to detect
        // thread explosion.
        let numberOfConcurrentReads = 10000
        
        // Wait for all concurrent reads to end
        let group = DispatchGroup()
        
        // The maximum number of threads we could witness
        let maxThreadCountMutex: Mutex<CInt> = Mutex(0)
        for _ in (0..<numberOfConcurrentReads) {
            group.enter()
            pool.asyncRead { result in
                if case let .failure(error) = result {
                    XCTFail("Unexpected error \(error)")
                }
                
                let threadsCount = getThreadsCount()
                maxThreadCountMutex.withLock {
                    $0 = max($0, threadsCount)
                }
                
                group.leave()
            }
        }
        group.wait()
        XCTAssert(maxThreadCountMutex.load() < 50)
#endif
    }
    
    // MARK: - Closing
    
    func testClose() throws {
        let dbPool = try makeDatabasePool()
        try dbPool.close()
        
        // After close, access throws SQLITE_MISUSE
        do {
            try dbPool.write { db in
                try db.execute(sql: "SELECT * FROM sqlite_master")
            }
            XCTFail("Expected Error")
        } catch DatabaseError.SQLITE_MISUSE { }
        
        do {
            try dbPool.read { db in
                _ = try Row.fetchOne(db, sql: "SELECT * FROM sqlite_master")
            }
            XCTFail("Expected Error")
        } catch DatabaseError.SQLITE_MISUSE { }
        
        // After close, closing is a noop
        try dbPool.close()
    }
    
    func testCloseAfterUse() throws {
        let dbPool = try makeDatabasePool()
        try dbPool.write { db in
            try db.execute(sql: "SELECT * FROM sqlite_master")
        }
        try dbPool.read { db in
            _ = try Row.fetchOne(db, sql: "SELECT * FROM sqlite_master")
        }
        try dbPool.close()
        
        // After close, access throws SQLITE_MISUSE
        do {
            try dbPool.write { db in
                try db.execute(sql: "SELECT * FROM sqlite_master")
            }
            XCTFail("Expected Error")
        } catch DatabaseError.SQLITE_MISUSE { }
        
        do {
            try dbPool.read { db in
                _ = try Row.fetchOne(db, sql: "SELECT * FROM sqlite_master")
            }
            XCTFail("Expected Error")
        } catch DatabaseError.SQLITE_MISUSE { }
        
        // After close, closing is a noop
        try dbPool.close()
    }
    
    func testCloseAfterCachedStatement() throws {
        let dbPool = try makeDatabasePool()
        try dbPool.write { db in
            _ = try db.cachedStatement(sql: "SELECT * FROM sqlite_master")
        }
        try dbPool.read { db in
            _ = try db.cachedStatement(sql: "SELECT * FROM sqlite_master")
        }
        try dbPool.close()
        
        // After close, access throws SQLITE_MISUSE
        do {
            try dbPool.write { db in
                try db.execute(sql: "SELECT * FROM sqlite_master")
            }
            XCTFail("Expected Error")
        } catch DatabaseError.SQLITE_MISUSE { }
        
        do {
            try dbPool.read { db in
                _ = try Row.fetchOne(db, sql: "SELECT * FROM sqlite_master")
            }
            XCTFail("Expected Error")
        } catch DatabaseError.SQLITE_MISUSE { }
        
        // After close, closing is a noop
        try dbPool.close()
    }
    
    func testCloseFailedDueToWriter() throws {
        let dbPool = try makeDatabasePool()
        let statement = try dbPool.write { db in
            try db.makeStatement(sql: "SELECT * FROM sqlite_master")
        }
        
        try withExtendedLifetime(statement) {
            do {
                try dbPool.close()
                XCTFail("Expected Error")
            } catch DatabaseError.SQLITE_BUSY { }
        }
        XCTAssert(lastSQLiteDiagnostic!.message.contains("unfinalized statement: SELECT * FROM sqlite_master"))
        
        // Database is not closed: no error
        try dbPool.write { db in
            try db.execute(sql: "SELECT * FROM sqlite_master")
        }
        try dbPool.read { db in
            try db.execute(sql: "SELECT * FROM sqlite_master")
        }
    }
    
    func testCloseFailedDueToReader() throws {
        let dbPool = try makeDatabasePool()
        let statement = try dbPool.read { db in
            try db.makeStatement(sql: "SELECT * FROM sqlite_master")
        }
        
        try withExtendedLifetime(statement) {
            do {
                try dbPool.close()
                XCTFail("Expected Error")
            } catch DatabaseError.SQLITE_BUSY { }
        }
        
        // The error message can be:
        // - unfinalized statement: SELECT * FROM sqlite_master
        // - close deferred due to unfinalized statement: "SELECT * FROM sqlite_master"
        //
        // The first comes from GRDB, and the second, depending on the SQLite
        // version, from `sqlite3_close_v2()`. Write the test so that it always pass:
        XCTAssert(lastSQLiteDiagnostic!.message.contains("unfinalized statement"))
        
        // Database is in a zombie state.
        // In the zombie state, access throws SQLITE_MISUSE
        do {
            try dbPool.write { db in
                try db.execute(sql: "SELECT * FROM sqlite_master")
            }
            XCTFail("Expected Error")
        } catch DatabaseError.SQLITE_MISUSE { }
        
        do {
            try dbPool.read { db in
                _ = try Row.fetchOne(db, sql: "SELECT * FROM sqlite_master")
            }
            XCTFail("Expected Error")
        } catch DatabaseError.SQLITE_MISUSE { }
        
        // In the zombie state, closing is a noop
        try dbPool.close()
    }
    
    // Regression test for <https://github.com/groue/GRDB.swift/issues/1612>
    func test_releaseMemory_after_close() throws {
        let dbPool = try makeDatabasePool()
        try dbPool.read { _ in } // Create a reader
        try dbPool.close()
        dbPool.releaseMemory()
    }
    
    // Run with the Thread Sanitizer.
    func testConcurrentReadsAndClose() throws {
        for _ in 0..<20 {
            let dbPool = try makeDatabasePool()
            let started = DispatchSemaphore(value: 0)
            let group = DispatchGroup()
            for _ in 0..<2 {
                DispatchQueue.global().async(group: group) {
                    started.signal()
                    // Read until the database is closed
                    do {
                        while true {
                            try dbPool.read { _ in }
                        }
                    } catch DatabaseError.SQLITE_MISUSE {
                    } catch {
                        XCTFail("Unexpected error: \(error)")
                    }
                }
            }
            started.wait()
            started.wait()
            try dbPool.close()
            group.wait()
        }
    }
    
    func testConcurrentAsyncAwaitReadsAndClose() async throws {
        for _ in 0..<20 {
            let dbPool = try makeDatabasePool()
            try await withThrowingTaskGroup(of: Void.self) { group in
                let started = DispatchSemaphore(value: 0)
                for _ in 0..<2 {
                    group.addTask {
                        started.signal()
                        do {
                            while true {
                                try await dbPool.read { _ in }
                            }
                        } catch DatabaseError.SQLITE_MISUSE {
                        }
                    }
                }
                started.wait()
                started.wait()
                try dbPool.close()
                try await group.waitForAll()
            }
        }
    }
    
    func testAsyncReadScheduledBeforeCloseDoesNotOpenConnectionAfterClose() throws {
        struct OpeningError: Error { }
        let failsOpening = Mutex(false)
        let openedCount = Mutex(0)
        dbConfiguration.prepareDatabase { _ in
            if failsOpening.load() { throw OpeningError() }
            openedCount.increment()
        }
        let dbPool = try makeDatabasePool()
        
        // Hold the queue where asynchronous reads wait for a connection:
        // a read that can't open its connection is notified there.
        failsOpening.store(true)
        let holding = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        dbPool.asyncRead { dbResult in
            holding.signal()
            switch dbResult {
            case .success:
                XCTFail("Expected OpeningError")
            case .failure(let error):
                XCTAssertTrue(error is OpeningError)
                resume.wait()
            }
        }
        holding.wait()
        failsOpening.store(false)
        
        // This read is scheduled before close(), and runs after.
        let result = Mutex<Result<Int?, Error>?>(nil)
        let done = DispatchSemaphore(value: 0)
        dbPool.asyncRead { dbResult in
            result.store(Result { try Int.fetchOne(dbResult.get(), sql: "SELECT 1") })
            done.signal()
        }
        
        let closeResult = Result { try dbPool.close() }
        let openedCountAtClose = openedCount.load()
        resume.signal()
        done.wait()
        
        try closeResult.get()
        XCTAssertEqual(openedCount.load(), openedCountAtClose)
        XCTAssertThrowsError(try XCTUnwrap(result.load()).get()) { error in
            XCTAssertEqual((error as? DatabaseError)?.resultCode, .SQLITE_MISUSE)
        }
    }
    
    func testAsyncReadAfterCloseIsAsynchronous() throws {
        let dbPool = try makeDatabasePool()
        try dbPool.close()
        
        let callerKey = DispatchSpecificKey<Bool>()
        let callerQueue = DispatchQueue(label: "testAsyncReadAfterCloseIsAsynchronous")
        callerQueue.setSpecific(key: callerKey, value: true)
        
        let ranOnCallerQueue = Mutex<Bool?>(nil)
        let result = Mutex<Result<Void, Error>?>(nil)
        let done = DispatchSemaphore(value: 0)
        callerQueue.sync {
            dbPool.asyncRead { dbResult in
                ranOnCallerQueue.store(DispatchQueue.getSpecific(key: callerKey) != nil)
                result.store(dbResult.map { _ in })
                done.signal()
            }
        }
        done.wait()
        
        XCTAssertEqual(ranOnCallerQueue.load(), false)
        XCTAssertThrowsError(try XCTUnwrap(result.load()).get()) { error in
            XCTAssertEqual((error as? DatabaseError)?.resultCode, .SQLITE_MISUSE)
        }
    }
    
    func testAsyncBarrierWriteAfterCloseIsAsynchronous() throws {
        let dbPool = try makeDatabasePool()
        try dbPool.close()
        
        let callerKey = DispatchSpecificKey<Bool>()
        let callerQueue = DispatchQueue(label: "testAsyncBarrierWriteAfterCloseIsAsynchronous")
        callerQueue.setSpecific(key: callerKey, value: true)
        
        let ranOnCallerQueue = Mutex<Bool?>(nil)
        let result = Mutex<Result<Void, Error>?>(nil)
        let done = DispatchSemaphore(value: 0)
        callerQueue.sync {
            dbPool.asyncBarrierWriteWithoutTransaction { dbResult in
                ranOnCallerQueue.store(DispatchQueue.getSpecific(key: callerKey) != nil)
                // Re-entering the pool from the failure callback must not deadlock.
                do {
                    try dbPool.close()
                } catch {
                    XCTFail("Unexpected error: \(error)")
                }
                do {
                    try dbPool.read { _ in }
                    XCTFail("Expected SQLITE_MISUSE")
                } catch DatabaseError.SQLITE_MISUSE {
                } catch {
                    XCTFail("Unexpected error: \(error)")
                }
                result.store(dbResult.map { _ in })
                done.signal()
            }
        }
        done.wait()
        
        XCTAssertEqual(ranOnCallerQueue.load(), false)
        XCTAssertThrowsError(try XCTUnwrap(result.load()).get()) { error in
            XCTAssertEqual((error as? DatabaseError)?.resultCode, .SQLITE_MISUSE)
        }
    }
    
    func testBarrierWriteAfterCloseFails() throws {
        let dbPool = try makeDatabasePool()
        try dbPool.close()
        
        XCTAssertThrowsError(try dbPool.barrierWriteWithoutTransaction { _ in }) { error in
            XCTAssertEqual((error as? DatabaseError)?.resultCode, .SQLITE_MISUSE)
        }
    }
    
    func testAsyncAwaitBarrierWriteAfterCloseFails() async throws {
        let dbPool = try makeDatabasePool()
        try dbPool.close()
        
        do {
            try await dbPool.barrierWriteWithoutTransaction { _ in }
            XCTFail("Expected SQLITE_MISUSE")
        } catch DatabaseError.SQLITE_MISUSE {
        }
    }
    
    // Run with the Thread Sanitizer.
    func testConcurrentBarrierWritesAndClose() throws {
        for _ in 0..<20 {
            let dbPool = try makeDatabasePool()
            let started = DispatchSemaphore(value: 0)
            let group = DispatchGroup()
            for _ in 0..<2 {
                DispatchQueue.global().async(group: group) {
                    started.signal()
                    do {
                        while true {
                            try dbPool.barrierWriteWithoutTransaction { db in
                                try db.execute(sql: "SELECT 1")
                            }
                        }
                    } catch DatabaseError.SQLITE_MISUSE {
                    } catch {
                        XCTFail("Unexpected error: \(error)")
                    }
                }
            }
            started.wait()
            started.wait()
            try dbPool.close()
            group.wait()
        }
    }
    
    func testDeinitDuringReaderPrepareDoesNotDeadlock() throws {
        let inReaderPrepare = DispatchSemaphore(value: 0)
        let resumeReaderPrepare = DispatchSemaphore(value: 0)
        dbConfiguration.prepareDatabase { db in
            if db.configuration.readonly {
                inReaderPrepare.signal()
                resumeReaderPrepare.wait()
            }
        }
        
        let readDone = DispatchSemaphore(value: 0)
        let readResult = Mutex<Result<Int?, Error>?>(nil)
        var dbPool: DatabasePool? = try makeDatabasePool()
        dbPool!.asyncRead { dbResult in
            readResult.store(Result { try Int.fetchOne(dbResult.get(), sql: "SELECT 1") })
            readDone.signal()
        }
        
        inReaderPrepare.wait()
        // Drop the last reference to DatabasePool while the reader is inside prepareDatabase.
        dbPool = nil
        resumeReaderPrepare.signal()
        readDone.wait()
        
        XCTAssertEqual(try XCTUnwrap(readResult.load()).get(), 1)
    }
    
    func testConcurrentCloseFailedDueToReader() throws {
        for _ in 0..<10 {
            let dbPool = try makeDatabasePool()
            let statement = try dbPool.read { db in
                try db.makeStatement(sql: "SELECT * FROM sqlite_master")
            }
            
            withExtendedLifetime(statement) {
                let inRead = DispatchSemaphore(value: 0)
                let releaseRead = DispatchSemaphore(value: 0)
                let readGroup = DispatchGroup()
                DispatchQueue.global().async(group: readGroup) {
                    try? dbPool.read { _ in
                        inRead.signal()
                        releaseRead.wait()
                    }
                }
                inRead.wait()
                
                let closeErrors = Mutex<[Error]>([])
                let closeGroup = DispatchGroup()
                let closeStarted = DispatchSemaphore(value: 0)
                for _ in 0..<2 {
                    DispatchQueue.global().async(group: closeGroup) {
                        closeStarted.signal()
                        do {
                            try dbPool.close()
                        } catch {
                            closeErrors.withLock { $0.append(error) }
                        }
                    }
                }
                closeStarted.wait()
                closeStarted.wait()
                releaseRead.signal()
                closeGroup.wait()
                readGroup.wait()
                
                let errors = closeErrors.load()
                XCTAssertEqual(errors.count, 1)
                XCTAssertEqual((errors.first as? DatabaseError)?.resultCode, .SQLITE_BUSY)
            }
        }
    }
}
