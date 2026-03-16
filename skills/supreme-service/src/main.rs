use actix_web::{App, HttpResponse, HttpServer, Responder, get};
use std::ffi::OsString;
use std::path::PathBuf;
use std::process::Command;
use std::time::{Duration, Instant};

use windows::Win32::Foundation::{CloseHandle, HANDLE};
use windows::Win32::Security::{
    DuplicateTokenEx, SecurityIdentification, SetTokenInformation, TOKEN_ALL_ACCESS, TokenPrimary,
    TokenSessionId,
};
use windows::Win32::System::RemoteDesktop::WTSGetActiveConsoleSessionId;
use windows::Win32::System::Threading::{
    CreateProcessAsUserW, CREATE_NEW_CONSOLE, PROCESS_INFORMATION, STARTUPINFOW,
};
use windows::Win32::UI::WindowsAndMessaging::SW_SHOWMINNOACTIVE;
use windows_service::service::{
    ServiceAccess, ServiceControl, ServiceControlAccept, ServiceErrorControl, ServiceExitCode,
    ServiceInfo, ServiceStartType, ServiceState, ServiceStatus, ServiceType,
};
use windows_service::service_control_handler::{self, ServiceControlHandlerResult};
use windows_service::service_manager::{ServiceManager, ServiceManagerAccess};
use windows_service::{define_windows_service, service_dispatcher};

const SERVICE_NAME: &str = "SupremeService";
const SERVICE_DISPLAY_NAME: &str = "Supreme Service (CE + MCP Bridge for Supreme Snowboarding)";
const INSTALL_DIR: &str = r"C:\ProgramData\SupremeService";
const SERVICE_EXE_NAME: &str = "supreme-service.exe";
const CE_EXE: &str = r"C:\Program Files\Cheat Engine\cheatengine-x86_64.exe";
const SUPREME_CT: &str = r"C:\Users\user\git\cheatengine-mcp-bridge\skills\supreme-service\supreme.ct";

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

fn is_admin() -> bool {
    use windows::Win32::Foundation::HANDLE;
    use windows::Win32::Security::{
        GetTokenInformation, TOKEN_ELEVATION, TOKEN_QUERY, TokenElevation,
    };
    use windows::Win32::System::Threading::{GetCurrentProcess, OpenProcessToken};

    unsafe {
        let mut token_handle = HANDLE::default();
        if OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut token_handle).is_err() {
            return false;
        }

        let mut elevation = TOKEN_ELEVATION::default();
        let mut return_length = 0u32;
        let result = GetTokenInformation(
            token_handle,
            TokenElevation,
            Some(&mut elevation as *mut _ as *mut _),
            std::mem::size_of::<TOKEN_ELEVATION>() as u32,
            &mut return_length,
        );

        let _ = windows::Win32::Foundation::CloseHandle(token_handle);
        result.is_ok() && elevation.TokenIsElevated != 0
    }
}

fn require_admin(context: &str) {
    if !is_admin() {
        eprintln!("Error: {context} requires administrator privileges.");
        std::process::exit(1);
    }
}

fn existing_instance_pid() -> Option<u32> {
    let Ok(result) = Command::new("netstat").args(["-ano"]).output() else {
        return None;
    };

    let stdout = String::from_utf8_lossy(&result.stdout);
    for line in stdout.lines() {
        if !line.contains(":6680") || !line.contains("LISTENING") {
            continue;
        }
        let Some(pid) = line
            .split_whitespace()
            .last()
            .and_then(|s| s.parse::<u32>().ok())
        else {
            continue;
        };
        let Ok(tl) = Command::new("tasklist")
            .args(["/FI", &format!("PID eq {pid}"), "/FO", "CSV", "/NH"])
            .output()
        else {
            continue;
        };

        let tl_out = String::from_utf8_lossy(&tl.stdout);
        if tl_out.contains("supreme_service") || tl_out.contains("supreme-service") {
            return Some(pid);
        }
    }
    None
}

fn kill_existing_instances() {
    let Ok(result) = Command::new("netstat").args(["-ano"]).output() else {
        return;
    };

    let stdout = String::from_utf8_lossy(&result.stdout);
    for line in stdout.lines() {
        if !line.contains(":6680") || !line.contains("LISTENING") {
            continue;
        }
        let Some(pid) = line
            .split_whitespace()
            .last()
            .and_then(|s| s.parse::<u32>().ok())
        else {
            continue;
        };
        let Ok(tl) = Command::new("tasklist")
            .args(["/FI", &format!("PID eq {pid}"), "/FO", "CSV", "/NH"])
            .output()
        else {
            continue;
        };

        let tl_out = String::from_utf8_lossy(&tl.stdout);
        if !tl_out.contains("supreme_service") && !tl_out.contains("supreme-service") {
            continue;
        }

        println!("Found existing instance (PID {pid}), killing...");
        let _ = Command::new("taskkill")
            .args(["/F", "/PID", &pid.to_string()])
            .output();
    }
}

