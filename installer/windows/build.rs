fn main() {
    println!("cargo:rerun-if-changed=payload.zip");
    println!("cargo:rerun-if-changed=../../windows/runner/resources/app_icon.ico");

    #[cfg(windows)]
    {
        let mut res = winres::WindowsResource::new();
        res.set_icon("../../windows/runner/resources/app_icon.ico");
        res.set("ProductName", "Quick Share");
        res.set("FileDescription", "Quick Share Setup");
        res.set("ProductVersion", "1.0.2757.0");
        res.set("FileVersion", "1.0.2757.0");
        if let Err(e) = res.compile() {
            println!("cargo:warning=winres icon embedding skipped: {e}");
        }
    }
}
