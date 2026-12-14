//! プロセスの中の SSH（russh）。`ssh` を起動できない FE（iOS）が、SSH 先のエンジンにつなぐのに使う
//! （`amonhen_remote::ssh::Transport`）。調べる・送る・起動するの手順は OpenSSH のときと同じ
//! （`amonhen_remote::ssh::connect_with`）で、違うのはコマンドの運び方だけ。
//!
//! - 接続は接続先ごとに 1 本を使い回す（OpenSSH の ControlMaster の代わり）。`share` でないものは、その分だけの
//!   接続を張り、つながりが切れるまで持つ。
//! - 鍵は渡されたもの（iOS では Keychain から読んだもの。複数なら順に試す）か、ssh-agent（デスクトップでの試し用）。
//!   端末の鍵は [`generate_key`] で作る。
//! - 鍵交換は ML-KEM のハイブリッド（`mlkem768x25519-sha256`）を先に出す（russh の既定の順）。
//! - SSH 先の鍵は `known_hosts` の形のファイルで確かめる。知らない SSH 先にはつながず、指紋を添えて失敗する。
//!   利用者が確かめたら `trust_host` で覚える。

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use amonhen_model::{Result, tr};
use amonhen_remote::Connection;
use amonhen_remote::ssh::{RunError, Target, Transport};
use russh::client::{self, Handle};
use russh::keys::{HashAlg, PrivateKey, PrivateKeyWithHashAlg, PublicKey};
use russh::{ChannelMsg, Disconnect};
use tokio_util::io::SyncIoBridge;

/// SSH 先へのログインのしかた。
pub enum Auth {
    /// 秘密鍵（復号したもの）。先のものから順に試す（ハイブリッドの鍵を受け付けない古い SSH 先には、次の鍵で入る）。
    Keys(Vec<Arc<PrivateKey>>),
    /// ssh-agent（`SSH_AUTH_SOCK`）。デスクトップで試すとき用。
    #[cfg(unix)]
    Agent,
}

impl Auth {
    /// ファイルの秘密鍵（OpenSSH の形）。`passphrase` は暗号化されているとき。
    pub fn key_file(path: &Path, passphrase: Option<&str>) -> Result<Self> {
        let key = russh::keys::load_secret_key(path, passphrase).map_err(|e| {
            tr!(
                "Can’t read the SSH key {path}: {e}",
                path = path.display(),
                e = e
            )
        })?;
        Ok(Self::Keys(vec![Arc::new(key)]))
    }

    /// 文字列の秘密鍵（OpenSSH の形。Keychain に置いたものなど）。いくつかの鍵を続けて書いたものなら、その順に試す。
    pub fn key_text(text: &str, passphrase: Option<&str>) -> Result<Self> {
        const END: &str = "-----END OPENSSH PRIVATE KEY-----";
        let mut keys = Vec::new();
        let mut rest = text;
        while let Some(at) = rest.find(END) {
            let (block, after) = rest.split_at(at + END.len());
            let key = russh::keys::decode_secret_key(block.trim(), passphrase)
                .map_err(|e| tr!("Can’t read the SSH key: {e}", e = e))?;
            keys.push(Arc::new(key));
            rest = after;
        }
        if keys.is_empty() {
            // 古い PEM の形など（russh に任せる）。
            let key = russh::keys::decode_secret_key(text, passphrase)
                .map_err(|e| tr!("Can’t read the SSH key: {e}", e = e))?;
            keys.push(Arc::new(key));
        }
        Ok(Self::Keys(keys))
    }
}

/// 作る鍵の種類。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum KeyKind {
    /// `ssh-mldsa44-ed25519`（ML-DSA-44 と Ed25519 のハイブリッド。OpenSSH 10.6 から）。
    MlDsa44Ed25519,
    /// `ssh-ed25519`（古い SSH 先・サービス向け）。
    Ed25519,
}

