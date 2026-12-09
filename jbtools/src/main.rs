//! jbtools: install, update, remove and launch JetBrains IDEs.
//!
//! Every command talks JSON on stdout so the Omarchy bar widget can follow
//! along: `list` and `projects` print one object, the others print one event per line
//! (`progress`, `phase`, `done`, `error`).

mod clean;
mod vmoptions;

use std::collections::HashSet;
use std::fs::{self, File};
use std::io::{self, Read, Write};
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode, Stdio};
use std::time::{Duration, Instant};

use serde_json::{json, Value};
use sha2::{Digest, Sha256};

struct Product {
    id: &'static str,
    code: &'static str,
    name: &'static str,
    /// What the IDE's folder in ~/.config/JetBrains starts with, before the version.
    config_prefix: &'static str,
}

const PRODUCTS: &[Product] = &[
    Product { id: "idea", code: "IIU", name: "IntelliJ IDEA", config_prefix: "IntelliJIdea" },
    Product { id: "pycharm", code: "PCP", name: "PyCharm", config_prefix: "PyCharm" },
    Product { id: "webstorm", code: "WS", name: "WebStorm", config_prefix: "WebStorm" },
    Product { id: "clion", code: "CL", name: "CLion", config_prefix: "CLion" },
    Product { id: "rustrover", code: "RR", name: "RustRover", config_prefix: "RustRover" },
    Product { id: "goland", code: "GO", name: "GoLand", config_prefix: "GoLand" },
    Product { id: "phpstorm", code: "PS", name: "PhpStorm", config_prefix: "PhpStorm" },
    Product { id: "rider", code: "RD", name: "Rider", config_prefix: "Rider" },
    Product { id: "rubymine", code: "RM", name: "RubyMine", config_prefix: "RubyMine" },
    Product { id: "datagrip", code: "DG", name: "DataGrip", config_prefix: "DataGrip" },
];

const FEED_URL: &str = "https://data.services.jetbrains.com/products/releases";
const DOWNLOAD_HOSTS: &[&str] = &[
    "https://download.jetbrains.com/",
    "https://download-cdn.jetbrains.com/",
];
const FEED_LIMIT: u64 = 4 * 1024 * 1024;
const PROGRESS_EVERY: Duration = Duration::from_millis(150);

type Res<T> = Result<T, String>;

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let arg = |i: usize| args.get(i).map(String::as_str).unwrap_or("");
    let id = arg(1);

    let result = match arg(0) {
        "list" => list(args.iter().any(|a| a == "--offline")),
        "install" | "update" => install(id),
        "remove" => remove(id),
        "launch" => launch(id, None),
        "open" => launch(id, Some(arg(2))),
        "projects" => projects(),
        "clean" => clean::run(args.iter().any(|a| a == "--dry-run")),
        "vmoptions" => vmoptions::run(&args[1..]),
        _ => {
            eprintln!("usage: jbtools list [--offline] | install <ide> | update <ide> | remove <ide> | launch <ide> | projects | open <ide> <path> | clean [--dry-run] | vmoptions ...");
            eprintln!("ides: {}", PRODUCTS.iter().map(|p| p.id).collect::<Vec<_>>().join(", "));
            return ExitCode::from(2);
        }
    };

    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(message) => {
            emit(json!({ "event": "error", "id": id, "message": message }));
            ExitCode::FAILURE
        }
    }
}

fn emit(value: Value) {
    let mut out = io::stdout().lock();
    let _ = writeln!(out, "{value}");
    let _ = out.flush();
}

// ---- Paths -----------------------------------------------------------------

fn home() -> PathBuf {
    PathBuf::from(std::env::var_os("HOME").unwrap_or_default())
}

fn xdg(var: &str, fallback: &str) -> PathBuf {
    match std::env::var_os(var) {
        Some(dir) if !dir.is_empty() => PathBuf::from(dir),
        _ => home().join(fallback),
    }
}