fn installed_exe_path() -> PathBuf {
    PathBuf::from(INSTALL_DIR).join(SERVICE_EXE_NAME)
}

fn wait_for_service_stop(service: &windows_service::service::Service) {
    for _ in 0..30 {
        if let Ok(status) = service.query_status()
            && status.current_state == ServiceState::Stopped
        {
            return;
        }
        std::thread::sleep(Duration::from_secs(1));
    }
}

// ---------------------------------------------------------------------------
// HTTP handlers
// ---------------------------------------------------------------------------

fn kill_all_ce() -> (u32, Vec<String>) {
    let mut killed = 0u32;
    let mut log = Vec::new();

    let names = [
        "cheatengine-x86_64.exe",
        "cheatengine-i386.exe",
        "Cheat Engine.exe",
    ];
    for name in &names {
        let Ok(result) = Command::new("tasklist")
            .args(["/FI", &format!("IMAGENAME eq {name}"), "/FO", "CSV", "/NH"])
            .output()
        else {
            continue;
        };

        let stdout = String::from_utf8_lossy(&result.stdout);
        for line in stdout.lines() {
            let fields: Vec<&str> = line.split(',').collect();
            if fields.len() < 2 {
                continue;
            }
            let Ok(pid) = fields[1].trim_matches('"').trim().parse::<u32>() else {
                continue;
            };
            if let Ok(kr) = Command::new("taskkill")
                .args(["/F", "/PID", &pid.to_string()])
                .output()
                && kr.status.success()
            {
                log.push(format!("killed {name} (PID {pid})"));
                killed += 1;
            }
        }
    }

    (killed, log)
}

/// Launch CE with admin permissions in the active user's desktop session.
///
/// When running as a Windows service (Session 0), a plain `Command::new().spawn()`
/// would create the process in Session 0 — invisible to the user. Instead we:
///   1. Find the active console session (`WTSGetActiveConsoleSessionId`)
///   2. Duplicate our SYSTEM token (already fully elevated)
///   3. Set the token's session ID to the interactive session
///   4. `CreateProcessAsUserW` — CE appears on the user's desktop with admin
///      privileges, no UAC prompt
///
/// When running in console mode (already in the user's session) we fall back to
/// the simple `Command::spawn()` path.
fn launch_ce() -> Result<u32, String> {
    let ct_path = PathBuf::from(SUPREME_CT);
    let cmd_line = if ct_path.exists() {
        format!("\"{}\" \"{}\"", CE_EXE, SUPREME_CT)
    } else {
        format!("\"{}\"", CE_EXE)
    };

    // Try the interactive-session path first (needed when running as a service).
    match launch_ce_in_user_session(&cmd_line) {
        Ok(pid) => return Ok(pid),
        Err(e) => {
            eprintln!("launch_ce_in_user_session failed ({e}), falling back to Command::spawn");
        }
    }

    // Fallback: simple spawn (works when already running in the user's session).
    let mut cmd = Command::new(CE_EXE);
    if ct_path.exists() {
        cmd.arg(SUPREME_CT);
    }
    cmd.spawn()
        .map(|child| child.id())
        .map_err(|e| format!("failed to launch CE: {e}"))
}