impl KeyKind {
    pub fn parse(name: &str) -> Option<Self> {
        match name {
            "ssh-mldsa44-ed25519" | "mldsa44-ed25519" => Some(Self::MlDsa44Ed25519),
            "ssh-ed25519" | "ed25519" => Some(Self::Ed25519),
            _ => None,
        }
    }
}

/// 作った鍵。
pub struct GeneratedKey {
    /// 秘密鍵（OpenSSH の形、暗号化なし。置き場所で守る）。
    pub private: String,
    /// 公開鍵の 1 行（`authorized_keys` の形、`comment` 付き）。
    pub public: String,
    /// 公開鍵の指紋（`SHA256:…`）。
    pub fingerprint: String,
}

/// 端末の鍵を作る。
pub fn generate_key(kind: KeyKind, comment: &str) -> Result<GeneratedKey> {
    use russh::keys::ssh_key::LineEnding;
    let algorithm = match kind {
        KeyKind::MlDsa44Ed25519 => russh::keys::Algorithm::MlDsa44Ed25519,
        KeyKind::Ed25519 => russh::keys::Algorithm::Ed25519,
    };
    let failed = |e: &dyn std::fmt::Display| tr!("Can’t make an SSH key: {e}", e = e);
    let mut key = PrivateKey::random(&mut rand::rng(), algorithm).map_err(|e| failed(&e))?;
    key.set_comment(comment);
    let private = key.to_openssh(LineEnding::LF).map_err(|e| failed(&e))?;
    let public = key.public_key().to_openssh().map_err(|e| failed(&e))?;
    Ok(GeneratedKey {
        private: private.to_string(),
        public,
        fingerprint: key.public_key().fingerprint(HashAlg::Sha256).to_string(),
    })
}

/// プロセスの中の SSH。
pub struct NativeSsh {
    runtime: tokio::runtime::Runtime,
    auth: Auth,
    /// SSH 先の鍵を確かめるファイル（`known_hosts` の形）。
    known_hosts: PathBuf,
    /// 接続先にユーザー名がないときのユーザー名。
    user: String,
    /// 接続先ごとの、使い回しの接続。
    shared: Mutex<HashMap<String, Arc<Handle<Client>>>>,
}

/// 接続先（`user@host` と port）。
struct Address {
    user: String,
    host: String,
    port: u16,
}

impl Address {
    fn key(&self) -> String {
        format!("{}@{}:{}", self.user, self.host, self.port)
    }
}

impl NativeSsh {
    pub fn new(auth: Auth, known_hosts: PathBuf, user: String) -> Result<Self> {
        let runtime = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .thread_name("amonhen-ssh")
            .enable_all()
            .build()
            .map_err(|e| tr!("Can’t start SSH: {e}", e = e))?;
        Ok(Self {
            runtime,
            auth,
            known_hosts,
            user,
            shared: Mutex::default(),
        })
    }

    fn address(&self, target: &Target) -> Result<Address> {
        let (user, host) = match target.destination.rsplit_once('@') {
            Some((user, host)) => (user.to_owned(), host),
            None => (self.user.clone(), target.destination.as_str()),
        };
        let host = host
            .trim_start_matches('[')
            .trim_end_matches(']')
            .to_owned();
        let port = match &target.port {
            Some(p) => p
                .parse()
                .map_err(|_| tr!("Not a port number: {port}", port = p))?,
            None => 22,
        };
        Ok(Address { user, host, port })
    }

