//! Desktop access to the shared `awe-system-status --json` backend
//! wiring. The single implementation lives in
//! `aweui_framework::system_status` (also used by the standalone
//! control-center and diagnostics apps); this module only re-exports
//! it so desktop code keeps its `crate::system_status` path and there
//! is exactly one parser / fail-closed policy to maintain. Do not add
//! a second copy of the parsing logic here.

pub use aweui_framework::system_status::*;

#[cfg(test)]
mod tests {
    use super::*;

    /// The desktop path must resolve to the shared implementation:
    /// same fail-closed parsing and same rendered lines, not a fork.
    #[test]
    fn desktop_path_uses_shared_fail_closed_parser() {
        let forged = r#"{"tool":"awe-system-status","status":"OK","surfaces":{"packages":{"status":"NO-DATABASE"},"diagnostics":{"result":"NO-FAILING-CHECKS"},"identity":{"status":"LOCAL-UNAPPROVED-VERIFIED"},"awenet":{"status":"NOT-CONNECTED"}}}"#;
        let status = parse_system_status(forged, Some(0));
        assert!(matches!(status.overall, Overall::Unavailable(_)));
        assert_eq!(status.exit_code(), 3);

        let lines = SystemStatus::unavailable("status not fetched yet").control_center_lines();
        assert_eq!(
            lines[0],
            "System: UNAVAILABLE (status not fetched yet; state NOT known)"
        );
        assert!(lines.iter().all(|line| !line.contains("System: OK")));
    }
}
