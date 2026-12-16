use aweui_framework::ipc::{send_request, IpcRequest, IpcResponse};
use aweui_framework::system_status::fetch_system_status;

fn main() {
    aweui_framework::init();
    println!("========================================");
    println!("         AWEUI Control Center           ");
    println!("========================================");

    let socket = "/tmp/aweui-ipc.sock";
    println!("[Control Center] System Quick Service Status:");

    // Check network interface. Presence of an interface is NOT
    // connectivity and NOT AWENET status; the backend lines below
    // carry the authoritative (currently NOT-CONNECTED) AWENET state.
    if std::path::Path::new("/sys/class/net/eth0").exists() || std::path::Path::new("/sys/class/net/wlan0").exists() {
        println!(" [Network] Primary network interface present (connectivity not proven).");
    } else {
        println!(" [Network] No eth0/wlan0 interface present.");
    }

    // Real system backend: packages/diagnostics/identity/AWENET via
    // /usr/bin/awe-system-status --json. Missing or contradictory
    // backend renders UNAVAILABLE, never OK (no mock data).
    for line in fetch_system_status().control_center_lines() {
        println!(" [System] {}", line);
    }

    match send_request(socket, IpcRequest::ToggleControlCenter) {
        Ok(IpcResponse::Success(msg)) => println!(" IPC Status: {}", msg),
        _ => println!(" IPC Status: Offline mode (compositor socket inactive)"),
    }
}
