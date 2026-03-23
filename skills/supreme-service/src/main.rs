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
use windows::Win32::System::Diagnostics::ToolHelp::{
    CreateToolhelp32Snapshot, Process32FirstW, Process32NextW, PROCESSENTRY32W, TH32CS_SNAPPROCESS,
};
use windows::Win32::System::RemoteDesktop::WTSGetActiveConsoleSessionId;
use windows::Win32::System::Threading::{
    CreateProcessAsUserW, OpenProcess, TerminateProcess, CREATE_NEW_CONSOLE,
    PROCESS_INFORMATION, PROCESS_TERMINATE, STARTUPINFOW,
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

/// Get the PID of a process listening on a given TCP port using GetExtendedTcpTable.
fn pid_listening_on_port(port: u16) -> Option<u32> {
    use windows::Win32::NetworkManagement::IpHelper::GetExtendedTcpTable;
    use windows::Win32::Networking::WinSock::AF_INET;

    unsafe {
        let mut size = 0u32;
        // First call to get required buffer size.
        let _ = GetExtendedTcpTable(
            None,
            &mut size,
            false,
            AF_INET.0 as u32,
            windows::Win32::NetworkManagement::IpHelper::TCP_TABLE_OWNER_PID_LISTENER,
            0,
        );
        if size == 0 {
            return None;
        }

        let mut buf = vec![0u8; size as usize];
        let ret = GetExtendedTcpTable(
            Some(buf.as_mut_ptr() as *mut _),
            &mut size,
            false,
            AF_INET.0 as u32,
            windows::Win32::NetworkManagement::IpHelper::TCP_TABLE_OWNER_PID_LISTENER,
            0,
        );
        if ret != 0 {
            return None;
        }

        // The buffer starts with a DWORD count, then an array of MIB_TCPROW_OWNER_PID.
        let count = *(buf.as_ptr() as *const u32);
        #[repr(C)]
        struct TcpRowOwnerPid {
            state: u32,
            local_addr: u32,
            local_port: u32,
            remote_addr: u32,
            remote_port: u32,
            pid: u32,
        }
        let rows = std::slice::from_raw_parts(
            buf.as_ptr().add(4) as *const TcpRowOwnerPid,
            count as usize,
        );
        for row in rows {
            // local_port is in network byte order (big-endian) in the low 16 bits.
            let row_port = ((row.local_port & 0xFF) << 8 | (row.local_port >> 8) & 0xFF) as u16;
            if row_port == port {
                return Some(row.pid);
            }
        }
    }
    None
}

/// Get the executable name for a given PID using CreateToolhelp32Snapshot.
fn process_name_by_pid(pid: u32) -> Option<String> {
    unsafe {
        let snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0).ok()?;
        let mut entry = PROCESSENTRY32W {
            dwSize: std::mem::size_of::<PROCESSENTRY32W>() as u32,
            ..Default::default()
        };
        if Process32FirstW(snap, &mut entry).is_ok() {
            loop {
                if entry.th32ProcessID == pid {
                    let name = String::from_utf16_lossy(
                        &entry.szExeFile[..entry
                            .szExeFile
                            .iter()
                            .position(|&c| c == 0)
                            .unwrap_or(entry.szExeFile.len())],
                    );
                    let _ = CloseHandle(snap);
                    return Some(name);
                }
                if Process32NextW(snap, &mut entry).is_err() {
                    break;
                }
            }
        }
        let _ = CloseHandle(snap);
    }
    None
}

/// Terminate a process by PID.
fn terminate_process(pid: u32) -> bool {
    unsafe {
        let Ok(handle) = OpenProcess(PROCESS_TERMINATE, false, pid) else {
            return false;
        };
        let result = TerminateProcess(handle, 1).is_ok();
        let _ = CloseHandle(handle);
        result
    }
}

fn existing_instance_pid() -> Option<u32> {
    let pid = pid_listening_on_port(6680)?;
    let name = process_name_by_pid(pid)?;
    if name.contains("supreme_service") || name.contains("supreme-service") {
        Some(pid)
    } else {
        None
    }
}

