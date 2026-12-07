//! JVM options: defaults for every IDE, and more per IDE.
//!
//! They live in plain files, one option per line, in
//! ~/.config/jbtools/vmoptions/: `default.vmoptions` and `<ide>.vmoptions`.
//! An IDE's own options win over the defaults.
//!
//! JetBrains IDEs read extra options from a file in their settings folder
//! (~/.config/JetBrains/RustRover2026.3/rustrover64.vmoptions). jbtools keeps
//! a marked block at the end of that file and leaves the rest of it alone, so
//! options set from inside the IDE survive. The settings folder is never
//! created here: an IDE that finds one skips its offer to import settings from
//! the previous version. Until its first start the options simply wait.

use super::*;

const BEGIN: &str = "# jbtools:begin - managed by jbtools, edits here are overwritten";
const END: &str = "# jbtools:end";

pub fn run(args: &[String]) -> Res<()> {
    let arg = |i: usize| args.get(i).map(String::as_str).unwrap_or("");
    match arg(0) {
        "show" => show(),
        "apply" => {
            apply_all();
            emit(json!({ "event": "done", "action": "vmoptions" }));
            Ok(())
        }
        "heap" => {
            set_heap(arg(1), arg(2))?;
            apply_all();
            emit(json!({ "event": "done", "action": "vmoptions" }));
            Ok(())
        }
        "edit" => edit(arg(1)),
        _ => Err("usage: jbtools vmoptions show | apply | heap <default|ide> <size|none> | edit <default|ide>".to_owned()),
    }
}

fn scope_file(scope: &str) -> Res<PathBuf> {
    if scope != "default" {
        product(scope)?;
    }
    Ok(xdg("XDG_CONFIG_HOME", ".config").join(format!("jbtools/vmoptions/{scope}.vmoptions")))
}

/// The options in a scope's file: no comments, no blanks, nothing that is not
/// an option.
fn options(scope: &str) -> Vec<String> {
    let Ok(text) = scope_file(scope).and_then(|path| fs::read_to_string(path).map_err(|e| e.to_string())) else {
        return Vec::new();
    };
    text.lines()
        .map(str::trim)
        .filter(|line| line.starts_with('-') && line.len() <= 400 && !line.chars().any(char::is_control))
        .map(str::to_owned)
        .collect()
}

/// What makes two options the same setting: `-Xmx2g` and `-Xmx8g`,
/// `-XX:+Foo` and `-XX:-Foo`, `-Dkey=a` and `-Dkey=b`.
fn key(option: &str) -> String {
    for prefix in ["-Xmx", "-Xms", "-Xss", "-Xmn"] {
        if option.starts_with(prefix) {
            return prefix.to_owned();
        }
    }
    if let Some(flag) = option.strip_prefix("-XX:") {
        let name = flag.trim_start_matches(['+', '-']);
        return format!("-XX:{}", name.split('=').next().unwrap_or(name));
    }
    if option.starts_with("-D") {
        return option.split('=').next().unwrap_or(option).to_owned();
    }
    option.to_owned()
}

/// The defaults with the IDE's own options laid over them.
fn merged(id: &str) -> Vec<String> {
    let mut result: Vec<String> = Vec::new();
    for option in options("default").into_iter().chain(options(id)) {
        match result.iter_mut().find(|existing| key(existing) == key(&option)) {
            Some(existing) => *existing = option,
            None => result.push(option),
        }
    }
    result
}

fn heap_of(options: &[String]) -> String {
    options
        .iter()
        .rev()
        .find_map(|option| option.strip_prefix("-Xmx"))
        .map(plain)
        .unwrap_or_default()
}

/// Where the IDE reads its extra options from, when its settings folder exists.
fn target(ide: &Installed) -> Option<PathBuf> {
    let folder = xdg("XDG_CONFIG_HOME", ".config").join("JetBrains").join(ide.data_dir.as_ref()?);
    let file = ide.vm_options_file.as_ref()?;
    folder.is_dir().then(|| folder.join(file))
}

