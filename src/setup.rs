//! The per-user half of install.sh and uninstall.sh (systemd service, shortcut,
//! window rules), run by `copyninja setup` and `copyninja doctor --fix`. The
//! scripts are embedded, so installs from a package share the same logic.

use std::path::PathBuf;
use std::process::Command;

const INSTALL: &str = include_str!("../install.sh");
const UNINSTALL: &str = include_str!("../uninstall.sh");

/// The path of this program, for the service and the shortcut.
pub fn own_path() -> PathBuf {
    std::env::current_exe().unwrap_or_else(|_| PathBuf::from("copyninja"))
}

/// Set up the service, shortcut and window rules, or undo that.
pub fn run(undo: bool) -> bool {
    if undo {
        run_script(UNINSTALL, "--setup")
    } else {
        run_script(INSTALL, "--setup")
    }
}

/// Only the shortcut and the window rules.
pub fn shortcut() -> bool {
    run_script(INSTALL, "--shortcut")
}

fn run_script(script: &str, arg: &str) -> bool {
    let status = Command::new("bash")
        .args(["-c", script, "copyninja-setup", arg])
        .env("COPYNINJA_BIN", own_path())
        .status();
    match status {
        Ok(status) => status.success(),
        Err(e) => {
            eprintln!("Cannot run bash: {}", e);
            false
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn scripts_fit_in_one_argument() {
        // Linux limits a single argument to 128 KiB.
        assert!(INSTALL.len() < 128 * 1024 && UNINSTALL.len() < 128 * 1024);
    }

    /// install.sh writes its own copy of the unit, for binaries in the home folder.
    #[test]
    fn packaged_unit_matches_install_sh() {
        let packaged = include_str!("../packaging/copyninja.service");
        let written = packaged.replace("/usr/bin/copyninja", "$exec_start");
        assert!(INSTALL.contains(&written), "the two units have diverged");
    }
}