fn apps_dir() -> PathBuf {
    xdg("XDG_DATA_HOME", ".local/share").join("jbtools/apps")
}

fn cache_dir() -> PathBuf {
    xdg("XDG_CACHE_HOME", ".cache").join("jbtools")
}

fn desktop_file(id: &str) -> PathBuf {
    xdg("XDG_DATA_HOME", ".local/share").join(format!("applications/jbtools-{id}.desktop"))
}

fn product(id: &str) -> Res<&'static Product> {
    PRODUCTS
        .iter()
        .find(|p| p.id == id)
        .ok_or_else(|| format!("unknown IDE: {id}"))
}

// ---- Release feed ----------------------------------------------------------

struct Release {
    version: String,
    build: String,
    link: String,
    checksum_link: String,
    size: u64,
}

fn agent() -> ureq::Agent {
    ureq::AgentBuilder::new()
        .timeout_connect(Duration::from_secs(15))
        .timeout_read(Duration::from_secs(60))
        .user_agent(concat!("jbtools/", env!("CARGO_PKG_VERSION")))
        .build()
}

/// The feed for every product, and why it is stale when the network failed.
/// A fetched feed is cached so the widget can show versions without going
/// online.
fn feed(offline: bool) -> (Value, Option<String>) {
    let cached = cache_dir().join("releases.json");
    let read_cache = || {
        fs::read_to_string(&cached)
            .ok()
            .and_then(|text| serde_json::from_str(&text).ok())
            .unwrap_or(Value::Null)
    };
    if offline {
        return (read_cache(), None);
    }

    let codes: Vec<&str> = PRODUCTS.iter().map(|p| p.code).collect();
    let url = format!("{FEED_URL}?code={}&latest=true&type=release", codes.join(","));
    let fetched = agent()
        .get(&url)
        .call()
        .map_err(|e| e.to_string())
        .and_then(|response| {
            let mut text = String::new();
            response
                .into_reader()
                .take(FEED_LIMIT)
                .read_to_string(&mut text)
                .map_err(|e| e.to_string())?;
            serde_json::from_str::<Value>(&text).map_err(|e| e.to_string())
        });

    match fetched {
        Ok(value) => {
            let _ = fs::create_dir_all(cache_dir());
            let _ = fs::write(&cached, value.to_string());
            (value, None)
        }
        Err(error) => (read_cache(), Some(format!("Could not reach JetBrains: {error}"))),
    }
}

/// Versions end up in the widget and in file names: keep them plain.
fn plain(text: &str) -> String {
    text.chars()
        .filter(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '-' | '_' | ' '))
        .take(40)
        .collect()
}

fn trusted(link: &str) -> bool {
    DOWNLOAD_HOSTS.iter().any(|host| link.starts_with(host))
}

fn latest(feed: &Value, product: &Product) -> Option<Release> {
    let release = feed.get(product.code)?.get(0)?;
    let platform = match std::env::consts::ARCH {
        "aarch64" => "linuxARM64",
        _ => "linux",
    };
    let download = release.get("downloads")?.get(platform)?;
    let text = |value: &Value, key: &str| value.get(key).and_then(Value::as_str).map(str::to_owned);

    let link = text(download, "link")?;
    let checksum_link = text(download, "checksumLink")?;
    if !trusted(&link) || !trusted(&checksum_link) {
        return None;
    }
    Some(Release {
        version: plain(&text(release, "version")?),
        build: plain(&text(release, "build")?),
        link,
        checksum_link,
        size: download.get("size").and_then(Value::as_u64).unwrap_or(0),
    })
}

// ---- Installed IDEs --------------------------------------------------------

struct Installed {
    version: String,
    build: String,
    launcher: PathBuf,
    icon: Option<PathBuf>,
    wm_class: Option<String>,
    /// The IDE's folder name in ~/.config/JetBrains and friends: "RustRover2026.3".
    data_dir: Option<String>,
    /// The name of its options file there: "rustrover64.vmoptions".
    vm_options_file: Option<String>,
}

