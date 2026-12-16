//! Shared wiring to the real `awe-system-status --json` backend
//! surface (scripts/awe-system-status.sh, shipped as
//! /usr/bin/awe-system-status) for the AWEUI desktop (via its
//! `crate::system_status` re-export) and system apps (control
//! center, diagnostics). Consumers render ONLY what
//! that aggregator reports: no mock data, no locally re-derived
//! health claims. Anything missing, unparsable, or self-contradictory
//! renders as UNAVAILABLE — never as OK. In particular an aggregate
//! "OK" is rejected unless every surface is in its strict-ok state,
//! which today cannot happen (identity is local-unapproved and AWENET
//! has no peer-handshake proof), so the UI can never paint a green
//! "all healthy" the backend did not earn.

use std::process::Command;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Overall {
    Ok,
    Incomplete,
    Fail,
    /// Backend missing/crashed/contradictory: state is NOT known.
    Unavailable(String),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SystemStatus {
    pub overall: Overall,
    pub packages: String,
    pub diagnostics: String,
    pub identity: String,
    pub awenet: String,
}

impl SystemStatus {
    pub fn unavailable(reason: impl Into<String>) -> Self {
        Self {
            overall: Overall::Unavailable(reason.into()),
            packages: "UNAVAILABLE".into(),
            diagnostics: "UNAVAILABLE".into(),
            identity: "UNAVAILABLE".into(),
            awenet: "UNAVAILABLE".into(),
        }
    }

    /// Backend-mirroring exit code: 0 OK, 3 INCOMPLETE, 1 FAIL.
    /// UNAVAILABLE maps to 3 (not known-good), never 0.
    pub fn exit_code(&self) -> i32 {
        match self.overall {
            Overall::Ok => 0,
            Overall::Incomplete | Overall::Unavailable(_) => 3,
            Overall::Fail => 1,
        }
    }

    /// Lines for the control-center overlay, verbatim surface states.
    pub fn control_center_lines(&self) -> Vec<String> {
        let overall = match &self.overall {
            Overall::Ok => "System: OK (every surface verified)".to_string(),
            Overall::Incomplete => {
                "System: INCOMPLETE (a surface is absent, unverified or not connected)"
                    .to_string()
            }
            Overall::Fail => "System: FAIL (a surface reported a failing check)".to_string(),
            Overall::Unavailable(reason) => {
                format!("System: UNAVAILABLE ({reason}; state NOT known)")
            }
        };
        vec![
            overall,
            format!("Packages: {}", self.packages),
            format!("Diagnostics: {}", self.diagnostics),
            format!("Identity: {} (not authentication, not approval)", self.identity),
            format!("AWENET: {} (connectivity not proven)", self.awenet),
        ]
    }
}

/// Strict-ok surface states: the only values compatible with an
/// aggregate OK. Identity/AWENET have no strict-ok state yet by
/// design, so OK is currently unreachable — matching the backend.
fn surface_is_strict_ok(surface: &str, status: &str) -> bool {
    matches!(
        (surface, status),
        ("packages", "OK") | ("diagnostics", "NO-FAILING-CHECKS")
    )
}

fn surface_status(surfaces: &serde_json::Value, name: &str) -> Option<String> {
    let obj = surfaces.get(name)?;
    // diagnostics reports "result"; the other surfaces report "status".
    let value = obj.get("status").or_else(|| obj.get("result"))?;
    let text = value.as_str()?;
    if text.is_empty()
        || !text
            .chars()
            .all(|c| c.is_ascii_uppercase() || c == '-' || c.is_ascii_digit())
    {
        return None;
    }
    Some(text.to_string())
}

/// Parse and cross-check one `awe-system-status --json` invocation.
/// `exit_code` is the process exit status (None if killed by signal).
pub fn parse_system_status(stdout: &str, exit_code: Option<i32>) -> SystemStatus {
    let Ok(value) = serde_json::from_str::<serde_json::Value>(stdout.trim()) else {
        return SystemStatus::unavailable("awe-system-status output is not valid JSON");
    };
    if value.get("tool").and_then(|v| v.as_str()) != Some("awe-system-status") {
        return SystemStatus::unavailable("unexpected tool identity in status output");
    }
    let Some(status) = value.get("status").and_then(|v| v.as_str()) else {
        return SystemStatus::unavailable("status output has no status field");
    };
    // Exit code and embedded status must agree (0/3/1 contract).
    let expected_exit = match status {
        "OK" => 0,
        "INCOMPLETE" => 3,
        "FAIL" => 1,
        _ => return SystemStatus::unavailable(format!("unknown aggregate status {status}")),
    };
    if exit_code != Some(expected_exit) {
        return SystemStatus::unavailable(format!(
            "awe-system-status exit {exit_code:?} contradicts status {status}"
        ));
    }
    let Some(surfaces) = value.get("surfaces") else {
        return SystemStatus::unavailable("status output has no surfaces object");
    };
    let mut parsed = Vec::new();
    for name in ["packages", "diagnostics", "identity", "awenet"] {
        match surface_status(surfaces, name) {
            Some(text) => parsed.push(text),
            None => {
                return SystemStatus::unavailable(format!(
                    "surface {name} missing or malformed in status output"
                ))
            }
        }
    }
    let overall = match status {
        "OK" => {
            // Never paint OK the surfaces did not earn.
            let earned = ["packages", "diagnostics", "identity", "awenet"]
                .iter()
                .zip(&parsed)
                .all(|(name, text)| surface_is_strict_ok(name, text));
            if !earned {
                return SystemStatus::unavailable(
                    "aggregate OK contradicted by surface states; not trusted",
                );
            }
            Overall::Ok
        }
        "INCOMPLETE" => Overall::Incomplete,
        _ => Overall::Fail,
    };
    SystemStatus {
        overall,
        packages: parsed[0].clone(),
        diagnostics: parsed[1].clone(),
        identity: parsed[2].clone(),
        awenet: parsed[3].clone(),
    }
}

/// Run the backend surface. Path overridable via
/// $AWE_SYSTEM_STATUS_BIN (tests/fixtures); default is the shipped
/// /usr/bin location. Spawn failure is UNAVAILABLE, never OK.
pub fn fetch_system_status() -> SystemStatus {
    let bin = std::env::var("AWE_SYSTEM_STATUS_BIN")
        .unwrap_or_else(|_| "/usr/bin/awe-system-status".to_string());
    fetch_system_status_from(&bin)
}

/// Run a specific backend binary (tests/fixtures). Spawn failure is
/// UNAVAILABLE, never OK.
pub fn fetch_system_status_from(bin: &str) -> SystemStatus {
    match Command::new(bin).arg("--json").output() {
        Ok(output) => parse_system_status(
            &String::from_utf8_lossy(&output.stdout),
            output.status.code(),
        ),
        Err(error) => SystemStatus::unavailable(format!(
            "cannot run {bin}: {error}; assume NOT-CONNECTED/unverified"
        )),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const INCOMPLETE_JSON: &str = r#"{"tool":"awe-system-status","root":"/","status":"INCOMPLETE","surfaces":{"packages":{"tool":"awe-packages-status","status":"NO-DATABASE"},"diagnostics":{"tool":"aweos-diagnostics","result":"NO-FAILING-CHECKS"},"identity":{"status":"LOCAL-UNAPPROVED-VERIFIED"},"awenet":{"tool":"awe-awenet-status","status":"NOT-CONNECTED","connectivityProven":false}}}"#;

    #[test]
    fn parses_honest_incomplete_aggregate() {
        let status = parse_system_status(INCOMPLETE_JSON, Some(3));
        assert_eq!(status.overall, Overall::Incomplete);
        assert_eq!(status.awenet, "NOT-CONNECTED");
        assert_eq!(status.identity, "LOCAL-UNAPPROVED-VERIFIED");
        let lines = status.control_center_lines();
        assert!(lines[0].contains("INCOMPLETE"));
        assert!(lines.iter().all(|line| !line.contains("System: OK")));
    }

    #[test]
    fn rejects_ok_the_surfaces_did_not_earn() {
        let forged = INCOMPLETE_JSON.replace("\"INCOMPLETE\"", "\"OK\"");
        let status = parse_system_status(&forged, Some(0));
        assert!(matches!(status.overall, Overall::Unavailable(_)));
    }

    #[test]
    fn rejects_exit_status_contradiction_and_garbage() {
        assert!(matches!(
            parse_system_status(INCOMPLETE_JSON, Some(0)).overall,
            Overall::Unavailable(_)
        ));
        assert!(matches!(
            parse_system_status(INCOMPLETE_JSON, None).overall,
            Overall::Unavailable(_)
        ));
        assert!(matches!(
            parse_system_status("not json", Some(3)).overall,
            Overall::Unavailable(_)
        ));
        assert!(matches!(
            parse_system_status(r#"{"tool":"other","status":"OK","surfaces":{}}"#, Some(0))
                .overall,
            Overall::Unavailable(_)
        ));
    }

    #[test]
    fn rejects_missing_or_malformed_surface() {
        let missing = INCOMPLETE_JSON.replace(
            r#","awenet":{"tool":"awe-awenet-status","status":"NOT-CONNECTED","connectivityProven":false}"#,
            "",
        );
        assert!(matches!(
            parse_system_status(&missing, Some(3)).overall,
            Overall::Unavailable(_)
        ));
        let malformed = INCOMPLETE_JSON.replace("NOT-CONNECTED", "connected!!");
        assert!(matches!(
            parse_system_status(&malformed, Some(3)).overall,
            Overall::Unavailable(_)
        ));
    }

    #[test]
    fn fail_aggregate_is_trusted_as_fail() {
        let failed = INCOMPLETE_JSON
            .replace("\"INCOMPLETE\"", "\"FAIL\"")
            .replace("NO-DATABASE", "CORRUPT");
        let status = parse_system_status(&failed, Some(1));
        assert_eq!(status.overall, Overall::Fail);
        assert_eq!(status.packages, "CORRUPT");
    }

    #[test]
    fn exit_code_never_zero_unless_ok() {
        assert_eq!(parse_system_status(INCOMPLETE_JSON, Some(3)).exit_code(), 3);
        assert_eq!(SystemStatus::unavailable("x").exit_code(), 3);
        let failed = INCOMPLETE_JSON.replace("\"INCOMPLETE\"", "\"FAIL\"");
        assert_eq!(parse_system_status(&failed, Some(1)).exit_code(), 1);
    }

    #[test]
    fn missing_backend_binary_is_unavailable_not_ok() {
        let status = fetch_system_status_from("/nonexistent/awe-system-status");
        assert!(matches!(status.overall, Overall::Unavailable(_)));
        assert_eq!(status.awenet, "UNAVAILABLE");
        assert!(status
            .control_center_lines()
            .iter()
            .all(|line| !line.contains("System: OK")));
    }
}
