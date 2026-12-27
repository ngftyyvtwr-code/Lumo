use std::collections::{HashSet, VecDeque};
use std::sync::{Mutex, OnceLock};
use std::sync::atomic::{AtomicU32, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

use serde::Deserialize;
use serde_json::{json, Value};

wit_bindgen::generate!({
    path: "wit",
    world: "psys-world-v4-http",
    generate_all,
});

use astrobox::psys_host_v4::{device, http_server, interconnect, notification, register};
use astrobox::psys_host_v4::ui::Event as UiEvent;
use exports::astrobox::psys_plugin_v4::{event, http, lifecycle};

const BRIDGE_PORT: u16 = 42873;
const WATCH_APP_PACKAGE: &str = "com.pocketagent.pocket_agent";
static NEXT_NOTIFICATION_ID: AtomicU32 = AtomicU32::new(17500);

struct Plugin;

#[derive(Default)]
struct BridgeState {
    running: bool,
    paused: bool,
    registered: HashSet<String>,
    commands: VecDeque<WatchCommand>,
    last_scan_ms: u64,
}

struct WatchCommand {
    addr: String,
    payload: String,
}

fn bridge_state() -> &'static Mutex<BridgeState> {
    static STATE: OnceLock<Mutex<BridgeState>> = OnceLock::new();
    STATE.get_or_init(|| Mutex::new(BridgeState::default()))
}

fn with_state<R>(f: impl FnOnce(&mut BridgeState) -> R) -> R {
    let mut state = bridge_state().lock().unwrap_or_else(|error| error.into_inner());
    f(&mut state)
}

fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_millis() as u64)
        .unwrap_or_default()
}

async fn register_connected_devices() {
    let now = now_ms();
    let should_scan = with_state(|state| {
        if now.saturating_sub(state.last_scan_ms) < 5_000 {
            false
        } else {
            state.last_scan_ms = now;
            true
        }
    });
    if !should_scan {
        return;
    }

    let devices = device::get_connected_device_list().await;
    let connected: HashSet<String> = devices.iter().map(|item| item.addr.clone()).collect();
    with_state(|state| state.registered.retain(|addr| connected.contains(addr)));

    for watch in devices {
        let already_registered = with_state(|state| state.registered.contains(&watch.addr));
        if already_registered {
            continue;
        }
        match register::register_interconnect_recv(
            watch.addr.clone(),
            WATCH_APP_PACKAGE.to_string(),
        )
        .await
        {
            Ok(()) => with_state(|state| {
                state.registered.insert(watch.addr.clone());
            }),
            Err(reason) => println!("Lumo interconnect receive registration failed: {reason}"),
        }
    }
}

fn focus_response(op: &str) -> String {
    let (running, paused) = with_state(|state| (state.running, state.paused));
    let mut response = json!({
        "ok": true,
        "running": running,
        "paused": paused,
        "message": if !running { "专注模式未运行" } else if paused { "已暂停" } else { "正在识别" },
    });
    if op == "ping" {
        response["pong"] = json!(true);
    }
    response.to_string()
}

async fn send_watch_message(addr: &str, payload: &str) -> Result<(), String> {
    interconnect::send_qaic_message(
        addr.to_string(),
        WATCH_APP_PACKAGE.to_string(),
        payload.to_string(),
    )
    .await
}

fn parse_interconnect_event(event_payload: &str) -> (String, String, String) {
    let envelope: Value = match serde_json::from_str(event_payload) {
        Ok(value) => value,
        Err(_) => return (String::new(), String::new(), event_payload.to_string()),
    };
    if let Some(raw) = envelope.as_str() {
        return (String::new(), String::new(), raw.to_string());
    }
    let addr = envelope
        .get("addr")
        .and_then(Value::as_str)
        .unwrap_or_default()
        .to_string();
    let package = envelope
        .get("pkgName")
        .or_else(|| envelope.get("pkg_name"))
        .or_else(|| envelope.get("package"))
        .and_then(Value::as_str)
        .unwrap_or_default()
        .to_string();
    let payload = envelope
        .get("payloadText")
        .or_else(|| envelope.get("payload_text"))
        .or_else(|| envelope.get("data"))
        .or_else(|| envelope.get("payload"))
        .and_then(Value::as_str)
        .unwrap_or(event_payload)
        .to_string();
    (addr, package, payload)
}

async fn handle_interconnect_event(event_payload: &str) {
    let (addr, package, payload) = parse_interconnect_event(event_payload);
    if !package.is_empty() && package != WATCH_APP_PACKAGE {
        return;
    }
    if addr.is_empty() || payload.is_empty() {
        return;
    }

    let message: Value = match serde_json::from_str(&payload) {
        Ok(value) => value,
        Err(_) => return,
    };
    let op = message
        .get("op")
        .or_else(|| message.get("cmd"))
        .and_then(Value::as_str)
        .unwrap_or_default();

    match op {
        "ping" | "focus_status" | "status" => {
            let response = focus_response(op);
            if let Err(reason) = send_watch_message(&addr, &response).await {
                println!("Lumo interconnect reply failed: {reason}");
            }
        }
        "focus_pause" | "pause" | "focus_resume" | "resume" => {
            let running = with_state(|state| state.running);
            if !running {
                let response = json!({
                    "ok": false,
                    "running": false,
                    "paused": false,
                    "error": "专注模式未运行",
                })
                .to_string();
                if let Err(reason) = send_watch_message(&addr, &response).await {
                    println!("Lumo interconnect reply failed: {reason}");
                }
            } else {
                with_state(|state| {
                    if state.commands.len() < 16 {
                        state.commands.push_back(WatchCommand {
                            addr,
                            payload,
                        });
                    }
                });
            }
        }
        _ => {}
    }
}