/// Reads the `product-info.json` every JetBrains IDE ships at its root.
fn installed_at(dir: &Path) -> Option<Installed> {
    let info: Value = serde_json::from_str(&fs::read_to_string(dir.join("product-info.json")).ok()?).ok()?;
    let text = |value: &Value, key: &str| value.get(key).and_then(Value::as_str).map(str::to_owned);
    // Paths come from the archive: only ones that stay inside the IDE's folder.
    let inside = |relative: String| {
        let path = Path::new(&relative);
        let safe = path.is_relative() && !relative.split('/').any(|part| part == "..");
        safe.then(|| dir.join(path))
    };

    let launch = info
        .get("launch")
        .and_then(Value::as_array)
        .and_then(|entries| {
            entries
                .iter()
                .find(|e| e.get("os").and_then(Value::as_str) == Some("Linux"))
                .or_else(|| entries.first())
        })?;
    let launcher = inside(text(launch, "launcherPath")?)?;
    if !launcher.is_file() {
        return None;
    }

    Some(Installed {
        version: plain(&text(&info, "version")?),
        build: plain(&text(&info, "buildNumber").unwrap_or_default()),
        launcher,
        icon: text(&info, "svgIconPath").and_then(inside).filter(|p| p.is_file()),
        wm_class: text(launch, "startupWmClass").map(|c| plain(&c)).filter(|c| !c.is_empty()),
        data_dir: text(&info, "dataDirectoryName").filter(|name| file_name_only(name)),
        vm_options_file: text(launch, "vmOptionsFilePath")
            .and_then(|path| path.rsplit('/').next().map(str::to_owned))
            .filter(|name| file_name_only(name)),
    })
}

fn installed(id: &str) -> Option<Installed> {
    installed_at(&apps_dir().join(id))
}

/// A plain name, safe to join onto a folder.
fn file_name_only(name: &str) -> bool {
    !name.is_empty() && name != "." && name != ".." && !name.contains('/') && name == plain(name)
}

/// The IDEs with a process running out of their install folder.
fn running() -> HashSet<String> {
    let apps = apps_dir();
    let mut ids = HashSet::new();
    for entry in fs::read_dir("/proc").into_iter().flatten().filter_map(Result::ok) {
        if !entry.file_name().to_string_lossy().bytes().all(|b| b.is_ascii_digit()) {
            continue;
        }
        let Ok(exe) = fs::read_link(entry.path().join("exe")) else {
            continue;
        };
        if let Some(id) = exe.strip_prefix(&apps).ok().and_then(|rest| rest.components().next()) {
            ids.insert(id.as_os_str().to_string_lossy().into_owned());
        }
    }
    ids
}

fn refuse_if_running(product: &Product) -> Res<()> {
    if running().contains(product.id) {
        return Err(format!("{} is running. Close it first.", product.name));
    }
    Ok(())
}

/// Brings a running IDE's window to the front: the one used last, when it has
/// several. Only Hyprland is asked.
fn focus(wm_class: &str) -> bool {
    let hyprctl = |args: &[&str]| {
        Command::new("hyprctl")
            .args(args)
            .stdin(Stdio::null())
            .stderr(Stdio::null())
            .output()
            .ok()
            .filter(|output| output.status.success())
            .map(|output| String::from_utf8_lossy(&output.stdout).into_owned())
    };
    let Some(clients) = hyprctl(&["clients", "-j"]).and_then(|text| serde_json::from_str::<Value>(&text).ok()) else {
        return false;
    };
    let Some(address) = last_used_window(&clients, wm_class) else {
        return false;
    };

    // Hyprland configured in Lua takes a Lua call; older ones the plain form.
    let lua = format!("hl.dsp.focus({{ window = \"address:{address}\" }})");
    let plain = format!("address:{address}");
    [vec!["dispatch", lua.as_str()], vec!["dispatch", "focuswindow", plain.as_str()]]
        .iter()
        .any(|args| hyprctl(args).is_some_and(|reply| reply.trim() == "ok"))
}

