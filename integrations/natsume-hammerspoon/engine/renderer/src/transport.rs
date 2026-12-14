//! 传输：协议行从哪进、回报往哪写。
//! - `--socket <路径>`（正式）：在 Unix 域套接字上监听，只接一个连接；收发都是一行一个 JSON。连接断了 = Lua 停了 → 退出；退出时删掉套接字文件。
//!   （不用标准输入：hs.task 的 setInput 连续调用会互相覆盖、丢行。）
//! - 不带 `--socket`（手测）：读标准输入，回报写标准输出。
//! 标准错误只当日志。

use std::io::{BufRead, Write};
use std::path::PathBuf;
use std::sync::Mutex;

use natsume_render::input::protocol::{In, Out};
use winit::event_loop::EventLoopProxy;

pub enum Ev {
    Msg(In),
    Bad(String),
    /// 输入断了（套接字连接关闭 / 标准输入读完）
    Closed,
    /// 窗口收到的鼠标事件、光标进出她身上 / 窗口附近（平台层交来，见 platform/mac.rs）
    Pointer(natsume_render::input::pointer::Pointer),
    /// 窗口被完全挡住 / 又露出来
    Occluded(bool),
    /// 窗口换了倍率（挪到别的屏幕）
    Rescaled,
    /// 系统「减弱动态效果」变了
    ReducedMotion(bool),
}

/// 回报写到哪；连上套接字前（和手测时）是标准输出。
static OUT: Mutex<Option<Box<dyn Write + Send>>> = Mutex::new(None);
static SOCKET: Mutex<Option<PathBuf>> = Mutex::new(None);

pub fn send(msg: &Out) {
    write_line(msg.line());
}

/// 原样发一条 JSON（外壳的回报）
pub fn send_value(v: &serde_json::Value) {
    let mut line = serde_json::to_vec(v).unwrap_or_default();
    line.push(b'\n');
    write_line(line);
}

fn write_line(line: Vec<u8>) {
    let mut g = OUT.lock().unwrap_or_else(|e| e.into_inner());
    match g.as_mut() {
        Some(w) => {
            let _ = w.write_all(&line);
            let _ = w.flush();
        }
        None => {
            let mut o = std::io::stdout().lock();
            let _ = o.write_all(&line);
            let _ = o.flush();
        }
    }
}

/// 退出前调用：删套接字文件。
pub fn cleanup() {
    if let Some(p) = SOCKET.lock().unwrap_or_else(|e| e.into_inner()).take() {
        let _ = std::fs::remove_file(p);
    }
}

fn pump(reader: impl BufRead, proxy: &EventLoopProxy<Ev>) {
    for line in reader.lines() {
        let Ok(line) = line else { break };
        if line.trim().is_empty() {
            continue;
        }
        let ev = match serde_json::from_str::<In>(&line) {
            Ok(m) => Ev::Msg(m),
            Err(e) => Ev::Bad(format!("看不懂的消息：{e}")),
        };
        if proxy.send_event(ev).is_err() {
            return;
        }
    }
    let _ = proxy.send_event(Ev::Closed);
}

pub fn start(proxy: EventLoopProxy<Ev>, socket: Option<PathBuf>) -> Result<(), String> {
    let Some(path) = socket else {
        std::thread::spawn(move || pump(std::io::stdin().lock(), &proxy));
        return Ok(());
    };
    #[cfg(unix)]
    {
        use std::os::unix::net::UnixListener;
        let _ = std::fs::remove_file(&path);
        let listener = UnixListener::bind(&path).map_err(|e| format!("监听套接字失败 {}：{e}", path.display()))?;
        *SOCKET.lock().unwrap_or_else(|e| e.into_inner()) = Some(path);
        std::thread::spawn(move || {
            let stream = match listener.accept() {
                Ok((s, _)) => s,
                Err(e) => {
                    eprintln!("natsume-render：接受连接失败：{e}");
                    let _ = proxy.send_event(Ev::Closed);
                    return;
                }
            };
            drop(listener); // 只接一个连接
            if let Ok(w) = stream.try_clone() {
                *OUT.lock().unwrap_or_else(|e| e.into_inner()) = Some(Box::new(w));
            }
            pump(std::io::BufReader::new(stream), &proxy);
        });
        Ok(())
    }
    #[cfg(not(unix))]
    {
        let _ = (proxy, path);
        Err("这个平台还不支持 --socket".into())
    }
}
