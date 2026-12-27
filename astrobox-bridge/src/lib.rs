use std::collections::{HashSet, VecDeque};
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::{Mutex, OnceLock};
use std::time::{SystemTime, UNIX_EPOCH};

use serde::Deserialize;
use serde_json::{json, Value};

wit_bindgen::generate!({
    path: "wit",
    world: "psys-world-v4-http",
    generate_all,
});

use astrobox::psys_host_v4::ui::Event as UiEvent;
use astrobox::psys_host_v4::{device, http_server, interconnect, notification, register};
use exports::astrobox::psys_plugin_v4::{event, http, lifecycle};

const BRIDGE_PORT: u16 = 42873;
const BRIDGE_VERSION: &str = "1.3.8";
const WATCH_APP_PACKAGE: &str = "com.pocketagent.pocket_agent";
const SCAN_INTERVAL_MS: u64 = 2_000;
static NEXT_NOTIFICATION_ID: AtomicU32 = AtomicU32::new(17500);
/// 防止并发请求同时枚举/注册同一台设备，避免重复注册互联接收器。
static SCANNING: AtomicBool = AtomicBool::new(false);

struct Plugin;

#[derive(Default)]
struct BridgeState {
    running: bool,
    paused: bool,
    registered: HashSet<String>,
    commands: VecDeque<WatchCommand>,
    last_scan_ms: u64,
    last_sync_ms: u64,
    last_watch_ms: u64,
    last_addr: String,
    devices: Vec<String>,
    mouse: bool,
    /// 最近一次 register_interconnect_recv 失败的原因（透传到 /health，便于手机端显示/排查）
    register_error: String,
    register_tries: u32,
    scanned_devices: u32,
    received_events: u32,
    accepted_events: u32,
    reply_ok: u32,
    reply_failed: u32,
    last_rx: String,
    inbox: VecDeque<Note>,
    last_received_id: u64,
}

struct Note {
    addr: String,
    id: u64,
    title: String,
    body: String,
}

impl BridgeState {
    fn enqueue_note(&mut self, addr: &str, now: u64, title: &str, body: &str) -> u64 {
        let id = now.max(self.inbox.front().map_or(1,|n| n.id.saturating_add(1)));
        self.inbox.push_front(Note{addr:addr.into(),id,title:title.into(),body:body.into()});
        self.inbox.truncate(5);
        id
    }
    fn pull_note(&mut self, addr:&str, now:u64, request:&Value)->Option<Value> {
        self.inbox.retain(|n| now.saturating_sub(n.id)<1_800_000);
        let seen=request.get("seen").and_then(Value::as_array);
        let mut result=None;
        for n in self.inbox.iter().filter(|n|n.addr==addr) {
            if seen.is_some_and(|ids|ids.iter().take(5).any(|x|x.as_u64()==Some(n.id))) {
                self.last_received_id=self.last_received_id.max(n.id);
            } else if result.is_none() {
                result=Some(json!({"id":n.id,"title":n.title,"body":n.body}));
            }
        }
        result
    }
}

struct WatchCommand {
    addr: String,
    payload: String,
    mouse: bool,
    /// 空闲（专注模式未运行）时也允许排队并投递的命令，例如手环发起的 focus_start / focus_stop。
    allow_idle: bool,
    at_ms: u64,
}

fn bridge_state() -> &'static Mutex<BridgeState> {
    static STATE: OnceLock<Mutex<BridgeState>> = OnceLock::new();
    STATE.get_or_init(|| Mutex::new(BridgeState::default()))
}

