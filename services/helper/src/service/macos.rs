use crate::service::hub::{
    ensure_core_sha256_configured, log_message, release_managed_core_on_shutdown, routes,
};

use anyhow::{bail, Context, Result};
use std::ffi::{CString, OsStr, OsString};
use std::fs;
use std::future::Future;
use std::io::{Error, ErrorKind};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::{FileTypeExt, MetadataExt, PermissionsExt};
use std::path::Path;
use std::pin::Pin;
use std::process::{Command, Stdio};
use std::task::{Context as TaskContext, Poll};
use std::time::Duration;
use tokio::net::{UnixListener, UnixStream};
use tokio::runtime::Runtime;
use tokio::signal::unix::{signal, SignalKind};
use tokio::time::Sleep;
use tokio_stream::Stream;

const SERVICE_LABEL: &str = "com.cloudrift.dclash.helper";
const PLIST_PATH: &str = "/Library/LaunchDaemons/com.cloudrift.dclash.helper.plist";
const RUNTIME_DIR: &str = "/var/run/dclash";
const SOCKET_PATH: &str = "/var/run/dclash/helper.sock";
const OWNER_UID_ENV: &str = "DCLASH_HELPER_OWNER_UID";
const OWNER_GID_ENV: &str = "DCLASH_HELPER_OWNER_GID";
const SOCKET_MODE: u32 = 0o660;
const ACCEPT_RETRY_DELAY: Duration = Duration::from_secs(1);

