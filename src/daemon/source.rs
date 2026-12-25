//! Which app a clip comes from, for `ignore_apps`. The clipboard itself
//! doesn't say, so the focused window at the time of the copy is used.
//!
//! Hyprland, Sway and X11 tell. Other Wayland desktops (GNOME, KDE) hide
//! native windows from other programs; only apps running through XWayland can
//! be identified there.

use super::session;
use std::fs;
use std::path::PathBuf;

/// The class or app ID of the focused window, if it can be found out.
pub fn focused_app() -> Option<String> {
    if let Some(instance) = session::var("HYPRLAND_INSTANCE_SIGNATURE").or_else(|| {
        // Usually missing from the daemon's environment: look for its folder.
        let dir = newest_in_runtime_dir("hypr", "")?;
        Some(dir.file_name()?.to_str()?.to_string())
    }) {
        let mut hyprctl = session::std_command("hyprctl");
        hyprctl.args(["activewindow", "-j"]);
        hyprctl.env("HYPRLAND_INSTANCE_SIGNATURE", instance);
        if let Some(json) = json_output(hyprctl) {
            return name(json.get("class"));
        }
    }

    if let Some(socket) = session::var("SWAYSOCK")
        .map(PathBuf::from)
        .or_else(|| newest_in_runtime_dir("", "sway-ipc."))
    {
        let mut swaymsg = session::std_command("swaymsg");
        swaymsg.arg("-s").arg(socket).args(["-t", "get_tree"]);
        if let Some(tree) = json_output(swaymsg) {
            return sway_focused(&tree);
        }
    }

    let output = session::std_command("xdotool")
        .args(["getactivewindow", "getwindowclassname"])
        .output()
        .ok()
        .filter(|o| o.status.success())?;
    let class = String::from_utf8_lossy(&output.stdout).trim().to_string();
    // "(null)" stands for a native Wayland window.
    (!class.is_empty() && class != "(null)").then_some(class)
}

/// True if `app` is on the ignore list: its full name, or the last part of a
/// reverse-DNS one ("KeePassXC" for "org.keepassxc.KeePassXC").
pub fn is_ignored(app: &str, ignore: &[String]) -> bool {
    let app = app.to_lowercase();
    let short = app.rsplit('.').next().unwrap_or(&app);
    ignore.iter().any(|entry| {
        let entry = entry.trim().to_lowercase();
        entry == app || entry == short
    })
}

fn json_output(mut command: std::process::Command) -> Option<serde_json::Value> {
    let output = command.output().ok().filter(|o| o.status.success())?;
    serde_json::from_slice(&output.stdout).ok()
}

fn name(value: Option<&serde_json::Value>) -> Option<String> {
    let name = value?.as_str()?;
    (!name.is_empty()).then(|| name.to_string())
}

/// The focused window in a Sway layout tree.
fn sway_focused(node: &serde_json::Value) -> Option<String> {
    if node.get("focused").and_then(|f| f.as_bool()) == Some(true) {
        return name(node.get("app_id"))
            .or_else(|| name(node.get("window_properties")?.get("class")));
    }
    ["nodes", "floating_nodes"]
        .iter()
        .filter_map(|key| node.get(key)?.as_array())
        .flatten()
        .find_map(sway_focused)
}

/// The newest entry of $XDG_RUNTIME_DIR/`dir` starting with `prefix`; older
/// ones are leftovers of earlier sessions.
fn newest_in_runtime_dir(dir: &str, prefix: &str) -> Option<PathBuf> {
    let dir = PathBuf::from(session::var("XDG_RUNTIME_DIR")?).join(dir);
    fs::read_dir(dir)
        .ok()?
        .flatten()
        .filter(|e| e.file_name().to_string_lossy().starts_with(prefix))
        .max_by_key(|e| e.metadata().and_then(|m| m.modified()).ok())
        .map(|e| e.path())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ignore_list_matches_full_and_short_names() {
        let ignore = ["keepassxc".to_string(), "org.gnome.Secrets".to_string()];
        assert!(is_ignored("KeePassXC", &ignore));
        assert!(is_ignored("org.keepassxc.KeePassXC", &ignore));
        assert!(is_ignored("org.gnome.secrets", &ignore));
        assert!(!is_ignored("Secrets", &ignore));
        assert!(!is_ignored("keepassxc-browser", &ignore));
        assert!(!is_ignored("firefox", &[]));
    }

    #[test]
    fn sway_tree_gives_native_and_xwayland_windows() {
        let tree = |window: &str| {
            let json = format!(
                r#"{{"focused": false, "nodes": [
                    {{"focused": false, "app_id": "foot", "nodes": []}},
                    {{"focused": false, "nodes": [], "floating_nodes": [{}]}}]}}"#,
                window
            );
            sway_focused(&serde_json::from_str(&json).unwrap())
        };
        assert_eq!(
            tree(r#"{"focused": true, "app_id": "org.keepassxc.KeePassXC"}"#).as_deref(),
            Some("org.keepassxc.KeePassXC")
        );
        assert_eq!(
            tree(r#"{"focused": true, "app_id": null, "window_properties": {"class": "Steam"}}"#)
                .as_deref(),
            Some("Steam")
        );
        assert_eq!(tree(r#"{"focused": false, "app_id": "x"}"#), None);
    }
}