/// "applied", "pending" (the IDE has not been started yet) or "none".
fn apply(id: &str) -> &'static str {
    let Some(ide) = installed(id) else { return "none" };
    let wanted = merged(id);
    let Some(path) = target(&ide) else {
        return if wanted.is_empty() { "none" } else { "pending" };
    };

    let existing = fs::read_to_string(&path).unwrap_or_default();
    let mut lines: Vec<&str> = Vec::new();
    let mut inside = false;
    for line in existing.lines() {
        if line.starts_with("# jbtools:begin") {
            inside = true;
        } else if line.starts_with("# jbtools:end") {
            inside = false;
        } else if !inside {
            lines.push(line);
        }
    }
    while lines.last().is_some_and(|line| line.trim().is_empty()) {
        lines.pop();
    }

    let mut text = lines.join("\n");
    if !text.is_empty() {
        text.push('\n');
    }
    if !wanted.is_empty() {
        // Last in the file, so these win over an earlier line for the same setting.
        text.push_str(&format!("{BEGIN}\n{}\n{END}\n", wanted.join("\n")));
    }
    if text != existing && !(text.is_empty() && !path.exists()) {
        let _ = fs::write(&path, text);
    }
    if wanted.is_empty() { "none" } else { "applied" }
}

/// Brings every installed IDE's options file up to date. Cheap, and called
/// whenever something may have changed: an install, a launch, an edit.
pub fn apply_all() {
    for product in PRODUCTS {
        apply(product.id);
    }
}

fn show() -> Res<()> {
    let defaults = options("default");
    let mut scopes = vec![json!({
        "id": "default",
        "name": "",
        "heap": heap_of(&defaults),
        "count": defaults.len(),
        "state": "",
    })];
    for product in PRODUCTS {
        if installed(product.id).is_none() {
            continue;
        }
        let own = options(product.id);
        scopes.push(json!({
            "id": product.id,
            "name": product.name,
            "heap": heap_of(&own),
            "count": own.len(),
            "state": apply(product.id),
        }));
    }
    emit(json!({ "scopes": scopes }));
    Ok(())
}

const HEADER: &str = "# JVM options set through jbtools, one per line. Lines starting with # are ignored.\n# They take effect the next time the IDE starts.\n";

fn ensure_file(scope: &str) -> Res<PathBuf> {
    let path = scope_file(scope)?;
    if !path.exists() {
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent).map_err(|e| e.to_string())?;
        }
        fs::write(&path, HEADER).map_err(|e| format!("{}: {e}", path.display()))?;
    }
    Ok(path)
}

/// Sets the maximum heap for a scope, or with "none" leaves it to the next
/// scope down: the defaults, then the IDE's own built-in value.
fn set_heap(scope: &str, size: &str) -> Res<()> {
    let size = size.to_ascii_lowercase();
    let valid = size.len() >= 2
        && size.len() <= 7
        && size.ends_with(['m', 'g'])
        && size[..size.len() - 1].chars().all(|c| c.is_ascii_digit());
    if size != "none" && !valid {
        return Err(format!("Not a heap size: {size} (use something like 4g or 2048m)"));
    }

    let path = ensure_file(scope)?;
    let text = fs::read_to_string(&path).map_err(|e| e.to_string())?;
    let mut lines: Vec<String> = text
        .lines()
        .filter(|line| !line.trim().starts_with("-Xmx"))
        .map(str::to_owned)
        .collect();
    if size != "none" {
        lines.push(format!("-Xmx{size}"));
    }
    fs::write(&path, lines.join("\n") + "\n").map_err(|e| format!("{}: {e}", path.display()))
}

fn edit(scope: &str) -> Res<()> {
    let path = ensure_file(scope)?;
    Command::new("omarchy-launch-editor")
        .arg(&path)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .process_group(0)
        .spawn()
        .or_else(|_| Command::new("xdg-open").arg(&path).process_group(0).spawn())
        .map_err(|e| format!("Could not open an editor: {e}"))?;
    emit(json!({ "event": "done", "action": "edit", "path": path }));
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn same_setting_same_key() {
        assert_eq!(key("-Xmx2g"), key("-Xmx8192m"));
        assert_eq!(key("-XX:+UseZGC"), key("-XX:-UseZGC"));
        assert_eq!(key("-XX:ReservedCodeCacheSize=512m"), key("-XX:ReservedCodeCacheSize=1g"));
        assert_eq!(key("-Dawt.toolkit.name=auto"), key("-Dawt.toolkit.name=WLToolkit"));
        assert_ne!(key("-Xmx2g"), key("-Xms2g"));
        assert_ne!(key("-Da=1"), key("-Db=1"));
    }

    #[test]
    fn reads_the_heap() {
        let options = vec!["-Xms256m".to_owned(), "-Xmx4g".to_owned()];
        assert_eq!(heap_of(&options), "4g");
        assert_eq!(heap_of(&[]), "");
    }
}
