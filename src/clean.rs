//! Freeing the space old IDE versions leave behind.
//!
//! Each major version of an IDE gets its own folders: settings in
//! ~/.config/JetBrains, caches in ~/.cache/JetBrains and plugins in
//! ~/.local/share/JetBrains. After an upgrade the old ones stay.
//!
//! Settings are never touched: a newer version finds them there and offers to
//! import them. The old caches and plugins go only once the installed version
//! has settings of its own, which means it has been started and has imported
//! what it wanted (plugins included).

use super::*;

struct Leftover {
    product: &'static Product,
    kind: &'static str,
    path: PathBuf,
    size: u64,
    reclaimable: bool,
}

pub fn run(dry_run: bool) -> Res<()> {
    let leftovers = find();
    let total = |reclaimable: bool| -> u64 {
        leftovers.iter().filter(|l| l.reclaimable == reclaimable).map(|l| l.size).sum()
    };

    if dry_run {
        let items: Vec<Value> = leftovers
            .iter()
            .map(|l| {
                json!({
                    "ide": l.product.id,
                    "name": l.product.name,
                    "kind": l.kind,
                    "folder": l.path.file_name().map(|n| n.to_string_lossy().into_owned()),
                    "path": l.path,
                    "size": l.size,
                    "reclaimable": l.reclaimable,
                })
            })
            .collect();
        emit(json!({ "items": items, "reclaimable": total(true), "kept": total(false) }));
        return Ok(());
    }

    let mut freed = 0;
    for leftover in leftovers.iter().filter(|l| l.reclaimable) {
        fs::remove_dir_all(&leftover.path).map_err(|e| format!("{}: {e}", leftover.path.display()))?;
        freed += leftover.size;
    }
    emit(json!({ "event": "done", "action": "clean", "freed": freed }));
    Ok(())
}

fn find() -> Vec<Leftover> {
    let config = xdg("XDG_CONFIG_HOME", ".config").join("JetBrains");
    let places = [
        ("cache", xdg("XDG_CACHE_HOME", ".cache").join("JetBrains")),
        ("plugins", xdg("XDG_DATA_HOME", ".local/share").join("JetBrains")),
    ];
    let mut leftovers = Vec::new();

    for product in PRODUCTS {
        // Only IDEs installed here: an IDE from elsewhere may still use its folders.
        let Some(current) = installed(product.id).and_then(|ide| ide.data_dir) else {
            continue;
        };
        let Some(current_version) = folder_version(product, &current) else {
            continue;
        };
        let imported = config.join(&current).is_dir();

        for (kind, place) in &places {
            for entry in fs::read_dir(place).into_iter().flatten().filter_map(Result::ok) {
                let name = entry.file_name().to_string_lossy().into_owned();
                let older = folder_version(product, &name).is_some_and(|version| version < current_version);
                // A real folder, not a link to somewhere else.
                let is_dir = entry.file_type().is_ok_and(|kind| kind.is_dir());
                if !older || !is_dir {
                    continue;
                }
                leftovers.push(Leftover {
                    product,
                    kind,
                    size: dir_size(&entry.path()),
                    path: entry.path(),
                    reclaimable: imported,
                });
            }
        }
    }
    leftovers
}

/// "RustRover2026.3" -> [2026, 3]; nothing for another product's folder, such
/// as "PyCharmCE2024.1" when looking for PyCharm.
pub fn folder_version(product: &Product, folder: &str) -> Option<Vec<u32>> {
    let version = folder.strip_prefix(product.config_prefix)?;
    if !version.starts_with(|c: char| c.is_ascii_digit()) {
        return None;
    }
    version.split('.').map(|part| part.parse().ok()).collect()
}

/// Bytes on disk under a folder, without following links out of it.
fn dir_size(dir: &Path) -> u64 {
    let mut total = 0;
    let mut pending = vec![dir.to_path_buf()];
    while let Some(dir) = pending.pop() {
        for entry in fs::read_dir(&dir).into_iter().flatten().filter_map(Result::ok) {
            let Ok(meta) = entry.metadata() else { continue };
            if meta.is_dir() {
                pending.push(entry.path());
            } else {
                total += meta.len();
            }
        }
    }
    total
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_folder_versions() {
        let pycharm = PRODUCTS.iter().find(|p| p.id == "pycharm").unwrap();
        assert_eq!(folder_version(pycharm, "PyCharm2026.3"), Some(vec![2026, 3]));
        assert_eq!(folder_version(pycharm, "PyCharmCE2024.1"), None);
        assert_eq!(folder_version(pycharm, "RustRover2026.3"), None);
        assert!(folder_version(pycharm, "PyCharm2025.12") < folder_version(pycharm, "PyCharm2026.1"));
    }
}