fn kill_existing_instances() {
    let Some(pid) = pid_listening_on_port(6680) else {
        return;
    };
    let Some(name) = process_name_by_pid(pid) else {
        return;
    };
    if !name.contains("supreme_service") && !name.contains("supreme-service") {
        return;
    }
    println!("Found existing instance (PID {pid}), killing...");
    terminate_process(pid);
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

    let targets: &[&str] = &[
        "cheatengine-x86_64.exe",
        "cheatengine-i386.exe",
        "Cheat Engine.exe",
    ];

    unsafe {
        let Ok(snap) = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0) else {
            return (killed, log);
        };
        let mut entry = PROCESSENTRY32W {
            dwSize: std::mem::size_of::<PROCESSENTRY32W>() as u32,
            ..Default::default()
        };
        if Process32FirstW(snap, &mut entry).is_ok() {
            loop {
                let name = String::from_utf16_lossy(
                    &entry.szExeFile[..entry
                        .szExeFile
                        .iter()
                        .position(|&c| c == 0)
                        .unwrap_or(entry.szExeFile.len())],
                );
                let name_lower = name.to_lowercase();
                for &target in targets {
                    if name_lower == target.to_lowercase() {
                        let pid = entry.th32ProcessID;
                        if terminate_process(pid) {
                            log.push(format!("killed {name} (PID {pid})"));
                            killed += 1;
                        }
                        break;
                    }
                }
                if Process32NextW(snap, &mut entry).is_err() {
                    break;
                }
            }
        }
        let _ = CloseHandle(snap);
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
    let (killed, kill_log) = match tokio::task::spawn_blocking(kill_all_ce).await {
        Ok(result) => result,
        Err(e) => return HttpResponse::InternalServerError().body(format!("task failed: {e}")),
    };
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

    let (killed, kill_log) = match tokio::task::spawn_blocking(kill_all_ce).await {
        Ok(result) => result,
        Err(e) => return HttpResponse::InternalServerError().body(format!("task failed: {e}")),
    };

    if killed > 0 {
        tokio::time::sleep(Duration::from_millis(500)).await;
    }

    let ms_kill = start.elapsed().as_secs_f64() * 1000.0;

    match tokio::task::spawn_blocking(launch_ce).await {
        Ok(Ok(pid)) => {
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
        Ok(Err(e)) => HttpResponse::InternalServerError()
            .body(format!("killed {killed} instance(s) but {e}")),
        Err(e) => HttpResponse::InternalServerError().body(format!("task failed: {e}")),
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

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

#[cfg(test)]
mod tests {
    use super::*;
    use actix_web::test;

    /// The index endpoint should always respond quickly, even when
    /// /kill-ce and /restart-ce are being hammered concurrently.
    /// This validates that spawn_blocking keeps the async runtime free.
    #[actix_web::test]
    async fn server_stays_responsive_under_concurrent_ce_ops() {
        let app =
            test::init_service(App::new().service(index).service(restart_ce).service(kill_ce))
                .await;

        // Fire off concurrent /kill-ce and /restart-ce requests.
        // These exercise the spawn_blocking paths. On CI without CE
        // installed, they return errors or "no instances found" — that's fine.
        // The point is the server stays responsive.
        let kill_fut = async {
            let req = test::TestRequest::get().uri("/kill-ce").to_request();
            let resp = test::call_service(&app, req).await;
            resp.status()
        };
        let restart_fut = async {
            let req = test::TestRequest::get().uri("/restart-ce").to_request();
            let resp = test::call_service(&app, req).await;
            resp.status()
        };
        let index_fut = async {
            let req = test::TestRequest::get().uri("/").to_request();
            let resp = test::call_service(&app, req).await;
            resp.status()
        };

        let (kill_status, restart_status, index_status) =
            tokio::join!(kill_fut, restart_fut, index_fut);

        // Index must always succeed.
        assert_eq!(index_status, 200, "index should respond 200");

        // kill-ce should succeed (200 = killed or no instances found).
        assert_eq!(kill_status, 200, "kill-ce should respond 200");

        // restart-ce may be 200 (success) or 500 (CE not installed) — both are
        // acceptable as long as the server didn't hang.
        assert!(
            restart_status == 200 || restart_status == 500,
            "restart-ce should respond 200 or 500, got {restart_status}"
        );
    }

    /// Verify /kill-ce returns 200 even when no CE instances exist.
    #[actix_web::test]
    async fn kill_ce_no_instances() {
        let app = test::init_service(App::new().service(kill_ce)).await;
        let req = test::TestRequest::get().uri("/kill-ce").to_request();
        let resp = test::call_service(&app, req).await;
        assert_eq!(resp.status(), 200);
        let body = test::read_body(resp).await;
        assert!(
            String::from_utf8_lossy(&body).contains("no CE instances found"),
            "expected 'no CE instances found' in body"
        );
    }

    /// Verify index returns HTML with version.
    #[actix_web::test]
    async fn index_returns_html() {
        let app = test::init_service(App::new().service(index)).await;
        let req = test::TestRequest::get().uri("/").to_request();
        let resp = test::call_service(&app, req).await;
        assert_eq!(resp.status(), 200);
        let body = String::from_utf8_lossy(&test::read_body(resp).await).to_string();
        assert!(body.contains("Supreme Service"), "should contain title");
        assert!(
            body.contains(env!("CARGO_PKG_VERSION")),
            "should contain version"
        );
    }
}