fn last_used_window(clients: &Value, wm_class: &str) -> Option<String> {
    clients
        .as_array()?
        .iter()
        .filter(|client| client.get("class").and_then(Value::as_str) == Some(wm_class))
        .min_by_key(|client| client.get("focusHistoryID").and_then(Value::as_i64).unwrap_or(i64::MAX))
        .and_then(|client| client.get("address")?.as_str())
        .filter(|address| address.starts_with("0x") && address[2..].chars().all(|c| c.is_ascii_hexdigit()))
        .map(str::to_owned)
}

// ---- Commands --------------------------------------------------------------

fn list(offline: bool) -> Res<()> {
    let (feed, error) = feed(offline);
    let running = running();
    let ides: Vec<Value> = PRODUCTS
        .iter()
        .map(|product| {
            let latest = latest(&feed, product);
            let installed = installed(product.id);
            let update = match (&installed, &latest) {
                (Some(have), Some(new)) => !have.build.is_empty() && !new.build.is_empty() && have.build != new.build,
                _ => false,
            };
            json!({
                "id": product.id,
                "name": product.name,
                "installed": installed.map(|i| i.version).unwrap_or_default(),
                "latest": latest.as_ref().map(|l| l.version.clone()).unwrap_or_default(),
                "size": latest.map(|l| l.size).unwrap_or(0),
                "update": update,
                "running": running.contains(product.id),
            })
        })
        .collect();
    emit(json!({ "ides": ides, "error": error }));
    Ok(())
}

fn install(id: &str) -> Res<()> {
    let product = product(id)?;
    // An update swaps the IDE's files; not underneath a running one.
    refuse_if_running(product)?;
    let (feed, feed_error) = feed(false);
    let release = latest(&feed, product)
        .ok_or_else(|| feed_error.unwrap_or_else(|| format!("No Linux download listed for {}", product.name)))?;

    let apps = apps_dir();
    let cache = cache_dir();
    fs::create_dir_all(&apps).map_err(|e| format!("{}: {e}", apps.display()))?;
    fs::create_dir_all(&cache).map_err(|e| format!("{}: {e}", cache.display()))?;

    let archive = cache.join(format!("{id}.tar.gz.part"));
    let staging = apps.join(format!(".{id}.new"));
    let previous = apps.join(format!(".{id}.old"));
    let target = apps.join(id);
    let cleanup = || {
        let _ = fs::remove_file(&archive);
        let _ = fs::remove_dir_all(&staging);
    };
    cleanup();

    let result = (|| {
        let digest = download(id, &release, &archive)?;

        emit(json!({ "event": "phase", "id": id, "phase": "verify" }));
        let expected = checksum(&release.checksum_link)?;
        if digest != expected {
            return Err("Checksum mismatch: the download is corrupt or was tampered with".to_owned());
        }

        unpack(id, &archive, &staging)?;
        let unpacked = single_dir(&staging)?;
        if installed_at(&unpacked).is_none() {
            return Err("The archive does not look like a JetBrains IDE".to_owned());
        }

        // Swap the new version in, keeping the old one until the new is in place.
        let _ = fs::remove_dir_all(&previous);
        if target.exists() {
            fs::rename(&target, &previous).map_err(|e| e.to_string())?;
        }
        if let Err(error) = fs::rename(&unpacked, &target) {
            let _ = fs::rename(&previous, &target);
            return Err(error.to_string());
        }
        let _ = fs::remove_dir_all(&previous);
        Ok(())
    })();
    cleanup();
    result?;

    let now = installed(id).ok_or("Installed, but the IDE could not be read back")?;
    write_desktop_file(product, &now)?;
    vmoptions::apply_all();
    emit(json!({ "event": "done", "id": id, "action": "install", "version": now.version }));
    Ok(())
}

