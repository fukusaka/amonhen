//! 手元の共有の daemon の通り道。Unix は Unix ドメインソケット、Windows は名前付きパイプ（git の fsmonitor・
//! VSCode と同じ使い分け）。どちらもバイトの流れで、その上の取り決め（最初に送る場所・フレーム）は同じ。
//!
//! Windows では、パイプの名前に利用者（SID のハッシュ）を入れ、権限は自分の SID だけにする（何も
//! 指定しないと Everyone に読み取りが付く）。最初の作成は `FILE_FLAG_FIRST_PIPE_INSTANCE`（`interprocess` が付ける）
//! で、ほかの利用者が先に同じ名前で待ち構えることを防ぐ。読み書きは重ねた I/O で、読む側と書く側を分けて同時に
//! 使える（同期式のハンドル 1 つでは、読み取りの待ちが書き込みを止める）。

use std::io::{self, Read, Write};

/// つないだ通り道の、読む側と書く側（別々のスレッドで同時に使える）。
pub struct Duplex {
    pub reader: Box<dyn Read + Send>,
    pub writer: Box<dyn Write + Send>,
}

/// 共有の daemon の通り道の名前（Unix はソケットのパス、Windows は `\\.\pipe\...`）。
#[derive(Clone, Debug)]
pub struct Endpoints {
    /// どの版も先に見る、共通のもの。
    pub common: String,
    /// このビルドだけのもの（共通のものを使えないとき）。
    pub own: String,
}

impl Endpoints {
    pub fn current() -> Self {
        Self {
            common: imp::endpoint(None),
            own: imp::endpoint(Some(crate::BUILD_ID)),
        }
    }
}

/// `endpoint` につなぐ。
pub fn connect(endpoint: &str) -> io::Result<Duplex> {
    imp::connect(endpoint)
}

/// 共有の daemon が待つところ。
pub struct Listener(imp::Listener);

impl Listener {
    /// `endpoint` で待つ。ほかの daemon がもう待っていれば `None`。
    pub fn bind(endpoint: &str) -> io::Result<Option<Self>> {
        Ok(imp::Listener::bind(endpoint)?.map(Self))
    }

    /// 次の相手を待つ。
    pub fn accept(&self) -> io::Result<Duplex> {
        self.0.accept()
    }
}

/// 待つところを片付ける（Unix ではソケットのファイルを消す。Windows では何もしない）。
pub fn remove(endpoint: &str) {
    imp::remove(endpoint)
}

#[cfg(unix)]
mod imp {
    use super::Duplex;
    use std::io;
    use std::os::unix::net::{UnixListener, UnixStream};

    pub fn endpoint(build: Option<&str>) -> String {
        crate::local::socket_path(build).display().to_string()
    }

    /// Unix ソケットのパスは `sun_path`（macOS は 104 バイト、Linux は 108 バイト。最後の NUL を除く）に収まらないと
    /// 使えない。標準の「path must be shorter than SUN_LEN」では直し方が分からないので、長さと直し方を出す。
    fn fits(endpoint: &str) -> io::Result<()> {
        // SAFETY: ゼロ埋めの sockaddr_un（数と配列だけの構造体）を作って、`sun_path` の大きさを見るだけ。
        let max = unsafe { std::mem::zeroed::<libc::sockaddr_un>() }
            .sun_path
            .len()
            - 1;
        if endpoint.len() <= max {
            return Ok(());
        }
        Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            amonhen_model::tr!(
                "The shared daemon’s socket path is too long ({length} bytes, at most {max}): {path}. Set AMONHEN_DAEMON_DIR to a shorter folder",
                length = endpoint.len(),
                max = max,
                path = endpoint
            ),
        ))
    }

    pub fn connect(endpoint: &str) -> io::Result<Duplex> {
        fits(endpoint)?;
        let stream = UnixStream::connect(endpoint)?;
        Ok(Duplex {
            reader: Box::new(stream.try_clone()?),
            writer: Box::new(Closing(stream)),
        })
    }

    /// つないだ側の、書く側。手放したら、もう送らないことを daemon に伝える。読む側は別のスレッドが次の答えを待った
    /// まま複製を持っているので、閉じるだけでは伝わらず、互いに待ち続ける。
    struct Closing(UnixStream);

    impl io::Write for Closing {
        fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
            self.0.write(buf)
        }

        fn flush(&mut self) -> io::Result<()> {
            self.0.flush()
        }
    }

    impl Drop for Closing {
        fn drop(&mut self) {
            let _ = self.0.shutdown(std::net::Shutdown::Write);
        }
    }

    pub struct Listener(UnixListener);

    impl Listener {
        pub fn bind(endpoint: &str) -> io::Result<Option<Self>> {
            fits(endpoint)?;
            let path = std::path::Path::new(endpoint);
            if let Some(dir) = path.parent() {
                std::fs::create_dir_all(dir)?;
            }
            // もう動いている daemon があれば、それに任せる。
            if UnixStream::connect(path).is_ok() {
                return Ok(None);
            }
            let _ = std::fs::remove_file(path);
            let listener = match UnixListener::bind(path) {
                Ok(l) => l,
                // 同時に起動された別の daemon が先に作った。
                Err(e) if e.kind() == io::ErrorKind::AddrInUse => return Ok(None),
                Err(e) => return Err(e),
            };
            // ソケットは自分だけが読み書きできるようにする。
            use std::os::unix::fs::PermissionsExt;
            let _ = std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600));
            Ok(Some(Self(listener)))
        }

        pub fn accept(&self) -> io::Result<Duplex> {
            let (stream, _) = self.0.accept()?;
            Ok(Duplex {
                reader: Box::new(stream.try_clone()?),
                writer: Box::new(stream),
            })
        }
    }

    pub fn remove(endpoint: &str) {
        let _ = std::fs::remove_file(endpoint);
    }
}

