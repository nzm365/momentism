// アイコンの描画処理は本体と共有する（src/icon.rs）。
#[allow(dead_code)]
#[path = "src/icon.rs"]
mod icon;

fn main() {
    println!("cargo:rerun-if-changed=src/icon.rs");
    println!("cargo:rerun-if-changed=ui/app.slint");
    println!("cargo:rerun-if-changed=lang");

    let config = slint_build::CompilerConfiguration::new().with_style("fluent-dark".into()).with_bundled_translations("lang");
    slint_build::compile_with_config("ui/app.slint", config).expect("slint build failed");

    // 実行ファイルに埋め込むアイコン。エクスプローラーの表示倍率や DPI ごとに
    // Windows が選べるよう、よく使われるサイズをすべて入れる。
    let out_dir = std::path::PathBuf::from(std::env::var_os("OUT_DIR").expect("OUT_DIR"));
    let ico_path = out_dir.join("app.ico");
    let ico = icon::build_ico(&[16, 20, 24, 32, 40, 48, 64, 256], icon::Style::App);
    std::fs::write(&ico_path, ico).expect("write app.ico");

    let mut resource = winresource::WindowsResource::new();
    resource
        .set_icon(ico_path.to_str().expect("utf-8 path"))
        .set("FileDescription", "Momentism")
        .set("ProductName", "Momentism");
    resource.compile().expect("embed icon resource");
}
