//! One Overnight at a time. Two copies would each start a root helper on the
//! same control files, and the second helper would take the first one's hold
//! for the Mac's own setting. Open at login and a relaunch by macOS have
//! started two copies a second apart, so this uses a lock the kernel hands
//! out atomically and drops when the process ends, however it ends.

use std::{
    fs::{self, File},
    io,
    os::fd::AsRawFd,
    path::Path,
    thread,
    time::{Duration, Instant},
};

/// An update restarts the app by starting the new copy just before the old
/// one exits, so the new copy waits this long for the lock before giving up.
const WAIT: Duration = Duration::from_secs(5);

/// Takes the lock in `dir`, waiting up to `WAIT` for another copy to exit.
/// `None` means another Overnight is running; keep the file for as long as
/// this one runs. A lock that can't be set up at all doesn't stop the app.
pub fn claim(dir: &Path) -> Option<Option<File>> {
    claim_within(dir, WAIT)
}

fn claim_within(dir: &Path, wait: Duration) -> Option<Option<File>> {
    let file = match fs::create_dir_all(dir).and_then(|_| File::options().create(true).append(true).open(dir.join("instance.lock"))) {
        Ok(f) => f,
        Err(_) => return Some(None),
    };
    let started = Instant::now();
    loop {
        // SAFETY: flock on a descriptor this function owns.
        if unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } == 0 {
            return Some(Some(file));
        }
        if io::Error::last_os_error().raw_os_error() != Some(libc::EWOULDBLOCK) {
            return Some(None);
        }
        if started.elapsed() >= wait {
            return None;
        }
        thread::sleep(Duration::from_millis(100));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn second_copy_is_refused_until_the_first_lets_go() {
        let dir = std::env::temp_dir().join(format!("overnight-lock-{}", std::process::id()));
        let first = claim_within(&dir, Duration::ZERO).expect("first copy runs");
        assert!(first.is_some(), "first copy holds the lock");
        // flock locks belong to the open file, so a second open in this
        // process conflicts just as another process would.
        assert!(claim_within(&dir, Duration::from_millis(250)).is_none(), "second copy refused");
        drop(first);
        assert!(claim_within(&dir, Duration::ZERO).is_some(), "runs once the first is gone");
        fs::remove_dir_all(&dir).unwrap();
    }
}