#[cfg(windows)]
mod imp {
    use super::Duplex;
    use interprocess::local_socket::prelude::*;
    use interprocess::local_socket::{GenericNamespaced, ListenerOptions, Stream};
    use interprocess::os::windows::local_socket::ListenerOptionsExt;
    use interprocess::os::windows::security_descriptor::SecurityDescriptor;
    use std::io::{self, Read, Write};
    use std::os::windows::io::{AsHandle, AsRawHandle};
    use std::sync::Arc;
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::time::Duration;

    const PIPE_PREFIX: &str = r"\\.\pipe\";

    /// パイプの名前（`\\.\pipe\` を除いた部分）: `amonhen-<SID のハッシュ>`、ビルドごとのものは後ろに `-<ビルドの指紋>`。
    /// `AMONHEN_DAEMON_DIR` があれば、それも混ぜる（試験で手元の daemon と分ける）。
    fn pipe_name(build: Option<&str>) -> String {
        let mut key =
            sid::current().unwrap_or_else(|_| std::env::var("USERNAME").unwrap_or_default());
        if let Some(dir) = std::env::var_os("AMONHEN_DAEMON_DIR") {
            key.push('|');
            key.push_str(&dir.to_string_lossy());
        }
        let hash = sha1_smol::Sha1::from(key.as_bytes()).digest().to_string();
        match build {
            Some(build) => format!("amonhen-{}-{build}", &hash[..16]),
            None => format!("amonhen-{}", &hash[..16]),
        }
    }

    pub fn endpoint(build: Option<&str>) -> String {
        format!("{PIPE_PREFIX}{}", pipe_name(build))
    }

    /// 空いているパイプを待つ長さ（ミリ秒）。ふつうの daemon は、相手を受けるとすぐ次のパイプを作る。
    const FREE_WITHIN: u32 = 200;

    /// つなげるパイプがあるか。交代して新しい相手を受けない daemon の、使用中のパイプだけが残っていると、`interprocess`
    /// は空くまでいつまでも待つので、つなぐ前に確かめる。
    fn free(endpoint: &str) -> io::Result<()> {
        use windows_sys::Win32::System::Pipes::WaitNamedPipeW;
        let wide = widestring::U16CString::from_str(endpoint).map_err(io::Error::other)?;
        // SAFETY: NUL で終わる名前を渡して待つだけ。
        if unsafe { WaitNamedPipeW(wide.as_ptr(), FREE_WITHIN) } == 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(())
    }

