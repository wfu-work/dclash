use interprocess::local_socket::tokio::{prelude::*, Stream};
use interprocess::local_socket::ListenerOptions;
use std::io;

#[cfg(any(windows, test))]
const LOCAL_SYSTEM_SID: &str = "S-1-5-18";

/// Restricts the listener to the current user (plus SYSTEM/Administrators on
/// Windows so an elevated Core started by the Helper can connect).
pub fn owner_only(options: ListenerOptions<'_>) -> io::Result<ListenerOptions<'_>> {
    #[cfg(target_os = "linux")]
    {
        use interprocess::os::unix::local_socket::ListenerOptionsExt as _;

        Ok(options.mode(0o600))
    }
    #[cfg(windows)]
    {
        use interprocess::os::windows::local_socket::ListenerOptionsExt as _;

        let own_sid = windows_access::process_sid(std::process::id())?;
        let sd = windows_access::build_owner_pipe_sd(&own_sid)?;
        Ok(options.security_descriptor(sd))
    }
    #[cfg(all(not(target_os = "linux"), not(windows)))]
    {
        Ok(options)
    }
}

pub fn restrict_socket(path: &str) -> io::Result<()> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;

        std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600))?;
    }
    #[cfg(windows)]
    {
        let _ = path;
    }
    Ok(())
}

/// Reports the admitted peer's process ID where the platform knows it.
pub fn admit(stream: &Stream) -> io::Result<Option<u32>> {
    let credentials = stream.peer_creds()?;
    #[cfg(unix)]
    {
        let peer_uid = credentials
            .euid()
            .ok_or_else(|| denied("peer user ID is unavailable".into()))?;
        // SAFETY: geteuid() takes no arguments and cannot fail.
        let own_uid = unsafe { libc::geteuid() };
        if !is_permitted_uid(peer_uid, own_uid) {
            return Err(denied(format!(
                "peer uid {peer_uid} is neither {own_uid} nor root"
            )));
        }
    }
    #[cfg(windows)]
    {
        let peer_pid = credentials
            .pid()
            .ok_or_else(|| denied("peer process ID is unavailable".into()))?;
        let own_sid = windows_access::process_sid(std::process::id())?;
        let peer_sid = windows_access::process_sid(peer_pid)
            .map_err(|error| denied(format!("peer SID is unavailable: {error}")))?;
        if !is_permitted_sid(&peer_sid, &own_sid) {
            return Err(denied(format!(
                "peer SID {peer_sid} is neither {own_sid} nor LocalSystem"
            )));
        }
        return Ok(Some(peer_pid));
    }
    #[allow(clippy::useless_conversion)]
    Ok(credentials.pid().and_then(|pid| u32::try_from(pid).ok()))
}

fn denied(reason: String) -> io::Error {
    io::Error::new(io::ErrorKind::PermissionDenied, reason)
}

#[cfg(unix)]
fn is_permitted_uid(peer_uid: libc::uid_t, own_uid: libc::uid_t) -> bool {
    peer_uid == own_uid || peer_uid == 0
}

#[cfg(any(windows, test))]
fn is_permitted_sid(peer_sid: &str, own_sid: &str) -> bool {
    peer_sid.eq_ignore_ascii_case(own_sid) || peer_sid.eq_ignore_ascii_case(LOCAL_SYSTEM_SID)
}

#[cfg(any(windows, test))]
fn owner_pipe_sddl(own_sid: &str) -> String {
    // Protected DACL granting full access only to LocalSystem, Administrators,
    // and the owning desktop account.
    format!("D:P(A;;GA;;;SY)(A;;GA;;;BA)(A;;GA;;;{own_sid})")
}

#[cfg(windows)]
mod windows_access {
    use super::owner_pipe_sddl;
    use interprocess::os::windows::security_descriptor::{
        AsSecurityDescriptorExt as _, BorrowedSecurityDescriptor, SecurityDescriptor,
    };
    use std::ffi::c_void;
    use std::io;
    use std::ptr::null_mut;
    use windows_sys::Win32::Foundation::{CloseHandle, LocalFree, HANDLE};
    use windows_sys::Win32::Security::Authorization::{
        ConvertSidToStringSidW, ConvertStringSecurityDescriptorToSecurityDescriptorW,
        SDDL_REVISION_1,
    };
    use windows_sys::Win32::Security::{
        GetTokenInformation, TokenUser, PSECURITY_DESCRIPTOR, TOKEN_QUERY, TOKEN_USER,
    };
    use windows_sys::Win32::System::Threading::{
        OpenProcess, OpenProcessToken, PROCESS_QUERY_LIMITED_INFORMATION,
    };