fn with_state<R>(f: impl FnOnce(&mut BridgeState) -> R) -> R {
    let mut state = bridge_state()
        .lock()
        .unwrap_or_else(|error| error.into_inner());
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
        if now.saturating_sub(state.last_scan_ms) < SCAN_INTERVAL_MS {
            false
        } else {
            state.last_scan_ms = now;
            true
        }
    });
    if !should_scan || SCANNING.swap(true, Ordering::AcqRel) {
        return;
    }
    let devices = device::get_connected_device_list().await;
    SCANNING.store(false, Ordering::Release);
    let scanned = devices.len() as u32;
    let connected: HashSet<String> = devices.iter().map(|item| item.addr.clone()).collect();
    with_state(|state| {
        state.scanned_devices = scanned;
        state.devices = devices.iter().map(|d| d.name.clone()).collect();
        state.inbox.retain(|n| connected.contains(&n.addr) && now.saturating_sub(n.id)<1_800_000);
        state.registered.retain(|addr| connected.contains(addr));
        state.commands.retain(|cmd| connected.contains(&cmd.addr));
        if !connected.contains(&state.last_addr) {
            state.last_watch_ms = 0;
            state.last_addr.clear();
            state.mouse = false;
        }
    });

    for watch in devices {
        let already_registered = with_state(|state| state.registered.contains(&watch.addr));
        if already_registered {
            continue;
        }
        // 再次确认（并发扫描时另一条路径可能已注册）
        if with_state(|state| state.registered.contains(&watch.addr)) {
            continue;
        }
        with_state(|state| state.register_tries = state.register_tries.saturating_add(1));
        match register::register_interconnect_recv(
            watch.addr.clone(),
            WATCH_APP_PACKAGE.to_string(),
        )
        .await
        {
            Ok(()) => with_state(|state| {
                state.registered.insert(watch.addr.clone());
                state.register_error.clear();
            }),
            Err(reason) => {
                println!("Lumo interconnect receive registration failed: {reason}");
                with_state(|state| state.register_error = reason);
            }
        }
    }
}

impl BridgeState {
    fn active(&self, now: u64) -> bool {
        self.last_watch_ms != 0
            && now.abs_diff(self.last_watch_ms) < 21_000
            && self.registered.contains(&self.last_addr)
    }

    fn live(&self, now: u64) -> bool {
        self.last_sync_ms != 0 && now.abs_diff(self.last_sync_ms) < 22_000
    }

    fn health(&self, now: u64) -> Value {
        json!({"ok":true, "version":BRIDGE_VERSION, "devices":self.devices,
            "interconnect":!self.registered.is_empty(), "exchange":true,
            "watch_active":self.active(now), "phone_alive":self.live(now),
            "registered_count":self.registered.len(), "register_tries":self.register_tries,
            "inbox_count":self.inbox.len(),"latest_id":self.inbox.front().map(|n|n.id),
            "received_id":self.last_received_id,
            "received_events":self.received_events, "accepted_events":self.accepted_events,
            "reply_ok":self.reply_ok, "reply_failed":self.reply_failed, "last_rx":self.last_rx,
            "register_error":self.register_error, "scanned_devices":self.scanned_devices})
    }

    fn take_commands(&mut self, now: u64) -> Vec<Value> {
        let queue = std::mem::take(&mut self.commands);
        queue
            .into_iter()
            .filter(|c| {
                if !self.registered.contains(&c.addr) {
                    return false;
                }
                if c.mouse {
                    self.mouse
                        && self.active(now)
                        && self.last_addr == c.addr
                        && now.abs_diff(c.at_ms) < 700
                } else if c.allow_idle {
                    now.abs_diff(c.at_ms) < 4_000
                } else {
                    self.running && now.abs_diff(c.at_ms) < 4_000
                }
            })
            .map(|c| json!({"addr":c.addr,"payload":c.payload,"paired":c.mouse,
                "age_ms": now.saturating_sub(c.at_ms)}))
            .collect()
    }

    /// 手机端同步完运行状态后清理过时命令：鼠标关掉就丢鼠标命令；
    /// 专注模式未运行就丢暂停/继续命令，但保留手环发起的开启/关闭命令（allow_idle）。
    fn prune_commands_for_state(&mut self) {
        if !self.mouse {
            self.commands.retain(|c| !c.mouse);
        }
        if !self.running {
            self.commands.retain(|c| c.mouse || c.allow_idle);
        }
    }
}

fn focus_response(op: &str) -> Value {
    let now = now_ms();
    let (alive, running, paused, mouse) = with_state(|state| {
        (
            state.live(now),
            state.live(now) && state.running,
            state.paused,
            state.mouse && state.active(now) && state.live(now),
        )
    });
    json!({"ok":alive,"pong":op=="ping","running":running,"paused":running && paused,
      "mouse":mouse,"phone_alive":alive,
      "message":if !alive {"等待手机回应"} else if !running {"专注模式未运行"} else if paused {"已暂停"} else {"正在识别"}
    })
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
        .map(|value| match value.as_str() {
            Some(text) => text.to_string(),
            None => value.to_string(),
        })
        .unwrap_or_else(|| event_payload.to_string());
    (addr, package, payload)
}