    fn name(endpoint: &str) -> io::Result<interprocess::local_socket::Name<'static>> {
        let short = endpoint
            .strip_prefix(PIPE_PREFIX)
            .unwrap_or(endpoint)
            .to_owned();
        short
            .to_ns_name::<GenericNamespaced>()
            .map(|n| n.into_owned())
    }

    /// 待つ側の、読む側と書く側。1 つのストリームを共有する（`&Stream` が読み書きできる）。Unix の `try_clone` と同じく、
    /// 片方を手放しても接続は閉じない。
    struct Shared(Arc<Stream>);

    impl Read for Shared {
        fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
            (&*self.0).read(buf)
        }
    }

    impl Write for Shared {
        fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
            (&*self.0).write(buf)
        }

        fn flush(&mut self) -> io::Result<()> {
            (&*self.0).flush()
        }
    }

    fn duplex(stream: Stream) -> Duplex {
        let stream = Arc::new(stream);
        Duplex {
            reader: Box::new(Shared(stream.clone())),
            writer: Box::new(Shared(stream)),
        }
    }

    /// つないだ側の、読む側と書く側で共有するもの。
    struct Client {
        stream: Stream,
        /// 書く側を手放した（もう読まない）。
        left: AtomicBool,
        /// 読んでいる途中（読み取りを始める前に立て、終えてから下ろす）。
        reading: AtomicBool,
    }

    struct ClientReader(Arc<Client>);

    impl Read for ClientReader {
        fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
            let client = &*self.0;
            // `reading` を立ててから `left` を見る（手放す側は逆の順）。どちらかが必ず相手に気づく。
            client.reading.store(true, Ordering::SeqCst);
            let result = if client.left.load(Ordering::SeqCst) {
                Ok(0)
            } else {
                (&client.stream).read(buf)
            };
            client.reading.store(false, Ordering::SeqCst);
            // 手放したために取り消された読み取りは、相手が閉じたのと同じに終わらせる。
            match result {
                Err(_) if client.left.load(Ordering::SeqCst) => Ok(0),
                other => other,
            }
        }
    }

    /// つないだ側の、書く側。手放したら、待っている読み取りを取り消して、読む側も手放せるようにする。パイプは片方だけ
    /// 閉じることができず、読む側のスレッドが次の答えを待っていると、離れたことが daemon に伝わらない。書いたものは、
    /// 相手が読み終えるまで `interprocess` が待ってから閉じる。
    struct ClientWriter(Arc<Client>);

    impl Write for ClientWriter {
        fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
            (&self.0.stream).write(buf)
        }

        fn flush(&mut self) -> io::Result<()> {
            (&self.0.stream).flush()
        }
    }

    impl Drop for ClientWriter {
        fn drop(&mut self) {
            use windows_sys::Win32::System::IO::CancelIoEx;
            let client = &*self.0;
            let Stream::NamedPipe(pipe) = &client.stream;
            client.left.store(true, Ordering::SeqCst);
            // 読む側が読み取りを始める直前だと、取り消すものがまだない。読み終えるまで繰り返す。
            while client.reading.load(Ordering::SeqCst) {
                // SAFETY: 開いているハンドルの、待っている読み書きを取り消すだけ（書き込みは、この側しかしない）。
                unsafe { CancelIoEx(pipe.as_handle().as_raw_handle(), std::ptr::null()) };
                std::thread::sleep(Duration::from_millis(1));
            }
        }
    }

    pub fn connect(endpoint: &str) -> io::Result<Duplex> {
        free(endpoint)?;
        let client = Arc::new(Client {
            stream: Stream::connect(name(endpoint)?)?,
            left: AtomicBool::new(false),
            reading: AtomicBool::new(false),
        });
        Ok(Duplex {
            reader: Box::new(ClientReader(client.clone())),
            writer: Box::new(ClientWriter(client)),
        })
    }

    pub struct Listener(interprocess::local_socket::Listener);

    impl Listener {
        pub fn bind(endpoint: &str) -> io::Result<Option<Self>> {
            // もう動いている daemon があれば、それに任せる。
            if connect(endpoint).is_ok() {
                return Ok(None);
            }
            // 自分の SID だけに全権を与え、ほかは何も許さない（P: 継承しない）。
            let sddl = format!("D:P(A;;GA;;;{})", sid::current()?);
            let wide = widestring::U16CString::from_str(&sddl).map_err(io::Error::other)?;
            let sd = SecurityDescriptor::deserialize(&wide)?;
            match ListenerOptions::new()
                .name(name(endpoint)?)
                .security_descriptor(sd)
                .create_sync()
            {
                Ok(l) => Ok(Some(Self(l))),
                // 同時に起動された別の daemon が先に作った（最初の作成は FIRST_PIPE_INSTANCE）。
                Err(e)
                    if matches!(
                        e.kind(),
                        io::ErrorKind::AddrInUse | io::ErrorKind::PermissionDenied
                    ) =>
                {
                    Ok(None)
                }
                Err(e) => Err(e),
            }
        }

        pub fn accept(&self) -> io::Result<Duplex> {
            Ok(duplex(self.0.accept()?))
        }
    }

    pub fn remove(_endpoint: &str) {}

    /// 今の利用者の SID（`S-1-5-21-...`）。
    mod sid {
        use std::io;
        use windows_sys::Win32::Foundation::{CloseHandle, HANDLE, LocalFree};
        use windows_sys::Win32::Security::Authorization::ConvertSidToStringSidW;
        use windows_sys::Win32::Security::{
            GetTokenInformation, TOKEN_QUERY, TOKEN_USER, TokenUser,
        };
        use windows_sys::Win32::System::Threading::{GetCurrentProcess, OpenProcessToken};

        pub fn current() -> io::Result<String> {
            // SAFETY: 自分のプロセスのトークンを開き、TokenUser を十分な大きさのバッファに読み、SID を文字列にして
            // 写してから、確保したものを解放する。
            unsafe {
                let mut token: HANDLE = std::ptr::null_mut();
                if OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut token) == 0 {
                    return Err(io::Error::last_os_error());
                }
                let mut len = 0u32;
                GetTokenInformation(token, TokenUser, std::ptr::null_mut(), 0, &mut len);
                let mut buf = vec![0u64; (len as usize).div_ceil(8)];
                let ok =
                    GetTokenInformation(token, TokenUser, buf.as_mut_ptr().cast(), len, &mut len);
                CloseHandle(token);
                if ok == 0 {
                    return Err(io::Error::last_os_error());
                }
                let user = &*(buf.as_ptr() as *const TOKEN_USER);
                let mut wide: *mut u16 = std::ptr::null_mut();
                if ConvertSidToStringSidW(user.User.Sid, &mut wide) == 0 {
                    return Err(io::Error::last_os_error());
                }
                let mut n = 0;
                while *wide.add(n) != 0 {
                    n += 1;
                }
                let sid = String::from_utf16_lossy(std::slice::from_raw_parts(wide, n));
                LocalFree(wide.cast());
                Ok(sid)
            }
        }
    }
}

