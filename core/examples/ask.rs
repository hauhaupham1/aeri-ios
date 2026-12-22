//! Try the core from a computer: `cargo run --example ask -- '{"op":"search","query":"…"}'`
use std::sync::Arc;

#[tokio::main]
async fn main() {
    let dir = std::env::temp_dir().join("aeri-core");
    std::fs::create_dir_all(&dir).unwrap();
    aeri_core::init(&dir, "America/Chicago", "en", "US");
    for request in std::env::args().skip(1) {
        println!("{}", aeri_core::call(&request, Arc::new(|p| eprintln!("{p:.2}"))).await);
    }
}
