//! Finds the socket of the running ydotoold, for the picker and the doctor.
//!
//! ydotool can type clip text into that socket, so it must belong to this user
//! or root: anyone can create `/tmp/.ydotool_socket`.
//!
//! What ydotool does (checked in its source, v0.1.8 to v1.0.4):
//! - 1.x talks to ydotoold over a datagram socket: `$YDOTOOL_SOCKET`, else
//!   `$XDG_RUNTIME_DIR/.ydotool_socket`, else `/tmp/.ydotool_socket` (1.0.1
//!   only knows the variable and /tmp). `ydotoold --socket-path` moves it, and
//!   the client is not told.
//! - 0.x writes to /dev/uinput itself, unless something listens on
//!   `/tmp/.ydotool_socket`. That path is fixed.

use std::ffi::{OsStr, OsString};
use std::fmt;
use std::fs;
use std::io::{self, ErrorKind};
use std::os::unix::ffi::OsStringExt;
use std::os::unix::fs::{FileTypeExt, MetadataExt};
use std::os::unix::net::UnixDatagram;
use std::path::{Path, PathBuf};
use std::process::Command;

pub const SOCKET_VAR: &str = "YDOTOOL_SOCKET";
const SOCKET_NAME: &str = ".ydotool_socket";

/// How ydotool can send keys.
#[derive(Debug, Clone, PartialEq)]
pub enum Access {
    /// ydotool 0.x, which needs no daemon.
    Direct,
    /// A ydotoold that accepts our connection.
    Socket(PathBuf),
}

impl Access {
    /// A ydotool command that uses exactly this access.
    pub fn command(&self) -> Command {
        let mut command = Command::new("ydotool");
        if let Self::Socket(path) = self {
            command.env(SOCKET_VAR, path);
        }
        command
    }
}

/// Why ydotool can't be used.
#[derive(Debug, Clone, PartialEq)]
pub enum Problem {
    NotInstalled,
    NotRunning,
    /// ydotoold runs, but not where we looked.
    NoSocket,
    Dead(PathBuf),
    Denied(PathBuf),
    /// Another user owns the socket, or could replace it.
    Untrusted(PathBuf),
    Unusable(PathBuf, String),
    /// ydotool 0.x would use this socket, and another user controls it.
    Hijacked(PathBuf),
}

impl fmt::Display for Problem {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
        match self {
            Self::NotInstalled => write!(f, "ydotool is not installed"),
            Self::NotRunning => write!(f, "ydotoold is not running"),
            Self::NoSocket => write!(f, "ydotoold is running, but its socket was not found"),
            Self::Dead(p) => write!(f, "no ydotoold is listening on {}", p.display()),
            Self::Denied(p) => write!(f, "no permission to use ydotoold's socket {}", p.display()),
            Self::Untrusted(p) => write!(
                f,
                "{} is not used, because another user controls it",
                p.display()
            ),
            Self::Unusable(p, e) => write!(f, "can't connect to {}: {}", p.display(), e),
            Self::Hijacked(p) => write!(
                f,
                "ydotool 0.1.x would send its keys to {}, which another user controls",
                p.display()
            ),
        }
    }
}

/// Find out how ydotool can send keys. `socket_var` is the value of
/// YDOTOOL_SOCKET; when set, only that socket is considered. Connects to
/// check, but sends nothing.
pub fn find(socket_var: Option<&OsStr>) -> Result<Access, Problem> {
    // ydotool has no --version, but only 0.x lists a "recorder" tool in its
    // help, and only 1.x mentions YDOTOOL_SOCKET (same check as install.sh).
    let help = Command::new("ydotool")
        .arg("help")
        .output()
        .map_err(|_| Problem::NotInstalled)?;
    let help = [help.stdout, help.stderr].concat();
    let help = String::from_utf8_lossy(&help);
    let places = Places::real();
    if help.contains("recorder") && !help.contains(SOCKET_VAR) {
        places.check_direct().map(|()| Access::Direct)
    } else {
        places.find_socket(socket_var).map(Access::Socket)
    }
}

/// Where ydotool and ydotoold put the socket when nobody says otherwise.
pub fn default_socket() -> PathBuf {
    Places::real().runtime_dir.join(SOCKET_NAME)
}

