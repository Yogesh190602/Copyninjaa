mod config;
mod content;
mod daemon;
mod doctor;
mod picker;
mod setup;
mod storage;
mod sync;
mod theme;
mod ydotool;

use clap::{Parser, Subcommand};

#[derive(Parser)]
#[command(
    name = "copyninja",
    about = "Clipboard history manager for Linux",
    version
)]
struct Cli {
    #[command(subcommand)]
    command: Commands,
}

#[derive(Subcommand)]
enum Commands {
    /// Run the clipboard monitoring daemon
    Daemon,
    /// Open the clipboard picker UI
    Pick,
    /// Stop recording copies, for some minutes or until `resume`
    Pause {
        /// Resume by itself after this many minutes
        #[arg(value_parser = clap::value_parser!(u32).range(1..=525_600))]
        minutes: Option<u32>,
    },
    /// Record copies again after `pause`
    Resume,
    /// List the built-in picker themes
    Themes,
    /// Check the installation and explain how to fix problems
    Doctor {
        /// Repair what doesn't need root, and print the commands that do
        #[arg(long)]
        fix: bool,
    },
    /// Set up the service, shortcut and window rules for your user
    /// (once, after installing a package; ./install.sh does it for you)
    Setup {
        /// Undo the setup, before removing the package
        #[arg(long)]
        undo: bool,
    },
    /// Print the ydotoold socket that auto-paste uses (for install.sh)
    #[command(hide = true)]
    YdotoolSocket,
}

fn main() {
    let cli = Cli::parse();
    let (config, config_warnings) = config::load();

    // Initialize logging from config (RUST_LOG env var overrides)
    env_logger::Builder::from_env(env_logger::Env::default().default_filter_or(&config.log_level))
        .init();
    // Reported only now: the logger didn't exist while the config was read.
    // (The doctor shows them in its own list.)
    if !matches!(cli.command, Commands::Doctor { .. }) {
        for warning in &config_warnings {
            log::warn!("Config: {}", warning);
        }
    }

    match cli.command {
        Commands::Daemon => {
            storage::init(&config);
            daemon::run();
        }
        Commands::Pick => {
            storage::init(&config);
            picker::run(&config);
        }
        Commands::Pause { minutes } => {
            storage::init(&config);
            exit_unless(match storage::global().pause(minutes) {
                Ok(pause) => {
                    println!("Recording is paused {}.", pause);
                    true
                }
                Err(e) => {
                    eprintln!("Cannot pause: {}", e);
                    false
                }
            });
        }
        Commands::Resume => {
            storage::init(&config);
            exit_unless(match storage::global().resume() {
                Ok(()) => {
                    println!("Recording copies.");
                    true
                }
                Err(e) => {
                    eprintln!("Cannot resume: {}", e);
                    false
                }
            });
        }
        Commands::Themes => list_themes(&config.appearance.theme),
        Commands::Doctor { fix } => exit_unless(doctor::run(fix)),
        Commands::Setup { undo } => exit_unless(setup::run(undo)),
        Commands::YdotoolSocket => exit_unless(doctor::print_ydotool_socket()),
    }
}

fn exit_unless(ok: bool) {
    if !ok {
        std::process::exit(1);
    }
}

fn list_themes(current: &str) {
    println!("Built-in themes (set with `theme = \"<name>\"` under [appearance]):\n");
    for (name, dark, _) in theme::PRESETS {
        let marker = if *name == current { "  (current)" } else { "" };
        let kind = if *dark { "dark" } else { "light" };
        println!("  {:<22} {}{}", name, kind, marker);
    }
    let auto = if current == "auto" { "  (current)" } else { "" };
    println!(
        "  {:<22} follows the system's light/dark setting{}",
        "auto", auto
    );
}
