//! `copyninja doctor`: checks an installation, and with `--fix` repairs what
//! doesn't need root. It never runs sudo; those commands are printed instead.

use crate::config::{self, Config, PasteMode};
use crate::daemon::session::{self, SessionType};
use crate::setup;
use crate::storage::Storage;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::Duration;

/// The udev rule install.sh installs, as one command.
const UINPUT_FIX: &str = "echo 'KERNEL==\"uinput\", SUBSYSTEM==\"misc\", TAG+=\"uaccess\", OPTIONS+=\"static_node=uinput\"' | sudo tee /etc/udev/rules.d/60-copyninja-uinput.rules && sudo udevadm control --reload-rules && sudo udevadm trigger --name-match=uinput";
const MODPROBE_FIX: &str =
    "sudo modprobe uinput && echo uinput | sudo tee /etc/modules-load.d/copyninja-uinput.conf";

#[derive(Debug, Clone, Copy, PartialEq)]
enum Level {
    Ok,
    /// Plain information, not counted.
    Note,
    Warn,
    Fail,
}

/// Repairs `--fix` can make without root.
#[derive(Debug, Clone, Copy, PartialEq)]
enum Fix {
    Setup,
    Service,
    Ydotool,
    PasteMode,
    Shortcut,
    HistoryMode,
}

struct Check {
    level: Level,
    text: String,
    /// What to do about it.
    advice: String,
    fix: Option<Fix>,
    /// The advice is a command that needs root.
    root: bool,
}

impl Check {
    fn new(level: Level, text: impl Into<String>, advice: impl Into<String>) -> Self {
        Self {
            level,
            text: text.into(),
            advice: advice.into(),
            fix: None,
            root: false,
        }
    }
    fn ok(text: impl Into<String>) -> Self {
        Self::new(Level::Ok, text, "")
    }
    fn note(text: impl Into<String>) -> Self {
        Self::new(Level::Note, text, "")
    }
    fn warn(text: impl Into<String>, advice: impl Into<String>) -> Self {
        Self::new(Level::Warn, text, advice)
    }
    fn fail(text: impl Into<String>, advice: impl Into<String>) -> Self {
        Self::new(Level::Fail, text, advice)
    }
    fn fix(mut self, fix: Fix) -> Self {
        self.fix = Some(fix);
        self
    }
    fn needs_root(mut self) -> Self {
        self.root = true;
        self
    }
}