#[derive(Debug, PartialEq, Eq)]
enum ServiceCommand {
    Run,
    Install { owner_uid: Option<u32> },
    Uninstall,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Owner {
    uid: u32,
    gid: u32,
}

pub fn main() -> Result<()> {
    match service_command(std::env::args_os().skip(1))? {
        ServiceCommand::Run => run_service(),
        ServiceCommand::Install { owner_uid } => install_service(owner_uid),
        ServiceCommand::Uninstall => uninstall_service(),
    }
}

fn service_command(args: impl IntoIterator<Item = OsString>) -> Result<ServiceCommand> {
    let mut args = args.into_iter();
    match args.next().as_deref() {
        None => Ok(ServiceCommand::Run),
        Some(value) if value == OsStr::new("install") => {
            let mut owner_uid = None;
            while let Some(flag) = args.next() {
                if flag == OsStr::new("--owner-uid") {
                    if owner_uid.is_some() {
                        bail!("--owner-uid may only be specified once");
                    }
                    let raw = args
                        .next()
                        .context("missing value for --owner-uid")?;
                    let text = raw
                        .to_str()
                        .context("--owner-uid must be valid UTF-8")?;
                    owner_uid = Some(parse_owner_id(text)?);
                } else {
                    bail!("unknown install option: {}", flag.to_string_lossy());
                }
            }
            Ok(ServiceCommand::Install { owner_uid })
        }
        Some(value) if value == OsStr::new("uninstall") => {
            if args.next().is_some() {
                bail!("uninstall accepts no extra arguments");
            }
            Ok(ServiceCommand::Uninstall)
        }
        Some(value) => bail!("unknown helper command: {}", value.to_string_lossy()),
    }
}

pub(super) fn core_owner() -> Result<(u32, u32), Error> {
    let owner = owner_from_env().map_err(Error::other)?;
    Ok((owner.uid, owner.gid))
}

pub(super) fn ensure_owner_socket(address: &str) -> Result<(), Error> {
    let owner = owner_from_env().map_err(Error::other)?;
    let metadata = fs::symlink_metadata(address)?;
    if !metadata.file_type().is_socket() || metadata.uid() != owner.uid {
        return Err(Error::other(
            "Core address is not a socket owned by the Helper owner",
        ));
    }
    Ok(())
}

fn owner_from_env() -> Result<Owner> {
    Ok(Owner {
        uid: read_id_env(OWNER_UID_ENV)?,
        gid: read_id_env(OWNER_GID_ENV)?,
    })
}

fn read_id_env(name: &str) -> Result<u32> {
    let value = std::env::var(name).with_context(|| format!("{name} is not set"))?;
    parse_owner_id(&value).with_context(|| format!("{name} is not a usable ID"))
}

fn parse_owner_id(value: &str) -> Result<u32> {
    let id: u32 = value.trim().parse().context("expected an unsigned ID")?;
    if id == 0 {
        bail!("expected a non-root ID");
    }
    Ok(id)
}

fn resolve_owner(explicit_uid: Option<u32>) -> Result<Owner> {
    let uid = match explicit_uid {
        Some(uid) => uid,
        None => {
            let env_uid = std::env::var("SUDO_UID")
                .context("pass --owner-uid <uid> or run via sudo so SUDO_UID is set")?;
            parse_owner_id(&env_uid).context("SUDO_UID is not usable")?
        }
    };
    let gid = parse_owner_id(&invoking_gid(uid)?).context("the invoking group is not usable")?;
    Ok(Owner { uid, gid })
}

fn invoking_gid(uid: u32) -> Result<String> {
    let output = Command::new("/usr/bin/id")
        .args(["-g", &uid.to_string()])
        .output()
        .context("query the invoking user's primary group")?;
    if !output.status.success() {
        bail!("/usr/bin/id -g {uid} failed with {}", output.status);
    }
    let value = String::from_utf8(output.stdout)
        .context("/usr/bin/id returned invalid UTF-8")?
        .trim()
        .to_string();
    if value.is_empty() {
        bail!("/usr/bin/id -g {uid} returned nothing");
    }
    Ok(value)
}

fn xml_escape(value: &str) -> String {
    let mut escaped = String::with_capacity(value.len());
    for character in value.chars() {
        match character {
            '&' => escaped.push_str("&amp;"),
            '<' => escaped.push_str("&lt;"),
            '>' => escaped.push_str("&gt;"),
            '"' => escaped.push_str("&quot;"),
            '\'' => escaped.push_str("&apos;"),
            _ => escaped.push(character),
        }
    }
    escaped
}

fn plist_contents(executable: &Path, owner: Owner) -> String {
    format!(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n\
         <!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n\
         <plist version=\"1.0\">\n\
         <dict>\n\
           <key>Label</key>\n\
           <string>{label}</string>\n\
           <key>ProgramArguments</key>\n\
           <array>\n\
             <string>{executable}</string>\n\
           </array>\n\
           <key>EnvironmentVariables</key>\n\
           <dict>\n\
             <key>{uid_key}</key>\n\
             <string>{uid}</string>\n\
             <key>{gid_key}</key>\n\
             <string>{gid}</string>\n\
           </dict>\n\
           <key>RunAtLoad</key>\n\
           <true/>\n\
           <key>KeepAlive</key>\n\
           <dict>\n\
             <key>SuccessfulExit</key>\n\
             <false/>\n\
           </dict>\n\
         </dict>\n\
         </plist>\n",
        label = SERVICE_LABEL,
        executable = xml_escape(&executable.to_string_lossy()),
        uid_key = OWNER_UID_ENV,
        uid = owner.uid,
        gid_key = OWNER_GID_ENV,
        gid = owner.gid,
    )
}

/// The LaunchDaemon runs as root at boot, so both the helper binary and its
/// containing directory must be owned by root and not group/world writable.
fn ensure_root_owned(executable: &Path) -> Result<()> {
    let directory = executable
        .parent()
        .context("helper executable has no parent directory")?;
    for path in [executable, directory] {
        let metadata =
            fs::symlink_metadata(path).with_context(|| format!("inspect {}", path.display()))?;
        if metadata.file_type().is_symlink() || metadata.uid() != 0 || metadata.mode() & 0o022 != 0
        {
            bail!(
                "{} must be owned by root and not writable by group or others to run as a LaunchDaemon",
                path.display()
            );
        }
    }
    Ok(())
}

fn installed_owner_uid(plist: &str) -> Option<u32> {
    let key_tag = format!("<key>{OWNER_UID_ENV}</key>");
    let (_, rest) = plist.split_once(key_tag.as_str())?;
    let (_, after_open) = rest.split_once("<string>")?;
    let (value, _) = after_open.split_once("</string>")?;
    value.trim().parse().ok()
}

fn ensure_plist_is_free_for(owner: Owner) -> Result<()> {
    let existing = match fs::read_to_string(PLIST_PATH) {
        Ok(contents) => contents,
        Err(error) if error.kind() == ErrorKind::NotFound => return Ok(()),
        Err(error) => return Err(error).with_context(|| format!("read {PLIST_PATH}")),
    };
    match installed_owner_uid(&existing) {
        Some(uid) if uid != owner.uid => bail!(
            "the Helper is already installed for UID {uid}; \
             run `DClashHelperService uninstall` first"
        ),
        _ => Ok(()),
    }
}

fn install_service(explicit_uid: Option<u32>) -> Result<()> {
    let executable = std::env::current_exe().context("resolve helper executable path")?;
    ensure_root_owned(&executable)?;
    let owner = resolve_owner(explicit_uid)?;
    ensure_plist_is_free_for(owner)?;

    fs::create_dir_all(RUNTIME_DIR).with_context(|| format!("create {RUNTIME_DIR}"))?;
    fs::set_permissions(RUNTIME_DIR, fs::Permissions::from_mode(0o755))
        .with_context(|| format!("secure {RUNTIME_DIR}"))?;

    fs::write(PLIST_PATH, plist_contents(&executable, owner))
        .with_context(|| format!("write {PLIST_PATH}"))?;
    fs::set_permissions(PLIST_PATH, fs::Permissions::from_mode(0o644))
        .with_context(|| format!("secure {PLIST_PATH}"))?;

    let target = format!("system/{SERVICE_LABEL}");
    silence_launchctl(&["bootout", &target]);
    run_launchctl(&["bootstrap", "system", PLIST_PATH])?;
    run_launchctl(&["kickstart", "-k", &target])
}

fn uninstall_service() -> Result<()> {
    let target = format!("system/{SERVICE_LABEL}");
    silence_launchctl(&["bootout", &target]);
    for path in [PLIST_PATH, SOCKET_PATH] {
        match fs::remove_file(path) {
            Ok(()) => {}
            Err(error) if error.kind() == ErrorKind::NotFound => {}
            Err(error) => return Err(error).with_context(|| format!("remove {path}")),
        }
    }
    Ok(())
}

fn silence_launchctl(arguments: &[&str]) {
    let _ = Command::new("/bin/launchctl")
        .args(arguments)
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status();
}

fn run_launchctl(arguments: &[&str]) -> Result<()> {
    let status = Command::new("/bin/launchctl")
        .args(arguments)
        .status()
        .with_context(|| format!("run launchctl {}", arguments.join(" ")))?;
    if !status.success() {
        bail!("launchctl {} failed with {status}", arguments.join(" "));
    }
    Ok(())
}

fn run_service() -> Result<()> {
    ensure_core_sha256_configured()?;
    let owner = owner_from_env()?;
    let runtime = Runtime::new().context("create helper runtime")?;
    runtime.block_on(async move {
        let mut terminate = signal(SignalKind::terminate()).context("listen for SIGTERM")?;
        let mut interrupt = signal(SignalKind::interrupt()).context("listen for SIGINT")?;
        let shutdown = async move {
            tokio::select! {
                _ = terminate.recv() => {}
                _ = interrupt.recv() => {}
            }
        };
        let incoming = AuthorizedIncoming::bind(owner)?;
        warp::serve(routes())
            .serve_incoming_with_graceful_shutdown(incoming, shutdown)
            .await;
        release_managed_core_on_shutdown();
        let _ = fs::remove_file(SOCKET_PATH);
        Ok(())
    })
}

fn chown_socket_group(path: &Path, gid: u32) -> Result<()> {
    let c_path = CString::new(path.as_os_str().as_bytes())
        .context("socket path contains interior NUL")?;
    // SAFETY: `c_path` is NUL-terminated and valid for the duration of the call.
    if unsafe { libc::chown(c_path.as_ptr(), u32::MAX, gid as libc::gid_t) } != 0 {
        return Err(Error::last_os_error()).with_context(|| format!("chown {}", path.display()));
    }
    Ok(())
}

struct AuthorizedIncoming {
    listener: UnixListener,
    owner: Owner,
    retry: Option<Pin<Box<Sleep>>>,
}

impl AuthorizedIncoming {
    fn bind(owner: Owner) -> Result<Self> {
        fs::create_dir_all(RUNTIME_DIR).with_context(|| format!("create {RUNTIME_DIR}"))?;
        fs::set_permissions(RUNTIME_DIR, fs::Permissions::from_mode(0o755))
            .with_context(|| format!("secure {RUNTIME_DIR}"))?;
        if Path::new(SOCKET_PATH).exists() {
            fs::remove_file(SOCKET_PATH).with_context(|| format!("remove stale {SOCKET_PATH}"))?;
        }
        let listener =
            UnixListener::bind(SOCKET_PATH).with_context(|| format!("bind {SOCKET_PATH}"))?;
        chown_socket_group(Path::new(SOCKET_PATH), owner.gid)?;
        fs::set_permissions(SOCKET_PATH, fs::Permissions::from_mode(SOCKET_MODE))
            .with_context(|| format!("secure {SOCKET_PATH}"))?;
        Ok(Self {
            listener,
            owner,
            retry: None,
        })
    }
}

fn is_authorized_peer(stream: &UnixStream, owner: Owner) -> bool {
    matches!(stream.peer_cred(), Ok(credentials) if credentials.uid() == owner.uid)
}

impl Stream for AuthorizedIncoming {
    type Item = Result<UnixStream, Error>;