#[cfg(not(any(unix, windows)))]
mod imp {
    use super::Duplex;
    use std::io;

    pub fn endpoint(_build: Option<&str>) -> String {
        String::new()
    }

    pub fn connect(_endpoint: &str) -> io::Result<Duplex> {
        Err(io::Error::other(amonhen_model::tr!(
            "The shared daemon isn’t available in this environment"
        )))
    }

    pub struct Listener;

    impl Listener {
        pub fn bind(_endpoint: &str) -> io::Result<Option<Self>> {
            Err(io::Error::other(amonhen_model::tr!(
                "The shared daemon isn’t available in this environment"
            )))
        }

        pub fn accept(&self) -> io::Result<Duplex> {
            Err(io::Error::other(amonhen_model::tr!(
                "The shared daemon isn’t available in this environment"
            )))
        }
    }

    pub fn remove(_endpoint: &str) {}
}

#[cfg(all(test, any(unix, windows)))]
mod tests {
    use super::*;

    /// 読む側を別のスレッドが使っていても、つなぐ側が離れたことは相手に伝わる。
    #[test]
    fn leaving_reaches_the_other_side_while_a_read_waits() {
        let tmp = tempfile::tempdir().unwrap();
        // Windows のパイプの名前には区切りを使えないので、一時フォルダの名前だけを使う。
        #[cfg(windows)]
        let socket = format!(
            r"\\.\pipe\amonhen-test-{}",
            tmp.path().file_name().unwrap().display()
        );
        #[cfg(unix)]
        let socket = tmp.path().join("s").display().to_string();
        let listener = Listener::bind(&socket).unwrap().unwrap();
        let mut here = connect(&socket).unwrap();
        let mut there = listener.accept().unwrap();
        let (tx, rx) = std::sync::mpsc::channel();
        let waiting = std::thread::spawn(move || here.reader.read(&mut [0; 1]).unwrap());
        here.writer.write_all(b"x").unwrap();
        drop(here.writer);
        std::thread::spawn(move || {
            let mut all = Vec::new();
            there.reader.read_to_end(&mut all).unwrap();
            tx.send(all).unwrap();
        });
        let got = rx.recv_timeout(std::time::Duration::from_secs(10));
        assert_eq!(got.unwrap(), b"x");
        drop(there.writer);
        assert_eq!(waiting.join().unwrap(), 0);
    }
}