    struct Handle(HANDLE);

    impl Drop for Handle {
        fn drop(&mut self) {
            // SAFETY: handle came from a successful Open* call.
            unsafe {
                CloseHandle(self.0);
            }
        }
    }

    pub(super) fn build_owner_pipe_sd(own_sid: &str) -> io::Result<SecurityDescriptor> {
        let sddl = owner_pipe_sddl(own_sid);
        let wide: Vec<u16> = sddl.encode_utf16().chain(std::iter::once(0)).collect();
        let mut raw_sd: PSECURITY_DESCRIPTOR = null_mut();
        // SAFETY: wide is NUL-terminated and lives across the call; raw_sd is
        // freed via LocalFree after cloning into an owned absolute descriptor.
        let ok = unsafe {
            ConvertStringSecurityDescriptorToSecurityDescriptorW(
                wide.as_ptr(),
                SDDL_REVISION_1,
                &mut raw_sd,
                null_mut(),
            )
        };
        if ok == 0 || raw_sd.is_null() {
            return Err(io::Error::last_os_error());
        }
        let cloned = unsafe { BorrowedSecurityDescriptor::from_ptr(raw_sd as *const c_void) }
            .to_owned_sd();
        unsafe {
            LocalFree(raw_sd as *mut c_void);
        }
        cloned
    }

    pub(super) fn process_sid(pid: u32) -> io::Result<String> {
        unsafe {
            let process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid);
            if process.is_null() {
                return Err(io::Error::last_os_error());
            }
            let process = Handle(process);

            let mut token: HANDLE = null_mut();
            if OpenProcessToken(process.0, TOKEN_QUERY, &mut token) == 0 || token.is_null() {
                return Err(io::Error::last_os_error());
            }
            let token = Handle(token);

            let mut length = 0u32;
            GetTokenInformation(token.0, TokenUser, null_mut(), 0, &mut length);
            if length == 0 {
                return Err(io::Error::last_os_error());
            }
            let mut buffer = vec![0u64; (length as usize).div_ceil(8)];
            if GetTokenInformation(
                token.0,
                TokenUser,
                buffer.as_mut_ptr() as *mut c_void,
                length,
                &mut length,
            ) == 0
            {
                return Err(io::Error::last_os_error());
            }
            let user = &*(buffer.as_ptr() as *const TOKEN_USER);
            let mut wide: *mut u16 = null_mut();
            if ConvertSidToStringSidW(user.User.Sid, &mut wide) == 0 || wide.is_null() {
                return Err(io::Error::last_os_error());
            }
            let mut len = 0;
            while *wide.add(len) != 0 {
                len += 1;
            }
            let sid = String::from_utf16_lossy(std::slice::from_raw_parts(wide, len));
            LocalFree(wide as *mut c_void);
            Ok(sid)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{is_permitted_sid, owner_pipe_sddl};
    #[cfg(unix)]
    use super::is_permitted_uid;

    #[cfg(unix)]
    #[test]
    fn admits_the_socket_owner() {
        assert!(is_permitted_uid(501, 501));
    }

    #[cfg(unix)]
    #[test]
    fn admits_root_because_the_core_runs_privileged_for_tun() {
        assert!(is_permitted_uid(0, 501));
    }

    #[cfg(unix)]
    #[test]
    fn rejects_every_other_user() {
        assert!(!is_permitted_uid(502, 501));
        assert!(!is_permitted_uid(501, 0));
    }

    #[test]
    fn windows_pipe_admits_owner_and_local_system_only() {
        let owner = "S-1-5-21-1004336348-1177238915-682003330-1001";
        assert!(is_permitted_sid(owner, owner));
        assert!(is_permitted_sid(&owner.to_lowercase(), owner));
        assert!(is_permitted_sid("S-1-5-18", owner));
        assert!(!is_permitted_sid("S-1-5-21-1004336348-1177238915-682003330-1002", owner));
        assert!(!is_permitted_sid("S-1-1-0", owner));
    }

    #[test]
    fn windows_pipe_sddl_uses_protected_owner_system_admin_dacl() {
        let owner = "S-1-5-21-1-2-3-1001";
        assert_eq!(
            owner_pipe_sddl(owner),
            "D:P(A;;GA;;;SY)(A;;GA;;;BA)(A;;GA;;;S-1-5-21-1-2-3-1001)"
        );
    }
}