fn decode_watch(raw: &str, addr: &str) -> Result<Value,String> {
    let mut v:Value=serde_json::from_str(raw).map_err(|_|"invalid_json".to_owned())?;
    for _ in 0..6 {
        if let Some(m)=v.as_object() {
            for k in ["pkgName","pkg_name","package"] {
                if let Some(p)=m.get(k).and_then(Value::as_str) {
                    if !p.is_empty() && p!=WATCH_APP_PACKAGE {return Err("package_mismatch".into());}
                }
            }
            if let Some(a)=m.get("addr").and_then(Value::as_str) {
                if !a.is_empty() && a!=addr {return Err("address_mismatch".into());}
            }
            if m.contains_key("op") || m.contains_key("cmd") {return Ok(v);}
            if let Some(inner)=["data","payloadText","payload_text","payload","message","body","content","msg","value"]
                .iter().find_map(|k|m.get(*k)) {v=inner.clone(); continue;}
            let keys=m.keys().take(6).map(|k|k.chars().take(24).filter(|c|c.is_ascii_alphanumeric()||*c=='_').collect::<String>()).collect::<Vec<_>>();
            return Err(format!("missing_op:{}",keys.join(",")));
        } else if let Some(t)=v.as_str() {
            v=serde_json::from_str(t).map_err(|_|"invalid_text".to_owned())?;
        } else if let Some(items)=v.as_array() {
            let bytes=items.iter().map(|x|x.as_u64().and_then(|n|u8::try_from(n).ok())).collect::<Option<Vec<_>>>().ok_or("invalid_bytes")?;
            v=serde_json::from_slice(&bytes).map_err(|_|"invalid_bytes_json".to_owned())?;
        } else {return Err("invalid_type".into());}
    }
    Err("too_deep".into())
}

