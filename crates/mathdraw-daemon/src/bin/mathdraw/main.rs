#[cfg(unix)]
mod checks;
mod figure_stream;
#[cfg(unix)]
mod runtime;

#[cfg(unix)]
use mathdraw_cas_worker::CasWorkerClient;
#[cfg(unix)]
use mathdraw_core::FormulaBackend;
use mathdraw_daemon::CORE_RPC_VERSION;
use std::env;
#[cfg(unix)]
use std::io::IsTerminal;
#[cfg(unix)]
use std::os::unix::process::CommandExt;
use std::path::Path;
#[cfg(unix)]
use std::path::PathBuf;
#[cfg(unix)]
use std::process::Command;
use std::process::ExitCode;
#[cfg(unix)]
use std::time::{Duration, Instant};

const VERSION: &str = env!("CARGO_PKG_VERSION");
const CAS_PROTOCOL_VERSION: u8 = mathdraw_cas_worker::VERSION;

#[cfg(unix)]
fn help() -> String {
    format!(
        "Usage: mathdraw --help | --version
       mathdraw figure-stream
       mathdraw daemon {}
       mathdraw --check [--profile core|symbolic|typeset|haskell|animation|full | --strict] [--color auto|always|never] [--cas-adapter /PATH]
       mathdraw wrap-html <IN.mdva> <OUT.html> [--title TITLE]",
        mathdraw_daemon::DAEMON_OPTIONS
    )
}

#[cfg(not(unix))]
fn help() -> String {
    "Usage: mathdraw --help | --version
       mathdraw figure-stream
       mathdraw wrap-html <IN.mdva> <OUT.html> [--title TITLE]"
        .into()
}

#[cfg(unix)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Profile {
    Core,
    Symbolic,
    Typeset,
    Haskell,
    Animation,
    Full,
}

#[cfg(unix)]
impl Profile {
    fn includes(self, other: Self) -> bool {
        self == Self::Full || self == other
    }
}

#[cfg(unix)]
struct Options {
    profile: Profile,
    color: bool,
    adapter: Option<PathBuf>,
}

#[cfg(unix)]
fn options(args: &[String]) -> Result<Options, String> {
    let mut color = "auto";
    let mut adapter = None;
    let mut profile = None;
    let mut it = args.iter();
    while let Some(opt) = it.next() {
        match opt.as_str() {
            "--color" => color = it.next().ok_or("missing color")?,
            "--strict" | "--profile" if profile.is_some() => return Err("specify only one check profile".into()),
            "--strict" => profile = Some(Profile::Full),
            "--profile" => {
                profile = Some(match it.next().map(String::as_str) {
                    Some("core") => Profile::Core,
                    Some("symbolic") => Profile::Symbolic,
                    Some("typeset") => Profile::Typeset,
                    Some("haskell") => Profile::Haskell,
                    Some("animation") => Profile::Animation,
                    Some("full") => Profile::Full,
                    _ => return Err("invalid --profile".into()),
                });
            }
            "--cas-adapter" => {
                adapter = Some(PathBuf::from(
                    it.next().filter(|v| Path::new(v).is_absolute()).ok_or("expected absolute adapter path")?,
                ))
            }
            _ => return Err(format!("unknown option: {opt}")),
        }
    }
    let color = match color {
        "always" => true,
        "never" => false,
        "auto" => {
            std::io::stdout().is_terminal()
                && env::var_os("NO_COLOR").is_none_or(|s| s.is_empty())
                && env::var("TERM").as_deref() != Ok("dumb")
        }
        _ => return Err("invalid --color".into()),
    };
    let profile = profile.unwrap_or(if adapter.is_some() { Profile::Symbolic } else { Profile::Core });
    if adapter.is_some() && !profile.includes(Profile::Symbolic) {
        return Err("--cas-adapter requires the symbolic or full profile".into());
    }
    Ok(Options { profile, color, adapter })
}

#[cfg(unix)]
struct Report {
    options: Options,
    passed: u32,
    failed: u32,
    skipped: u32,
}

#[cfg(unix)]
impl Report {
    fn line(&self, label: &str, code: u8, name: &str, msg: &str) {
        let tag = if self.options.color { format!("\x1b[{code}m[{label}]\x1b[0m") } else { format!("[{label}]") };
        println!("{tag} {name}  {msg}");
    }

    fn check<T>(&mut self, name: &str, job: impl FnOnce() -> Result<T, String>) -> Option<T> {
        let start = Instant::now();
        let result = job();
        let elapsed = format!("{} ms", start.elapsed().as_millis());
        match result {
            Ok(value) => {
                self.passed += 1;
                self.line("PASS", 32, name, &elapsed);
                Some(value)
            }
            Err(e) => {
                let msg = format!("{elapsed}  {e}");
                self.failed += 1;
                self.line("FAIL", 31, name, &msg);
                None
            }
        }
    }
}

#[cfg(unix)]
fn symbolic(report: &mut Report, dir: &Path, adapter: Option<PathBuf>) {
    for (label, path) in [("Giac", Some(dir.join("mathdraw-cas-worker"))), ("Adapter", adapter)] {
        let Some(path) = path else { continue };
        let mut client = CasWorkerClient::new(path.clone());
        if let Some(identity) = report.check(&format!("Symbolic / {label} ({})", path.display()), || {
            client.check(true).map(str::to_string).map_err(|e| format!("{e}. Check the adapter, Giac and PATH."))
        }) {
            println!("  {identity}");
        }
    }
}