    /// SSH 先の鍵を覚える（利用者が指紋を確かめた後に）。今の鍵を取りに行き、`known_hosts` に足して、その指紋を返す。
    pub fn trust_host(&self, target: &Target) -> Result<String> {
        let address = self.address(target)?;
        let seen: Arc<Mutex<Option<PublicKey>>> = Arc::default();
        let client = Client {
            host: address.host.clone(),
            port: address.port,
            known_hosts: self.known_hosts.clone(),
            seen: seen.clone(),
            learn: true,
        };
        let config = Arc::new(client::Config::default());
        let result = self.runtime.block_on(async {
            let handle =
                client::connect(config, (address.host.as_str(), address.port), client).await?;
            handle
                .disconnect(Disconnect::ByApplication, "", "en")
                .await?;
            Ok::<_, russh::Error>(())
        });
        let key = seen.lock().unwrap().take();
        match (result, key) {
            (Ok(()), Some(key)) => Ok(key.fingerprint(HashAlg::Sha256).to_string()),
            (Err(e), _) => Err(self.failed(&address, e).into()),
            (Ok(()), None) => Err(tr!(
                "The SSH host ({host}) didn’t show its key",
                host = address.host
            )
            .into()),
        }
    }

    /// つないでログインした接続。
    async fn login(&self, address: &Address) -> std::result::Result<Handle<Client>, String> {
        let seen: Arc<Mutex<Option<PublicKey>>> = Arc::default();
        let client = Client {
            host: address.host.clone(),
            port: address.port,
            known_hosts: self.known_hosts.clone(),
            seen: seen.clone(),
            learn: false,
        };
        let config = Arc::new(client::Config {
            // 切れたことに気づけるよう、ときどき確かめる。
            keepalive_interval: Some(Duration::from_secs(30)),
            ..Default::default()
        });
        let mut handle = match client::connect(
            config,
            (address.host.as_str(), address.port),
            client,
        )
        .await
        {
            Ok(handle) => handle,
            Err(russh::Error::UnknownKey) => {
                let fingerprint = seen
                    .lock()
                    .unwrap()
                    .as_ref()
                    .map(|k| k.fingerprint(HashAlg::Sha256).to_string())
                    .unwrap_or_default();
                return Err(tr!(
                    "The SSH host ({host}) isn’t known yet. Check that its key is {fingerprint} before trusting it",
                    host = address.host,
                    fingerprint = fingerprint
                ));
            }
            Err(e) => return Err(self.failed(address, e)),
        };
        let accepted = match &self.auth {
            Auth::Keys(keys) => {
                let hash = handle
                    .best_supported_rsa_hash()
                    .await
                    .map_err(|e| self.failed(address, e))?
                    .flatten();
                let mut accepted = false;
                for key in keys {
                    accepted = handle
                        .authenticate_publickey(
                            address.user.clone(),
                            PrivateKeyWithHashAlg::new(key.clone(), hash),
                        )
                        .await
                        .map_err(|e| self.failed(address, e))?
                        .success();
                    if accepted {
                        break;
                    }
                }
                accepted
            }
            #[cfg(unix)]
            Auth::Agent => self.login_with_agent(&mut handle, address).await?,
        };
        if !accepted {
            return Err(tr!(
                "The SSH host ({host}) didn’t accept the key for {user}",
                host = address.host,
                user = address.user
            ));
        }
        Ok(handle)
    }

    /// ssh-agent の鍵を順に試す。
    #[cfg(unix)]
    async fn login_with_agent(
        &self,
        handle: &mut Handle<Client>,
        address: &Address,
    ) -> std::result::Result<bool, String> {
        let mut agent = russh::keys::agent::client::AgentClient::connect_env()
            .await
            .map_err(|e| tr!("Can’t reach ssh-agent: {e}", e = e))?;
        let keys = agent
            .request_identities()
            .await
            .map_err(|e| tr!("Can’t reach ssh-agent: {e}", e = e))?;
        let hash = handle
            .best_supported_rsa_hash()
            .await
            .map_err(|e| self.failed(address, e))?
            .flatten();
        for key in keys {
            let result = handle
                .authenticate_publickey_with(
                    address.user.clone(),
                    key.public_key().into_owned(),
                    hash,
                    &mut agent,
                )
                .await
                .map_err(|e| self.failed(address, e))?;
            if result.success() {
                return Ok(true);
            }
        }
        Ok(false)
    }