    fn poll_next(
        mut self: Pin<&mut Self>,
        context: &mut TaskContext<'_>,
    ) -> Poll<Option<Self::Item>> {
        loop {
            if let Some(retry) = self.retry.as_mut() {
                match retry.as_mut().poll(context) {
                    Poll::Ready(()) => self.retry = None,
                    Poll::Pending => return Poll::Pending,
                }
            }
            match self.listener.poll_accept(context) {
                Poll::Ready(Ok((stream, _))) => {
                    if is_authorized_peer(&stream, self.owner) {
                        return Poll::Ready(Some(Ok(stream)));
                    }
                }
                Poll::Ready(Err(error)) => {
                    log_message(format!("Helper could not accept a connection: {error}"));
                    self.retry = Some(Box::pin(tokio::time::sleep(ACCEPT_RETRY_DELAY)));
                }
                Poll::Pending => return Poll::Pending,
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_service_commands() {
        assert_eq!(service_command([]).unwrap(), ServiceCommand::Run);
        assert_eq!(
            service_command([OsString::from("install")]).unwrap(),
            ServiceCommand::Install { owner_uid: None }
        );
        assert_eq!(
            service_command([
                OsString::from("install"),
                OsString::from("--owner-uid"),
                OsString::from("501"),
            ])
            .unwrap(),
            ServiceCommand::Install {
                owner_uid: Some(501)
            }
        );
        assert_eq!(
            service_command([OsString::from("uninstall")]).unwrap(),
            ServiceCommand::Uninstall
        );
    }

    #[test]
    fn rejects_invalid_commands_and_root_owner() {
        assert!(service_command([OsString::from("unknown")]).is_err());
        assert!(service_command([OsString::from("install"), OsString::from("--owner-uid")]).is_err());
        assert!(service_command([
            OsString::from("install"),
            OsString::from("--owner-uid"),
            OsString::from("0"),
        ])
        .is_err());
        assert!(service_command([OsString::from("uninstall"), OsString::from("extra")]).is_err());
    }

    #[test]
    fn plist_names_label_owner_and_escapes_xml() {
        let plist = plist_contents(
            Path::new("/Applications/dclash & Co.app/Contents/MacOS/DClashHelperService"),
            Owner { uid: 501, gid: 20 },
        );

        assert!(plist.contains("<string>com.cloudrift.dclash.helper</string>"));
        assert!(plist.contains(
            "<string>/Applications/dclash &amp; Co.app/Contents/MacOS/DClashHelperService</string>"
        ));
        assert!(plist.contains("<key>DCLASH_HELPER_OWNER_UID</key>\n<string>501</string>"));
        assert!(plist.contains("<key>DCLASH_HELPER_OWNER_GID</key>\n<string>20</string>"));
        assert_eq!(installed_owner_uid(&plist), Some(501));
    }

    #[test]
    fn installed_owner_uid_handles_missing_key() {
        assert_eq!(installed_owner_uid("<plist><dict></dict></plist>"), None);
    }

    #[test]
    fn rejects_non_root_helper_binary() {
        let dir = std::env::temp_dir().join(format!("dclash-macos-helper-{}", std::process::id()));
        let _ = fs::create_dir_all(&dir);
        let binary = dir.join("DClashHelperService");
        fs::write(&binary, b"stub").unwrap();
        assert!(ensure_root_owned(&binary).is_err());
        let _ = fs::remove_dir_all(&dir);
    }
}