impl lifecycle::Guest for Plugin {
    async fn on_load() {
        let options = http_server::ServerOptions {
            port: BRIDGE_PORT,
            bind_all_interfaces: false,
        };
        match http_server::start(options).await {
            Ok(server) => println!("Lumo bridge listening at {}", server.url),
            Err(reason) => println!("Lumo bridge failed to start: {reason}"),
        }
        register_connected_devices().await;
    }
}

impl event::Guest for Plugin {
    async fn on_event(event_type: event::EventType, event_payload: String) -> String {
        if matches!(event_type, event::EventType::InterconnectMessage) {
            handle_interconnect_event(&event_payload).await;
        }
        String::new()
    }

    async fn on_ui_event(
        _event_id: String,
        _event: UiEvent,
        _event_payload: String,
    ) -> String {
        String::new()
    }

    async fn on_ui_render(_element_id: String) {}

    async fn on_card_render(_card_id: String) {}
}

impl http::Guest for Plugin {
    async fn handle(
        _server_id: u32,
        request: http_server::Request,
    ) -> http_server::Response {
        match (request.method.as_str(), request.path.as_str()) {
            ("GET", "/health") => {
                register_connected_devices().await;
                let devices = device::get_connected_device_list().await;
                let names: Vec<String> = devices.into_iter().map(|item| item.name).collect();
                let registered = with_state(|state| state.registered.len());
                json_response(200, json!({"ok": true, "devices": names, "interconnect": registered > 0}))
            }
            ("GET", "/watch/commands") => {
                register_connected_devices().await;
                let commands = with_state(|state| state.commands.drain(..).collect::<Vec<_>>());
                let values: Vec<Value> = commands
                    .into_iter()
                    .map(|command| json!({"addr": command.addr, "payload": command.payload}))
                    .collect();
                json_response(200, json!({"commands": values}))
            }
            ("POST", "/watch/reply") => reply_to_watch(&request.body).await,
            ("POST", "/focus/state") => update_focus_state(&request.body),
            ("POST", "/notify") => send_notification(&request.body).await,
            _ => json_response(404, json!({"error": "not found"})),
        }
    }
}

#[derive(Deserialize)]
struct NotifyRequest {
    title: Option<String>,
    text: String,
}

#[derive(Deserialize)]
struct FocusStateRequest {
    running: bool,
    paused: bool,
}

#[derive(Deserialize)]
struct WatchReplyRequest {
    addr: String,
    payload: String,
}

fn update_focus_state(body: &[u8]) -> http_server::Response {
    let payload: FocusStateRequest = match serde_json::from_slice(body) {
        Ok(value) => value,
        Err(_) => return json_response(400, json!({"error": "invalid focus state"})),
    };
    with_state(|state| {
        state.running = payload.running;
        state.paused = payload.running && payload.paused;
    });
    json_response(200, json!({"ok": true}))
}

async fn reply_to_watch(body: &[u8]) -> http_server::Response {
    if body.len() > 16_384 {
        return json_response(413, json!({"error": "message is too large"}));
    }
    let payload: WatchReplyRequest = match serde_json::from_slice(body) {
        Ok(value) => value,
        Err(_) => return json_response(400, json!({"error": "invalid reply"})),
    };
    let state: Value = serde_json::from_str(&payload.payload).unwrap_or(Value::Null);
    if let Some(running) = state.get("running").and_then(Value::as_bool) {
        let paused = state.get("paused").and_then(Value::as_bool).unwrap_or(false);
        with_state(|current| {
            current.running = running;
            current.paused = running && paused;
        });
    }
    match send_watch_message(&payload.addr, &payload.payload).await {
        Ok(()) => json_response(200, json!({"ok": true})),
        Err(reason) => json_response(502, json!({"error": reason})),
    }
}

async fn send_notification(body: &[u8]) -> http_server::Response {
    if body.len() > 8192 {
        return json_response(413, json!({"error": "message is too large"}));
    }
    let payload: NotifyRequest = match serde_json::from_slice(body) {
        Ok(value) => value,
        Err(_) => return json_response(400, json!({"error": "invalid message"})),
    };
    let text = payload.text.trim();
    if text.is_empty() {
        return json_response(400, json!({"error": "message is empty"}));
    }
    let devices = device::get_connected_device_list().await;
    let Some(watch) = devices.first() else {
        return json_response(409, json!({"error": "AstroBox has no connected watch"}));
    };
    let title: String = payload
        .title
        .unwrap_or_else(|| "Lumo".to_string())
        .chars()
        .take(48)
        .collect();
    let body: String = text.chars().take(300).collect();
    let timestamp_ms = now_ms();
    let message = notification::Message {
        id: NEXT_NOTIFICATION_ID.fetch_add(1, Ordering::Relaxed),
        app_name: "Lumo".to_string(),
        title,
        sub_title: "手机助手回复".to_string(),
        body,
        timestamp_ms: Some(timestamp_ms),
        live_activity: None,
    };
    match notification::send(watch.addr.clone(), message).await {
        Ok(()) => json_response(200, json!({"ok": true, "device": watch.name})),
        Err(reason) => json_response(502, json!({"error": reason})),
    }
}

fn json_response(status: u16, value: Value) -> http_server::Response {
    http_server::Response {
        status,
        headers: vec![http_server::Header {
            name: "content-type".to_string(),
            value: "application/json; charset=utf-8".to_string(),
        }],
        body: serde_json::to_vec(&value).unwrap_or_else(|_| b"{}".to_vec()),
    }
}

export!(Plugin);
