import Darwin
import Foundation

/// Holds an exclusive lock on a file in the person's own folder while it lives, so that the app and the programs Claude
/// starts change shared data one after the other. Not the program itself: any user of the Mac can open that.
public final class FileLock {
    private let file: Int32

    /// Nil if the lock cannot be had within `limit`.
    public init?(_ url: URL, waiting limit: Duration = .seconds(5)) {
        file = open(url.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        // Only `deinit` closes the file: a class whose `init?` fails after this point still runs it.
        guard file >= 0 else { return nil }
        let clock = ContinuousClock(), deadline = clock.now + limit
        while flock(file, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR, clock.now < deadline else { return nil }
            usleep(20_000)
        }
    }

    deinit {
        // Closing also lets the lock go.
        if file >= 0 { close(file) }
    }
}