type Section = (&'static str, Vec<Check>);

/// Check the installation, repairing it first if `fix` is set. Returns true
/// when nothing failed.
pub fn run(fix: bool) -> bool {
    println!("=== CopyNinja health check ===");
    let mut sections = check_all();
    print_sections(&sections);

    if fix {
        if session::uid() == Some(0) {
            eprintln!("\nNot fixing anything as root: run this as your normal user.");
            return false;
        }
        let mut fixes: Vec<Fix> = Vec::new();
        for fix in all(&sections).filter_map(|c| c.fix) {
            if !fixes.contains(&fix) {
                fixes.push(fix);
            }
        }
        // Setting everything up covers these.
        if fixes.contains(&Fix::Setup) {
            fixes.retain(|f| !matches!(f, Fix::Service | Fix::Shortcut));
        }
        if fixes.is_empty() {
            println!("\nNothing to fix without root.");
        } else {
            println!("\n=== Fixing ===");
            for fix in fixes {
                apply(fix);
            }
            println!("\n=== After fixing ===");
            sections = check_all();
            for (_, checks) in &mut sections {
                checks.retain(|c| matches!(c.level, Level::Warn | Level::Fail));
            }
            print_sections(&sections);
        }
        let mut commands: Vec<&str> = Vec::new();
        for check in all(&sections).filter(|c| c.root) {
            if !commands.contains(&check.advice.as_str()) {
                commands.push(&check.advice);
            }
        }
        if !commands.is_empty() {
            println!("\nThese need root. Run them yourself:");
            for command in commands {
                println!("\n  {}", command);
            }
        }
    }
    summary(&sections, fix)
}

fn all(sections: &[Section]) -> impl Iterator<Item = &Check> {
    sections.iter().flat_map(|(_, checks)| checks)
}

fn print_sections(sections: &[Section]) {
    for (title, checks) in sections.iter().filter(|(_, checks)| !checks.is_empty()) {
        println!("\n-- {} --", title);
        for check in checks {
            let (tag, label) = match check.level {
                Level::Ok => ("[OK]", ""),
                Level::Note => ("[--]", ""),
                Level::Warn => ("[??]", "note"),
                Level::Fail => ("[!!]", "fix"),
            };
            println!("  {}  {}", tag, check.text);
            if !check.advice.is_empty() {
                println!("        {}: {}", label, check.advice);
            }
        }
    }
}

fn summary(sections: &[Section], fix: bool) -> bool {
    let count = |level| all(sections).filter(|c| c.level == level).count();
    let (failures, warnings) = (count(Level::Fail), count(Level::Warn));
    println!("\n=== Summary ===");
    match (failures, warnings) {
        (0, 0) => println!("  All checks passed. CopyNinja is healthy."),
        (0, _) => println!("  {} warning(s), no failures. Probably fine.", warnings),
        _ => println!(
            "  {} failure(s), {} warning(s). Fix the failures above.",
            failures, warnings
        ),
    }
    if !fix && all(sections).any(|c| c.fix.is_some()) {
        println!("  `copyninja doctor --fix` repairs what doesn't need root.");
    }
    if failures > 0 && all(sections).any(|c| c.root) {
        println!("  Log out and back in if a change to /dev/uinput doesn't apply right away.");
    }
    failures == 0
}

fn check_all() -> Vec<Section> {
    let (config, warnings) = config::load();
    let wayland = match session::detect() {
        SessionType::Wayland => Some(true),
        SessionType::X11 => Some(false),
        SessionType::Unknown => None,
    };
    let desktop = desktop();
    let gnome_wayland = wayland == Some(true) && desktop.to_lowercase().contains("gnome");

    let mut settings = vec![match wayland {
        Some(wayland) => Check::note(format!(
            "session: {} ({})",
            if wayland { "wayland" } else { "x11" },
            desktop
        )),
        None => Check::warn(
            "could not detect the session type",
            "run this inside your desktop session; checking both the Wayland and X11 tools",
        ),
    }];
    settings.extend(check_config(&config, &warnings, gnome_wayland));
    settings.extend(check_ignore_apps(&config, wayland, &desktop));
    settings.push(check_shortcut(&desktop));

    vec![
        ("Program & service", check_program()),
        ("Config & shortcut", settings),
        ("Auto-paste (Wayland)", check_auto_paste(wayland)),
        ("Required tools", check_tools(wayland)),
        ("Clipboard history", check_history(&config)),
        ("Recent daemon warnings/errors", recent_log()),
    ]
}

// ── Checks ────────────────────────────────────────────────────────────────

fn check_program() -> Vec<Check> {
    let own = setup::own_path();
    let mut checks = vec![Check::ok(format!(
        "copyninja {} ({})",
        env!("CARGO_PKG_VERSION"),
        own.display()
    ))];

    // A leftover ./install.sh copy hides the package's one, or the reverse.
    let copies = [
        dirs::home_dir().map(|h| h.join(".local/bin/copyninja")),
        Some(PathBuf::from("/usr/bin/copyninja")),
    ];
    for other in copies.into_iter().flatten() {
        if other.canonicalize().is_ok_and(|p| p != own) {
            checks.push(Check::warn(
                format!("another copy is installed: {}", other.display()),
                "remove the one you don't use, so an old version can't start by accident",
            ));
        }
    }

    const UNIT: &str = "copyninja.service";
    if !succeeds("systemctl", &["--user", "cat", UNIT]) {
        checks.push(
            Check::fail("the daemon's service is not installed", "copyninja setup").fix(Fix::Setup),
        );
        return checks;
    }
    for (state, good, bad) in [
        ("is-active", "daemon running", "daemon not running"),
        (
            "is-enabled",
            "daemon starts at login",
            "daemon does not start at login",
        ),
    ] {
        checks.push(if succeeds("systemctl", &["--user", state, UNIT]) {
            Check::ok(good)
        } else {
            Check::fail(bad, "systemctl --user enable --now copyninja.service").fix(Fix::Service)
        });
    }
    checks
}

fn check_config(config: &Config, warnings: &[String], gnome_wayland: bool) -> Vec<Check> {
    let mut checks: Vec<Check> = warnings
        .iter()
        .map(|w| {
            let check = Check::warn(w, "edit ~/.config/copyninja/config.toml");
            if w.contains("ignoring `paste_mode`") {
                check.fix(Fix::PasteMode)
            } else {
                check
            }
        })
        .collect();
    if checks.is_empty() {
        checks.push(Check::ok("config has no problems"));
    }

    // GNOME hides the focused window, so only "auto" (Shift+Insert) pastes
    // into both terminals and text editors.
    if gnome_wayland {
        checks.push(match config.paste_mode {
            PasteMode::Terminal => Check::warn(
                "paste_mode = \"terminal\" (always Ctrl+Shift+V)",
                "text editors and other GTK apps ignore it — set paste_mode = \"auto\" to paste with Shift+Insert, which works in terminals too",
            )
            .fix(Fix::PasteMode),
            PasteMode::Normal => Check::warn(
                "paste_mode = \"normal\" (always Ctrl+V)",
                "terminals ignore it — set paste_mode = \"auto\" to paste with Shift+Insert, which works in text fields too",
            )
            .fix(Fix::PasteMode),
            PasteMode::Auto => {
                Check::ok("paste_mode = auto (Shift+Insert: pastes in terminals and text fields)")
            }
        });
    }
    checks
}

/// `ignore_apps` only works where the focused window can be identified.
fn check_ignore_apps(config: &Config, wayland: Option<bool>, desktop: &str) -> Option<Check> {
    let desktop_lower = desktop.to_lowercase();
    if config.ignore_apps.is_empty()
        || wayland != Some(true)
        || ["hyprland", "sway"]
            .iter()
            .any(|d| desktop_lower.contains(d))
    {
        return None;
    }
    Some(Check::warn(
        format!("ignore_apps can't work for native Wayland apps on {}", desktop),
        "the desktop doesn't say which window a copy comes from; run `copyninja pause` before copying secrets",
    ))
}

fn check_shortcut(desktop: &str) -> Check {
    let missing = || {
        Check::warn(
            "no shortcut for the picker found",
            "`copyninja doctor --fix` adds Super+Shift+V, or prints what to add",
        )
        .fix(Fix::Shortcut)
    };
    let config = |dir: &str| dirs::home_dir().map(|h| h.join(".config").join(dir));

    let desktop_lower = desktop.to_lowercase();
    let dir = if desktop_lower.contains("gnome") {
        return match gnome_shortcut() {
            Some(binding) => Check::ok(format!("shortcut registered ({})", binding)),
            None => missing(),
        };
    } else if desktop_lower.contains("hyprland") {
        config("hypr")
    } else if desktop_lower.contains("sway") {
        config("sway")
    } else if desktop_lower.contains("i3") {
        config("i3")
    } else {
        return Check::note(format!(
            "shortcuts on {} can't be checked: bind Super+Shift+V to `{} pick` in its settings",
            desktop,
            setup::own_path().display()
        ));
    };
    match dir {
        Some(dir) if mentions_picker(&dir, 4) => Check::ok("shortcut found in the config"),
        _ => missing(),
    }
}

/// The binding of the GNOME custom shortcut that runs copyninja.
fn gnome_shortcut() -> Option<String> {
    const KEYS: &str = "org.gnome.settings-daemon.plugins.media-keys";
    let list = output("gsettings", &["get", KEYS, "custom-keybindings"])?;
    list.split(|c: char| "[]', \n".contains(c))
        .filter(|path| path.starts_with('/'))
        .map(|path| format!("{}.custom-keybinding:{}", KEYS, path))
        .find(|key| {
            output("gsettings", &["get", key, "command"]).is_some_and(|c| c.contains("copyninja"))
        })
        .and_then(|key| output("gsettings", &["get", &key, "binding"]))
        .map(|binding| binding.trim().trim_matches('\'').to_string())
}

/// True if a config file under `dir` has a line running `copyninja pick`
/// (the config may be split into several files).
fn mentions_picker(dir: &Path, depth: u32) -> bool {
    let Ok(entries) = fs::read_dir(dir) else {
        return false;
    };
    entries.flatten().any(|entry| {
        let path = entry.path();
        if path.is_dir() {
            return depth > 0 && mentions_picker(&path, depth - 1);
        }
        if fs::metadata(&path).map_or(true, |m| m.len() > 1024 * 1024) {
            return false;
        }
        fs::read_to_string(&path).is_ok_and(|text| {
            text.lines().map(str::trim_start).any(|line| {
                !line.starts_with('#') && !line.starts_with("--") && line.contains("copyninja pick")
            })
        })
    })
}

fn check_auto_paste(wayland: Option<bool>) -> Vec<Check> {
    if wayland == Some(false) {
        return Vec::new();
    }
    let mut checks = Vec::new();
    if has("ydotool") {
        checks.push(if ydotool_needs_no_daemon() {
            Check::ok("ydotool 0.1.x (uses /dev/uinput directly, no daemon needed)")
        } else if succeeds("pgrep", &["-x", "ydotoold"]) {
            Check::ok("ydotoold running")
        } else if !succeeds("systemctl", &["--user", "cat", "ydotool.service"]) {
            Check::warn(
                "ydotoold is not running, and the ydotool.service unit is not installed",
                "ydotool 1.x needs it: start `ydotoold` from your desktop's autostart",
            )
        } else if succeeds("systemctl", &["--user", "is-active", "ydotool.service"]) {
            Check::ok("ydotoold running (user service)")
        } else {
            Check::fail(
                "ydotoold is not running",
                "systemctl --user enable --now ydotool.service",
            )
            .fix(Fix::Ydotool)
        });
    }
    checks.push(check_uinput(&uinput_path()));
    checks
}

fn check_uinput(path: &Path) -> Check {
    if !path.exists() {
        Check::fail("/dev/uinput does not exist", MODPROBE_FIX).needs_root()
    } else if fs::OpenOptions::new().write(true).open(path).is_ok() {
        Check::ok("/dev/uinput writable (ydotool can send keystrokes)")
    } else {
        Check::fail(
            "/dev/uinput is not writable, so ydotool can't paste",
            UINPUT_FIX,
        )
        .needs_root()
    }
}

/// Debug builds let the script tests point this at a file of their own.
fn uinput_path() -> PathBuf {
    #[cfg(debug_assertions)]
    if let Some(path) = std::env::var_os("COPYNINJA_TEST_UINPUT") {
        return path.into();
    }
    PathBuf::from("/dev/uinput")
}

/// ydotool has no --version, but only 0.1.x lists a "recorder" tool in its
/// help, and only 1.x mentions YDOTOOL_SOCKET (same check as install.sh).
fn ydotool_needs_no_daemon() -> bool {
    let Ok(output) = Command::new("ydotool").arg("help").output() else {
        return false;
    };
    let help = [output.stdout, output.stderr].concat();
    let help = String::from_utf8_lossy(&help);
    help.contains("recorder") && !help.contains("YDOTOOL_SOCKET")
}

/// GTK 4 isn't checked: without it this program couldn't have started.
fn check_tools(wayland: Option<bool>) -> Vec<Check> {
    let mut tools = vec![
        ("notify-send", "notifications"),
        ("xclip", "X11 clipboard"),
        ("xdotool", "X11 paste"),
    ];
    if wayland != Some(false) {
        tools.extend([
            ("wl-paste", "Wayland clipboard"),
            ("wtype", "Wayland paste"),
            ("ydotool", "Wayland paste through /dev/uinput"),
        ]);
    }
    let manager = ["pacman", "apt-get", "dnf", "zypper"]
        .into_iter()
        .find(|m| has(m));
    let missing: Vec<&str> = tools
        .iter()
        .map(|(tool, _)| *tool)
        .filter(|tool| !has(tool))
        .collect();
    let command = install_command(manager, &missing);

    let mut checks: Vec<Check> = tools
        .iter()
        .map(|(tool, purpose)| {
            if missing.contains(tool) {
                Check::fail(format!("{} is missing ({})", tool, purpose), &command).needs_root()
            } else {
                Check::ok(format!("{} ({})", tool, purpose))
            }
        })
        .collect();
    if wayland == Some(false) {
        checks.push(Check::note(
            "wl-paste, wtype and ydotool are only used on Wayland (not checked)",
        ));
    }
    checks
}

/// One command that installs every missing tool. Same names as install.sh.
fn install_command(manager: Option<&str>, tools: &[&str]) -> String {
    let packages: Vec<&str> = tools
        .iter()
        .map(|tool| match (manager, *tool) {
            (Some("apt-get"), "notify-send") => "libnotify-bin",
            (Some("zypper"), "notify-send") => "libnotify-tools",
            (_, "notify-send") => "libnotify",
            (_, "wl-paste") => "wl-clipboard",
            (_, tool) => tool,
        })
        .collect();
    let packages = packages.join(" ");
    match manager {
        Some("pacman") => format!("sudo pacman -S {}", packages),
        Some(manager) => format!("sudo {} install {}", manager, packages),
        None => format!("install with your package manager: {}", packages),
    }
}

/// The history file and its backups.
fn history_files(config: &Config) -> Vec<PathBuf> {
    let main = &config.history_file;
    let name = main.file_name().unwrap_or_default().to_string_lossy();
    let backup = |n| main.with_file_name(format!("{}.bak.{}", name, n));
    std::iter::once(main.clone())
        .chain((1..=config.max_backups).map(backup))
        .filter(|path| path.exists())
        .collect()
}

fn check_history(config: &Config) -> Vec<Check> {
    let files = history_files(config);
    let paused = Storage::pause_state(&config.history_file).map(|pause| {
        Check::note(format!(
            "recording is paused {} (`copyninja resume`)",
            pause
        ))
    });
    if !config.history_file.exists() {
        let missing = Check::warn(
            "no history file yet",
            "copy some text; it should appear within 1 second",
        );
        return std::iter::once(missing).chain(paused).collect();
    }
    let mut checks: Vec<Check> = paused.into_iter().collect();
    let mode = |path: &Path| fs::metadata(path).map_or(0, |m| m.permissions().mode() & 0o777);
    checks.push(match files.iter().find(|f| mode(f) & 0o077 != 0) {
        None => Check::ok("history is private (only you can read it)"),
        Some(file) => Check::warn(
            format!(
                "{} is open to other users (mode {:o})",
                file.display(),
                mode(file)
            ),
            format!("chmod 600 {}*", config.history_file.display()),
        )
        .fix(Fix::HistoryMode),
    });
    // Only counted: the content is never shown.
    let count = fs::read_to_string(&config.history_file)
        .ok()
        .and_then(|text| serde_json::from_str::<Vec<serde::de::IgnoredAny>>(&text).ok());
    checks.push(match count {
        Some(entries) => Check::note(format!("clipboard entries captured: {}", entries.len())),
        None => Check::warn(
            "the history file can't be read",
            "the daemon restores it from a backup on the next copy",
        ),
    });
    checks
}

fn recent_log() -> Vec<Check> {
    let args = [
        "--user",
        "-u",
        "copyninja",
        "--since",
        "1 hour ago",
        "--no-pager",
    ];
    let log = output("journalctl", &args).unwrap_or_default();
    let lines: Vec<&str> = log
        .lines()
        .filter(|l| l.contains("WARN") || l.contains("ERROR"))
        .collect();
    if lines.is_empty() {
        return vec![Check::note("none in the last hour")];
    }
    lines[lines.len().saturating_sub(5)..]
        .iter()
        .map(|line| Check::note(*line))
        .collect()
}

fn desktop() -> String {
    if let Some(desktop) = session::var("XDG_CURRENT_DESKTOP") {
        return desktop;
    }
    [
        ("gnome-shell", "GNOME"),
        ("Hyprland", "Hyprland"),
        ("sway", "sway"),
        ("i3", "i3"),
        ("plasmashell", "KDE"),
        ("xfce4-session", "XFCE"),
    ]
    .into_iter()
    .find(|(process, _)| succeeds("pgrep", &["-x", process]))
    .map_or("unknown desktop", |(_, name)| name)
    .to_string()
}

// ── Fixes ─────────────────────────────────────────────────────────────────

fn apply(fix: Fix) {
    let (what, done) = match fix {
        Fix::Setup => ("set up the service and shortcut", setup::run(false)),
        Fix::Service => ("start the daemon", start_service("copyninja.service")),
        Fix::Ydotool => ("start ydotoold", start_service("ydotool.service")),
        Fix::PasteMode => ("set paste_mode to \"auto\"", fix_paste_mode()),
        Fix::Shortcut => ("set the shortcut", setup::shortcut()),
        Fix::HistoryMode => (
            "make the history private",
            history_files(&config::load().0)
                .iter()
                .all(|file| fs::set_permissions(file, fs::Permissions::from_mode(0o600)).is_ok()),
        ),
    };
    // Hyprland's Lua config is never edited; the lines to paste were printed.
    let by_hand = done
        && matches!(fix, Fix::Setup | Fix::Shortcut)
        && check_shortcut(&desktop()).level == Level::Warn;
    println!(
        "  {}: {}",
        what,
        match (done, by_hand) {
            (_, true) => "follow the steps printed above",
            (true, _) => "done",
            (false, _) => "FAILED",
        }
    );
}

/// Enable and start a user service, and see that it doesn't crash right away.
fn start_service(unit: &str) -> bool {
    let state = || {
        let args = [
            "--user",
            "show",
            unit,
            "-p",
            "SubState",
            "-p",
            "MainPID",
            "-p",
            "NRestarts",
        ];
        output("systemctl", &args).unwrap_or_default()
    };
    if !succeeds("systemctl", &["--user", "enable", "--now", unit]) {
        return false;
    }
    let first = state();
    first.contains("SubState=running")
        && (0..5).all(|_| {
            std::thread::sleep(Duration::from_secs(1));
            state() == first
        })
}

fn fix_paste_mode() -> bool {
    let Some(path) = config::config_path() else {
        return false;
    };
    let Ok(text) = fs::read_to_string(&path) else {
        return false;
    };
    // Written in place, so a symlinked config stays one.
    set_paste_mode_auto(&text).is_some_and(|fixed| fs::write(&path, fixed).is_ok())
}

/// Replace the top-level `paste_mode` line, keeping the rest of the file.
fn set_paste_mode_auto(text: &str) -> Option<String> {
    let mut found = false;
    let mut in_table = false;
    let lines: Vec<&str> = text
        .lines()
        .map(|line| {
            let trimmed = line.trim_start();
            in_table |= trimmed.starts_with('[');
            let is_key = trimmed
                .strip_prefix("paste_mode")
                .is_some_and(|rest| rest.trim_start().starts_with('='));
            if is_key && !in_table {
                found = true;
                return "paste_mode = \"auto\"";
            }
            line
        })
        .collect();
    found.then(|| lines.join("\n") + "\n")
}

// ── Helpers ───────────────────────────────────────────────────────────────

fn has(program: &str) -> bool {
    std::env::var_os("PATH").is_some_and(|paths| {
        std::env::split_paths(&paths).any(|dir| {
            fs::metadata(dir.join(program))
                .is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0)
        })
    })
}