/// Streams the archive to disk, reporting progress, and returns its SHA-256.
fn download(id: &str, release: &Release, to: &Path) -> Res<String> {
    let response = agent().get(&release.link).call().map_err(|e| e.to_string())?;
    let total = response
        .header("Content-Length")
        .and_then(|length| length.parse::<u64>().ok())
        .unwrap_or(release.size);
    let mut reader = response.into_reader();
    let mut file = File::create(to).map_err(|e| format!("{}: {e}", to.display()))?;
    let mut hasher = Sha256::new();
    let mut buffer = vec![0u8; 256 * 1024];
    let mut done = 0u64;
    let mut reported = Instant::now() - PROGRESS_EVERY;

    loop {
        let read = reader.read(&mut buffer).map_err(|e| format!("Download failed: {e}"))?;
        if read == 0 {
            break;
        }
        file.write_all(&buffer[..read]).map_err(|e| format!("{}: {e}", to.display()))?;
        hasher.update(&buffer[..read]);
        done += read as u64;
        if reported.elapsed() >= PROGRESS_EVERY {
            reported = Instant::now();
            progress(id, "download", done, total);
        }
    }
    progress(id, "download", done, total.max(done));
    if total > 0 && done < total {
        return Err("Download ended early".to_owned());
    }

    Ok(hasher.finalize().iter().map(|byte| format!("{byte:02x}")).collect())
}

fn progress(id: &str, phase: &str, done: u64, total: u64) {
    emit(json!({ "event": "progress", "id": id, "phase": phase, "done": done, "total": total }));
}

fn checksum(link: &str) -> Res<String> {
    let mut text = String::new();
    agent()
        .get(link)
        .call()
        .map_err(|e| e.to_string())?
        .into_reader()
        .take(4096)
        .read_to_string(&mut text)
        .map_err(|e| e.to_string())?;
    let sum = text.split_whitespace().next().unwrap_or("").to_ascii_lowercase();
    if sum.len() == 64 && sum.chars().all(|c| c.is_ascii_hexdigit()) {
        Ok(sum)
    } else {
        Err("JetBrains sent no usable checksum".to_owned())
    }
}

/// Counts the compressed bytes read, which is what unpacking progress is
/// measured in.
struct Counting<'a> {
    inner: File,
    id: &'a str,
    done: u64,
    total: u64,
    reported: Instant,
}

impl Read for Counting<'_> {
    fn read(&mut self, buffer: &mut [u8]) -> io::Result<usize> {
        let read = self.inner.read(buffer)?;
        self.done += read as u64;
        if self.reported.elapsed() >= PROGRESS_EVERY {
            self.reported = Instant::now();
            progress(self.id, "unpack", self.done, self.total);
        }
        Ok(read)
    }
}

fn unpack(id: &str, archive: &Path, into: &Path) -> Res<()> {
    let file = File::open(archive).map_err(|e| e.to_string())?;
    let total = file.metadata().map(|m| m.len()).unwrap_or(0);
    progress(id, "unpack", 0, total);
    fs::create_dir_all(into).map_err(|e| e.to_string())?;
    let reader = Counting { inner: file, id, done: 0, total, reported: Instant::now() };
    // `unpack` refuses entries that would land outside `into`.
    tar::Archive::new(flate2::read::GzDecoder::new(reader))
        .unpack(into)
        .map_err(|e| format!("Unpacking failed: {e}"))?;
    progress(id, "unpack", total, total);
    Ok(())
}

fn single_dir(parent: &Path) -> Res<PathBuf> {
    let mut dirs = fs::read_dir(parent)
        .map_err(|e| e.to_string())?
        .filter_map(Result::ok)
        .map(|entry| entry.path())
        .filter(|path| path.is_dir());
    match (dirs.next(), dirs.next()) {
        (Some(dir), None) => Ok(dir),
        _ => Err("The archive has an unexpected layout".to_owned()),
    }
}

