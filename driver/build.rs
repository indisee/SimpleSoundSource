//! Generates the CoreAudio plug-in bindings from the macOS SDK headers.

use std::env;
use std::path::PathBuf;
use std::process::Command;

fn main() {
    println!("cargo:rerun-if-changed=build.rs");
    println!("cargo:rerun-if-env-changed=SDKROOT");
    println!("cargo:rustc-link-lib=framework=CoreAudio");
    println!("cargo:rustc-link-lib=framework=CoreFoundation");
    // Without this the linker records the absolute path of the build directory.
    println!("cargo:rustc-cdylib-link-arg=-Wl,-install_name,@rpath/SimpleSoundSource");

    let out = PathBuf::from(env::var_os("OUT_DIR").expect("OUT_DIR is set by cargo"));
    bindgen::Builder::default()
        .header_contents(
            "driver.h",
            "#include <CoreAudio/AudioServerPlugIn.h>\n\
             #include <dispatch/dispatch.h>\n\
             #include <mach/mach_time.h>\n",
        )
        .clang_args(["-isysroot", &sdk_path()])
        .allowlist_item("AudioServerPlugIn.*")
        .allowlist_item("AudioObject.*")
        .allowlist_item("kAudio.*")
        .allowlist_type("AudioStreamBasicDescription")
        .allowlist_type("AudioStreamRangedDescription")
        .allowlist_type("AudioValueRange")
        .allowlist_type("AudioChannelLayout")
        .allowlist_function("CFEqual")
        .allowlist_function("CFRelease")
        .allowlist_function("CFStringCreateWithBytes")
        .allowlist_function("CFStringGetCString")
        .allowlist_function("CFUUIDCreateFromUUIDBytes")
        .allowlist_function("CFUUIDGetUUIDBytes")
        .allowlist_var("kCFStringEncodingUTF8")
        .allowlist_function("dispatch_async_f")
        .allowlist_function("dispatch_get_global_queue")
        .allowlist_function("mach_absolute_time")
        .allowlist_function("mach_timebase_info")
        .formatter(bindgen::Formatter::Prettyplease)
        .generate_comments(false)
        .generate()
        .expect("bindgen failed on CoreAudio/AudioServerPlugIn.h")
        .write_to_file(out.join("bindings.rs"))
        .expect("cannot write bindings.rs");
}

fn sdk_path() -> String {
    if let Ok(path) = env::var("SDKROOT") {
        return path;
    }
    let output = Command::new("xcrun")
        .args(["--sdk", "macosx", "--show-sdk-path"])
        .output()
        .expect("xcrun is part of the Xcode command line tools");
    assert!(output.status.success(), "xcrun found no macOS SDK");
    String::from_utf8(output.stdout)
        .expect("the SDK path is UTF-8")
        .trim()
        .to_owned()
}