    fn failed(&self, address: &Address, e: impl std::fmt::Display) -> String {
        tr!(
            "Can’t connect to the SSH host ({host}): {e}",
            host = address.host,
            e = e
        )
    }

    /// `share` なら使い回しの接続（切れていればつなぎ直す）、でなければこの分だけの接続。
    async fn session(
        &self,
        address: &Address,
        share: bool,
    ) -> std::result::Result<Arc<Handle<Client>>, String> {
        if !share {
            return self.login(address).await.map(Arc::new);
        }
        let key = address.key();
        if let Some(handle) = self.shared.lock().unwrap().get(&key)
            && !handle.is_closed()
        {
            return Ok(handle.clone());
        }
        let handle = Arc::new(self.login(address).await?);
        self.shared.lock().unwrap().insert(key, handle.clone());
        Ok(handle)
    }
}

impl Drop for NativeSsh {
    fn drop(&mut self) {
        // 接続は runtime の中で捨てる（`InRuntime`）。
        let _entered = self.runtime.enter();
        self.shared.lock().unwrap().clear();
    }
}

impl Transport for NativeSsh {
    fn exec(
        &self,
        target: &Target,
        command: &str,
        input: Option<&[u8]>,
        share: bool,
        limit: Option<Duration>,
    ) -> std::result::Result<String, RunError> {
        let address = self.address(target).map_err(RunError::Other)?;
        let run = async {
            let handle = self
                .session(&address, share)
                .await
                .map_err(|e| RunError::Other(e.into()))?;
            let mut channel = match handle.channel_open_session().await {
                Ok(channel) => channel,
                // 使い回しの接続が、新しいセッションを断った（`MaxSessions`）。
                Err(russh::Error::ChannelOpenFailure(_)) if share => {
                    return Err(RunError::Refused);
                }
                Err(e) => return Err(RunError::Other(self.failed(&address, e).into())),
            };
            let other = |e: russh::Error| RunError::Other(self.failed(&address, e).into());
            channel.exec(true, command).await.map_err(other)?;
            if let Some(data) = input {
                channel.data(data).await.map_err(other)?;
            }
            channel.eof().await.map_err(other)?;
            let (mut out, mut err, mut status) = (Vec::new(), Vec::new(), None);
            while let Some(msg) = channel.wait().await {
                match msg {
                    ChannelMsg::Data { data } => out.extend_from_slice(&data),
                    ChannelMsg::ExtendedData { data, ext: 1 } => err.extend_from_slice(&data),
                    ChannelMsg::ExitStatus { exit_status } => status = Some(exit_status),
                    _ => {}
                }
            }
            match status {
                Some(0) => Ok(String::from_utf8_lossy(&out).into_owned()),
                Some(_) => Err(RunError::Command(
                    tr!(
                        "Error on the SSH host ({host}): {message}",
                        host = address.host,
                        message = String::from_utf8_lossy(&err).trim()
                    )
                    .into(),
                )),
                None => Err(RunError::Other(
                    tr!(
                        "The SSH host ({host}) closed the session without an exit status",
                        host = address.host
                    )
                    .into(),
                )),
            }
        };
        self.runtime.block_on(async {
            match limit {
                Some(limit) => tokio::time::timeout(limit, run).await.unwrap_or_else(|_| {
                    Err(RunError::Other(
                        tr!(
                            "ssh to {host} didn’t finish in {seconds} seconds",
                            host = target.destination,
                            seconds = limit.as_secs()
                        )
                        .into(),
                    ))
                }),
                None => run.await,
            }
        })
    }