fn write_desktop_file(product: &Product, ide: &Installed) -> Res<()> {
    let path = desktop_file(product.id);
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).map_err(|e| e.to_string())?;
    }
    let mut entry = format!(
        "[Desktop Entry]\nType=Application\nName={}\nComment=Installed by jbtools\nExec=\"{}\" %f\nTerminal=false\nStartupNotify=true\nCategories=Development;IDE;\n",
        product.name,
        ide.launcher.display(),
    );
    if let Some(icon) = &ide.icon {
        entry.push_str(&format!("Icon={}\n", icon.display()));
    }
    if let Some(wm_class) = &ide.wm_class {
        entry.push_str(&format!("StartupWMClass={wm_class}\n"));
    }
    fs::write(&path, entry).map_err(|e| format!("{}: {e}", path.display()))
}

fn remove(id: &str) -> Res<()> {
    refuse_if_running(product(id)?)?;
    let dir = apps_dir().join(id);
    if dir.exists() {
        fs::remove_dir_all(&dir).map_err(|e| format!("{}: {e}", dir.display()))?;
    }
    let _ = fs::remove_file(desktop_file(id));
    emit(json!({ "event": "done", "id": id, "action": "remove" }));
    Ok(())
}

fn launch(id: &str, project: Option<&str>) -> Res<()> {
    product(id)?;
    let ide = installed(id).ok_or("Not installed")?;
    vmoptions::apply_all();

    // Already running and nothing to open: show its window instead.
    if project.is_none() && running().contains(id) && ide.wm_class.as_deref().is_some_and(focus) {
        emit(json!({ "event": "done", "id": id, "action": "focus" }));
        return Ok(());
    }

    let mut command = Command::new(&ide.launcher);
    if let Some(project) = project {
        if !Path::new(project).is_absolute() || !Path::new(project).exists() {
            return Err(format!("No such project: {project}"));
        }
        command.arg(project);
    }
    command
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        // Its own process group, so it outlives whoever asked for it.
        .process_group(0)
        .spawn()
        .map_err(|e| format!("{}: {e}", ide.launcher.display()))?;
    emit(json!({ "event": "done", "id": id, "action": "launch" }));
    Ok(())
}

// ---- Recent projects -------------------------------------------------------

const PROJECT_LIMIT: usize = 60;

/// The projects the installed IDEs opened last, newest first, read from each
/// IDE's own `recentProjects.xml` (`recentSolutions.xml` for Rider).
fn projects() -> Res<()> {
    let config = xdg("XDG_CONFIG_HOME", ".config").join("JetBrains");
    let home = home().to_string_lossy().into_owned();
    // (path, ide) -> last opened, in milliseconds.
    let mut found: Vec<(String, &Product, u64)> = Vec::new();

    let dirs = fs::read_dir(&config).into_iter().flatten().filter_map(Result::ok);
    for dir in dirs {
        let name = dir.file_name().to_string_lossy().into_owned();
        let Some(product) = PRODUCTS.iter().find(|p| {
            // "PyCharm2026.3", but not "PyCharmCE2024.1".
            name.strip_prefix(p.config_prefix)
                .is_some_and(|rest| rest.starts_with(|c: char| c.is_ascii_digit()))
        }) else {
            continue;
        };
        if installed(product.id).is_none() {
            continue;
        }
        for file in ["recentProjects.xml", "recentSolutions.xml"] {
            let Ok(xml) = fs::read_to_string(dir.path().join("options").join(file)) else {
                continue;
            };
            for (path, opened) in recent_entries(&xml) {
                let path = path.replace("$USER_HOME$", &home);
                match found.iter_mut().find(|(p, ide, _)| *p == path && ide.id == product.id) {
                    Some(entry) => entry.2 = entry.2.max(opened),
                    None => found.push((path, product, opened)),
                }
            }
        }
    }

    found.retain(|(path, _, _)| Path::new(path).is_absolute() && Path::new(path).exists());
    found.sort_by(|a, b| b.2.cmp(&a.2).then_with(|| a.0.cmp(&b.0)));
    found.truncate(PROJECT_LIMIT);

    let projects: Vec<Value> = found
        .iter()
        .map(|(path, product, opened)| {
            let name = Path::new(path)
                .file_name()
                .map(|n| n.to_string_lossy().into_owned())
                .unwrap_or_else(|| path.clone());
            json!({ "path": path, "name": name, "ide": product.id, "ideName": product.name, "opened": opened })
        })
        .collect();
    emit(json!({ "projects": projects }));
    Ok(())
}