fn launch_ce_in_user_session(cmd_line: &str) -> Result<u32, String> {
    unsafe {
        // 1. Active console session
        let session_id = WTSGetActiveConsoleSessionId();
        if session_id == 0xFFFFFFFF {
            return Err("no active console session".into());
        }

        // 2. Duplicate our own process token (SYSTEM). This preserves full
        //    admin/SYSTEM privileges so CE launches elevated — no UAC prompt.
        use windows::Win32::System::Threading::{GetCurrentProcess, OpenProcessToken};

        let mut process_token = HANDLE::default();
        OpenProcessToken(GetCurrentProcess(), TOKEN_ALL_ACCESS, &mut process_token)
            .map_err(|e| format!("OpenProcessToken failed: {e}"))?;

        let mut primary_token = HANDLE::default();
        DuplicateTokenEx(
            process_token,
            TOKEN_ALL_ACCESS,
            None,
            SecurityIdentification,
            TokenPrimary,
            &mut primary_token,
        )
        .map_err(|e| {
            CloseHandle(process_token).ok();
            format!("DuplicateTokenEx failed: {e}")
        })?;
        CloseHandle(process_token).ok();

        // 3. Switch the duplicated token to the user's interactive session so
        //    the process appears on their desktop (not Session 0).
        SetTokenInformation(
            primary_token,
            TokenSessionId,
            &session_id as *const u32 as *const std::ffi::c_void,
            std::mem::size_of::<u32>() as u32,
        )
        .map_err(|e| {
            CloseHandle(primary_token).ok();
            format!("SetTokenInformation(TokenSessionId) failed: {e}")
        })?;

        // 4. Build STARTUPINFOW targeting the default interactive desktop.
        let desktop: Vec<u16> = "WinSta0\\Default\0".encode_utf16().collect();
        let mut si = STARTUPINFOW {
            cb: std::mem::size_of::<STARTUPINFOW>() as u32,
            lpDesktop: windows::core::PWSTR(desktop.as_ptr() as *mut _),
            dwFlags: windows::Win32::System::Threading::STARTF_USESHOWWINDOW,
            wShowWindow: SW_SHOWMINNOACTIVE.0 as u16,
            ..Default::default()
        };
        let mut pi = PROCESS_INFORMATION::default();

        // 5. Build mutable UTF-16 command line.
        let mut cmd_wide: Vec<u16> = cmd_line.encode_utf16().chain(std::iter::once(0)).collect();

        // 6. CreateProcessAsUserW — runs as SYSTEM in user's session (elevated, no UAC).
        CreateProcessAsUserW(
            Some(primary_token),
            None,
            Some(windows::core::PWSTR(cmd_wide.as_mut_ptr())),
            None,
            None,
            false,
            CREATE_NEW_CONSOLE,
            None,
            None,
            &mut si,
            &mut pi,
        )
        .map_err(|e| {
            CloseHandle(primary_token).ok();
            format!("CreateProcessAsUserW failed: {e}")
        })?;

        let pid = pi.dwProcessId;
        CloseHandle(pi.hProcess).ok();
        CloseHandle(pi.hThread).ok();
        CloseHandle(primary_token).ok();

        Ok(pid)
    }
}

#[get("/")]
async fn index() -> impl Responder {
    HttpResponse::Ok().content_type("text/html").body(format!(
        r#"<!DOCTYPE html>
<html>
<head><title>Supreme Service</title></head>
<body>
<h1>Supreme Service <small>v{version}</small></h1>
<p>Local control plane for the Supreme Snowboarding TAS project.
Manages Cheat Engine lifecycle so scripts and the MCP bridge can
recover from crashes without manual intervention.</p>
<ul>
  <li><a href="/restart-ce">/restart-ce</a> &mdash; kill all CE instances, then relaunch with admin privileges and <code>supreme.ct</code> (auto-attaches to Supreme.exe, loads MCP bridge)</li>
  <li><a href="/kill-ce">/kill-ce</a> &mdash; kill all CE instances if any exist, without relaunching</li>
</ul>
</body>
</html>"#,
        version = env!("CARGO_PKG_VERSION"),
    ))
}

#[get("/kill-ce")]
async fn kill_ce() -> impl Responder {
    let start = Instant::now();
    let (killed, kill_log) = kill_all_ce();
    let ms = start.elapsed().as_secs_f64() * 1000.0;

    if killed > 0 {
        HttpResponse::Ok().body(format!(
            "OK - killed {killed} instance(s): [{}] in {ms:.0}ms",
            kill_log.join(", ")
        ))
    } else {
        HttpResponse::Ok().body("OK - no CE instances found")
    }
}

#[get("/restart-ce")]
async fn restart_ce() -> impl Responder {
    let start = Instant::now();

    let (killed, kill_log) = kill_all_ce();

    if killed > 0 {
        tokio::time::sleep(Duration::from_millis(500)).await;
    }

    let ms_kill = start.elapsed().as_secs_f64() * 1000.0;

    match launch_ce() {
        Ok(pid) => {
            let ms_total = start.elapsed().as_secs_f64() * 1000.0;
            let kill_summary = if killed > 0 {
                format!("killed {killed} instance(s): [{}], ", kill_log.join(", "))
            } else {
                "no existing instances, ".to_string()
            };
            HttpResponse::Ok().body(format!(
                "OK - {kill_summary}launched CE (PID {pid}) in {ms_total:.0}ms (kill: {ms_kill:.0}ms)"
            ))
        }
        Err(e) => HttpResponse::InternalServerError()
            .body(format!("killed {killed} instance(s) but {e}")),
    }
}