async fn handle_interconnect_event(event_payload: &str) {
    with_state(|s| {
        s.received_events = s.received_events.saturating_add(1);
        s.last_rx = "package_mismatch".into();
    });
    let (mut addr, package, payload) = parse_interconnect_event(event_payload);
    if !package.is_empty() && package != WATCH_APP_PACKAGE {
        return;
    }
    if addr.is_empty() {
        addr = with_state(|s| {
            if s.registered.len() == 1 {
                s.registered.iter().next().cloned().unwrap_or_default()
            } else {
                String::new()
            }
        });
    }
    with_state(|s| s.last_rx = "address_or_size".into());
    if addr.is_empty()
        || payload.is_empty()
        || payload.len() > 2048
        || !with_state(|s| s.registered.contains(&addr))
    {
        return;
    }

    let message = match decode_watch(&payload,&addr) {
        Ok(value) => value,
        Err(reason) => {with_state(|s|s.last_rx=reason); return;}
    };
    let payload = message.to_string();
    let op = message
        .get("op")
        .or_else(|| message.get("cmd"))
        .and_then(Value::as_str)
        .unwrap_or_default();

    if !matches!(op, "ping"|"focus_status"|"status"|"focus_pause"|"pause"|"focus_resume"|"resume"|"focus_start"|"focus_stop"|"move"|"click"|"tap"|"longpress"|"dblclick"|"show"|"hide"|"home"|"back"|"recents"|"scroll"|"cancel") {
        with_state(|s| s.last_rx = "missing_op".into());
        return;
    }
    let now = now_ms();
    with_state(|s| {
        s.accepted_events = s.accepted_events.saturating_add(1);
        s.last_rx = "received".into();
        if s.last_addr != addr || !s.active(now) {
            s.mouse = false;
            s.commands.retain(|c| !c.mouse);
        }
        s.last_watch_ms = now;
        s.last_addr = addr.clone();
    });
    match op {
        "ping" | "focus_status" | "status" => {
            let mut response = focus_response(op);
            if let Some(note)=with_state(|s|s.pull_note(&addr,now,&message)){
                response["note"]=note;
            }
            let response=response.to_string();
            if let Err(reason) = send_watch_message(&addr, &response).await {
                with_state(|s| s.reply_failed = s.reply_failed.saturating_add(1));
                println!("Lumo interconnect reply failed: {reason}");
            } else {
                with_state(|s| s.reply_ok = s.reply_ok.saturating_add(1));
            }
        }
        "focus_pause" | "pause" | "focus_resume" | "resume" => {
            let running = with_state(|state| state.running && state.live(now));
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
                    // Only the last pending pause/resume is relevant.
                    state.commands.retain(|c| c.mouse || c.addr != addr);
                    if state.commands.len() >= 16 {
                        state.commands.pop_front();
                    }
                    state.commands.push_back(WatchCommand {
                        addr,
                        payload,
                        mouse: false,
                        allow_idle: false,
                        at_ms: now,
                    });
                });
            }
        }
        "focus_start" | "focus_stop" => {
            let (alive, running) = with_state(|state| (state.live(now), state.running));
            if op == "focus_stop" && !running {
                let response = json!({
                    "ok": true,
                    "running": false,
                    "paused": false,
                    "message": "专注模式未运行",
                })
                .to_string();
                if let Err(reason) = send_watch_message(&addr, &response).await {
                    println!("Lumo interconnect reply failed: {reason}");
                }
            } else if !alive {
                let response = json!({
                    "ok": false,
                    "running": false,
                    "paused": false,
                    "error": "请先打开 Lumo",
                })
                .to_string();
                if let Err(reason) = send_watch_message(&addr, &response).await {
                    println!("Lumo interconnect reply failed: {reason}");
                }
            } else {
                with_state(|state| {
                    // 只保留最新一条待执行的专注模式启停命令
                    state.commands.retain(|c| c.mouse || c.addr != addr);
                    if state.commands.len() >= 16 {
                        state.commands.pop_front();
                    }
                    state.commands.push_back(WatchCommand {
                        addr,
                        payload,
                        mouse: false,
                        allow_idle: true,
                        at_ms: now,
                    });
                });
            }
        }
        "move" | "click" | "tap" | "longpress" | "dblclick" | "show" | "hide" | "home" | "back"
        | "recents" | "scroll" | "cancel" => {
            let accepted = with_state(|s| {
                if !s.live(now) || !s.mouse || s.registered.len() != 1 || s.devices.len() != 1 {
                    return false;
                }
                if s.commands.len() >= 16 {
                    return false;
                }
                s.commands.push_back(WatchCommand {
                    addr: addr.clone(),
                    payload: payload.clone(),
                    mouse: true,
                    allow_idle: false,
                    at_ms: now,
                });
                true
            });
            if !accepted && op != "move" && op != "cancel" {
                let mut reply = json!({"ok":false,"error":"请在手机开启腕上鼠标"});
                if let Some(id) = message.get("id") {
                    reply["id"] = id.clone();
                }
                reply["op"] = json!(op);
                let _ = send_watch_message(&addr, &reply.to_string()).await;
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
        match event_type {
            event::EventType::InterconnectMessage => {
                handle_interconnect_event(&event_payload).await
            }
            event::EventType::DeviceAction => {
                with_state(|s| {
                    s.last_scan_ms = 0;
                    s.mouse = false;
                    s.last_watch_ms = 0;
                    s.commands.clear();
                    if let Ok(event) = serde_json::from_str::<Value>(&event_payload) {
                        if event["action"] == "disconnected" {
                            if let Some(addr) = event["addr"].as_str() {
                                s.registered.remove(addr);
                                s.inbox.retain(|n| n.addr!=addr);
                            }
                        }
                    }
                });
                register_connected_devices().await;
            }
            _ => {}
        }
        String::new()
    }

    async fn on_ui_event(_event_id: String, _event: UiEvent, _event_payload: String) -> String {
        String::new()
    }

    async fn on_ui_render(_element_id: String) {}

    async fn on_card_render(_card_id: String) {}
}