/// Where to look, so that tests can use folders of their own.
struct Places {
    runtime_dir: PathBuf,
    tmp: PathBuf,
    proc: PathBuf,
    /// This user.
    uid: u32,
}

impl Places {
    fn real() -> Self {
        // If the user is unknown, only root's sockets are trusted.
        let uid = crate::daemon::session::uid().unwrap_or(0);
        let runtime_dir = std::env::var_os("XDG_RUNTIME_DIR")
            .filter(|dir| !dir.is_empty())
            .map_or_else(|| format!("/run/user/{}", uid).into(), PathBuf::from);
        let places = Self {
            runtime_dir,
            tmp: "/tmp".into(),
            proc: "/proc".into(),
            uid,
        };
        // Debug builds let the script tests replace /tmp and /proc.
        #[cfg(debug_assertions)]
        if let Some(root) = std::env::var_os("COPYNINJA_TEST_ROOT").map(PathBuf::from) {
            return Self {
                tmp: root.join("tmp"),
                proc: root.join("proc"),
                ..places
            };
        }
        places
    }

    fn find_socket(&self, socket_var: Option<&OsStr>) -> Result<PathBuf, Problem> {
        if let Some(path) = socket_var.filter(|v| !v.is_empty()) {
            return self.connect(Path::new(path));
        }
        let daemons = self.daemons();
        let mut candidates = vec![
            self.runtime_dir.join(SOCKET_NAME),
            self.tmp.join(SOCKET_NAME),
        ];
        // A relative path is relative to the daemon's folder, which we can't
        // always read.
        candidates.extend(
            daemons
                .iter()
                .filter_map(|args| socket_path_option(args))
                .filter(|path| path.is_absolute()),
        );

        let mut problems = Vec::new();
        for path in &candidates {
            match self.connect(path) {
                Ok(socket) => return Ok(socket),
                Err(problem) => problems.push(problem),
            }
        }
        // Dead sockets are what a stopped ydotoold leaves behind.
        let telling = |p: &Problem| match p {
            Problem::Denied(_) => 0,
            Problem::Unusable(..) => 1,
            Problem::Untrusted(_) => 2,
            _ => 3,
        };
        problems.sort_by_key(telling);
        Err(match problems.into_iter().next() {
            Some(problem) if telling(&problem) < 3 => problem,
            _ if daemons.is_empty() => Problem::NotRunning,
            _ => Problem::NoSocket,
        })
    }

    /// Connect to a socket to see that ydotoold is there. Returns its real path.
    fn connect(&self, path: &Path) -> Result<PathBuf, Problem> {
        let problem = |e: io::Error| match e.kind() {
            ErrorKind::NotFound | ErrorKind::ConnectionRefused => Problem::Dead(path.into()),
            ErrorKind::PermissionDenied => Problem::Denied(path.into()),
            _ => Problem::Unusable(path.into(), e.to_string()),
        };
        let real = self
            .trusted(path)
            .map_err(problem)?
            .ok_or_else(|| Problem::Untrusted(path.into()))?;
        UnixDatagram::unbound()
            .and_then(|socket| socket.connect(&real))
            .map_err(problem)?;
        Ok(real)
    }

    /// 0.x can't be told which socket to use, so it can only be used while
    /// nobody else has put one in its place.
    fn check_direct(&self) -> Result<(), Problem> {
        let path = self.tmp.join(SOCKET_NAME);
        match self.trusted(&path) {
            Ok(None) => Err(Problem::Hijacked(path)),
            // Not there or not a socket: ydotool uses /dev/uinput then.
            _ => Ok(()),
        }
    }

    /// The real path of a socket that nobody but this user and root controls:
    /// they own it, and nobody else can swap it for another one.
    fn trusted(&self, path: &Path) -> io::Result<Option<PathBuf>> {
        let ours = |m: &fs::Metadata| m.uid() == self.uid || m.uid() == 0;
        // Someone else's symlink could lead to any socket of ours.
        if !ours(&fs::symlink_metadata(path)?) {
            return Ok(None);
        }
        let real = path.canonicalize()?;
        let socket = fs::symlink_metadata(&real)?;
        if !ours(&socket) {
            return Ok(None);
        }
        if !socket.file_type().is_socket() {
            return Err(io::Error::other("not a socket"));
        }
        for dir in real.ancestors().skip(1) {
            let dir = fs::metadata(dir)?;
            // Others may write to /tmp, but its sticky bit protects our files.
            let writable = dir.mode() & 0o002 != 0 && dir.mode() & 0o1000 == 0;
            if !ours(&dir) || writable {
                return Ok(None);
            }
        }
        Ok(Some(real))
    }