/// Every `<entry key="path">` of a recent-projects file with the newest
/// timestamp inside it. The files are simple and machine-written, so they are
/// scanned rather than parsed.
fn recent_entries(xml: &str) -> Vec<(String, u64)> {
    let mut entries = Vec::new();
    let mut chunks = xml.split("<entry key=\"");
    chunks.next();
    for chunk in chunks {
        let Some((key, body)) = chunk.split_once('"') else {
            continue;
        };
        let newest = ["activationTimestamp", "projectOpenTimestamp"]
            .iter()
            .filter_map(|option| {
                let after = body.split_once(&format!("name=\"{option}\" value=\""))?.1;
                after.split_once('"')?.0.parse::<u64>().ok()
            })
            .max()
            .unwrap_or(0);
        entries.push((unescape(key), newest));
    }
    entries
}

fn unescape(text: &str) -> String {
    text.replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&apos;", "'")
        .replace("&amp;", "&")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_recent_projects() {
        let xml = r#"<application>
  <component name="RecentProjectsManager">
    <option name="additionalInfo">
      <map>
        <entry key="$USER_HOME$/Sources/a &amp; b">
          <value>
            <RecentProjectMetaInfo frameTitle="a" opened="true" projectWorkspaceId="x">
              <option name="activationTimestamp" value="200" />
              <option name="buildTimestamp" value="999999" />
              <option name="projectOpenTimestamp" value="150" />
            </RecentProjectMetaInfo>
          </value>
        </entry>
        <entry key="/srv/old">
          <value><RecentProjectMetaInfo><option name="projectOpenTimestamp" value="50" /></RecentProjectMetaInfo></value>
        </entry>
      </map>
    </option>
    <option name="lastOpenedProject" value="$USER_HOME$/Sources/a" />
  </component>
</application>"#;
        assert_eq!(
            recent_entries(xml),
            vec![("$USER_HOME$/Sources/a & b".to_owned(), 200), ("/srv/old".to_owned(), 50)]
        );
    }

    #[test]
    fn picks_the_window_used_last() {
        let clients = json!([
            { "class": "jetbrains-rustrover", "address": "0xaaa", "focusHistoryID": 4 },
            { "class": "jetbrains-rustrover", "address": "0xbbb", "focusHistoryID": 1 },
            { "class": "foot", "address": "0xccc", "focusHistoryID": 0 },
            { "class": "jetbrains-clion", "address": "nonsense", "focusHistoryID": 0 },
        ]);
        assert_eq!(last_used_window(&clients, "jetbrains-rustrover"), Some("0xbbb".to_owned()));
        assert_eq!(last_used_window(&clients, "jetbrains-clion"), None);
        assert_eq!(last_used_window(&clients, "jetbrains-idea"), None);
    }

    #[test]
    fn keeps_versions_plain() {
        assert_eq!(plain("2026.3.1 <b>x</b>"), "2026.3.1 bxb");
    }

    #[test]
    fn trusts_only_jetbrains_downloads() {
        assert!(trusted("https://download.jetbrains.com/rustrover/RustRover-2026.3.1.tar.gz"));
        assert!(!trusted("https://download.jetbrains.com.example.org/x.tar.gz"));
        assert!(!trusted("http://download.jetbrains.com/x.tar.gz"));
    }
}