fn succeeds(program: &str, args: &[&str]) -> bool {
    Command::new(program)
        .args(args)
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .is_ok_and(|status| status.success())
}

/// What a command printed, if it succeeded.
fn output(program: &str, args: &[&str]) -> Option<String> {
    let output = Command::new(program).args(args).output().ok()?;
    output
        .status
        .success()
        .then(|| String::from_utf8_lossy(&output.stdout).into_owned())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn paste_mode_fix_keeps_the_rest_of_the_config() {
        let text =
            "# mine\nmax_entries = 9\n  paste_mode = \"Terminal\" # old\n[sync]\nenabled = true\n";
        assert_eq!(
            set_paste_mode_auto(text).unwrap(),
            "# mine\nmax_entries = 9\npaste_mode = \"auto\"\n[sync]\nenabled = true\n"
        );
        assert_eq!(set_paste_mode_auto("# paste_mode = \"x\"\n"), None);
        assert_eq!(set_paste_mode_auto("[sync]\npaste_mode = 1\n"), None);
    }

    #[test]
    fn install_command_uses_each_distros_names() {
        let tools = ["notify-send", "wl-paste", "xclip"];
        for (manager, expected) in [
            (
                Some("pacman"),
                "sudo pacman -S libnotify wl-clipboard xclip",
            ),
            (
                Some("apt-get"),
                "sudo apt-get install libnotify-bin wl-clipboard xclip",
            ),
            (Some("dnf"), "sudo dnf install libnotify wl-clipboard xclip"),
            (
                Some("zypper"),
                "sudo zypper install libnotify-tools wl-clipboard xclip",
            ),
            (
                None,
                "install with your package manager: libnotify wl-clipboard xclip",
            ),
        ] {
            assert_eq!(install_command(manager, &tools), expected);
        }
    }

    #[test]
    fn shortcut_is_found_in_split_configs_but_not_in_comments() {
        let dir = tempfile::tempdir().unwrap();
        fs::write(dir.path().join("hyprland.conf"), "# exec, copyninja pick\n").unwrap();
        assert!(!mentions_picker(dir.path(), 4));
        fs::create_dir(dir.path().join("conf.d")).unwrap();
        fs::write(
            dir.path().join("conf.d/binds.lua"),
            "hl.bind(\"SUPER + V\", hl.dsp.exec_cmd(\"/usr/bin/copyninja pick\"))\n",
        )
        .unwrap();
        assert!(mentions_picker(dir.path(), 4));
    }

    #[test]
    fn missing_uinput_needs_root() {
        let check = check_uinput(Path::new("/nonexistent/uinput"));
        assert_eq!(check.level, Level::Fail);
        assert!(check.root && check.fix.is_none());
        assert!(check.advice.contains("sudo modprobe uinput"));
    }
}