    /// The command lines of the ydotoold processes of this user and root.
    fn daemons(&self) -> Vec<Vec<OsString>> {
        let Ok(processes) = fs::read_dir(&self.proc) else {
            return Vec::new();
        };
        processes
            .flatten()
            .filter(|p| p.file_name().as_encoded_bytes()[0].is_ascii_digit())
            .filter_map(|p| self.daemon_args(&p.path()))
            .collect()
    }

    fn daemon_args(&self, process: &Path) -> Option<Vec<OsString>> {
        let name = fs::read(process.join("comm")).ok()?;
        if name.trim_ascii_end() != b"ydotoold" {
            return None;
        }
        // "Uid:" lists the real, effective, saved and file system user. All
        // must be trusted: anyone can start a setuid program under this name.
        let status = fs::read_to_string(process.join("status")).ok()?;
        let mut uids = status
            .lines()
            .find_map(|line| line.strip_prefix("Uid:"))?
            .split_whitespace();
        if !uids.all(|uid| uid.parse() == Ok(self.uid) || uid == "0") {
            return None;
        }
        let args = fs::read(process.join("cmdline")).ok()?;
        Some(
            args.strip_suffix(b"\0")
                .unwrap_or(&args)
                .split(|b| *b == 0)
                .map(|arg| OsString::from_vec(arg.to_vec()))
                .collect(),
        )
    }
}

