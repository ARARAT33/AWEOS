use aweui_framework::system_status::fetch_system_status;
use std::fs;

fn main() {
    aweui_framework::init();
    println!("========================================");
    println!("          AWEUI Diagnostics             ");
    println!("========================================");

    println!("Checking system integration & Wayland compositor status...");
    // A regular file/directory at the socket path is not a live
    // compositor; require an actual Unix socket. (Presence still
    // does not prove the compositor answers IPC.)
    let socket_present = {
        use std::os::unix::fs::FileTypeExt;
        fs::metadata("/tmp/aweui-ipc.sock")
            .map(|m| m.file_type().is_socket())
            .unwrap_or(false)
    };
    if socket_present {
        println!(" [OK] AWEUI Compositor IPC Socket (/tmp/aweui-ipc.sock) is present.");
    } else {
        println!(" [WARN] AWEUI Compositor IPC Socket is offline.");
    }

    if let Ok(release) = fs::read_to_string("/etc/os-release") {
        println!("\nOS Environment:\n{}", release);
    }

    // Real system backend aggregate (packages/diagnostics/identity/
    // AWENET) via /usr/bin/awe-system-status --json; UNAVAILABLE when
    // the backend is missing or contradicts itself, never mocked OK.
    // Exit code mirrors the backend: 0 OK, 3 INCOMPLETE/UNAVAILABLE,
    // 1 FAIL, so scripts/launchers can trust it.
    let status = fetch_system_status();
    println!("\nSystem Status (awe-system-status):");
    for line in status.control_center_lines() {
        println!(" {}", line);
    }
    std::process::exit(status.exit_code());
}