    fn open(&self, target: &Target, command: &str, share: bool) -> Result<Arc<Connection>> {
        let address = self.address(target)?;
        let (handle, stream) = self.runtime.block_on(async {
            let handle = self.session(&address, share).await?;
            let channel = handle
                .channel_open_session()
                .await
                .map_err(|e| self.failed(&address, e))?;
            channel
                .exec(true, command)
                .await
                .map_err(|e| self.failed(&address, e))?;
            Ok::<_, String>((handle, channel.into_stream()))
        })?;
        let (reader, writer) = tokio::io::split(stream);
        let runtime = self.runtime.handle();
        let conn = Connection::new(
            InRuntime::new(
                SyncIoBridge::new_with_handle(reader, runtime.clone()),
                runtime,
            ),
            InRuntime::new(
                SyncIoBridge::new_with_handle(writer, runtime.clone()),
                runtime,
            ),
        );
        if !share {
            // この分だけの接続は、つながりが切れるまで持つ。
            conn.hold(Box::new(InRuntime::new(handle, runtime)));
        }
        Ok(conn)
    }

    /// SSH 先の `scp -t`（scp の受け手。Windows の OpenSSH にもある）に、scp の古い取り決めで 1 つのファイルを送る
    /// （Windows の SSH 先にエンジンを置くのに使う）。
    fn upload(&self, target: &Target, local: &Path, remote: &str) -> Result<()> {
        let address = self.address(target)?;
        let data = std::fs::read(local)
            .map_err(|e| tr!("Can’t read {path}: {e}", path = local.display(), e = e))?;
        let name = remote
            .rsplit(['/', '\\'])
            .next()
            .unwrap_or(remote)
            .to_owned();
        let failed = |e: String| -> amonhen_model::Error {
            tr!(
                "Can’t send {name} to the SSH host ({host}): {e}",
                name = name,
                host = address.host,
                e = e
            )
            .into()
        };
        self.runtime.block_on(async {
            use tokio::io::{AsyncReadExt, AsyncWriteExt};
            let handle = self.session(&address, true).await.map_err(failed)?;
            let channel = handle
                .channel_open_session()
                .await
                .map_err(|e| failed(e.to_string()))?;
            channel
                .exec(true, format!("scp -t \"{remote}\""))
                .await
                .map_err(|e| failed(e.to_string()))?;
            let mut stream = channel.into_stream();
            // 受け手は区切りごとに 0 を返す（1・2 なら続く 1 行がエラー）。
            async fn ack(
                stream: &mut (impl AsyncReadExt + Unpin),
            ) -> std::result::Result<(), String> {
                let mut byte = [0u8; 1];
                stream
                    .read_exact(&mut byte)
                    .await
                    .map_err(|e| e.to_string())?;
                if byte[0] == 0 {
                    return Ok(());
                }
                let mut line = Vec::new();
                while stream.read_exact(&mut byte).await.is_ok() && byte[0] != b'\n' {
                    line.push(byte[0]);
                }
                Err(String::from_utf8_lossy(&line).trim().to_owned())
            }
            ack(&mut stream).await.map_err(failed)?;
            let header = format!("C0755 {} {name}\n", data.len());
            stream
                .write_all(header.as_bytes())
                .await
                .map_err(|e| failed(e.to_string()))?;
            ack(&mut stream).await.map_err(failed)?;
            stream
                .write_all(&data)
                .await
                .map_err(|e| failed(e.to_string()))?;
            stream
                .write_all(&[0])
                .await
                .map_err(|e| failed(e.to_string()))?;
            stream.flush().await.map_err(|e| failed(e.to_string()))?;
            ack(&mut stream).await.map_err(failed)?;
            let _ = stream.shutdown().await;
            Ok(())
        })
    }
}

/// 捨てるときに tokio の runtime の中に入るもの。russh のチャネルは、捨てるときに閉じる知らせを `tokio::spawn`
/// で送るので、runtime の外（`Connection` の読むスレッド）で捨てると panic する。
struct InRuntime<T> {
    inner: Option<T>,
    runtime: tokio::runtime::Handle,
}