/// The socket path on a ydotoold command line, read like its getopt_long does:
/// `-p PATH`, `-pPATH`, `--socket-path=PATH`, `--socket-path PATH`, and
/// unambiguous abbreviations. The last one counts.
fn socket_path_option(args: &[OsString]) -> Option<PathBuf> {
    let mut found = None;
    let mut args = args.iter().skip(1).map(|arg| arg.as_encoded_bytes());
    while let Some(arg) = args.next() {
        // Each option that takes a value: is it the path, and the value if attached.
        let (is_path, attached) = if arg == b"--" {
            break;
        } else if let Some(long) = arg.strip_prefix(b"--") {
            let (name, value) = match long.iter().position(|b| *b == b'=') {
                Some(i) => (&long[..i], Some(&long[i + 1..])),
                None => (long, None),
            };
            // "socket-p" could be the path or the permissions.
            let is = |option: &[u8], shortest: &[u8]| {
                option.starts_with(name) && name.starts_with(shortest)
            };
            if is(b"socket-path", b"socket-pa") {
                (true, value)
            } else if is(b"socket-perm", b"socket-pe") || is(b"socket-own", b"socket-o") {
                (false, value)
            } else {
                continue;
            }
        } else if let Some(short) = arg.strip_prefix(b"-") {
            // Flags can come first, as in -kp PATH.
            let Some(i) = short.iter().position(|b| b"pPo".contains(b)) else {
                continue;
            };
            let value = &short[i + 1..];
            (short[i] == b'p', (!value.is_empty()).then_some(value))
        } else {
            continue;
        };
        let value = attached.or_else(|| args.next());
        if is_path {
            found = value.or(found);
        }
    }
    found.map(|path| OsString::from_vec(path.to_vec()).into())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::{chown, PermissionsExt};
    use tempfile::TempDir;

    struct Sandbox {
        places: Places,
        dir: TempDir,
    }

    impl Sandbox {
        fn new() -> Self {
            let dir = tempfile::tempdir().unwrap();
            let sub = |name: &str| {
                let path = dir.path().join(name);
                fs::create_dir(&path).unwrap();
                path
            };
            let places = Places {
                runtime_dir: sub("runtime"),
                tmp: sub("tmp"),
                proc: sub("proc"),
                uid: crate::daemon::session::uid().unwrap(),
            };
            sub("run");
            Self { places, dir }
        }

        /// The path of a system service's socket.
        fn custom(&self) -> PathBuf {
            self.dir.path().join("run/ydotool.sock")
        }

        /// Add a process called ydotoold.
        fn process(&self, pid: u32, uids: &str, args: &[&str]) {
            let dir = self.places.proc.join(pid.to_string());
            fs::create_dir(&dir).unwrap();
            fs::write(dir.join("comm"), "ydotoold\n").unwrap();
            fs::write(
                dir.join("status"),
                format!("Name:\tydotoold\nUid:\t{}\n", uids),
            )
            .unwrap();
            let cmdline = [&["/usr/bin/ydotoold"], args].concat().join("\0") + "\0";
            fs::write(dir.join("cmdline"), cmdline).unwrap();
        }

        /// Make the socket look like another user's.
        fn give_away(&mut self, socket: &Path) {
            if self.places.uid == 0 {
                chown(socket, Some(12345), None).unwrap();
            } else {
                self.places.uid += 1;
            }
        }
    }

    const ROOT: &str = "0\t0\t0\t0";

    /// The report: root runs ydotoold with a socket of its own, and nothing
    /// sets YDOTOOL_SOCKET. (The masked user unit plays no part here.)
    #[test]
    fn root_daemon_with_a_custom_socket_is_found_and_passed_on() {
        let sandbox = Sandbox::new();
        let path = sandbox.custom();
        let _daemon = UnixDatagram::bind(&path).unwrap();
        fs::set_permissions(&path, fs::Permissions::from_mode(0o600)).unwrap();
        sandbox.process(
            812,
            ROOT,
            &[
                &format!("--socket-path={}", path.display()),
                "--socket-perm=0600",
                "--socket-own=1000:1000",
            ],
        );

        let socket = sandbox.places.find_socket(None).unwrap();
        assert_eq!(socket, path.canonicalize().unwrap());
        let command = Access::Socket(socket.clone()).command();
        let vars: Vec<_> = command.get_envs().collect();
        assert_eq!(vars, [(OsStr::new(SOCKET_VAR), Some(socket.as_os_str()))]);
    }

    #[test]
    fn default_places_are_tried_in_ydotools_order() {
        let sandbox = Sandbox::new();
        let places = &sandbox.places;
        let find = || places.find_socket(None);
        assert_eq!(find(), Err(Problem::NotRunning));

        let tmp = places.tmp.join(SOCKET_NAME);
        let _tmp = UnixDatagram::bind(&tmp).unwrap();
        assert_eq!(find(), Ok(tmp.canonicalize().unwrap()));
        let runtime = places.runtime_dir.join(SOCKET_NAME);
        let _runtime = UnixDatagram::bind(&runtime).unwrap();
        assert_eq!(find(), Ok(runtime.canonicalize().unwrap()));
    }

    #[test]
    fn dead_sockets_are_not_used() {
        let sandbox = Sandbox::new();
        let default = sandbox.places.runtime_dir.join(SOCKET_NAME);
        drop(UnixDatagram::bind(&default).unwrap());
        assert_eq!(sandbox.places.find_socket(None), Err(Problem::NotRunning));

        // With a live one elsewhere, the search goes on.
        let path = sandbox.custom();
        sandbox.process(5, ROOT, &["-p", path.to_str().unwrap()]);
        assert_eq!(sandbox.places.find_socket(None), Err(Problem::NoSocket));
        let _daemon = UnixDatagram::bind(&path).unwrap();
        assert!(sandbox.places.find_socket(None).is_ok());
    }

    #[test]
    fn the_variable_is_respected_even_when_it_is_wrong() {
        let sandbox = Sandbox::new();
        let default = sandbox.places.runtime_dir.join(SOCKET_NAME);
        let _daemon = UnixDatagram::bind(&default).unwrap();
        let path = sandbox.custom();
        let find = |var: &Path| sandbox.places.find_socket(Some(var.as_os_str()));
        assert_eq!(find(&path), Err(Problem::Dead(path.clone())), "missing");
        drop(UnixDatagram::bind(&path).unwrap());
        assert_eq!(find(&path), Err(Problem::Dead(path.clone())), "refused");
        assert!(find(Path::new("")).is_ok(), "empty counts as unset");
    }

    #[test]
    fn a_socket_without_permission_is_denied() {
        if crate::daemon::session::uid() == Some(0) {
            return; // root may use any socket
        }
        let sandbox = Sandbox::new();
        let path = sandbox.custom();
        let _daemon = UnixDatagram::bind(&path).unwrap();
        fs::set_permissions(&path, fs::Permissions::from_mode(0o400)).unwrap();
        sandbox.process(5, ROOT, &["--socket-path", path.to_str().unwrap()]);
        assert_eq!(
            sandbox.places.find_socket(None),
            Err(Problem::Denied(path.clone()))
        );
        fs::set_permissions(path.parent().unwrap(), fs::Permissions::from_mode(0o000)).unwrap();
        let hidden = sandbox.places.find_socket(None);
        fs::set_permissions(path.parent().unwrap(), fs::Permissions::from_mode(0o700)).unwrap();
        assert_eq!(hidden, Err(Problem::Denied(path)), "hidden by its folder");
    }

    #[test]
    fn another_users_socket_is_never_used() {
        let mut sandbox = Sandbox::new();
        let path = sandbox.places.tmp.join(SOCKET_NAME);
        let _daemon = UnixDatagram::bind(&path).unwrap();
        sandbox.give_away(&path);
        let untrusted = Problem::Untrusted(path.clone());
        assert_eq!(sandbox.places.find_socket(None), Err(untrusted.clone()));
        assert_eq!(
            sandbox.places.find_socket(Some(path.as_os_str())),
            Err(untrusted)
        );
        assert_eq!(
            sandbox.places.check_direct(),
            Err(Problem::Hijacked(path)),
            "0.1.x"
        );
    }

    #[test]
    fn a_socket_others_can_replace_is_not_used() {
        let sandbox = Sandbox::new();
        let path = sandbox.custom();
        let _daemon = UnixDatagram::bind(&path).unwrap();
        let find = |mode| {
            let dir = fs::Permissions::from_mode(mode);
            fs::set_permissions(path.parent().unwrap(), dir).unwrap();
            sandbox.places.find_socket(Some(path.as_os_str()))
        };
        assert_eq!(find(0o777), Err(Problem::Untrusted(path.clone())));
        assert!(find(0o1777).is_ok(), "sticky, like /tmp");
    }

    #[test]
    fn only_our_and_roots_processes_are_asked() {
        let sandbox = Sandbox::new();
        let path = sandbox.custom();
        let _daemon = UnixDatagram::bind(&path).unwrap();
        let option = format!("-p{}", path.display());
        let other = sandbox.places.uid + 1;
        sandbox.process(5, &vec![other.to_string(); 4].join("\t"), &[&option]);
        // A setuid program, started by someone else.
        sandbox.process(6, &format!("{}\t0\t0\t0", other), &[&option]);
        assert_eq!(sandbox.places.find_socket(None), Err(Problem::NotRunning));
        sandbox.process(
            7,
            &vec![sandbox.places.uid.to_string(); 4].join("\t"),
            &[&option],
        );
        assert!(sandbox.places.find_socket(None).is_ok());
    }

    #[test]
    fn old_ydotool_needs_no_socket() {
        let sandbox = Sandbox::new();
        assert_eq!(sandbox.places.check_direct(), Ok(()));
        assert_eq!(Access::Direct.command().get_envs().count(), 0);
        // Our own 0.1.x daemon is fine too.
        let _daemon =
            std::os::unix::net::UnixListener::bind(sandbox.places.tmp.join(SOCKET_NAME)).unwrap();
        assert_eq!(sandbox.places.check_direct(), Ok(()));
        // 1.x can't use that one.
        assert!(matches!(
            sandbox.places.find_socket(None),
            Err(Problem::Unusable(..))
        ));
    }

    #[test]
    fn socket_path_is_read_like_getopt() {
        for (args, expected) in [
            (&["--socket-path=/a"][..], Some("/a")),
            (&["--socket-path", "/a"], Some("/a")),
            (&["--socket-pa=/a"], Some("/a")),
            (&["-p", "/a", "-P", "0600"], Some("/a")),
            (&["-p/a"], Some("/a")),
            (&["-mkp", "/a"], Some("/a")),
            (&["-p", "/a", "--socket-path=/b"], Some("/b")),
            (&["--socket-perm", "-p", "/a"], None),
            (&["-P0600", "-o1000:1000", "--mouse-off"], None),
            (&["--", "-p", "/a"], None),
            (&["-p"], None),
            (&[], None),
        ] {
            let args: Vec<OsString> = std::iter::once(&"ydotoold")
                .chain(args)
                .map(Into::into)
                .collect();
            assert_eq!(
                socket_path_option(&args),
                expected.map(PathBuf::from),
                "{:?}",
                args
            );
        }
    }
}