impl http::Guest for Plugin {
    async fn handle(_server_id: u32, request: http_server::Request) -> http_server::Response {
        match (request.method.as_str(), request.path.as_str()) {
            ("GET", "/health") => {
                register_connected_devices().await;
                json_response(200, with_state(|s| s.health(now_ms())))
            }
            ("GET", "/watch/commands") => {
                register_connected_devices().await;
                let values = with_state(|s| s.take_commands(now_ms()));
                json_response(200, json!({"commands": values}))
            }
            ("POST", "/watch/reply") => reply_to_watch(&request.body).await,
            ("POST", "/focus/state") => {
                // 手机端以 exchange 模式轮询时不会单独请求 /health，
                // 这里必须先刷新真实连接的设备列表，再回报状态，避免把已断开的蓝牙缓存成「已连接」。
                register_connected_devices().await;
                update_focus_state(&request.body)
            }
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
    #[serde(default)]
    mouse: bool,
    #[serde(default)]
    exchange: bool,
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
    let now = now_ms();
    let result = with_state(|state| {
        state.last_sync_ms = now;
        state.running = payload.running;
        state.paused = payload.running && payload.paused;
        state.mouse = payload.exchange
            && payload.mouse
            && state.active(now)
            && state.devices.len() == 1
            && state.registered.len() == 1;
        if !state.mouse {
            state.commands.retain(|c| !c.mouse);
        }
        state.prune_commands_for_state();
        if !payload.exchange {
            return json!({"ok":true});
        }
        let mut data = state.health(now);
        data["commands"] = json!(state.take_commands(now));
        data
    });
    json_response(200, result)
}

async fn reply_to_watch(body: &[u8]) -> http_server::Response {
    if body.len() > 16_384 {
        return json_response(413, json!({"error": "message is too large"}));
    }
    let payload: WatchReplyRequest = match serde_json::from_slice(body) {
        Ok(value) => value,
        Err(_) => return json_response(400, json!({"error": "invalid reply"})),
    };
    if !with_state(|s| s.registered.contains(&payload.addr)) {
        return json_response(409, json!({"error":"watch disconnected"}));
    }
    let state: Value = serde_json::from_str(&payload.payload).unwrap_or(Value::Null);
    if let Some(running) = state.get("running").and_then(Value::as_bool) {
        let paused = state
            .get("paused")
            .and_then(Value::as_bool)
            .unwrap_or(false);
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
    if devices.len() > 1 {
        return json_response(409, json!({"error":"multiple devices connected"}));
    }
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
    let note_id=with_state(|s|s.enqueue_note(&watch.addr,timestamp_ms,&title,&body));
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
        Ok(()) => json_response(200, json!({"ok": true, "device": watch.name, "note_id":note_id})),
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

#[cfg(test)]
mod tests {
    use super::*;

    fn connected() -> BridgeState {
        BridgeState {
            registered: HashSet::from(["band".to_owned()]),
            last_addr: "band".into(),
            last_watch_ms: 1000,
            last_sync_ms: 1000,
            running: true,
            mouse: true,
            ..BridgeState::default()
        }
    }

    fn event(mouse: bool) -> WatchCommand {
        WatchCommand { addr:"band".into(), payload: if mouse {"click"} else {"pause"}.into(), mouse, allow_idle:false, at_ms:1000 }
    }

    #[test]
    fn idle_focus_start_and_stop_are_delivered() {
        let mut s = connected();
        s.running = false;
        s.mouse = false;
        s.commands.push_back(WatchCommand {
            addr: "band".into(),
            payload: r#"{"op":"focus_start"}"#.into(),
            mouse: false,
            allow_idle: true,
            at_ms: 1000,
        });
        // 手机端回报未运行状态时，空闲启停命令不能被清掉
        s.prune_commands_for_state();
        let out = s.take_commands(1500);
        assert_eq!(out.len(), 1);
        assert_eq!(out[0]["payload"], r#"{"op":"focus_start"}"#);
        // 同时排队的暂停命令在未运行状态下被丢弃，只留启停命令
        s.commands.push_back(event(false));
        s.commands.push_back(WatchCommand {
            addr: "band".into(),
            payload: r#"{"op":"focus_stop"}"#.into(),
            mouse: false,
            allow_idle: true,
            at_ms: 1000,
        });
        s.prune_commands_for_state();
        assert_eq!(s.commands.len(), 1);
        assert!(s.commands[0].allow_idle);
        // 超过 4 秒同样过期
        assert!(s.take_commands(5100).is_empty());
    }

    #[test]
    fn separates_receipt_from_registration() {
        let s = connected();
        assert!(s.active(1200));
        assert!(!s.active(23000));
        assert!(!s.live(24000));
        assert_eq!(s.health(24000)["interconnect"], true);
        assert_eq!(s.health(24000)["watch_active"], false);
    }

    #[test]
    fn no_stale_clicks_or_replays() {
        let mut s = connected();
        s.commands.extend([event(true),event(false)]);
        let commands = s.take_commands(1800);
        assert_eq!(commands.len(),1);
        assert_eq!(commands[0]["payload"],"pause");
        assert!(s.take_commands(1850).is_empty());
        s.commands.push_back(event(false));
        assert!(s.take_commands(5100).is_empty());
    }

    #[test]
    fn filters_unauthorized_and_disconnected() {
        let mut s = connected();
        s.mouse = false;
        s.commands.push_back(event(true));
        assert!(s.take_commands(1050).is_empty());
        s.registered.clear();
        s.commands.push_back(event(false));
        assert!(s.take_commands(1050).is_empty());
    }

    #[test]
    fn commands_carry_queue_age_for_phone_side_expiry() {
        let mut s = connected();
        s.commands.push_back(event(true));
        let c = s.take_commands(1420);
        assert_eq!(c.len(), 1);
        assert_eq!(c[0]["age_ms"], 420);
        assert_eq!(c[0]["paired"], true);
        // 排队超过 700ms 的触控指令被插件直接丢弃（过期不执行）
        s.commands.push_back(event(true));
        assert!(s.take_commands(1710).is_empty());
    }

    #[test]
    fn disconnect_drops_pending_commands() {
        let mut s = connected();
        s.commands.push_back(event(true));
        s.commands.push_back(event(false));
        // 模拟设备断开：registered 清空、last_addr 清空、mouse 关闭
        s.registered.clear();
        s.last_addr.clear();
        s.mouse = false;
        assert!(s.take_commands(1050).is_empty());
        assert_eq!(s.health(1200)["interconnect"], false);
        assert_eq!(s.health(1200)["watch_active"], false);
    }

    #[test]
    fn accepts_text_and_structured_host_messages() {
        let a = parse_interconnect_event(r#"{"addr":"a","pkgName":"p","payloadText":"{\"op\":\"focus_pause\"}"}"#);
        let b = parse_interconnect_event(r#"{"addr":"a","pkg_name":"p","data":{"op":"focus_pause"}}"#);
        assert_eq!(a,b);
        assert_eq!(a.2, r#"{"op":"focus_pause"}"#);
    }

    #[test]
    fn wrapped_and_encoded_watch_messages() {
        let m=json!({"op":"focus_status"});
        for v in [m.clone(),json!({"data":m.to_string()}),json!({"payload":{"data":m}}),json!(m.to_string().as_bytes())] {
            assert_eq!(decode_watch(&v.to_string(),"A").unwrap(),m);
        }
    }
    #[test]
    fn foreign_envelopes_and_bad_data_are_rejected() {
        for v in [json!({"package":"other","op":"click"}),json!({"addr":"B","op":"tap"}),json!([999]),json!({"unknown":1})] {
            assert!(decode_watch(&v.to_string(),"A").is_err());
        }
    }

    #[test]
    fn inbox_order_ack_expiry_and_isolation(){
        let mut s=connected();
        for t in 1..=6 {s.enqueue_note("band",t,"Lumo","消息");}
        assert_eq!(s.inbox.len(),5);
        assert!(s.pull_note("other",7,&json!({})).is_none());
        assert_eq!(s.pull_note("band",7,&json!({})).unwrap()["id"],6);
        assert_eq!(s.last_received_id,0);
        assert_eq!(s.pull_note("band",8,&json!({"seen":[6,999]})).unwrap()["id"],5);
        assert_eq!(s.last_received_id,6);
        assert!(s.pull_note("band",9,&json!({"seen":[6,5,4,3,2]})).is_none());
        assert!(s.pull_note("band",1800006,&json!({})).is_none());
    }
    #[test]
    fn inbox_private_and_unique(){
        let mut s=connected();
        let a=s.enqueue_note("band",100,"private-title","private-body");
        let b=s.enqueue_note("band",100,"private-title","private-body");
        assert!(b>a);
        assert!(!s.health(110).to_string().contains("private"));
    }
}
