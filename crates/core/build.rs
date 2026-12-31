//! History の永続キャッシュの形式の指紋を渡す（`build/format.rs`）。

#[path = "build/format.rs"]
mod format;

fn main() {
    println!("cargo:rerun-if-changed=build/format.rs");
    let manifest = std::path::PathBuf::from(std::env::var_os("CARGO_MANIFEST_DIR").unwrap());
    format::emit(manifest.parent().unwrap());
}