// ---------------------------------------------------------------------------
// Shared server startup
// ---------------------------------------------------------------------------

async fn run_server(shutdown: tokio::sync::oneshot::Receiver<()>) -> std::io::Result<()> {
    let server = HttpServer::new(|| App::new().service(index).service(restart_ce).service(kill_ce))
        .bind(("127.0.0.1", 6680))?
        .run();

    let server_handle = server.handle();

    tokio::spawn(async move {
        let _ = shutdown.await;
        server_handle.stop(true).await;
    });

    server.await
}

// ---------------------------------------------------------------------------
// Windows Service plumbing
// ---------------------------------------------------------------------------

define_windows_service!(ffi_service_main, service_main);

fn service_main(_arguments: Vec<OsString>) {
    if let Err(e) = run_service() {
        eprintln!("Service failed: {e}");
    }
}

fn run_service() -> windows_service::Result<()> {
    kill_existing_instances();

    let (shutdown_tx, shutdown_rx) = tokio::sync::oneshot::channel::<()>();
    let shutdown_tx = std::sync::Mutex::new(Some(shutdown_tx));

    let event_handler = move |control_event| -> ServiceControlHandlerResult {
        match control_event {
            ServiceControl::Stop => {
                if let Ok(mut guard) = shutdown_tx.lock()
                    && let Some(tx) = guard.take()
                {
                    let _ = tx.send(());
                }
                ServiceControlHandlerResult::NoError
            }
            ServiceControl::Interrogate => ServiceControlHandlerResult::NoError,
            _ => ServiceControlHandlerResult::NotImplemented,
        }
    };

    let status_handle = service_control_handler::register(SERVICE_NAME, event_handler)?;

    status_handle.set_service_status(ServiceStatus {
        service_type: ServiceType::OWN_PROCESS,
        current_state: ServiceState::Running,
        controls_accepted: ServiceControlAccept::STOP,
        exit_code: ServiceExitCode::Win32(0),
        checkpoint: 0,
        wait_hint: Duration::default(),
        process_id: None,
    })?;

    let rt = tokio::runtime::Runtime::new().expect("Failed to create tokio runtime");
    let result = rt.block_on(run_server(shutdown_rx));

    let exit_code = if result.is_ok() {
        ServiceExitCode::Win32(0)
    } else {
        ServiceExitCode::ServiceSpecific(1)
    };

    status_handle.set_service_status(ServiceStatus {
        service_type: ServiceType::OWN_PROCESS,
        current_state: ServiceState::Stopped,
        controls_accepted: ServiceControlAccept::empty(),
        exit_code,
        checkpoint: 0,
        wait_hint: Duration::default(),
        process_id: None,
    })?;

    Ok(())
}

// ---------------------------------------------------------------------------
// Install / Uninstall
// ---------------------------------------------------------------------------

fn do_install() -> anyhow::Result<()> {
    require_admin("--install");

    let current_exe = std::env::current_exe()?;
    let install_path = installed_exe_path();

    std::fs::create_dir_all(INSTALL_DIR)?;

    let manager = ServiceManager::local_computer(
        None::<&str>,
        ServiceManagerAccess::CONNECT | ServiceManagerAccess::CREATE_SERVICE,
    )?;

    if let Ok(service) = manager.open_service(
        SERVICE_NAME,
        ServiceAccess::STOP | ServiceAccess::DELETE | ServiceAccess::QUERY_STATUS,
    ) {
        println!("Existing service found — stopping...");
        let _ = service.stop();
        wait_for_service_stop(&service);
        let _ = service.delete();
        std::thread::sleep(Duration::from_millis(500));
    }

    println!(
        "Copying {} -> {}",
        current_exe.display(),
        install_path.display()
    );
    std::fs::copy(&current_exe, &install_path)?;

    let service_info = ServiceInfo {
        name: OsString::from(SERVICE_NAME),
        display_name: OsString::from(SERVICE_DISPLAY_NAME),
        service_type: ServiceType::OWN_PROCESS,
        start_type: ServiceStartType::AutoStart,
        error_control: ServiceErrorControl::Normal,
        executable_path: install_path,
        launch_arguments: vec![],
        dependencies: vec![],
        account_name: None,
        account_password: None,
    };

    let service = manager.create_service(
        &service_info,
        ServiceAccess::START | ServiceAccess::CHANGE_CONFIG,
    )?;

    use windows_service::service::{
        ServiceAction, ServiceActionType, ServiceFailureActions, ServiceFailureResetPeriod,
    };
    let failure_actions = ServiceFailureActions {
        reset_period: ServiceFailureResetPeriod::After(Duration::from_secs(60)),
        reboot_msg: None,
        command: None,
        actions: Some(vec![
            ServiceAction {
                action_type: ServiceActionType::Restart,
                delay: Duration::from_secs(5),
            },
            ServiceAction {
                action_type: ServiceActionType::Restart,
                delay: Duration::from_secs(10),
            },
            ServiceAction {
                action_type: ServiceActionType::Restart,
                delay: Duration::from_secs(30),
            },
        ]),
    };
    service.update_failure_actions(failure_actions)?;
    service.set_failure_actions_on_non_crash_failures(true)?;
    service.set_description(
        "Local control plane for the Supreme Snowboarding TAS project. Manages Cheat Engine lifecycle so scripts and the MCP bridge can recover from crashes without manual intervention. Endpoints: /restart-ce (kill + relaunch CE with supreme.ct), /kill-ce (kill CE without relaunch).",
    )?;

    println!("Starting service...");
    service.start::<OsString>(&[])?;
    println!("Service '{SERVICE_NAME}' installed and started successfully.");
    println!("  Install path: {INSTALL_DIR}\\{SERVICE_EXE_NAME}");
    println!("  Listening on: http://localhost:6680");
    println!(
        "\nTo update: cargo build --release && .\\target\\release\\supreme-service.exe --install"
    );

    Ok(())
}