#[cfg(unix)]
fn check(dir: &Path, opts: Options) -> ExitCode {
    let deadline = Instant::now() + Duration::from_secs(150);
    let adapter = opts.adapter.clone();
    let profile = opts.profile;
    let mut report = Report { options: opts, passed: 0, failed: 0, skipped: 0 };
    println!("MathDraw {VERSION}  |  {}  |  profile: {profile:?}", dir.display());
    let share = report.check("Runtime / components", || runtime::components(dir));
    report.check("Geometry / transform, cut, boolean, SSI", checks::geometry);
    report.check("Rendering / HLR, PDF, SVG, GLB", checks::render);
    let service = report.check("Runtime / socket and sessions", || runtime::Service::start(dir, adapter.as_deref()));
    if profile.includes(Profile::Symbolic) {
        symbolic(&mut report, dir, adapter);
    } else {
        println!("Symbolic / not requested (Giac availability not tested)");
    }
    if profile.includes(Profile::Typeset) {
        for backend in [FormulaBackend::LaTeX, FormulaBackend::Typst] {
            report.check(&format!("Typesetting / {backend:?}"), || {
                checks::formula(backend).map_err(|e| format!("{e}. Check {backend:?} tools and fonts."))
            });
        }
    }
    if profile.includes(Profile::Animation) {
        report.check("Animation / MDVA encode, decode and offline HTML", checks::animation);
    }
    if profile.includes(Profile::Haskell) {
        if let (Some(service), Some(share)) = (service, share) {
            report.check("Haskell / offline Cabal and PDF, SVG, GLB", || {
                service.example(&share, deadline)?;
                checks::exports(service.dir.path())
            });
        } else {
            report.skipped += 1;
            report.line("SKIP", 33, "Haskell", "runtime unavailable");
        }
    }
    if Instant::now() >= deadline {
        report.line("FAIL", 31, "Runtime", "150 s check deadline exceeded");
        report.failed += 1;
    }
    println!("{} passed, {} failed, {} skipped", report.passed, report.failed, report.skipped);
    if report.failed == 0 && report.skipped == 0 {
        ExitCode::SUCCESS
    } else {
        ExitCode::FAILURE
    }
}

fn wrap_html(args: &[String]) -> Result<(), String> {
    let mut positional: Vec<&str> = Vec::new();
    let mut title: Option<String> = None;
    let mut it = args.iter();
    while let Some(arg) = it.next() {
        if arg == "--title" {
            let val = it.next().ok_or("missing value for --title")?;
            title = Some(val.clone());
        } else if arg.starts_with('-') {
            return Err(format!("unknown option: {arg}"));
        } else {
            positional.push(arg.as_str());
        }
    }
    if positional.len() != 2 {
        return Err("expected <IN.mdva> <OUT.html>".into());
    }
    let in_path = Path::new(positional[0]);
    let out_path = Path::new(positional[1]);
    let title = title
        .unwrap_or_else(|| in_path.file_stem().and_then(|s| s.to_str()).unwrap_or("MathDraw Animation").to_string());
    let dir = out_path.parent().filter(|p| !p.as_os_str().is_empty()).unwrap_or(Path::new("."));
    std::fs::create_dir_all(dir).map_err(|e| format!("failed to create output dir: {e}"))?;
    let mut tmp = tempfile::NamedTempFile::new_in(dir).map_err(|e| format!("failed to create temp file: {e}"))?;
    let reader = std::io::BufReader::new(
        std::fs::File::open(in_path).map_err(|e| format!("failed to open {}: {e}", in_path.display()))?,
    );
    mathdraw_export::write_self_contained_html_from_reader(reader, std::io::BufWriter::new(tmp.as_file_mut()), &title)
        .map_err(|e| format!("failed to wrap HTML: {e}"))?;
    tmp.as_file().sync_all().map_err(|e| format!("failed to sync temp file: {e}"))?;
    tmp.persist(out_path).map_err(|e| format!("failed to publish {}: {}", out_path.display(), e.error))?;
    Ok(())
}

fn main() -> ExitCode {
    let args: Vec<_> = env::args().skip(1).collect();
    #[cfg(unix)]
    let Ok(exe) = env::current_exe() else {
        return ExitCode::FAILURE;
    };
    #[cfg(unix)]
    let dir = exe.parent().unwrap();
    match args.first().map(String::as_str) {
        Some("--help") | None if args.len() <= 1 => println!("{}", help()),
        Some("--version") if args.len() == 1 => {
            println!("MathDraw {VERSION} (Core RPC {CORE_RPC_VERSION}, CAS {CAS_PROTOCOL_VERSION})")
        }
        Some("figure-stream") if args.len() == 1 => return figure_stream::entry(),
        Some("wrap-html") => match wrap_html(&args[1..]) {
            Ok(()) => {}
            Err(e) => {
                eprintln!("{e}\n{}", help());
                return ExitCode::from(2);
            }
        },
        #[cfg(unix)]
        Some("daemon") => {
            let e = Command::new(dir.join("mathdraw-daemon")).args(&args[1..]).exec();
            eprintln!("cannot launch daemon: {e}");
            return ExitCode::FAILURE;
        }
        #[cfg(not(unix))]
        Some("daemon") => {
            eprintln!("mathdraw daemon is not supported on this platform: it requires Unix domain sockets");
            return ExitCode::from(2);
        }
        #[cfg(unix)]
        Some("--check") => match options(&args[1..]) {
            Ok(opts) => return check(dir, opts),
            Err(e) => {
                eprintln!("{e}\n{}", help());
                return ExitCode::from(2);
            }
        },
        #[cfg(not(unix))]
        Some("--check") => {
            eprintln!("mathdraw --check is not supported on this platform: it requires a Unix runtime");
            return ExitCode::from(2);
        }
        _ => {
            eprintln!("{}", help());
            return ExitCode::from(2);
        }
    }
    ExitCode::SUCCESS
}
