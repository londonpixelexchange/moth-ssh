fn main() {
    if std::env::var_os("CARGO_FEATURE_UPSTREAM_MOSH").is_none() {
        return;
    }
    println!("cargo:rerun-if-env-changed=MOTH_MOSH_DIR");
    let target = std::env::var("TARGET").unwrap();
    let dir = std::path::PathBuf::from(
        std::env::var_os("MOTH_MOSH_DIR").expect("Run scripts/mosh-core.sh first"),
    )
    .join(&target);
    let archive = dir.join("libmosh_core.a");
    let inputs = [
        "src/live/mosh_bridge.cc",
        "scripts/mosh-core.sh",
        "scripts/mosh-failures.py",
    ];
    for input in inputs {
        println!("cargo:rerun-if-changed={input}");
    }
    let stamp = dir.join("inputs.sha256");
    println!("cargo:rerun-if-changed={}", stamp.display());
    let hashes = std::process::Command::new("/usr/bin/shasum")
        .args(["-a", "256"])
        .args(inputs)
        .arg(&archive)
        .output()
        .unwrap();
    assert!(hashes.status.success());
    let text = String::from_utf8(hashes.stdout).unwrap();
    let hashes = text
        .lines()
        .map(|l| l.split_whitespace().next().unwrap())
        .collect::<Vec<_>>()
        .join("\n");
    assert_eq!(
        std::fs::read_to_string(stamp)
            .expect("Run scripts/mosh-core.sh first")
            .trim(),
        format!("{target}\n{hashes}"),
        "Rebuild the upstream Mosh core"
    );
    println!("cargo:rerun-if-changed={}", archive.display());
    println!("cargo:rustc-link-search=native={}", dir.display());
    for lib in ["static=mosh_core", "c++", "z", "framework=CoreFoundation"] {
        println!("cargo:rustc-link-lib={lib}");
    }
}