fn do_uninstall() -> anyhow::Result<()> {
    require_admin("--uninstall");

    let manager = ServiceManager::local_computer(None::<&str>, ServiceManagerAccess::CONNECT)?;

    let service = manager.open_service(
        SERVICE_NAME,
        ServiceAccess::STOP | ServiceAccess::DELETE | ServiceAccess::QUERY_STATUS,
    )?;

    println!("Stopping service...");
    let _ = service.stop();
    wait_for_service_stop(&service);

    service.delete()?;
    println!("Service '{SERVICE_NAME}' uninstalled.");

    let install_path = installed_exe_path();
    if install_path.exists() {
        std::thread::sleep(Duration::from_millis(500));
        match std::fs::remove_file(&install_path) {
            Ok(()) => println!("Removed {}", install_path.display()),
            Err(e) => eprintln!("Warning: could not remove {}: {e}", install_path.display()),
        }
    }

    Ok(())
}

// ---------------------------------------------------------------------------
// Entrypoint
// ---------------------------------------------------------------------------

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let force = args.iter().any(|a| a == "-f");

    match args.get(1).map(|s| s.as_str()) {
        Some("--install") => {
            if let Err(e) = do_install() {
                eprintln!("Install failed: {e}");
                std::process::exit(1);
            }
        }
        Some("--uninstall") => {
            if let Err(e) = do_uninstall() {
                eprintln!("Uninstall failed: {e}");
                std::process::exit(1);
            }
        }
        Some("-f") => {
            if service_dispatcher::start(SERVICE_NAME, ffi_service_main).is_err() {
                run_console(true);
            }
        }
        Some(arg) => {
            eprintln!("Unknown argument: {arg}");
            eprintln!("Usage:");
            eprintln!("  supreme-service.exe              Run (service or console fallback)");
            eprintln!("  supreme-service.exe -f            Console mode, kill existing first");
            eprintln!("  supreme-service.exe --install     Install as Windows Service");
            eprintln!("  supreme-service.exe --uninstall   Remove Windows Service");
            std::process::exit(1);
        }
        None => {
            if service_dispatcher::start(SERVICE_NAME, ffi_service_main).is_err() {
                run_console(force);
            }
        }
    }
}

fn run_console(force: bool) {
    require_admin("Console mode");

    if let Some(pid) = existing_instance_pid() {
        if force {
            kill_existing_instances();
        } else {
            eprintln!("Error: another supreme-service instance is already running (PID {pid}).");
            eprintln!("Use -f to kill it and start a new instance.");
            std::process::exit(1);
        }
    }

    println!("Starting Supreme Service in console mode on http://localhost:6680");
    println!("Press Ctrl+C to stop.");

    let rt = tokio::runtime::Runtime::new().expect("Failed to create tokio runtime");
    let (_shutdown_tx, shutdown_rx) = tokio::sync::oneshot::channel::<()>();

    if let Err(e) = rt.block_on(run_server(shutdown_rx)) {
        eprintln!("Server error: {e}");
        std::process::exit(1);
    }
}