impl<T> InRuntime<T> {
    fn new(inner: T, runtime: &tokio::runtime::Handle) -> Self {
        Self {
            inner: Some(inner),
            runtime: runtime.clone(),
        }
    }

    fn get(&mut self) -> &mut T {
        self.inner.as_mut().expect("used after drop")
    }
}

impl<T> Drop for InRuntime<T> {
    fn drop(&mut self) {
        let _entered = self.runtime.enter();
        self.inner.take();
    }
}

impl<T: std::io::Read> std::io::Read for InRuntime<T> {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        self.get().read(buf)
    }
}

impl<T: std::io::Write> std::io::Write for InRuntime<T> {
    fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
        self.get().write(buf)
    }

    fn flush(&mut self) -> std::io::Result<()> {
        self.get().flush()
    }
}

/// russh の接続ごとの受け手。SSH 先の鍵を `known_hosts` で確かめる。
pub struct Client {
    host: String,
    port: u16,
    known_hosts: PathBuf,
    /// SSH 先が見せた鍵（知らない SSH 先のとき、指紋を伝えるのに使う）。
    seen: Arc<Mutex<Option<PublicKey>>>,
    /// 確かめずに覚える（`trust_host`）。
    learn: bool,
}

impl client::Handler for Client {
    type Error = russh::Error;

    async fn check_server_key(
        &mut self,
        key: &russh::keys::PublicKeyOrCertificate,
    ) -> std::result::Result<bool, Self::Error> {
        let russh::keys::PublicKeyOrCertificate::PublicKey { key, .. } = key else {
            return Ok(false);
        };
        *self.seen.lock().unwrap() = Some(key.clone());
        if self.learn {
            if let Some(dir) = self.known_hosts.parent() {
                let _ = std::fs::create_dir_all(dir);
            }
            russh::keys::known_hosts::learn_known_hosts_path(
                &self.host,
                self.port,
                key,
                &self.known_hosts,
            )?;
            return Ok(true);
        }
        match russh::keys::known_hosts::check_known_hosts_path(
            &self.host,
            self.port,
            key,
            &self.known_hosts,
        ) {
            Ok(known) => Ok(known),
            // ファイルがまだない。
            Err(russh::keys::Error::IO(e)) if e.kind() == std::io::ErrorKind::NotFound => Ok(false),
            Err(e) => Err(e.into()),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn generated_keys_read_back_in_order() {
        let hybrid = generate_key(KeyKind::MlDsa44Ed25519, "amonhen:test").unwrap();
        let classic = generate_key(KeyKind::Ed25519, "amonhen:test").unwrap();
        assert!(hybrid.public.starts_with("ssh-mldsa44-ed25519 "));
        assert!(hybrid.public.ends_with(" amonhen:test"));
        assert!(classic.public.starts_with("ssh-ed25519 "));
        assert!(hybrid.fingerprint.starts_with("SHA256:"));
        let both = format!("{}\n{}", hybrid.private, classic.private);
        // Windows では Agent がないので、ここは必ず Keys（`let … else` にすると到達しない else の警告になる）。
        #[allow(irrefutable_let_patterns)]
        let Auth::Keys(keys) = Auth::key_text(&both, None).unwrap() else {
            panic!("not keys")
        };
        assert_eq!(keys.len(), 2);
        assert_eq!(keys[0].public_key().to_openssh().unwrap(), hybrid.public);
        assert_eq!(keys[1].public_key().to_openssh().unwrap(), classic.public);
    }

    #[test]
    fn key_kind_names() {
        assert_eq!(
            KeyKind::parse("ssh-mldsa44-ed25519"),
            Some(KeyKind::MlDsa44Ed25519)
        );
        assert_eq!(KeyKind::parse("ed25519"), Some(KeyKind::Ed25519));
        assert_eq!(KeyKind::parse("ssh-rsa"), None);
    }
}
